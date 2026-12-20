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
        case file(String, MultipartFile?)
        case files(String, [MultipartFile]?)
        case text(String, String?)
        case texts(String, [String]?)
    }

    public let body: Data
    public let contentType: String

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

        func appendFile(_ name: String, _ file: MultipartFile) {
            let type = file.mimeType.rangeOfCharacter(from: .controlCharacters) == nil
                ? file.mimeType : "application/octet-stream"
            append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(quoted(name))\"; filename=\"\(quoted(file.fileName))\"\r\n")
            append("Content-Type: \(type)\r\n\r\n")
            data.append(file.data)
            append("\r\n")
        }

        func appendText(_ name: String, _ value: String) {
            append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(quoted(name))\"\r\n\r\n")
            append(value)
            append("\r\n")
        }

        for part in parts {
            switch part {
            case .file(let name, let file): if let file { appendFile(name, file) }
            case .files(let name, let files): files?.forEach { appendFile(name, $0) }
            case .text(let name, let value): if let value { appendText(name, value) }
            case .texts(let name, let values): values?.forEach { appendText(name, $0) }
            }
        }
        append("--\(boundary)--\r\n")
        self.body = data
        self.contentType = "multipart/form-data; boundary=\(boundary)"
    }
}
