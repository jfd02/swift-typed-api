import CreateOptions
import OpenAPIKit
import Foundation
import GrammaticalNumber

// TODO: Add support for common parameters and HTTP header parameteres
// TODO: Add support for inlining body with `x-www-form-urlencoded` encoding
// TODO: Add support for `application/json-patch+json`
// TODO: Add in documentation additional context, e.g. "only values from 100 to 500"

extension Generator {
    func paths() throws -> GeneratorOutput {
        let benchmark = Benchmark(name: "Generate paths")
        defer { benchmark.stop() }
        return try _paths()
    }

    private func _paths() throws -> GeneratorOutput {
        // Paths are rendered before entities. Index the component schemas by
        // their Swift names before the path workers start resolving error bodies.
        if options.paths.errorMessageProperty != nil || options.paths.errorCodeProperty != nil {
            for (key, schema) in spec.components.schemas {
                if let name = getTypeName(for: key) {
                    errorBodySchemas[name] = schema
                }
            }
        }
        let jobs = try makeJobs()
        var generated = [Result<GeneratedFile, Error>?](repeating: nil, count: jobs.count)
        let lock = NSLock()
        concurrentPerform(on: jobs, parallel: arguments.isParallel) { index, job in
            do {
                let entry = try makeEntry(for: job)
                let file = GeneratedFile(name: makeTypeName(job.filename).rawValue, contents: entry)
                lock.sync { generated[index] = .success(file) }
            } catch {
                if arguments.isIgnoringErrors {
                    print("ERROR: Failed to generate path for \(job.filename): \(error)")
                } else {
                    lock.sync { generated[index] = .failure(error) }
                }
            }
        }
        return GeneratorOutput(
            header: makeHeader(imports: makePathImports()),
            files: try generated.compactMap { $0 }.map { try $0.get() },
            extensions: makeExtensions()
        )
    }

    private func makeJobs() throws -> [Job] {
        switch options.paths.style {
        case .rest: return try makeJobsRest()
        case .operations: return try makeJobsOperations()
        }
    }

    private func makeEntry(for job: Job) throws -> String {
        switch job {
        case let job as JobGenerateRest: return try makePath(job: job)
        case let job as JobGenerateOperation: return try makePath(job: job)
        default: fatalError("Unsupported job")
        }
    }

    // MARK: - Jobs (Rest)

    // Generate code for the given (sub)path.
    private final class JobGenerateRest: Job {
        let types: [TypeName]
        var type: TypeName { types.last! }
        let component: String
        let path: OpenAPI.Path // Can be sub-path too
        let components: [String]
        var isSubpath: Bool
        let item: OpenAPI.PathItem
        let commonIndices: Int

        var isTopLevel: Bool { components.count == 1 }
        var filename: String { "Paths" + types.map(\.rawValue).joined(separator: "-") }

        init(types: [TypeName], component: String, path: OpenAPI.Path, components: [String], isSubpath: Bool, item: OpenAPI.PathItem, commonIndices: Int) {
            self.types = types
            self.component = component
            self.path = path
            self.components = components
            self.isSubpath = isSubpath
            self.item = item
            self.commonIndices = commonIndices
        }
    }

    // Make all jobs upfront so we could then parallelize code generation
    private func makeJobsRest() throws -> [JobGenerateRest] {
        guard !spec.paths.isEmpty else { return [] }

        let commonIndices = findCommonIndiciesCount()

        var jobs: [JobGenerateRest] = []
        var encountered = Set<OpenAPI.Path>()
        var generatedNames: [String: Int] = [:]
        for path in spec.paths {
            guard shouldGenerate(path: path.key.rawValue) else {
                verbose("Skipping path: \(path.key.rawValue)")
                continue
            }
            guard let resolvedItem = try resolvePathItem(path.value, at: path.key) else {
                continue
            }
            let components = path.key.components.isEmpty ? [""] : path.key.components
            for index in components.indices {
                guard index >= commonIndices else {
                    continue // Skip
                }
                let subpath = OpenAPI.Path(Array(components[...index]))
                let isSubpath = index < components.endIndex - 1
                if isSubpath && spec.paths.contains(key: subpath) {
                    continue // Will be generated when the full path is encountered
                }

                guard !encountered.contains(subpath) else { continue }
                encountered.insert(subpath)

                // Find duplicated type names generated for different paths,
                // e.g. /last-names and /last_names (yes, some specs have that)
                var types = subpath.components.map(makePathName)
                let typesKey = types.map(\.rawValue).joined(separator: ".")
                if let count = generatedNames[typesKey] {
                    if let last = types.popLast() {
                        types.append(last.appending("\(count + 1)"))
                    }
                    generatedNames[typesKey] = count + 1
                } else {
                    generatedNames[typesKey] = 1
                }

                let job = JobGenerateRest(types: types, component: components[index], path: subpath, components: Array(components[commonIndices...index]), isSubpath: isSubpath, item: resolvedItem, commonIndices: commonIndices)
                jobs.append(job)
            }
        }

        addTypedAPIPrefixIfNeeded(for: jobs)

        return jobs
    }

    private func shouldGenerate(path: String) -> Bool {
        if !options.paths.include.isEmpty {
            return options.paths.include.contains(path)
        }
        if !options.paths.exclude.isEmpty {
            return !options.paths.exclude.contains(path)
        }
        return true
    }

    // Add `TypedAPI.Request` instead of just `Request` in paths that themselves
    // define a `Request` type (to avoid conflicts).
    private func addTypedAPIPrefixIfNeeded(for jobs: [JobGenerateRest]) {
        // Figure out what subpaths contain "Request" type
        for job in jobs where job.type.rawValue == "Request" {
            let path = job.components.dropLast().joined(separator: "/")
            pathsContainingRequestType.append(path)
        }
    }

    private func needsTypedAPIPrefix(for path: OpenAPI.Path) -> Bool {
        pathsContainingRequestType.contains {
            path.components.joined(separator: "/").hasPrefix($0)
        }
    }

    // TODO: Make it smarter: skip intermediate path components too
    private func findCommonIndiciesCount() -> Int {
        guard options.paths.removeRedundantPaths else {
            return 0
        }
        var commonIndices = 0
        for index in spec.paths.keys[0].components.indices {
            let component = spec.paths.keys[0].components[index]
            if component.contains("{") { return commonIndices }
            for key in spec.paths.keys {
                guard key.components.indices.contains(index),
                      key.components[index] == component else {
                    return commonIndices
                }
                if key.components.indices.contains(index + 1),
                   key.components[(index + 1)].contains("{") {
                    return commonIndices
                }
                if let eitherItem = spec.paths[OpenAPI.Path(rawValue: key.components[...index].joined(separator: "/"))],
                   let item = eitherItem.pathItemValue,
                   !item.allOperations.isEmpty {
                    return commonIndices
                }
            }
            commonIndices += 1
        }
        return commonIndices
    }

    // MARK: - Jobs (Operation)

    private struct JobGenerateOperation: Job {
        let path: OpenAPI.Path
        let item: OpenAPI.PathItem
        let method: String
        let operation: OpenAPI.Operation
        var filename: String
    }

    private func getOperationId(for operation: OpenAPI.Operation) -> String {
        if !options.rename.operations.isEmpty, let name = options.rename.operations[operation.operationId ?? ""] {
            return name
        }
        return operation.operationId ?? ""
    }

    private func makeJobsOperations() throws -> [JobGenerateOperation] {
        try spec.paths.compactMap { path, eitherItem -> [JobGenerateOperation]? in
            guard shouldGenerate(path: path.rawValue) else {
                verbose("Skipping path: \(path.rawValue)")
                return nil
            }
            guard let item = try resolvePathItem(eitherItem, at: path) else {
                return nil
            }
            return item.allOperations.map { method, operation in
                JobGenerateOperation(path: path, item: item, method: method, operation: operation, filename: getOperationId(for: operation))
            }
        }.flatMap { $0 }
    }

    private func resolvePathItem(
        _ item: Either<OpenAPI.Reference<OpenAPI.PathItem>, OpenAPI.PathItem>,
        at path: OpenAPI.Path
    ) throws -> OpenAPI.PathItem? {
        do {
            return try item.resolvedPathItem(in: spec)
        } catch {
            return try handle(error: "Failed to resolve path item for \(path.rawValue). \(error)")
        }
    }

    // MARK: - Misc

    private func makePathImports() -> Set<String> {
        var imports = options.paths.imports
        if isHTTPHeadersDependencyNeeded { imports.insert("HTTPHeaders") }
        if isQueryEncoderNeeded { imports.insert("URLQueryEncoder") }
        return imports
    }

    private func makeExtensions() -> [GeneratedFile] {
        [GeneratedFile(name: options.paths.namespace, contents: templates.namespace(options.paths.namespace))]
    }

    // MARK: - Paths (Rest)

    private func makePath(job: JobGenerateRest) throws -> String {
        let parents = Array(job.components.dropLast().map(makePathName))
        let extensionOf = ([options.paths.namespace] + parents.map(\.rawValue)).joined(separator: ".")

        let context = Context(namespace: options.module.name)
        let operations = job.isSubpath ? [] : try makeOperations(for: job.path, item: job.item, context: context)
        let generatedType = templates.pathEntity(name: job.type.rawValue, subpath: job.path.rawValue, operations: operations)

        var names = ParameterNames()
        let parameters = try pathParameterNames(in: job.component).map { key in
            let name = names.claim(makePropertyName(key), suffix: "Path")
            return try getPathParameter(item: job.item, key: key, name: name)
        }
        let path = job.isTopLevel ? job.path.rawValue : "/\(job.component)"
        return templates.pathExtension(of: extensionOf, component: job.component.isEmpty ? "root" : job.component, type: job.type, isTopLevel: job.isTopLevel, path: path, parameters: parameters, contents: generatedType)
    }

    private func makePathName(for component: String) -> TypeName {
        if component.isEmpty {
            return TypeName("Root")
        }
        let keys = pathParameterNames(in: component)
        if let parameter = keys.first {
            func makeType(for input: String) -> TypeName {
                // Remove ticks from types like `Type`. Maybe use a different techinque?
                TypeName("With" + makeTypeName(input).rawValue.trimmingCharacters(in: CharacterSet(charactersIn: "`")))
            }
            if keys.count > 1 { return makeType(for: keys.joined(separator: "-and-")) }
            if parameter.count == component.count - 2 {
                return makeType(for: parameter)
            } else {
                return makeType(for: component.replacingOccurrences(of: "{\(parameter)}", with: ""))
            }
        }
        return makeTypeName(component)
    }

    // MARK: - Path Parameters

    private func getPathParameter(item: OpenAPI.PathItem, key: String, name: PropertyName) throws -> PathParameter {
        let parameters = item.allOperations.flatMap { $0.1.parameters } + item.parameters
        let parameter = try parameters
            .map { try $0.unwrapped(in: spec) }
            .first { $0.context.inPath && $0.name == key }
        let type: TypeIdentifier
        if let parameter = parameter {
            type = try getPathParameterType(for: parameter)
        } else {
            type = .builtin("String")
        }
        return PathParameter(key: key, name: name, type: type)
    }

    private func getPathParameterType(for parameter: OpenAPI.Parameter) throws -> TypeIdentifier {
        let schema = try parameter.unwrapped(in: spec).schema.unwrapped(in: spec)
        return try getPathParameterType(for: parameter.name, schema: schema)
    }

    private func getPathParameterType(for name: String, schema: JSONSchema) throws -> TypeIdentifier {
        switch schema.value {
        case .boolean:
            return .builtin("Bool")
        case .number(let info, _):
            return numberType(for: info.format)
        case .integer(let info, _):
            return integerType(for: info.format)
        case .string(let info, _):
            // Path parameters are interpolated directly into URLs, so enums
            // shouldn't introduce nested generated types here.
            if info.allowedValues != nil {
                return .builtin("String")
            }
            return stringType(for: info.format)
        case .reference(let ref, _):
            guard let key = OpenAPI.ComponentKey(rawValue: ref.name ?? ""),
                  let schema = spec.components.schemas[key] else {
                try handle(warning: "A reference \"\(ref.name ?? name)\" is missing for path parameter \"\(name)\". Defaulting to String.")
                return .builtin("String")
            }
            return try getPathParameterType(for: name, schema: schema)
        case .all(let schemas, _), .one(let schemas, _), .any(let schemas, _):
            let types = try schemas.compactMap { schema -> TypeIdentifier? in
                if case .null = schema.value {
                    return nil
                }
                return try getPathParameterType(for: name, schema: schema)
            }
            guard let first = types.first,
                  types.dropFirst().allSatisfy({ $0 == first }) else {
                // A URL path segment can represent mixed scalar unions (for
                // example, an integer ID or a filename) without a wrapper type.
                return .builtin("String")
            }
            return first
        default:
            try handle(warning: "Unsupported schema for path parameter \"\(name)\". Defaulting to String.")
            return .builtin("String")
        }
    }

    /// Deduplicate repeated placeholders, preserving their order in the component.
    private func pathParameterNames(in component: String) -> [String] {
        var keys: [String] = []
        var rest = component[...]
        while let start = rest.firstIndex(of: "{"), let end = rest[start...].firstIndex(of: "}") {
            let key = String(rest[rest.index(after: start)..<end])
            if !keys.contains(key) { keys.append(key) }
            rest = rest[rest.index(after: end)...]
        }
        return keys
    }

    /// Different OpenAPI locations and wire spellings can share a Swift identifier.
    private struct ParameterNames {
        private var used: Set<PropertyName> = []

        mutating func claim(_ name: PropertyName, suffix: String) -> PropertyName {
            if used.insert(name).inserted { return name }
            let base = name.accessor + suffix
            var candidate = PropertyName(base)
            var index = 2
            while !used.insert(candidate).inserted {
                candidate = PropertyName(base + String(index))
                index += 1
            }
            return candidate
        }
    }

    // MARK: - Paths (Operation)

    private func makePath(job: JobGenerateOperation) throws -> String {
        let context = Context(namespace: options.module.name)
        var nestedTypeNames = Set<TypeName>()
        let task = GenerateOperationTask(path: job.path, item: job.item, method: job.method, operation: job.operation, operationId: getOperationId(for: job.operation), options: options)
        guard let entry = try makeOperation(task: task, context, &nestedTypeNames) else {
            throw GeneratorError("Failed to generate operation")
        }
        return templates.extensionOf(options.paths.namespace, contents: entry)
    }

    // MARK: - Operations

    private final class GenerateOperationTask {
        let path: OpenAPI.Path
        let item: OpenAPI.PathItem
        let method: String
        let operation: OpenAPI.Operation
        let operationId: String
        let options: GenerateOptions

        init(path: OpenAPI.Path, item: OpenAPI.PathItem, method: String, operation: OpenAPI.Operation, operationId: String, options: GenerateOptions) {
            self.path = path
            self.item = item
            self.method = method
            self.operation = operation
            self.operationId = operationId
            self.options = options
        }

        func makeNestedTypeName(_ appending: String) -> TypeName {
            switch options.paths.style {
            case .operations:
                return TypeName(processing: operationId, options: options).appending(appending)
            case .rest:
                return TypeName("\(method.capitalizingFirstLetter())\(appending)")
            }
        }
    }

    private func makeOperations(for path: OpenAPI.Path, item: OpenAPI.PathItem, context: Context) throws -> [String] {
        var nestedTypeNames = Set<TypeName>()
        return try item.allOperations.map { method, operation in
            let task = GenerateOperationTask(path: path, item: item, method: method, operation: operation, operationId: getOperationId(for: operation), options: options)
            return try makeOperation(task: task, context, &nestedTypeNames)
        }.compactMap { $0 }
    }

    private func makeOperation(task: GenerateOperationTask, _ context: Context, _ nestedTypeNames: inout Set<TypeName>) throws -> String? {
        do {
            return try _makeOperation(task, context, &nestedTypeNames)
        } catch {
            return try handle(error: "Failed to generate \(task.method) for \(task.operation). \(error)")
        }
    }

    private func _makeOperation(_ task: GenerateOperationTask, _ context: Context, _ nestedTypeNames: inout Set<TypeName>) throws -> String {
        let style = options.paths.style
        if style == .operations, task.operationId.isEmpty {
            throw GeneratorError("OperationId is invalid or missing")
        }

        var parameters: [String] = []
        var names = ParameterNames()
        var call: [String] = []
        var nested: [Declaration] = []

        if style == .operations {
            var path = task.path.rawValue
            let definitions = try (task.operation.parameters + task.item.parameters)
                .map { try $0.unwrapped(in: spec) }
                .filter { $0.context.inPath }
                .removingDuplicates(by: \.name)
            for definition in definitions {
                let placeholder = "{\(definition.name)}"
                guard path.contains(placeholder) else { continue }
                let name = names.claim(makePropertyName(definition.name), suffix: "Path")
                let parameter = try PathParameter(key: definition.name, name: name, type: getPathParameterType(for: definition))
                path = path.replacingOccurrences(of: placeholder, with: parameter.interpolation)
                parameters.append("\(name): \(parameter.type)")
            }
            if path.contains("{") {
                throw GeneratorError("One or more path parameters for \(task.operationId) is missing")
            }
            call.append("path: \"\(path)\"")
        }

        // Add the `method` parameter to the call
        call.append("method: \"\(task.method.uppercased())\"")

        // Response type + error enum
        let typedResponse = try makeTypedResponse(for: task, context: context)
        let response = typedResponse.successType
        if let value = response.nested { nested.append(value) }
        for errorCase in typedResponse.errorCases {
            if let nestedDecl = errorCase.nested { nested.append(nestedDecl) }
        }

        // Response headers
        if let headers = try makeResponseHeaders(for: task) {
            nested.append(headers)
        }

        // Query parameters
        var query = try (task.operation.parameters + task.item.parameters).compactMap {
            try makeQueryParameter(for: $0, context: context)
        }.removingDuplicates(by: \.key)
        if query.isEmpty {
            // Do nothing
        } else if options.paths.inlineSimpleQueryParameters && query.count <= options.paths.simpleQueryParametersThreshold && (style == .rest || query.allSatisfy { $0.nested == nil }) {
            for index in query.indices {
                query[index].name = names.claim(query[index].name, suffix: "Query")
            }
            for item in query {
                parameters.append("\(item.name): \(item.type)\(item.isOptional ? "? = nil" : "")")
            }
            if query.count < 3, query.allSatisfy({ ["String", "Int", "Double", "Bool"].contains($0.type.name.rawValue) && !$0.isOptional }) {
                call.append("query: \(templates.asKeyValuePairs(query))")
            } else {
                // Skip creatning nested entity, and add simple make*Query method instead
                let initArgs = query.map { "\($0.name)" }.joined(separator: ", ")
                let initName = "make\(task.makeNestedTypeName("Query"))"
                let initalizer = "\(initName)(\(initArgs))"
                call.append("query: \(initalizer)")
                nested.append(AnyDeclaration(name: TypeName(initName), rawValue: templates.asQueryInline(name: initName, properties: query, isStatic: style == .operations)))
                nested += query.compactMap { $0.nested } // Add nested types directly
                setNeedsQuery()
            }
        } else {
            // Add full `\(Method)Parameters` entity
            let type = task.makeNestedTypeName("Parameters")

            let isOptional = query.allSatisfy { $0.isOptional }
            let name = names.claim(PropertyName("parameters"), suffix: "Query")
            parameters.append("\(name): \(type)\(isOptional ? "? = nil" : "")")
            call.append("query: \(name)\(isOptional ? "?" : "").asQuery")
            var fields = ParameterNames()
            for index in query.indices {
                query[index].name = fields.claim(query[index].name, suffix: "Query")
            }

            let entity = EntityDeclaration(name: type, type: .object, metadata: .init(nil), isForm: true)
            entity.isRenderedAsStruct = true
            entity.properties = query
            nested.append(entity)

            setNeedsQuery()
        }

        // Request body
        var withoutBody: (parameters: [String], call: [String])?
        let request = try task.operation.requestBody?.unwrapped(in: spec)
        if let request, task.method != "get", let form = try multipartForm(for: request, parameters: parameters) {
            // Keep required parts mandatory when a body is supplied.
            if !request.required && form.hasRequiredParts {
                withoutBody = (parameters, call)
            }
            parameters += form.parameters
            let label = !request.required && !form.hasRequiredParts ? "optionalParts: " : ""
            call.append("multipart: MultipartFormData(\(label)[\(form.parts.joined(separator: ", "))])")
        } else if let request, task.method != "get" {
            let requestBody = try makeRequestBodyType(for: request, method: task.method, nestedTypeName: task.makeNestedTypeName("Request"), context: context)
            let bodyName = names.claim(PropertyName("body"), suffix: "Value").rawValue
            if requestBody.type.rawValue == "Void" {
                // Do nothing
            } else if options.paths.inlineSimpleRequests, !requestBody.isOptional,
                      let entity = (requestBody.nested as? EntityDeclaration),
                      entity.properties.count == 1,
                      !entity.isForm,
                      !entity.properties[0].type.isPatchField,
                      !parameters.contains(where: { $0.hasPrefix(entity.properties[0].name.rawValue + ":") }) {
                let property = entity.properties[0]
                if entity.isNested(property.type.elementType) {
                    parameters.append("\(property.name): \(property.type.identifier(namespace: entity.name.rawValue))\(property.isOptional ? "? = nil" : "")")
                    call.append("body: \(entity.name)(\(property.name): \(property.name))")
                    if let value = requestBody.nested { nested.append(value) }
                } else {
                    parameters.append("\(property.name): \(property.type)\(property.isOptional ? "? = nil" : "")")
                    call.append("body: [\"\(property.key)\": \(property.name)]")
                }
            } else {
                parameters.append("_ \(bodyName): \(requestBody.type)\(requestBody.isOptional ? "? = nil" : "")")
                if requestBody.isFormObject {
                    call.append("body: \(templates.asURLEncodedBody(name: bodyName, requestBody.isOptional))")
                } else {
                    call.append("body: \(bodyName)")
                }
                if let value = requestBody.nested { nested.append(value) }
            }
            if let type = requestBody.contentTypeHeader {
                let condition = requestBody.isOptional ? "\(bodyName) == nil ? nil : " : ""
                call.append("headers: \(condition)[\"Content-Type\": \(templates.stringLiteral(type))]")
            }
        }

        // Only qualify the stored route when a parameter shadows it.
        if style == .rest {
            let path = parameters.contains { $0.hasPrefix("path:") } ? "self.path" : "path"
            call.insert("path: \(path)", at: 0)
            withoutBody?.call.insert("path: \(path)", at: 0)
        }

        // Add `id`
        if !task.operationId.isEmpty {
            let id = "id: \"\(task.operationId)\""
            call.append(id)
            withoutBody?.call.append(id)
        }

        // Finally, generate the output
        let suffix = typedResponse.emptyStatuses.map { ".ignoringResponseBody(for: \($0))" } ?? ""
        let contents = "Request(\(call.joined(separator: ", ")))\(suffix)"

        var output = templates.comments(for: .init(task.operation), name: "")
        let methodName = style == .operations ? makePropertyName(task.operationId).rawValue : task.method
        let prefix = needsTypedAPIPrefix(for: task.path) ? "TypedAPI." : ""

        // With `errorCodeProperty`, an operation that documents no errors still
        // gets an error type of its own, so the code of whatever it answers with
        // is kept.
        let hasErrorEnum = !typedResponse.errorCases.isEmpty || options.paths.errorCodeProperty != nil
        let errorType = hasErrorEnum ? typedResponse.errorEnumName : "DefaultRequestError"
        let successType = response.type.rawValue + (typedResponse.emptyStatuses == nil ? "" : "?")
        let returnType = "\(prefix)Request<\(successType), \(errorType)>"
        if let withoutBody {
            let empty = "Request(\(withoutBody.call.joined(separator: ", ")))\(suffix)"
            output += templates.method(name: methodName, parameters: withoutBody.parameters, returning: returnType, contents: empty, isStatic: style == .operations)
            output += "\n\n"
        }
        output += templates.methodOrProperty(name: methodName, parameters: parameters, returning: returnType, contents: contents, isStatic: style == .operations)

        if hasErrorEnum {
            let errorEnumName = typedResponse.errorEnumName
            if !nestedTypeNames.contains(TypeName(errorEnumName)) {
                nestedTypeNames.insert(TypeName(errorEnumName))
                output += "\n\n"
                let cases = typedResponse.errorCases
                output += try templates.errorEnum(name: errorEnumName, cases: cases, details: errorDetails(for: cases))
            }
        }

        for value in nested where !nestedTypeNames.contains(value.name) {
            nestedTypeNames.insert(value.name)
            output += "\n\n"
            output += try render(value)
        }
        return output
    }

    // MARK: - Query Parameters

    private func makeQueryParameter(for input: Either<OpenAPI.Reference<OpenAPI.Parameter>, OpenAPI.Parameter>, context: Context) throws -> Property? {
        do {
            var context = context
            context.isFormEncoding = true
            guard let property = try _makeQueryParameter(for: input, context: context) else {
                return nil
            }
            return property
        } catch {
            return try handle(error: "Failed to generate query parameter \(input.description). \(error)")
        }
    }

    private func _makeQueryParameter(for input: Either<OpenAPI.Reference<OpenAPI.Parameter>, OpenAPI.Parameter>, context: Context) throws -> Property? {
        let parameter = try input.unwrapped(in: spec)
        guard parameter.context.inQuery else {
            return nil
        }
        let schemaContext = try parameter.unwrapped(in: spec)
        let schema = try schemaContext.schema.unwrapped(in: spec)

        struct QueryItemType {
            var type: TypeIdentifier
            var nested: Declaration?

            init(type: TypeIdentifier, nested: Declaration? = nil) {
                self.type = type
                self.nested = nested
            }

            init(_ name: String) {
                self.type = .builtin(name)
            }
        }

        func getQueryItemType(for schema: JSONSchema, isTopLevel: Bool) throws -> QueryItemType? {
            if let schema = schema.singleNonNullCompositionSchema {
                return try getQueryItemType(for: schema, isTopLevel: isTopLevel)
            }

            switch schema.value {
            case .boolean: return QueryItemType("Bool")
            case .number(let info, _):
                return QueryItemType(type: numberType(for: info.format))
            case .integer(let info, _):
                return QueryItemType(type: integerType(for: info.format))
            case .string(let info, _):
                if info.allowedValues != nil {
                    let enumTypeName = makeTypeName(parameter.name)
                    let nested = try makeStringEnum(name: enumTypeName, info: info)
                    return QueryItemType(type: .userDefined(name: enumTypeName), nested: nested)
                }
                
                return QueryItemType(type: stringType(for: info.format))
            case .object, .all, .one, .any:
                let type = makeTypeName(parameter.name)
                let nested = try _makeDeclaration(name: type, schema: schema, context: context)
                return QueryItemType(type: .userDefined(name: type), nested: nested)
            case .array(_, let details):
                guard isTopLevel else {
                    return nil
                }
                guard let item = details.items else {
                    throw GeneratorError("Missing array item type")
                }
                if let type = try getQueryItemType(for: item, isTopLevel: false) {
                    return QueryItemType(type: type.type.asArray(), nested: type.nested)
                }
                return nil
            case .reference(let ref, _):
                guard let name = ref.name.map(makeTypeName) else {
                    throw GeneratorError("Missing or invalid reference name")
                }
                if let type = try getTypeIdentifier(for: name, schema: schema, context: context) {
                    return type.isVoid ? nil : QueryItemType(type: type)
                }
                return QueryItemType(type: .userDefined(name: name))
            case .fragment:
                return QueryItemType("String")
            case .null:
                return nil
            case .not:
                throw GeneratorError("Unsupported query parameter type: \(parameter)")
            }
        }

        guard let type = try getQueryItemType(for: schema, isTopLevel: true) else {
            return nil
        }

        func getPropertyName(for name: PropertyName, type: TypeIdentifier) -> PropertyName {
            if let name = options.rename.parameters[name.rawValue] {
                return PropertyName(name)
            }
            if options.useSwiftyPropertyNames && type.isBool {
                return name.asBoolean(options)
            }
            return name
        }

        let name = getPropertyName(for: makePropertyName(parameter.name), type: type.type)
        return Property(name: name, type: type.type, isOptional: !parameter.required || schema.isNullableComposition, key: parameter.name, explode: schemaContext.explode, style: schemaContext.style, metadata: .init(schema.coreContext), nested: type.nested)
    }

    // MARK: - Request Body

    private struct MultipartForm {
        var parameters: [String] = []
        var parts: [String] = []
        var hasRequiredParts = false
    }

    /// A repeated file field uses the same wire name for each file. Keep the
    /// raw Data option for custom encodings and non-object forms.
    private func multipartForm(for request: OpenAPI.Request, parameters: [String]) throws -> MultipartForm? {
        guard !options.paths.useDataForMultipartFormDataRequestBody,
              request.content.count == 1, let media = request.content[.multipartForm],
              options.paths.overriddenBodyTypes[OpenAPI.ContentType.multipartForm.rawValue] == nil,
              let schema = try media.schema?.unwrapped(in: spec),
              case .object(_, let object) = schema.value, !object.properties.isEmpty else { return nil }

        func resolve(_ schema: JSONSchema) -> JSONSchema {
            if case .reference(let ref, _) = schema.value { return componentSchema(for: ref) ?? schema }
            return schema.singleNonNullCompositionSchema ?? schema
        }

        var form = MultipartForm()
        for (key, field) in object.properties {
            let element: JSONSchema
            let repeated: Bool
            if case .array(_, let array) = resolve(field).value, let item = array.items {
                element = resolve(item)
                repeated = true
            } else {
                element = resolve(field)
                repeated = false
            }
            let type: String
            switch element.value {
            case .string(let info, _): type = info.format.rawValue == "binary" ? "MultipartFile" : "String"
            case .integer: type = "Int"
            case .number: type = "Double"
            case .boolean: type = "Bool"
            default: throw GeneratorError("Unsupported multipart field '\(key)'. Use paths.useDataForMultipartFormDataRequestBody for custom encoding.")
            }
            var contentType = ""
            if let encoding = media.encoding?[key] {
                guard encoding.headers?.isEmpty != false, encoding.style == .form, encoding.explode,
                      !encoding.allowReserved else {
                    throw GeneratorError("Unsupported encoding for multipart field '\(key)'. Use paths.useDataForMultipartFormDataRequestBody for custom encoding.")
                }
                if let mediaType = encoding.contentTypes.first {
                    guard !mediaType.rawValue.contains("*"), mediaType.rawValue.rangeOfCharacter(from: .controlCharacters) == nil else {
                        throw GeneratorError("Expected a concrete content type for multipart field '\(key)'. Use paths.useDataForMultipartFormDataRequestBody for custom encoding.")
                    }
                    contentType = ", contentType: \(templates.stringLiteral(mediaType.rawValue))"
                }
            }
            let optional = !object.requiredProperties.contains(key)
            if !optional { form.hasRequiredParts = true }
            var name = makePropertyName(key).rawValue
            while name == "path" || (parameters + form.parameters).contains(where: { $0.hasPrefix(name + ":") }) {
                name += "Part"
            }
            let parameterType = repeated ? "[\(type)]" : type
            form.parameters.append("\(name): \(parameterType)\(optional ? "? = nil" : "")")
            let kind: String
            switch type {
            case "MultipartFile": kind = "file"
            case "String": kind = "text"
            default: kind = contentType.isEmpty ? "text" : "scalar"
            }
            let part = kind + (repeated ? "s" : "")
            let value: String
            if type == "MultipartFile" || type == "String" {
                value = name
            } else if repeated {
                value = name + (optional ? "?" : "") + ".map { String($0) }"
            } else {
                value = optional ? "\(name).map { String($0) }" : "String(\(name))"
            }
            form.parts.append(".\(part)(\(templates.stringLiteral(key)), \(value)\(contentType))")
        }
        return form
    }

    private func makeRequestBodyType(for request: OpenAPI.Request, method: String, nestedTypeName: TypeName, context: Context) throws -> BodyType {
        var context = context
        context.isDecodableNeeded = false
        context.isPatch = method == "patch"

        var type = try makeBodyType(for: request.content, nestedTypeName: nestedTypeName, context: context)
        type.isOptional = !request.required
        return type
    }

    // MARK: - Response Body

    private typealias Response = Either<OpenAPI.Reference<OpenAPI.Response>, OpenAPI.Response>

    // MARK: - Typed Response with Error Enum

    private struct TypedResponse {
        var successType: BodyType
        var emptyStatuses: String?
        var errorEnumName: String
        var errorCases: [ErrorEnumCase]
    }

    private struct SuccessfulResponseCandidate {
        let statusCode: OpenAPI.Response.StatusCode
        let body: BodyType
        let contentSignature: String
    }

    private func makeTypedResponse(for task: GenerateOperationTask, context: Context) throws -> TypedResponse {
        var context = context
        context.isEncodableNeeded = false

        var successType = BodyType("Void")
        var emptyStatuses: String?
        var errorCases: [ErrorEnumCase] = []

        let successCandidates = try task.operation.successfulResponses.map { statusCode, responseRef in
            if let override = overriddenResponseType(for: responseRef, statusCode: statusCode) {
                return SuccessfulResponseCandidate(
                    statusCode: statusCode,
                    body: BodyType(override),
                    contentSignature: "override:\(override)"
                )
            }
            let response = try resolveResponse(responseRef)
            let typeName = task.makeNestedTypeName("Response")
            let body = try makeBodyType(for: response.content, nestedTypeName: typeName, context: context)
            return SuccessfulResponseCandidate(
                statusCode: statusCode,
                body: body,
                // Compare only the schemas (not examples, descriptions, or other
                // metadata) since those are all that determine the generated type.
                // This keeps responses like 200/201 that share a schema compatible.
                contentSignature: String(describing: response.content.values.map { $0.schema })
            )
        }

        // Responses without a body (e.g. 204 No Content, 205 Reset Content) don't
        // constrain the decoded success type, so only content-bearing responses
        // need to agree. This lets an operation mix, say, a 200 with a body and a
        // 205 without one.
        let bodyCandidates = successCandidates.filter { $0.body.type.rawValue != "Void" }
        if let first = bodyCandidates.first {
            successType = first.body
            let empty = successCandidates.filter { $0.body.type.rawValue == "Void" }
            if !empty.isEmpty {
                // Explicit statuses take precedence over a bodyless 2XX range.
                if empty.contains(where: { $0.statusCode.value == .range(.success) }) {
                    let populated = bodyCandidates.map { statusCodeLabel($0.statusCode) }.joined(separator: ", ")
                    emptyStatuses = "Set(200..<300).subtracting([\(populated)])"
                } else {
                    emptyStatuses = "[" + empty.map { statusCodeLabel($0.statusCode) }.joined(separator: ", ") + "]"
                }
            }
            let incompatible = bodyCandidates.dropFirst().first {
                $0.body.type.rawValue != first.body.type.rawValue ||
                $0.body.isOptional != first.body.isOptional ||
                $0.contentSignature != first.contentSignature
            }
            if let incompatible {
                throw GeneratorError("""
                    Operation \(task.operationId.isEmpty ? task.path.rawValue : task.operationId) has multiple successful responses with incompatible body types (\(statusCodeLabel(first.statusCode)) and \(statusCodeLabel(incompatible.statusCode))). Generate a single success schema or override the response types.
                    """)
            }
        }

        for (statusCode, responseRef) in task.operation.responses {
            let response = try resolveResponse(responseRef)
            let isSuccess = statusCode.isSuccess

            if isSuccess {
                continue
            } else {
                // Build an error enum case for this status code
                let errorCase = try makeErrorCase(statusCode: statusCode, response: response, task: task, context: context)
                errorCases.append(errorCase)
            }
        }

        let errorEnumName = task.makeNestedTypeName("Error").rawValue
        return TypedResponse(successType: successType, emptyStatuses: emptyStatuses, errorEnumName: errorEnumName, errorCases: errorCases)
    }

    private func overriddenResponseType(
        for responseRef: Either<OpenAPI.Reference<OpenAPI.Response>, OpenAPI.Response>,
        statusCode: OpenAPI.Response.StatusCode
    ) -> String? {
        if case .a(let reference) = responseRef,
           case .internal(let internalRef) = reference.jsonReference,
           let name = internalRef.name,
           let override = options.paths.overriddenResponses[name] {
            return override
        }

        let statusName: String
        switch statusCode.value {
        case .status(let code): statusName = httpStatusCaseName(for: code)
        case .default: statusName = "default"
        case .range(let range): statusName = rangeCaseName(for: range)
        }

        return options.paths.overriddenResponses[statusName]
            ?? options.paths.overriddenResponses[statusCodeLabel(statusCode)]
    }

    private func makeErrorCase(statusCode: OpenAPI.Response.StatusCode, response: OpenAPI.Response, task: GenerateOperationTask, context: Context) throws -> ErrorEnumCase {
        let caseName: String
        let caseStatusCode: Int?
        let isDefault: Bool
        let isRange: Bool

        switch statusCode.value {
        case .status(code: let code):
            caseName = httpStatusCaseName(for: code)
            caseStatusCode = code
            isDefault = false
            isRange = false
        case .default:
            caseName = "`default`"
            caseStatusCode = nil
            isDefault = true
            isRange = false
        case .range(let range):
            caseName = rangeCaseName(for: range)
            caseStatusCode = nil
            isDefault = false
            isRange = true
        }

        // Resolve the body type for this error response
        var responseBody: BodyType?
        if !response.content.isEmpty {
            let typeName = task.makeNestedTypeName("\(caseName.trimmingCharacters(in: CharacterSet(charactersIn: "`")).capitalizingFirstLetter())Body")
            let body = try makeBodyType(for: response.content, nestedTypeName: typeName, context: context)
            if body.type.rawValue != "Void" {
                responseBody = body
            }
        }

        let media = responseBody?.mediaType
        let encoding: ErrorEnumCase.BodyEncoding
        switch responseBody?.type.rawValue {
        case "Data" where media?.isJSONMediaType != true: encoding = .binary
        case "String" where media?.isJSONMediaType == false: encoding = .text
        default: encoding = .json
        }
        return ErrorEnumCase(
            name: caseName,
            statusCode: caseStatusCode,
            bodyType: responseBody?.type.rawValue,
            bodyEncoding: encoding,
            isDefault: isDefault,
            isRange: isRange,
            nested: responseBody?.nested,
            codes: media.flatMap { errorCodes(for: response.content, media: $0) }
        )
    }

    /// The codes an error response's JSON body can carry in
    /// `paths.errorCodeProperty`, read from its schema, or `nil` when the
    /// option is off or the schema leaves any code possible.
    private func errorCodes(for content: OpenAPI.Content.Map, media: OpenAPI.ContentType) -> [String]? {
        guard let property = options.paths.errorCodeProperty,
              media.isJSONMediaType, let schema = content[media]?.schema else {
            return nil
        }
        switch schema {
        case .a(let reference): return errorCodes(in: JSONSchema.reference(reference.jsonReference), property: property)
        case .b(let value): return errorCodes(in: value, property: property)
        }
    }

    /// The values `schema` allows in `property`: its `const` or `enum`, or,
    /// for a `oneOf` or `anyOf`, those of all its schemas. `nil` when any of
    /// them doesn't pin the property.
    private func errorCodes(in schema: JSONSchema, property: String) -> [String]? {
        switch schema.value {
        case .reference(let reference, _):
            return componentSchema(for: reference).flatMap { errorCodes(in: $0, property: property) }
        case .object(_, let details):
            return details.properties[property].flatMap(allowedStrings)
        case .one(let schemas, _), .any(let schemas, _):
            var codes: [String] = []
            for schema in schemas {
                guard let schemaCodes = errorCodes(in: schema, property: property) else { return nil }
                codes += schemaCodes.filter { !codes.contains($0) }
            }
            return codes.isEmpty ? nil : codes
        default:
            return nil
        }
    }

    private func allowedStrings(in schema: JSONSchema) -> [String]? {
        switch schema.value {
        case .reference(let reference, _):
            return componentSchema(for: reference).flatMap(allowedStrings)
        case .string(let info, _):
            let values = (info.allowedValues ?? []).compactMap { $0.value as? String }
            return values.isEmpty ? nil : values
        default:
            return nil
        }
    }

    private func componentSchema(for reference: JSONReference<JSONSchema>) -> JSONSchema? {
        OpenAPI.ComponentKey(rawValue: reference.name ?? "").flatMap { spec.components.schemas[$0] }
    }

    private func resolveResponse(_ responseRef: Either<OpenAPI.Reference<OpenAPI.Response>, OpenAPI.Response>) throws -> OpenAPI.Response {
        switch responseRef {
        case .a(let reference):
            switch reference.jsonReference {
            case .internal(let internalRef):
                guard let name = internalRef.name else {
                    throw GeneratorError("Response reference name is missing")
                }
                guard let key = OpenAPI.ComponentKey(rawValue: name), let value = spec.components.responses[key] else {
                    throw GeneratorError("Failed to find response named \(name)")
                }
                return value
            case .external:
                throw GeneratorError("External references are not supported")
            }
        case .b(let value):
            return value
        }
    }

    private func statusCodeLabel(_ statusCode: OpenAPI.Response.StatusCode) -> String {
        switch statusCode.value {
        case .status(let code):
            return "\(code)"
        case .default:
            return "default"
        case .range(let range):
            switch range {
            case .information: return "1XX"
            case .success: return "2XX"
            case .redirect: return "3XX"
            case .clientError: return "4XX"
            case .serverError: return "5XX"
            }
        }
    }

    private func httpStatusCaseName(for code: Int) -> String {
        switch code {
        case 200: return "ok"
        case 201: return "created"
        case 202: return "accepted"
        case 204: return "noContent"
        case 301: return "movedPermanently"
        case 304: return "notModified"
        case 400: return "badRequest"
        case 401: return "unauthorized"
        case 403: return "forbidden"
        case 404: return "notFound"
        case 405: return "methodNotAllowed"
        case 409: return "conflict"
        case 410: return "gone"
        case 415: return "unsupportedMediaType"
        case 422: return "unprocessableEntity"
        case 429: return "tooManyRequests"
        case 500: return "internalServerError"
        case 502: return "badGateway"
        case 503: return "serviceUnavailable"
        case 504: return "gatewayTimeout"
        default: return "status\(code)"
        }
    }

    private func rangeCaseName(for range: OpenAPI.Response.StatusCode.Range) -> String {
        switch range {
        case .information: return "informational"
        case .success: return "success"
        case .redirect: return "redirect"
        case .clientError: return "clientError"
        case .serverError: return "serverError"
        }
    }

    // MARK: - (Any) Body

    private struct BodyType {
        var type: TypeName
        var nested: Declaration?
        var mediaType: OpenAPI.ContentType?
        var isOptional = false

        var contentTypeHeader: String? {
            guard type.rawValue != "Void", let mediaType,
                  mediaType.rawValue != OpenAPI.ContentType.json.rawValue else { return nil }
            // The caller supplies the boundary for raw multipart bodies.
            if mediaType.typeAndSubtype == OpenAPI.ContentType.multipartForm.typeAndSubtype { return nil }
            if mediaType.typeAndSubtype.contains("*") {
                return type.rawValue == "String" ? "text/plain" : nil
            }
            return mediaType.rawValue
        }

        var isFormObject: Bool {
            mediaType?.typeAndSubtype == OpenAPI.ContentType.form.typeAndSubtype &&
                type.rawValue != "String" && type.rawValue != "Data"
        }

        init(_ name: String, mediaType: OpenAPI.ContentType? = nil) {
            self.init(type: TypeName(name), mediaType: mediaType)
        }

        init(type: TypeName, nested: Declaration? = nil, mediaType: OpenAPI.ContentType? = nil) {
            self.type = type
            self.nested = nested
            self.mediaType = mediaType
        }
    }

    private func makeBodyType(for content: OpenAPI.Content.Map, nestedTypeName: TypeName, context: Context) throws -> BodyType {
        if content.values.isEmpty {
            return BodyType("Void")
        }

        if !options.paths.overriddenBodyTypes.isEmpty {
            for key in content.keys {
                if let type = options.paths.overriddenBodyTypes[key.rawValue] {
                    return BodyType(type, mediaType: key)
                }
            }
        }

        func firstContent(for keys: [OpenAPI.ContentType]) -> (OpenAPI.Content, OpenAPI.ContentType)? {
            for key in keys {
                if let content = content.first(where: { $0.key.typeAndSubtype == key.typeAndSubtype }) {
                    return (content.value, content.key)
                }
            }
            return nil
        }

        // Keep JSON Patch as raw data until patch operations are supported.
        let jsonTypes = content.keys.filter { $0.isJSONMediaType && $0.typeAndSubtype != "application/json-patch+json" }
        let structuredTypes: [OpenAPI.ContentType] = [.json, .jsonapi, .other("application/scim+json")] + jsonTypes + [.form]
        if let (content, contentType) = firstContent(for: structuredTypes) {
            let schema: JSONSchema
            switch content.schema {
            case .a(let reference):
                schema = JSONSchema.reference(reference.jsonReference)
            case .b(let value):
                switch value.value {
                case .boolean:
                    return BodyType("Bool", mediaType: contentType)
                case .number(let info, _):
                    return BodyType(type: numberType(for: info.format).name, mediaType: contentType)
                case .integer(let info, _):
                    return BodyType(type: integerType(for: info.format).name, mediaType: contentType)
                case .string(let info, _):
                    return BodyType(type: stringType(for: info.format).name, mediaType: contentType)
                default: schema = value
                }
            default:
                return BodyType("String", mediaType: contentType)
            }
            var context = context
            let isForm = contentType.typeAndSubtype == OpenAPI.ContentType.form.typeAndSubtype
            if isForm {
                setNeedsQuery()
                context.isFormEncoding = true
            }
            let property = try makeProperty(key: nestedTypeName.rawValue, schema: schema, isRequired: true, in: context)
            setNeedsEncodable(for: property.type)
            return BodyType(type: property.type.name, nested: property.nested, mediaType: contentType)
        }
        if let (_, contentType) = firstContent(for: [.css, .csv, .form, .html, .javascript, .txt, .xml, .yaml, .anyText, .other("application/jwt"), .other("image/svg+xml"), .other("text/xml"), .other("plain/text")]) {
            return BodyType("String", mediaType: contentType)
        }
        if let (_, contentType) = firstContent(for: [
            .bmp, .jpg, .png, .tif, .anyImage, .other("image/jpg"),
            .mov, .mp4, .mpg, .anyVideo,
            .mp3, .anyAudio,
            .rar, .tar, .zip, .other("gzip"), .other("application/gzip"),
            .pdf,
            .multipartForm,
            .other("application/octet-stream")
        ]) {
            return BodyType("Data", mediaType: contentType)
        }
        if let (content, contentType) = firstContent(for: [.any]) {
            if case .b(let schema) = content.schema, case .string = schema.value {
                return BodyType("String", mediaType: contentType)
            }
            return BodyType("Data")
        }
        if firstContent(for: [.other("application/json-patch+json")]) != nil {
            return BodyType("Data") // Currently isn't supported
        }
        try handle(warning: "Unknown body content types: \(content.keys), defaulting to Data. Use paths.overriddenBodyTypes to add support for your content types.")
        return BodyType("Data")
    }

    // MARK: - Response Headers

    private func makeResponseHeaders(for task: GenerateOperationTask) throws -> Declaration? {
        guard options.paths.includeResponseHeaders,
              let response = task.operation.firstSuccessfulResponse,
              let headers = try resolveResponse(response).headers else {
            return nil
        }
        let contents = try headers.map(makeHeader)
        guard !contents.isEmpty else {
            return nil
        }
        setNeedsHTTPHeadersDependency()
        let name = task.makeNestedTypeName("ResponseHeaders")
        let raw = templates.headers(name: name.rawValue, contents: contents.joined(separator: "\n"))
        return AnyDeclaration(name: name, rawValue: raw)
    }

    private func makeHeader(key: String, header: Either<OpenAPI.Reference<OpenAPI.Header>, OpenAPI.Header>) throws -> String {
        let header = try header.unwrapped(in: spec)
        switch header.schemaOrContent {
        case .a(let value):
            let schema = try value.schema.unwrapped(in: spec)
            var property = try makeProperty(key: key, schema: schema, isRequired: schema.required, in: Context())
            // Avoid generating enums for properties
            if case .string = schema.value, case .userDefined = property.type {
                property.type = .builtin("String")
            }
            return templates.header(for: property, header: header)
        case .b:
            throw GeneratorError("HTTP headers with content map are not supported")
        }
    }
}

private protocol Job {
    var filename: String { get }
}

private extension OpenAPI.ContentType {
    var isJSONMediaType: Bool {
        let mime = typeAndSubtype.lowercased()
        return mime == "application/json" || mime.hasSuffix("+json")
    }
}
