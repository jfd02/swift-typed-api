// The MIT License (MIT)
//
// Copyright (c) 2021-2024 Alexander Grebenyuk (github.com/kean).

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Performs network requests constructed using ``Request``.
public actor APIClient {
    /// The configuration with which the client was initialized with.
    public nonisolated let configuration: Configuration
    /// The underlying `URLSession` instance.
    public nonisolated let session: URLSession

    private let decoder: JSONDecoder
    private let encoder: JSONEncoder
    private let delegate: APIClientDelegate
    private let dataLoader: DataLoader
    private let sessionHeaders: [String: String]

    /// The configuration for ``APIClient``.
    public struct Configuration: Sendable {
        /// A base URL. For example, `"https://api.github.com"`.
        public var baseURL: URL?
        /// The client delegate. The client holds a strong reference to it.
        public var delegate: APIClientDelegate?
        /// By default, `URLSessionConfiguration.default`.
        public var sessionConfiguration: URLSessionConfiguration = .default
        /// The (optional) URLSession delegate that allows you to monitor the underlying URLSession.
        public var sessionDelegate: URLSessionDelegate?
        /// Overrides the default delegate queue. Supply a serial queue so callbacks stay ordered.
        public var sessionDelegateQueue: OperationQueue?
        /// By default, uses `.iso8601` date decoding strategy.
        public var decoder: JSONDecoder
        /// By default, uses `.iso8601` date encoding strategy.
        public var encoder: JSONEncoder

        /// Initializes the configuration.
        public init(
            baseURL: URL?,
            sessionConfiguration: URLSessionConfiguration = .default,
            delegate: APIClientDelegate? = nil
        ) {
            self.baseURL = baseURL
            self.sessionConfiguration = sessionConfiguration
            self.delegate = delegate
            self.decoder = JSONDecoder()
            self.decoder.dateDecodingStrategy = .iso8601
            self.encoder = JSONEncoder()
            self.encoder.dateEncodingStrategy = .iso8601
        }
    }

    // MARK: Initializers

    /// Initializes the client with the given parameters.
    public init(baseURL: URL?, _ configure: @Sendable (inout APIClient.Configuration) -> Void = { _ in }) {
        var configuration = Configuration(baseURL: baseURL)
        configure(&configuration)
        self.init(configuration: configuration)
    }

    /// Initializes the client with the given configuration.
    public init(configuration: Configuration) {
        self.configuration = configuration
        let delegateQueue = configuration.sessionDelegateQueue ?? .serial()
        self.dataLoader = DataLoader(delegate: configuration.sessionDelegate)
        self.session = URLSession(configuration: configuration.sessionConfiguration, delegate: dataLoader, delegateQueue: delegateQueue)
        // URLSession snapshots its configuration. Normalize header names once.
        self.sessionHeaders = (configuration.sessionConfiguration.httpAdditionalHeaders ?? [:]).reduce(into: [:]) { headers, entry in
            if let name = entry.key as? String, let value = entry.value as? String {
                headers[name.lowercased()] = value
            }
        }
        self.delegate = configuration.delegate ?? DefaultAPIClientDelegate()
        self.decoder = configuration.decoder
        self.encoder = configuration.encoder
    }

    // MARK: Sending and uploading

    private enum Source {
        case request
        case data(Data)
        case file(URL)

        var usesRequestBody: Bool {
            if case .request = self { return true }
            return false
        }
    }

    /// Sends a request and decodes its response. All transports use the same
    /// retry policy, terminal error hook and typed error decoding.
    @discardableResult public func send<T: Decodable & Sendable, E: RequestError>(
        _ request: Request<T, E>,
        delegate: URLSessionDataDelegate? = nil,
        configure: (@Sendable (inout URLRequest) throws -> Void)? = nil
    ) async throws(E) -> Response<T> {
        try await decoded(request, source: .request, delegate: delegate, configure: configure)
    }

    @discardableResult public func send<E: RequestError>(
        _ request: Request<Void, E>,
        delegate: URLSessionDataDelegate? = nil,
        configure: (@Sendable (inout URLRequest) throws -> Void)? = nil
    ) async throws(E) -> Response<Void> {
        try await data(request, source: .request, delegate: delegate, configure: configure).map { _ in () }
    }

    @discardableResult public func upload<T: Decodable & Sendable, E: RequestError>(
        for request: Request<T, E>,
        fromFile fileURL: URL,
        delegate: URLSessionTaskDelegate? = nil,
        configure: (@Sendable (inout URLRequest) throws -> Void)? = nil
    ) async throws(E) -> Response<T> {
        try await decoded(request, source: .file(fileURL), delegate: delegate, configure: configure)
    }

    @discardableResult public func upload<E: RequestError>(
        for request: Request<Void, E>,
        fromFile fileURL: URL,
        delegate: URLSessionTaskDelegate? = nil,
        configure: (@Sendable (inout URLRequest) throws -> Void)? = nil
    ) async throws(E) -> Response<Void> {
        try await data(request, source: .file(fileURL), delegate: delegate, configure: configure).map { _ in () }
    }

    @discardableResult public func upload<T: Decodable & Sendable, E: RequestError>(
        for request: Request<T, E>,
        from data: Data,
        delegate: URLSessionTaskDelegate? = nil,
        configure: (@Sendable (inout URLRequest) throws -> Void)? = nil
    ) async throws(E) -> Response<T> {
        try await decoded(request, source: .data(data), delegate: delegate, configure: configure)
    }

    @discardableResult public func upload<E: RequestError>(
        for request: Request<Void, E>,
        from data: Data,
        delegate: URLSessionTaskDelegate? = nil,
        configure: (@Sendable (inout URLRequest) throws -> Void)? = nil
    ) async throws(E) -> Response<Void> {
        try await self.data(request, source: .data(data), delegate: delegate, configure: configure).map { _ in () }
    }

    private func decoded<T: Decodable & Sendable, E: RequestError>(
        _ request: Request<T, E>, source: Source, delegate: URLSessionTaskDelegate?,
        configure: (@Sendable (inout URLRequest) throws -> Void)?
    ) async throws(E) -> Response<T> {
        let response = try await data(request, source: source, delegate: delegate, configure: configure)
        do {
            let decoder = self.delegate.client(self, decoderForRequest: request) ?? self.decoder
            let ignoreBody = request.ignoredResponseStatuses?.contains(response.statusCode ?? 0)
            let value: T = try await decode(response.data, mimeType: response.response.mimeType, ignoreBody: ignoreBody, using: decoder)
            return response.map { _ in value }
        } catch {
            throw E.unhandled(APIError.invalidResponse(statusCode: response.statusCode ?? 0, code: nil, underlyingError: error))
        }
    }

    private func data<T, E: RequestError>(
        _ request: Request<T, E>, source: Source, delegate: URLSessionTaskDelegate?,
        configure: (@Sendable (inout URLRequest) throws -> Void)?
    ) async throws(E) -> Response<Data> {
        try await execute(failure: E.self, decoder: { self.delegate.client(self, decoderForRequest: request) ?? self.decoder }) {
            let urlRequest = try await makeURLRequest(for: request, includeBody: source.usesRequestBody, configure)
            switch source {
            case .request: return session.dataTask(with: urlRequest)
            case .data(let data): return session.uploadTask(with: urlRequest, from: data)
            case .file(let url): return session.uploadTask(with: urlRequest, fromFile: url)
            }
        } start: { (task: URLSessionDataTask) in
            try await dataLoader.startDataTask(task, delegate: delegate)
        }
    }

#if !os(Linux)
    // MARK: Downloads

    public func download<T, E: RequestError>(
        for request: Request<T, E>,
        delegate: URLSessionDownloadDelegate? = nil,
        configure: (@Sendable (inout URLRequest) throws -> Void)? = nil
    ) async throws(E) -> Response<URL> {
        try await execute(failure: E.self, decoder: { self.delegate.client(self, decoderForRequest: request) ?? self.decoder }) {
            let urlRequest = try await makeURLRequest(for: request, includeBody: true, configure)
            return session.downloadTask(with: urlRequest)
        } start: { (task: URLSessionDownloadTask) in
            try await dataLoader.startDownloadTask(task, delegate: delegate)
        }
    }

    /// Resume data contains an opaque URLSession request with no generated
    /// error type. Validate its status and report terminal errors as usual.
    public func download(
        resumeFrom resumeData: Data,
        delegate: URLSessionDownloadDelegate? = nil
    ) async throws(DefaultRequestError) -> Response<URL> {
        try await execute(failure: DefaultRequestError.self, decoder: { self.decoder }) {
            session.downloadTask(withResumeData: resumeData)
        } start: { (task: URLSessionDownloadTask) in
            try await dataLoader.startDownloadTask(task, delegate: delegate)
        }
    }
#endif

    // MARK: Shared transport policy

    private func execute<E: RequestError, TaskType: URLSessionTask, Value: Sendable>(
        failure: E.Type, decoder: () -> JSONDecoder,
        makeTask: () async throws -> TaskType,
        start: (TaskType) async throws -> Response<Value>
    ) async throws(E) -> Response<Value> {
        var attempts = 0
        do {
            while true {
                try Task.checkCancellation()
                attempts += 1
                let task = try await makeTask()
                let result: Response<Value>
                do {
                    result = try await start(task)
                } catch {
                    guard !Task.isCancelled,
                          try await delegate.client(self, shouldRetry: task, response: nil, error: error, attempts: attempts)
                    else { throw error }
                    continue
                }

                let response = result.response as? HTTPURLResponse
                let status = response?.statusCode ?? 0
                if (200..<300).contains(status) { return result }
                let failure = APIError.unacceptableStatusCode(status)
                if try await delegate.client(self, shouldRetry: task, response: response, error: failure, attempts: attempts) {
                    continue
                }

                await delegate.client(self, didReceiveErrorResponse: response, data: result.data, for: result.originalRequest)
                let typed: E
                do {
                    typed = try E.decode(statusCode: status, data: result.data, decoder: decoder())
                } catch {
                    let code = E.errorCodeProperty.flatMap { APIError.responseCode(in: result.data, property: $0) }
                    throw APIError.invalidResponse(statusCode: status, code: code, underlyingError: error)
                }
                throw typed
            }
        } catch let error as E {
            throw error
        } catch {
            throw E.unhandled(error)
        }
    }

    // MARK: Making Requests

    /// Creates `URLRequest` for the given request.
    public func makeURLRequest<T, E: RequestError>(for request: Request<T, E>) async throws -> URLRequest {
        try await makeURLRequest(for: request, includeBody: true, nil, willSend: false)
    }

    private func makeURLRequest<T, E: RequestError>(
        for request: Request<T, E>,
        includeBody: Bool,
        _ configure: (@Sendable (inout URLRequest) throws -> Void)?,
        willSend: Bool = true
    ) async throws -> URLRequest {
        let url = try makeURL(for: request)
        var urlRequest = URLRequest(url: url)
        urlRequest.allHTTPHeaderFields = request.headers
        urlRequest.httpMethod = request.method.rawValue
        var stringBody: (value: String, encoder: JSONEncoder, bytes: Data, json: Bool)?
        if includeBody, let body = request.body {
            let encoder = delegate.client(self, encoderForRequest: request) ?? self.encoder
            let contentType = urlRequest.value(forHTTPHeaderField: "Content-Type")
                ?? sessionHeaders["content-type"]
                ?? "application/json"
            let bytes = try await encode(body, contentType: contentType, using: encoder)
            urlRequest.httpBody = bytes
            if let string = body as? String {
                stringBody = (string, encoder, bytes, isJSON(contentType))
            }
            urlRequest.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        if urlRequest.value(forHTTPHeaderField: "Accept") == nil &&
            sessionHeaders["accept"] == nil {
            urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        }
        // Hooks can switch between text and JSON. Keep the next hook and the
        // transport in sync, but respect an explicitly replaced or removed body.
        func updateStringEncoding() throws {
            guard let body = stringBody else { return }
            guard urlRequest.httpBody == body.bytes else {
                stringBody = nil
                return
            }
            let json = isJSON(urlRequest.value(forHTTPHeaderField: "Content-Type") ?? "")
            guard json != body.json else { return }
            let bytes = json ? try body.encoder.encode(body.value) : Data(body.value.utf8)
            urlRequest.httpBody = bytes
            stringBody = (body.value, body.encoder, bytes, json)
        }
        if let configure {
            try configure(&urlRequest)
            try updateStringEncoding()
        }
        if willSend {
            try await delegate.client(self, willSendRequest: &urlRequest)
            try updateStringEncoding()
        }
        return urlRequest
    }

    private func makeURL<T, E: RequestError>(for request: Request<T, E>) throws -> URL {
        if let url = try delegate.client(self, makeURLForRequest: request) {
            return url
        }
        guard let url = request.url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw URLError(.badURL)
        }
        // Append new fields without decoding or re-escaping existing query bytes.
        func appendQuery(_ query: String, to components: inout URLComponents) {
            guard !query.isEmpty else { return }
            if let existing = components.percentEncodedQuery, !existing.isEmpty {
                components.percentEncodedQuery = existing + "&" + query
            } else {
                components.percentEncodedQuery = query
            }
        }
        if url.scheme == nil {
            guard let base = configuration.baseURL,
                  var root = URLComponents(url: base, resolvingAgainstBaseURL: false) else { throw URLError(.badURL) }
            // Both paths have already been escaped by Foundation. Appending
            // absoluteString as a raw component would escape each percent twice.
            let prefix = root.percentEncodedPath
            let suffix = components.percentEncodedPath
            root.percentEncodedPath = (prefix.hasSuffix("/") ? String(prefix.dropLast()) : prefix)
                + (suffix.hasPrefix("/") ? suffix : "/" + suffix)
            if let query = components.percentEncodedQuery { appendQuery(query, to: &root) }
            root.percentEncodedFragment = components.percentEncodedFragment
            components = root
        }
        if let query = request.query, !query.isEmpty {
            appendQuery(URLQueryString.encode(query), to: &components)
        }
        guard let url = components.url else {
            throw URLError(.badURL)
        }
        return url
    }
}

/// Represents an error encountered by the client.
public enum APIError: Error, LocalizedError {
    /// A response the request doesn't document: its status, or (with
    /// `paths.errorCodeProperty`) a body whose code no documented response at
    /// that status declares. `code` is the code the body carried, read from
    /// that property, or `nil` when there's no such property or it's absent.
    case unacceptableStatusCode(Int, code: String? = nil)

    /// An HTTP response arrived but did not match its documented payload.
    case invalidResponse(statusCode: Int, code: String?, underlyingError: any Error)

    /// The HTTP status code that triggered the error, if applicable.
    public var statusCode: Int? {
        switch self {
        case .unacceptableStatusCode(let statusCode, _), .invalidResponse(let statusCode, _, _): return statusCode
        }
    }

    /// The machine-readable code the response body carried, if it was read.
    public var code: String? {
        switch self {
        case .unacceptableStatusCode(_, let code), .invalidResponse(_, let code, _): return code
        }
    }

    /// Returns the debug description.
    public var errorDescription: String? {
        switch self {
        case .invalidResponse(let statusCode, _, _):
            return "The server returned an invalid response (HTTP \(statusCode))."
        case .unacceptableStatusCode(let statusCode, let code?):
            return "Response status code was unacceptable: \(statusCode) (\(code))."
        case .unacceptableStatusCode(let statusCode, nil):
            return "Response status code was unacceptable: \(statusCode)."
        }
    }

    /// Reads the string at `property` of a JSON object response body: the code
    /// generated error types match documented error responses on. `nil` when
    /// the body isn't a JSON object or has no string there.
    public static func responseCode(in data: Data, property: String) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return object[property] as? String
    }
}

extension APIError: CustomStringConvertible {
    public var description: String { errorDescription ?? "APIError" }
}
