import Foundation

func isJSON(_ contentType: String) -> Bool {
    let mimeType = contentType.prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces).lowercased()
    return mimeType == "application/json" || mimeType.hasSuffix("+json")
}

func encode(_ value: any Encodable & Sendable, contentType: String, using encoder: JSONEncoder) async throws -> Data {
    if let data = value as? Data { return data }
    if let string = value as? String, !isJSON(contentType) { return Data(string.utf8) }
    return try encoder.encode(value)
}

func decode<T: Decodable & Sendable>(
    _ data: Data, mimeType: String?, ignoreBody: Bool?, using decoder: JSONDecoder
) async throws -> T {
    if (ignoreBody ?? data.isEmpty), T.self is OptionalDecoding.Type {
        return Optional<Decodable>.none as! T
    }
    // A response may have a body on one success status and none on another.
    // Optional wrapping must preserve the wire format of the populated case.
    if T.self == Data.self || T.self == Data?.self { return data as! T }
    if T.self == String.self || T.self == String?.self, !isJSON(mimeType ?? "") {
        guard let string = String(data: data, encoding: .utf8) else { throw URLError(.badServerResponse) }
        return string as! T
    }
    return try decoder.decode(T.self, from: data)
}
