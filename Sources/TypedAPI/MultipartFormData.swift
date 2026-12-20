import Foundation

/// The bytes and metadata for a binary field in a multipart request.
public struct MultipartFile: Sendable {
    public let data: Data
    public let fileName: String
    public let mimeType: String

    public init(data: Data, fileName: String, mimeType: String) {
        self.data = data
        self.fileName = fileName
        self.mimeType = mimeType
    }
}

/// Encodes the body and matching Content-Type together, once per request.
public struct MultipartFormData: Sendable {
    public enum Part: Sendable {
        case file(String, MultipartFile?, contentType: String? = nil)
        case files(String, [MultipartFile]?, contentType: String? = nil)
        case text(String, String?, contentType: String? = nil)
        case texts(String, [String]?, contentType: String? = nil)
        /// Preformatted numbers or booleans are literals even for JSON parts.
        case scalar(String, String?, contentType: String)
        case scalars(String, [String]?, contentType: String)
    }

    public let body: Data
    public let contentType: String

    /// An optional form with no populated fields has no HTTP body or header.
    public init?(optionalParts parts: [Part]) {
        self.init(parts)
        guard hasParts else { return nil }
    }

    private let hasParts: Bool

    public init(_ parts: [Part]) {
        let boundary = UUID().uuidString
        var data = Data()

        func append(_ string: String) {
            data.append(contentsOf: string.utf8)
        }

        func quoted(_ value: String) -> String {
            value.replacingOccurrences(of: "\\", with: "%5C")
                .replacingOccurrences(of: "\"", with: "%22")
                .replacingOccurrences(of: "\r", with: "%0D")
                .replacingOccurrences(of: "\n", with: "%0A")
        }

        func appendFile(_ name: String, _ file: MultipartFile, _ contentType: String?) {
            let mimeType = contentType ?? file.mimeType
            let type = mimeType.rangeOfCharacter(from: .controlCharacters) == nil
                ? mimeType : "application/octet-stream"
            append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(quoted(name))\"; filename=\"\(quoted(file.fileName))\"\r\n")
            append("Content-Type: \(type)\r\n\r\n")
            data.append(file.data)
            append("\r\n")
        }

        func appendText(_ name: String, _ value: String, _ type: String?, isString: Bool = true) {
            append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(quoted(name))\"\r\n")
            if let type, type.rangeOfCharacter(from: .controlCharacters) == nil {
                append("Content-Type: \(type)\r\n")
            }
            append("\r\n")
            if isString, let type, isJSON(type) {
                // A single String is always representable in JSON.
                data.append(try! JSONEncoder().encode(value))
            } else {
                append(value)
            }
            append("\r\n")
        }

        for part in parts {
            switch part {
            case .file(let name, let file, let type): if let file { appendFile(name, file, type) }
            case .files(let name, let files, let type): files?.forEach { appendFile(name, $0, type) }
            case .text(let name, let value, let type): if let value { appendText(name, value, type) }
            case .texts(let name, let values, let type): values?.forEach { appendText(name, $0, type) }
            case .scalar(let name, let value, let type): if let value { appendText(name, value, type, isString: false) }
            case .scalars(let name, let values, let type): values?.forEach { appendText(name, $0, type, isString: false) }
            }
        }
        hasParts = !data.isEmpty
        append("--\(boundary)--\r\n")
        self.body = data
        self.contentType = "multipart/form-data; boundary=\(boundary)"
    }
}
