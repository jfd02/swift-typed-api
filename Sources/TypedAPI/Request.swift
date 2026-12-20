// The MIT License (MIT)
//
// Copyright (c) 2021-2024 Alexander Grebenyuk (github.com/kean).

import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// An HTTP network request with typed success and failure.
public struct Request<Success, Failure: RequestError>: Sendable {
    /// HTTP method, e.g. "GET".
    public var method: HTTPMethod
    /// Resource URL. Can be either absolute or relative.
    public var url: URL?
    /// Unescaped query items appended after any query already in the URL.
    public var query: [(String, String?)]?
    /// Request body.
    public var body: (any Encodable & Sendable)?
    /// Request headers to be added to the request.
    public var headers: [String: String]?
    /// ID provided by the user. Not used by the API client.
    public var id: String?

    /// A nil policy preserves the empty-data behavior of manually built optional requests.
    private(set) var ignoredResponseStatuses: Set<Int>?

    /// Initializes the request with the given parameters.
    public init(
        url: URL,
        method: HTTPMethod = .get,
        query: [(String, String?)]? = nil,
        body: (any Encodable & Sendable)? = nil,
        headers: [String: String]? = nil,
        id: String? = nil
    ) {
        self.method = method
        self.url = url
        self.query = query
        self.headers = headers
        self.body = body
        self.id = id
    }

    /// Initializes the request with the given parameters.
    public init(
        path: String,
        method: HTTPMethod = .get,
        query: [(String, String?)]? = nil,
        body: (any Encodable & Sendable)? = nil,
        headers: [String: String]? = nil,
        id: String? = nil
    ) {
        self.method = method
        self.url = URL(string: path.isEmpty ? "/" : path)
        self.query = query
        self.headers = headers
        self.body = body
        self.id = id
    }

    /// Keeps the multipart boundary in sync with the encoded body.
    public init(
        path: String,
        method: HTTPMethod,
        query: [(String, String?)]? = nil,
        multipart: MultipartFormData?,
        id: String? = nil
    ) {
        self.init(path: path, method: method, query: query, body: multipart?.body,
                  headers: multipart.map { ["Content-Type": $0.contentType] }, id: id)
    }

    private init(optionalUrl: URL?, method: HTTPMethod) {
        self.url = optionalUrl
        self.method = method
    }

    /// Returns nil for the specified successful statuses, even if the server
    /// sends bytes. Other statuses still have to decode the declared body.
    public func ignoringResponseBody(for statusCodes: Set<Int>) -> Request<Success?, Failure> {
        var copy = withResponse(Success?.self)
        copy.ignoredResponseStatuses = statusCodes
        return copy
    }

    /// Replaces the response type and any status-specific body policy.
    public func withResponse<T>(_ type: T.Type) -> Request<T, Failure> {
        var copy = Request<T, Failure>(optionalUrl: url, method: method)
        copy.query = query
        copy.body = body
        copy.headers = headers
        copy.id = id
        return copy
    }
}

/// Encodes query and form fields without losing repeated names or literal plus signs.
public enum URLQueryString {
    public static func encode(_ items: [(String, String?)]) -> String {
        var components = URLComponents()
        components.queryItems = items.map(URLQueryItem.init)
        // URLComponents leaves "+" unescaped, but form decoders read it as a space.
        return (components.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
    }
}

/// Escapes a single, unencoded path parameter before it becomes part of a URL.
public enum URLPathSegment {
    private static let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/%?#"))

    public static func encode(_ value: String) -> String {
        // A Swift String can always be represented in UTF-8.
        value.addingPercentEncoding(withAllowedCharacters: allowed)!
    }
}

public struct HTTPMethod: RawRepresentable, Hashable, ExpressibleByStringLiteral, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(stringLiteral value: String) {
        self.rawValue = value
    }

    public static let get: HTTPMethod = "GET"
    public static let post: HTTPMethod = "POST"
    public static let patch: HTTPMethod = "PATCH"
    public static let put: HTTPMethod = "PUT"
    public static let delete: HTTPMethod = "DELETE"
    public static let options: HTTPMethod = "OPTIONS"
    public static let head: HTTPMethod = "HEAD"
    public static let trace: HTTPMethod = "TRACE"
}
