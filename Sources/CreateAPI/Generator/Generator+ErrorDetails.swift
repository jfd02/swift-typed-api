import Foundation

extension Generator {
    /// Match the generated Swift cases, including any oneOf wrappers, so the
    /// accessor also works on errors constructed directly by a caller.
    func errorDetails(for cases: [ErrorEnumCase]) throws -> [String] {
        guard options.paths.errorCodeProperty != nil || options.paths.errorMessageProperty != nil else { return [] }

        return try cases.flatMap { item -> [String] in
            guard let type = item.bodyType else { return ["case .\(item.name): return (nil, nil)"] }
            let prefix = item.isRange || item.isDefault ? "_, " : ""
            return try errorPatterns(type: TypeName(type), nested: item.nested, visited: []) {
                ".\(item.name)(\(prefix)\($0))"
            }
        }
    }

    private func errorPatterns(
        type: TypeName, nested: Declaration?, visited: Set<TypeName>, pattern: (String) -> String
    ) throws -> [String] {
        let missing = ["case \(pattern("_")): return (nil, nil)"]
        guard !visited.contains(type),
              let entity = try (nested ?? errorDeclaration(for: type)) as? EntityDeclaration else { return missing }

        if entity.type == .oneOf {
            return try entity.properties.flatMap { variant in
                try errorPatterns(type: variant.type.name, nested: variant.nested, visited: visited.union([type])) {
                    pattern(".\(variant.name)(\($0))")
                }
            }
        }

        func value(for key: String?) throws -> String? {
            guard let key, let field = entity.properties.first(where: { $0.key == key }) else { return nil }
            let access = "body.\(field.name)"
            if field.type.isString { return access }
            guard case .userDefined(let name) = field.type else { return nil }
            let declaration = try field.nested ?? errorDeclaration(for: name)
            if declaration is EnumOfStringsDeclaration {
                return access + (field.isOptional ? "?.rawValue" : ".rawValue")
            }
            if let alias = declaration as? TypealiasDeclaration, alias.type.isString { return access }
            return nil
        }

        let code = try value(for: options.paths.errorCodeProperty)
        let message = try value(for: options.paths.errorMessageProperty)
        guard code != nil || message != nil else { return missing }
        return ["case \(pattern("let body")): return (\(code ?? "nil"), \(message ?? "nil"))"]
    }

    /// Resolve component references with the same naming and property rules
    /// as entity generation. Inline declarations are already on the case.
    private func errorDeclaration(for type: TypeName) throws -> Declaration? {
        let prefix = options.module.rawValue + "."
        let name = type.rawValue.hasPrefix(prefix) ? TypeName(String(type.rawValue.dropFirst(prefix.count))) : type
        guard let schema = errorBodySchemas[name] else { return nil }
        return try _makeDeclaration(name: name, schema: schema, context: Context())
    }
}
