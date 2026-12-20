import CreateOptions
import OpenAPIKit
import Foundation

// TODO: When parsing additionalProperties remove known keys
final class Templates {
    
    let options: GenerateOptions

    var access: String {
        guard options.access != .internal else { return ""}
        return options.access.rawValue + " "
    }

    init(options: GenerateOptions) {
        self.options = options
    }

    // MARK: Entity

    /// Generates an entity declaration:
    ///
    ///     public struct <name>: Decodable {
    ///         <contents>
    ///     }
    func entity(name: TypeName, contents: [String], protocols: Protocols) -> String {
        switch options.entities.preferredType(of: name.rawValue) {
        case .struct:
            return self.struct(name: name, contents: contents, protocols: protocols)
        case .class:
            return self.class(name: name, isFinal: false, contents: contents, protocols: protocols)
        case .finalClass:
            return self.class(name: name, isFinal: true, contents: contents, protocols: protocols)
        }
    }

    func `struct`(name: TypeName, contents: [String], protocols: Protocols) -> String {
        let access = options.access == .internal ? "" : options.access.rawValue
        let lhs = [access, "struct", name.rawValue].filter { !$0.isEmpty }
        let rhs = protocols.sorted()
        return declaration(lhs: lhs, rhs: rhs, contents: contents)
    }

    func `class`(name: TypeName, isFinal: Bool, contents: [String], protocols: Protocols) -> String {
        let type = isFinal ? "final class" : "class"
        let access = options.access == .internal ? "" : options.access.rawValue
        let lhs = [access, type, name.rawValue].filter { !$0.isEmpty }
        let rhs = ([options.entities.baseClass] + protocols.sorted()).compactMap { $0 }
        return declaration(lhs: lhs, rhs: rhs, contents: contents)
    }

    private func declaration(lhs: [String], rhs: [String], contents: [String]) -> String {
        let lhs = lhs.joined(separator: " ")
        let rhs = rhs.joined(separator: ", ")
        return """
        \(rhs.isEmpty ? lhs : "\(lhs): \(rhs)") {
        \(contents.joined(separator: "\n\n").indented)
        }
        """
    }

    func codingKeys(for properties: [Property]) -> String? {
        guard properties.contains(where: { $0.name.rawValue != $0.key }) else {
            return nil
        }
        let cases: [String] = properties.map { self.case(name: $0.name.rawValue, value: $0.key) }
        return """
        private enum CodingKeys: String, CodingKey {
        \(cases.joined(separator: "\n").indented)
        }
        """
    }

    // MARK: Enum

    func enumOneOf(name: TypeName, contents: [String], protocols: Protocols) -> String {
        return """
        \(access)enum \(name): \(protocols.sorted().joined(separator: ", ")) {
        \(contents.joined(separator: "\n\n").indented)
        }
        """
    }

    func `case`(property: Property) -> String {
        "case \(property.name)(\(property.type))"
    }

    func `case`(name: String, value: String) -> String {
        if name.trimmingCharacters(in: CharacterSet.ticks) != value {
            let value = value.isEscapingNeeded ? "#\"\(value)\"#" : "\"\(value)\""
            return "case \(name) = \(value)"
        } else {
            return "case \(name)"
        }
    }

    func enumOfStrings(name: TypeName, contents: String) -> String {
        return """
        \(access)enum \(name): String, Codable, CaseIterable, Sendable {
        \(contents.indented)
        }
        """
    }

    /// A string enum that survives values added to the API after generation.
    ///
    /// `RawRepresentable` is satisfied by a non-failable `init(rawValue:)`, so callers
    /// keep `Type(rawValue:)` and `.rawValue` but never get `nil`. `allCases` lists only
    /// the documented cases; `.unknown` carries the value the server actually sent.
    func openEnumOfStrings(name: TypeName, cases: [(name: String, key: String)], protocols: Protocols) -> String {
        let caseNames = Set(cases.map { $0.name.replacingOccurrences(of: "`", with: "") })
        var unknownCase = "unknown"
        if caseNames.contains(unknownCase) {
            unknownCase = "unknownValue"
            var suffix = 2
            while caseNames.contains(unknownCase) {
                unknownCase = "unknownValue\(suffix)"
                suffix += 1
            }
        }
        let conformances = protocols.rawValue
            .union(["CaseIterable", "Hashable", "RawRepresentable", "Sendable"])
            .sorted()
            .joined(separator: ", ")
        func literal(_ value: String) -> String {
            value.isEscapingNeeded ? "#\"\(value)\"#" : "\"\(value)\""
        }
        var lines: [String] = ["\(access)enum \(name): \(conformances) {"]
        lines += cases.map { "    case \($0.name)" }
        lines += [
            "    /// A value added to the API after this client was generated.",
            "    case \(unknownCase)(String)",
            "",
            "    \(access)init(rawValue: String) {",
            "        switch rawValue {",
        ]
        lines += cases.map { "        case \(literal($0.key)): self = .\($0.name)" }
        lines += [
            "        default: self = .\(unknownCase)(rawValue)",
            "        }",
            "    }",
            "",
            "    \(access)var rawValue: String {",
            "        switch self {",
        ]
        lines += cases.map { "        case .\($0.name): return \(literal($0.key))" }
        lines += [
            "        case .\(unknownCase)(let value): return value",
            "        }",
            "    }",
            "",
            "    \(access)static var allCases: [\(name)] {",
            "        [\(cases.map { ".\($0.name)" }.joined(separator: ", "))]",
            "    }",
            "",
            "    \(access)init(from decoder: Decoder) throws {",
            "        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))",
            "    }",
            "",
            "    \(access)func encode(to encoder: Encoder) throws {",
            "        var container = encoder.singleValueContainer()",
            "        try container.encode(rawValue)",
            "    }",
            "}",
        ]
        return lines.joined(separator: "\n")
    }

    // MARK: Query Parameters

    func asQuery(properties: [Property]) -> String {
        """
        \(access)var asQuery: [(String, String?)] {
        \(asQueryContents(properties).indented)
        }
        """
    }

    private func asQueryContents(_ properties: [Property]) -> String {
        var encoderParameters: [String] = []
        // Instead of passing `explode: false` too all individual calls,
        // try to set it once on an URLQueryEncoder itself
        if properties.filter({ !$0.explode }).count >= 2 &&
            properties.allSatisfy({ !$0.explode || $0.type.isBuiltin }) {
            encoderParameters.append("explode: false")
        }
        var encoder = "encoder"
        while properties.contains(where: { $0.name.rawValue == encoder }) { encoder += "Value" }
        let statements = properties.map { asQuery($0, encoder: encoder, encoderParameters: encoderParameters) }
        return """
        let \(encoder) = URLQueryEncoder(\(encoderParameters.joined(separator: ", ")))
        \(statements.joined(separator: "\n"))
        return \(encoder).items
        """
    }

    private func asQuery(_ property: Property, encoder: String = "encoder", encoderParameters: [String] = []) -> String {
        var parameters: [String] = []
        if !property.explode && !encoderParameters.contains("explode: false") { parameters.append("explode: false") }
        switch property.style {
        case .pipeDelimited: parameters.append("delimiter: \"|\"")
        case .spaceDelimited: parameters.append("delimiter: \" \"")
        case .deepObject: parameters.append("isDeepObject: true")
        default: break // Do nothing
        }
        parameters = [property.name.rawValue, "forKey: \(stringLiteral(property.key))"] + parameters
        return "\(encoder).encode(\(parameters.joined(separator: ", ")))"
    }

    private func delimeter(for style: OpenAPI.Parameter.SchemaContext.Style?) -> String {
        switch style {
        case .pipeDelimited: return "|"
        case .spaceDelimited: return " "
        default: return ","
        }
    }

    func enumAsQuery(properties: [Property]) -> String {
        let statements: [String] = properties.map {
            var property = $0
            property.key = "value"
            property.name = PropertyName("value")
            return "case .\($0.name)(let value): \(asQuery(property))"
        }
        let contents = """
        switch self {
        \(statements.joined(separator: "\n"))
        }
        """
        return """
        \(access)var asQuery: [(String, String?)] {
            let encoder = URLQueryEncoder()
        \(contents.indented)
            return encoder.items
        }
        """
    }

    /// Example:
    ///
    ///     private func makeGetQuery(_ perPage: Int?, _ page: Int?) -> [(String, String?)] {
    ///         [("per_page", perPage?.asQueryValue), ("page", page?.asQueryValue)]
    ///     }
    func asQueryInline(name: String, properties: [Property], isStatic: Bool) -> String {
        let arguments = properties.map { "_ \($0.name): \($0.type)\($0.isOptional ? "?" : "")" }.joined(separator: ", ")
        return """
        private \(isStatic ? "static " : "" )func \(name)(\(arguments)) -> [(String, String?)] {
        \(asQueryContents(properties).indented)
        }
        """
    }

    /// Example:
    ///
    ///     [("token": accessToken)]
    func asKeyValuePairs(_ properties: [Property]) -> String {
        let pairs: [String] = properties.map {
            let value = $0.type.isString ? $0.name.rawValue : "String(\($0.name))"
            return "(\(stringLiteral($0.key)), \(value))"
        }
        return "[\(pairs.joined(separator: ", "))]"
    }

    func asURLEncodedBody(name: String, _ isOptional: Bool) -> String {
        if isOptional {
            return "\(name).map { URLQueryString.encode(URLQueryEncoder.encode($0).items) }"
        }
        return "URLQueryString.encode(URLQueryEncoder.encode(\(name)).items)"
    }

    // MARK: Init

    func initializer(properties: [Property]) -> String {
        guard !properties.isEmpty else {
            return "public init() {}"
        }
        let statements = properties.map {
            let defaultValue = ($0.isOptional && $0.defaultValue != nil) ? " ?? \($0.defaultValue!)" : ""
            return "self.\($0.name.accessor) = \($0.name)\(defaultValue)"
        }.joined(separator: "\n")
        let arguments = properties.map {
            "\($0.name): \($0.type)\($0.type.isPatchField ? " = .omitted" : ($0.isOptional ? "? = nil" : ""))"
        }.joined(separator: ", ")
        return """
        \(access)init(\(arguments)) {
        \(statements.indented)
        }
        """
    }

    // MARK: Decodable

    func decode(properties: [Property], isUsingCodingKeys: Bool) -> String {
        properties
            .map { decode(property: $0, isUsingCodingKeys: isUsingCodingKeys) }
            .joined(separator: "\n")
    }

    /// Generates a decode statement.
    ///
    ///     self.id = values.decode(Int.self, forKey: "id")
    func decode(property: Property, isUsingCodingKeys: Bool) -> String {
        let decode = property.isOptional && !property.isRequiredNullable ? "decodeIfPresent" : "decode"
        let type = "\(property.type)\(property.isRequiredNullable ? "?" : "")"
        let key = isUsingCodingKeys ? ".\(property.name)" : "\"\(property.key)\""
        let defaultValue = (property.isOptional && property.defaultValue != nil) ? " ?? \(property.defaultValue!)" : ""
        if property.isOptional && !property.isRequiredNullable && (property.rejectsNull || property.type.isOptional) {
            let missing = property.defaultValue ?? "nil"
            let present = property.defaultValue == nil ? "Optional.some(try values.decode(\(type).self, forKey: \(key)))" : "try values.decode(\(type).self, forKey: \(key))"
            return "self.\(property.name.accessor) = values.contains(\(key)) ? \(present) : \(missing)"
        }
        return "self.\(property.name.accessor) = try values.\(decode)(\(type).self, forKey: \(key))\(defaultValue)"
    }

    func defaultValue(for property: Property) -> String {
        guard let value = property.defaultValue, !value.isEmpty, property.isOptional else {
            return ""
        }
        return " ?? \(value)"
    }

    /// Generated decoding of the directly inlined nested object.
    ///
    ///     self.animal = try Animal(from: decoder)
    func decodeFromDecoder(property: Property) -> String {
        "self.\(property.name.accessor) = try \(property.type)(from: decoder)"
    }

    func initFromDecoder(properties: [Property], isUsingCodingKeys: Bool) -> String {
        initFromDecoder(contents: decode(properties: properties, isUsingCodingKeys: isUsingCodingKeys), isUsingCodingKeys: isUsingCodingKeys)
    }

    func initFromDecoder(contents: String, needsValues: Bool = true, isUsingCodingKeys: Bool) -> String {
        let codingKeys = isUsingCodingKeys ? "CodingKeys.self" : "StringCodingKey.self"
        let values = needsValues ? "let values = try decoder.container(keyedBy: \(codingKeys))\n" : ""
        return """
        \(access)init(from decoder: Decoder) throws {
        \((values + contents).indented)
        }
        """
    }

    func initFromDecoderAnyOf(properties: [Property], allowsNull: Bool = false) -> String {
        let attempts = properties.enumerated().map { index, property in
            "let decodedValue\(index) = try? container.decode(\(property.type).self)"
        }.joined(separator: "\n")
        var matches = properties.indices.map { "decodedValue\($0) != nil" }
        if allowsNull { matches.append("container.decodeNil()") }
        let condition = matches.isEmpty ? "false" : matches.joined(separator: " || ")
        let contents = properties.enumerated().map { index, property in
            "self.\(property.name.accessor) = decodedValue\(index)\(defaultValue(for: property))"
        }.joined(separator: "\n")
        let typesList = properties.map(\.type.name.rawValue).joined(separator: ", ")
        return """
        \(access)init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
        \(attempts.indented)
            guard \(condition) else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Data could not be decoded as any of the expected types (\(typesList))."
                )
            }
        \(contents.indented)
        }
        """
    }

    func initFromDecoderOneOf(properties: [Property]) -> String {
        var statements = ""
        for property in properties {
            statements += """
            if let value = try? container.decode(\(property.type).self) {
                self = .\(property.name)(value)
            } else
            """
            statements += " "
        }

        let typesList = properties.map(\.type.name.rawValue).joined(separator: ", ")
        statements += """
        {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Data could not be decoded as any of the expected types (\(typesList))."
            )
        }
        """

        return """
        \(access)init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
        \(statements.indented)
        }
        """
    }

    func initFromDecoderOneOfWithDiscriminator(properties: [Property], discriminator: Discriminator) -> String {
        var enumCases: [String] = []
        var statements = ""
        var discriminatorCaseNameDeduplicator = NameDeduplicator()
        for property in properties {
            let correspondingMappings = discriminator.correspondingMappings(for: property)
            for mapping in correspondingMappings {
                let discriminatorCaseName = discriminatorCaseNameDeduplicator.add(
                    name: PropertyName(processing: mapping.key, options: options).rawValue
                )
                enumCases.append(self.case(name: discriminatorCaseName, value: mapping.key))
                statements += """
                case .\(discriminatorCaseName): self = .\(property.name)(try container.decode(\(property.type).self))

                """
            }
        }

        return """
        \(access)init(from decoder: Decoder) throws {

            enum DiscriminatorValue: String, Decodable {
        \(enumCases.joined(separator: "\n").indented(count: 2))
            }

            struct Discriminator: Decodable {
                let \(discriminator.propertyName): DiscriminatorValue
            }

            let container = try decoder.singleValueContainer()
            let discriminatorValue = try container.decode(Discriminator.self).\(discriminator.propertyName)

            switch discriminatorValue {
        \(statements.indented)
            }
        }
        """
    }

    func encodeOneOf(properties: [Property]) -> String {
        let statements: [String] = properties.map {
            "case .\($0.name)(let value): try container.encode(value)"
        }

        return """
        \(access)func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
        \(statements.joined(separator: "\n").indented)
            }
        }
        """
    }

    func encodeAnyOf(properties: [Property], allowsNull: Bool = false) -> String {
        let statements = properties.map {
            "if let value = \($0.name) { try container.encode(value) }"
        }
        return """
        \(access)func encode(to encoder: Encoder) throws {
            let container = AnyOfEncoder(encoder: encoder)
        \(statements.joined(separator: "\n").indented)
            try container.finish(allowsNull: \(allowsNull))
        }
        """
    }

    // MARK: Encodable

    func encode(properties: [Property]) -> String {
        let contents = properties.map {
            let encode = $0.isOptional && !$0.isRequiredNullable ? "encodeIfPresent" : "encode"
            let getter = $0.name.rawValue == "values" ? "self.values" : $0.name.rawValue
            return "try values.\(encode)(\(getter), forKey: \"\($0.key)\")"
        }.joined(separator: "\n")

        return """
        \(access)func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: StringCodingKey.self)
        \(contents.indented)
        }
        """
    }

    // MARK: Properties

    /// Generates a list of properties.
    func properties(_ properties: [Property], isReadonly: Bool) -> String {
        properties
            .map { property($0, isReadonly: isReadonly) }
            .joined(separator: "\n")
    }

    /// Generates a property with comments and everything.
    ///
    ///     public var files: [Files]?
    func property(_ property: Property, isReadonly: Bool) -> String {
        var output = ""
        if let metadata = property.metadata {
            output += comments(for: metadata, name: property.name.rawValue, isProperty: true)
        }
        let isOptional = property.isOptional && property.defaultValue == nil
        output += "\(access)\(isReadonly ? "let" : "var") \(property.name): \(property.type)\(isOptional ? "?" : "")"
        return output
    }

    // MARK: Typealias

    func `typealias`(name: DeclarationName, type: DeclarationName) -> String {
        "\(access)typealias \(name) = \(type)"
    }

    // MARK: Comments

    /// Generates inline comments for a declaration containing a title, description, and examples.
    func comments(for metadata: DeclarationMetadata, name: String, isProperty: Bool = false) -> String {
        guard options.commentsEnabled else { return "" }
        let options = options.commentOptions
        var output = ""

        var title = metadata.title ?? ""
        var description = metadata.description ?? ""
        if title == description && options.contains(.title) && options.contains(.description) {
            description = ""
        }
        if title.components(separatedBy: .whitespaces).joined(separator: "").caseInsensitiveCompare(name) == .orderedSame {
            title = ""
        }

        if options.contains(.title), !title.isEmpty {
            let title = options.contains(.capitalized) ? title.capitalizingFirstLetter() : title
            for line in title.lines {
                output += "/// \(line)\n"
            }
        }
        if options.contains(.description), !description.isEmpty, description != metadata.title {
            if !output.isEmpty {
                output += "///\n"
            }
            let description = options.contains(.capitalized) ? description.capitalizingFirstLetter() : description
            for line in description.lines {
                output += "/// \(line)\n"
            }
        }
        if options.contains(.example), let example = metadata.example?.value {
            let value: String

            if let example = example as? String, !example.hasPrefix("\"") {
                value = "\"\(example)\""
            } else if let example = example as? [String] {
                value = "\(example)"
            } else if let example = example as? [Int] {
                value = "\(example)"
            } else if let example = example as? [Bool] {
                value = "\(example)"
            } else if JSONSerialization.isValidJSONObject(example) {
                let data = try? JSONSerialization.data(withJSONObject: example, options: [.prettyPrinted, .sortedKeys])
                value = String(data: data ?? Data(), encoding: .utf8) ?? ""
            } else {
                value = "\(example)"
            }
            if value.count > 1 { // Only display if it's something substantial
                if !output.isEmpty {
                    output += "///\n"
                }
                let lines = value.lines
                if lines.count == 1 {
                    output += "/// Example: \(value)\n"
                } else {
                    output += "/// Example:\n///\n"
                    for line in lines {
                        output += "/// \(line)\n"
                    }
                }
            }
        }
        if options.contains(.externalDocumentation), let docsURL = metadata.externalDocsURL {
            if !output.isEmpty {
                output += "///\n"
            }
            // I tried to use `seealso`, but Xcode doesn't render it
            output += "/// [\(metadata.externalDocsDescription ?? "External Documentation")](\(docsURL.absoluteString))\n"
        }
        if self.options.annotateDeprecations, metadata.isDeprecated {
            // We can't mark properties deprecated because then initialier and
            // encoder will start throwing warnings.
            if isProperty {
                if !output.isEmpty {
                    output += "///\n"
                }
                output += "/// - warning: Deprecated.\n"
            } else {
                output += deprecated
            }
        }
        return output
    }

    // MARK: Method

    func methodOrProperty(name: String, parameters: [String] = [], returning type: String, contents: String, isStatic: Bool) -> String {
        if parameters.isEmpty {
            return property(name: name, returning: type, contents: contents, isStatic: isStatic)
        } else {
            return method(name: name, parameters: parameters, returning: type, contents: contents, isStatic: isStatic)
        }
    }

    func method(name: String, parameters: [String] = [], returning type: String, contents: String, isStatic: Bool) -> String {
        """
        \(isStatic ? "static " : "")\(access)func \(name)(\(parameters.joined(separator: ", "))) -> \(type) {
        \(contents.indented)
        }
        """
    }

    func property(name: String, returning type: String, contents: String, isStatic: Bool) -> String {
        """
        \(isStatic ? "static " : "")\(access)var \(name): \(type) {
        \(contents.indented)
        }
        """
    }

    // MARK: Headers

    func headers(name: String, contents: String) -> String {
        """
        \(access)enum \(name) {
        \(contents.indented)
        }
        """
    }

    func header(for property: Property, header: OpenAPI.Header) -> String {
        var name = property.name.rawValue
        if property.key.hasPrefix("x-") || property.key.hasPrefix("X-") {
            name = PropertyName(processing: String(property.key.dropFirst(2)), options: options).rawValue
        }
        var output = ""
        if options.commentsEnabled, options.commentOptions.contains(.description),
           let description = header.description, !description.isEmpty {
            let description = options.commentOptions.contains(.capitalized) ? description.capitalizingFirstLetter() : description
            for line in description.lines {
                output += "/// \(line)\n"
            }
        }
        if options.annotateDeprecations, header.deprecated {
            output += deprecated
        }
        output += """
        \(access)static let \(name) = HTTPHeader<\(property.type)>(field: \"\(property.key)\")
        """
        return output
    }

    // MARK: Paths

    func pathEntity(name: String, subpath: String, operations: [String]) -> String {
        let contents = ["""
        /// Path: `\(subpath)`
        \(access)let path: String
        """] + operations
        return """
        \(access)struct \(name) {
        \(contents.joined(separator: "\n\n").indented)
        }
        """
    }

    func pathExtension(of extensionOf: String, component: String, type: TypeName, isTopLevel: Bool, path: String, parameters: [PathParameter], contents: String) -> String {
        let stat = isTopLevel ? "static " : ""
        if let first = parameters.first {
            var segment = component
            for parameter in parameters {
                segment = segment.replacingOccurrences(of: "{\(parameter.key)}", with: parameter.interpolation)
            }
            let parent = parameters.contains { $0.name.rawValue == "path" } ? "self.path" : "path"
            let prefix = isTopLevel ? "" : "\\(\(parent))"
            let arguments = parameters.enumerated().map { index, parameter in
                "\(index == 0 ? "_ " : "")\(parameter.name): \(parameter.type)"
            }.joined(separator: ", ")
            return """
            extension \(extensionOf) {
                \(access)\(stat)func \(first.name)(\(arguments)) -> \(type) {
                    \(type)(path: "\(prefix)/\(segment)")
                }

            \(contents.indented)
            }
            """
        } else {
            return """
            extension \(extensionOf) {
                \(access)\(stat)var \(PropertyName(processing: type.rawValue, options: options)): \(type) {
                    \(type)(path: \(isTopLevel ? "\"\(path)\"" : ("path + \"/\(component)\"")))
                }

            \(contents.indented)
            }
            """
        }
    }

    func extensionOf(_ type: String, contents: String) -> String {
        """
        extension \(type) {
        \(contents.indented)
        }
        """
    }

    // MARK: Typed Errors

    /// Generates a typed error enum conforming to `RequestError`.
    ///
    /// Includes API-spec cases, an `unhandled` catch-all, and the required
    /// `decode(statusCode:data:decoder:)` and `unhandled(_:)` methods.
    ///
    /// With a `codeProperty`, the body's code is read from it first: a case
    /// with known codes decodes only those, and the fallback keeps the code.
    func errorEnum(name: String, cases: [ErrorEnumCase], details: [String]) -> String {
        let codeProperty = options.paths.errorCodeProperty
        var caseDecls = cases.map { errorCase($0) }
        caseDecls.append("case unhandled(any Swift.Error)")

        let readsCode = codeProperty != nil
        // OpenAPI gives explicit statuses precedence over ranges and default,
        // regardless of how the document happens to order its responses.
        let exact = cases.filter { $0.statusCode != nil }
        let ranges = cases.filter { $0.isRange }
        let fallback = cases.filter { $0.isDefault }
        let hasCatchAll = !ranges.isEmpty || !fallback.isEmpty
        var decodeBody = (exact + ranges + fallback).map { errorDecodeCase($0, hasCatchAll: hasCatchAll) }
        // If there's no `default` case from the spec, add a fallback that wraps
        // the undocumented response as an unhandled error.
        let hasFallback = fallback.isEmpty
        if hasFallback {
            let code = readsCode ? ", code: code" : ""
            decodeBody.append("default: return .unhandled(APIError.unacceptableStatusCode(statusCode\(code)))")
        }

        var decodeStatements: [String] = []
        if let codeProperty, hasFallback || cases.contains(where: { $0.codes != nil }) {
            decodeStatements.append("let code = APIError.responseCode(in: data, property: \(stringLiteral(codeProperty)))")
        }
        decodeStatements.append("""
        switch statusCode {
        \(decodeBody.joined(separator: "\n"))
        }
        """)

        let decodeMethod = """
        \(access)static func decode(statusCode: Int, data: Data, decoder: JSONDecoder) throws -> Self {
        \(decodeStatements.joined(separator: "\n").indented)
        }
        """

        // With no documented cases, `unhandled` is the only one: a `default`
        // would never run.
        let underlyingError = cases.isEmpty ? """
        \(access)var underlyingError: (any Swift.Error)? {
            switch self {
            case .unhandled(let error): return error
            }
        }
        """ : """
        \(access)var underlyingError: (any Swift.Error)? {
            switch self {
            case .unhandled(let error): return error
            default: return nil
            }
        }
        """

        var statusCodeCases = cases.compactMap { errorStatusCodeCase($0) }
        statusCodeCases.append("case .unhandled(let error): return (error as? APIError)?.statusCode")
        let statusCode = """
        \(access)var statusCode: Int? {
            switch self {
        \(statusCodeCases.map { "    \($0)" }.joined(separator: "\n"))
            }
        }
        """

        var members = [caseDecls.joined(separator: "\n"), decodeMethod, statusCode, underlyingError]
        if let codeProperty {
            members.append("\(access)static var errorCodeProperty: String? { \(stringLiteral(codeProperty)) }")
        }
        if !details.isEmpty {
            members.append("""
            \(access)var errorDetails: (code: String?, message: String?) {
                switch self {
            \(details.joined(separator: "\n").indented)
                case .unhandled: return (nil, nil)
                }
            }
            """)
        }
        let contents = members.joined(separator: "\n\n")

        return """
        \(access)enum \(name): RequestError {
        \(contents.indented)
        }
        """
    }

    private func errorCase(_ c: ErrorEnumCase) -> String {
        let bodyParam = c.bodyType.map { "(\($0))" } ?? ""
        if c.isDefault || c.isRange {
            let bodyPart = c.bodyType.map { ", \($0)" } ?? ""
            return "case \(c.name)(statusCode: Int\(bodyPart))"
        }
        return "case \(c.name)\(bodyParam)"
    }

    /// Generates a `statusCode` switch case mapping each error case to its
    /// documented HTTP status code.
    private func errorStatusCodeCase(_ c: ErrorEnumCase) -> String? {
        if c.isDefault || c.isRange {
            let binding = c.bodyType == nil ? "(let statusCode)" : "(let statusCode, _)"
            return "case .\(c.name)\(binding): return statusCode"
        }
        if let statusCode = c.statusCode {
            return "case .\(c.name): return \(statusCode)"
        }
        return nil
    }

    private func errorDecodeCase(_ c: ErrorEnumCase, hasCatchAll: Bool) -> String {
        var label: String
        var arguments: [String] = []
        if let status = c.statusCode {
            label = "case \(status)"
        } else {
            label = c.isDefault ? "default" : "case \(rangePattern(for: c.name))"
            arguments.append("statusCode: statusCode")
        }

        var statements: [String] = []
        if let codes = c.codes {
            let condition = codes.map { "code == \(stringLiteral($0))" }.joined(separator: " || ")
            if hasCatchAll {
                // A mismatched code must not fall through to a broader schema.
                statements.append("guard \(condition) else { return .unhandled(APIError.unacceptableStatusCode(statusCode, code: code)) }")
            } else {
                label += " where " + condition
            }
        }
        if let type = c.bodyType {
            switch c.bodyEncoding {
            case .binary:
                arguments.append("data")
            case .text:
                statements.append("guard let text = String(data: data, encoding: .utf8) else { throw URLError(.badServerResponse) }")
                arguments.append("text")
            case .json:
                arguments.append("try decoder.decode(\(type).self, from: data)")
            }
        }
        let payload = arguments.isEmpty ? "" : "(\(arguments.joined(separator: ", ")))"
        let result = "return .\(c.name)\(payload)"
        if statements.isEmpty { return "\(label): \(result)" }
        statements.append(result)
        return "\(label):\n" + statements.joined(separator: "\n").indented
    }

    func stringLiteral(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
        return "\"\(escaped)\""
    }

    private func rangePattern(for caseName: String) -> String {
        switch caseName {
        case "informational": return "100..<200"
        case "success": return "200..<300"
        case "redirect": return "300..<400"
        case "clientError": return "400..<500"
        case "serverError": return "500..<600"
        default: return "0..<0"
        }
    }

    // MARK: Misc

    func namespace(_ name: String) -> String {
        "\(access)enum \(name) {}"
    }

    var deprecated: String {
        #"@available(*, deprecated, message: "Deprecated")"# + "\n"
    }

    var anyJSON: String {
        """
        \(access)enum AnyJSON: Equatable, Codable, Sendable {
            case string(String)
            case number(Double)
            case object([String: AnyJSON])
            case array([AnyJSON])
            case bool(Bool)

            var value: Any {
                switch self {
                case .string(let string): return string
                case .number(let double): return double
                case .object(let dictionary): return dictionary
                case .array(let array): return array
                case .bool(let bool): return bool
                }
            }

            \(access)func encode(to encoder: Encoder) throws {
                var container = encoder.singleValueContainer()
                switch self {
                case let .array(array): try container.encode(array)
                case let .object(object): try container.encode(object)
                case let .string(string): try container.encode(string)
                case let .number(number): try container.encode(number)
                case let .bool(bool): try container.encode(bool)
                }
            }

            \(access)init(from decoder: Decoder) throws {
                let container = try decoder.singleValueContainer()
                if let object = try? container.decode([String: AnyJSON].self) {
                    self = .object(object)
                } else if let array = try? container.decode([AnyJSON].self) {
                    self = .array(array)
                } else if let string = try? container.decode(String.self) {
                    self = .string(string)
                } else if let bool = try? container.decode(Bool.self) {
                    self = .bool(bool)
                } else if let number = try? container.decode(Double.self) {
                    self = .number(number)
                } else {
                    throw DecodingError.dataCorrupted(
                        .init(codingPath: decoder.codingPath, debugDescription: "Invalid JSON value.")
                    )
                }
            }
        }
        """
    }
}

extension String {
    var indented: String {
        indented(count: 1)
    }

    func indented(count: Int) -> String {
        lines
            .map { $0.isEmpty ? $0 : String(repeating: " ", count: count * 4) + $0 }
            .joined(separator: "\n")
    }
}

extension String {
    var lines: [String] {
        self.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines)
    }
}

let stringCodingKey = """
struct StringCodingKey: CodingKey, ExpressibleByStringLiteral {
    private let string: String
    private var int: Int?

    var stringValue: String { return string }

    init(string: String) {
        self.string = string
    }

    init?(stringValue: String) {
        self.string = stringValue
    }

    var intValue: Int? { return int }

    init?(intValue: Int) {
        self.string = String(describing: intValue)
        self.int = intValue
    }

    init(stringLiteral value: String) {
        self.string = value
    }
}
"""
