import XCTest
import TypedAPI
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class APIClientTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    // MARK: Success

    func testSuccessDecodesValue() async throws {
        let pet = Pet(id: 1, name: "Fido")
        MockURLProtocol.responder = { _ in .success(.init(statusCode: 200, data: jsonData(pet))) }

        let client = MockURLProtocol.makeClient()
        let request = Request<Pet, PetError>(path: "/pets/1")
        let response = try await client.send(request)

        XCTAssertEqual(response.value, pet)
        XCTAssertEqual(response.statusCode, 200)
    }

    func testOptionalSuccessHandlesEmptyAndPopulatedResponses() async throws {
        let client = MockURLProtocol.makeClient()
        let request = Request<Pet?, PetError>(path: "/pets/1")
        MockURLProtocol.responder = { _ in .success(.init(statusCode: 204)) }
        let empty = try await client.send(request)
        XCTAssertEqual(empty.statusCode, 204)
        XCTAssertNil(empty.value)

        let pet = Pet(id: 1, name: "Fido")
        MockURLProtocol.responder = { _ in .success(.init(statusCode: 200, data: jsonData(pet))) }
        let json = try await client.send(request)
        XCTAssertEqual(json.value, pet)

        let text = "plain \"text\""
        MockURLProtocol.responder = { _ in
            .success(.init(statusCode: 200, data: Data(text.utf8), headers: ["Content-Type": "text/plain"]))
        }
        let plain = try await client.send(request.withResponse(String?.self))
        XCTAssertEqual(plain.value, text)

        let bytes = Data([0, 0xff, 42])
        MockURLProtocol.responder = { _ in
            .success(.init(statusCode: 200, data: bytes, headers: ["Content-Type": "application/octet-stream"]))
        }
        let binary = try await client.send(request.withResponse(Data?.self))
        XCTAssertEqual(binary.value, bytes)
    }

    func testOnlyDeclaredEmptySuccessStatusesIgnoreTheBody() async throws {
        let client = MockURLProtocol.makeClient()
        let request = Request<Pet, PetError>(path: "/pets").ignoringResponseBody(for: [202, 204])
        let receipt = Data(#"{"message":"processing"}"#.utf8)
        MockURLProtocol.responder = { _ in .success(.init(statusCode: 202, data: receipt)) }
        let accepted = try await client.send(request)
        XCTAssertNil(accepted.value)
        XCTAssertEqual(accepted.data, receipt)

        MockURLProtocol.responder = { _ in .success(.init(statusCode: 201)) }
        do {
            _ = try await client.send(request)
            XCTFail("Missing a required response body")
        } catch {
            guard case .invalidResponse(201, _, _) = error.underlyingError as? APIError else {
                return XCTFail("Unexpected failure \(error)")
            }
        }
    }

    func testVoidResponseSucceeds() async throws {
        MockURLProtocol.responder = { _ in .success(.init(statusCode: 204)) }

        let client = MockURLProtocol.makeClient()
        let request = Request<Void, PetError>(path: "/ping", method: .post)
        let response = try await client.send(request)

        XCTAssertEqual(response.statusCode, 204)
    }

    // MARK: Typed errors

    func testDocumentedStatusDecodesTypedCaseWithBody() async throws {
        let body = APIErrorBody(message: "already exists")
        MockURLProtocol.responder = { _ in .success(.init(statusCode: 409, data: jsonData(body))) }

        let client = MockURLProtocol.makeClient()
        let request = Request<Pet, PetError>(path: "/pets", method: .post)

        do {
            _ = try await client.send(request)
            XCTFail("Expected a typed error to be thrown")
        } catch {
            guard case .conflict(let decoded) = error else {
                return XCTFail("Expected .conflict, got \(error)")
            }
            XCTAssertEqual(decoded, body)
            XCTAssertEqual(error.statusCode, 409)
        }
    }

    func testDocumentedStatusWithoutBody() async throws {
        MockURLProtocol.responder = { _ in .success(.init(statusCode: 404)) }

        let client = MockURLProtocol.makeClient()
        let request = Request<Pet, PetError>(path: "/pets/99")

        do {
            _ = try await client.send(request)
            XCTFail("Expected a typed error to be thrown")
        } catch {
            guard case .notFound = error else {
                return XCTFail("Expected .notFound, got \(error)")
            }
        }
    }

    func testUndocumentedStatusBecomesUnhandled() async throws {
        MockURLProtocol.responder = { _ in .success(.init(statusCode: 500)) }

        let client = MockURLProtocol.makeClient()
        let request = Request<Pet, PetError>(path: "/pets")

        do {
            _ = try await client.send(request)
            XCTFail("Expected a typed error to be thrown")
        } catch {
            guard let underlying = error.underlyingError as? APIError,
                  case .unacceptableStatusCode(let code, _) = underlying else {
                return XCTFail("Expected .unhandled(APIError), got \(error)")
            }
            XCTAssertEqual(code, 500)
        }
    }

    func testDecodingFailureBecomesUnhandled() async throws {
        MockURLProtocol.responder = { _ in
            .success(.init(statusCode: 200, data: Data(#"{"unexpected":true}"#.utf8)))
        }

        let client = MockURLProtocol.makeClient()
        let request = Request<Pet, PetError>(path: "/pets/1")

        do {
            _ = try await client.send(request)
            XCTFail("Expected a decoding error to be thrown")
        } catch {
            XCTAssertEqual(error.statusCode, 200)
            guard case .invalidResponse(_, _, let cause) = error.underlyingError as? APIError else {
                return XCTFail("Missing HTTP response context")
            }
            XCTAssertTrue(cause is DecodingError)
        }
    }

    func testTransportErrorBecomesUnhandled() async throws {
        MockURLProtocol.responder = { _ in .failure(URLError(.notConnectedToInternet)) }

        let client = MockURLProtocol.makeClient()
        let request = Request<Pet, PetError>(path: "/pets")

        do {
            _ = try await client.send(request)
            XCTFail("Expected a transport error to be thrown")
        } catch {
            XCTAssertEqual((error.underlyingError as? URLError)?.code, .notConnectedToInternet)
        }
    }

    func testDefaultRequestErrorWrapsUnacceptableStatus() async throws {
        MockURLProtocol.responder = { _ in .success(.init(statusCode: 503)) }

        let client = MockURLProtocol.makeClient()
        let request = Request<Pet, DefaultRequestError>(path: "/pets")

        do {
            _ = try await client.send(request)
            XCTFail("Expected an error to be thrown")
        } catch {
            guard let underlying = error.underlyingError as? APIError,
                  case .unacceptableStatusCode(let code, _) = underlying else {
                return XCTFail("Expected .unhandled(APIError), got \(error)")
            }
            XCTAssertEqual(code, 503)
        }
    }

    func testMalformedErrorPreservesHTTPContext() async throws {
        MockURLProtocol.responder = { _ in .success(.init(statusCode: 409, data: Data(#"{"code":"conflict"}"#.utf8))) }
        let client = MockURLProtocol.makeClient()
        do {
            try await client.send(Request<Void, PetError>(path: "/pets"))
            XCTFail("Expected a failed request")
        } catch {
            XCTAssertEqual(error.statusCode, 409)
            XCTAssertEqual(error.code, "conflict")
            XCTAssertNil(error.message)
            guard case .invalidResponse(_, _, let cause) = error.underlyingError as? APIError else {
                return XCTFail("Missing HTTP response context")
            }
            XCTAssertTrue(cause is DecodingError)
        }
    }

    func testVoidDataUploadRetriesThenThrowsTerminalErrorOnce() async throws {
        let attempts = Counter()
        let body = jsonData(APIErrorBody(message: "duplicate"))
        MockURLProtocol.responder = { _ in
            .success(.init(statusCode: attempts.increment() == 1 ? 401 : 409, data: body))
        }
        let delegate = RecordingErrorResponseDelegate(retryOn401: true)
        let client = MockURLProtocol.makeClient(delegate: delegate)
        do {
            try await client.upload(for: Request<Void, PetError>(path: "/pets", method: .post), from: Data([1]))
            XCTFail("Expected the upload to fail")
        } catch {
            guard case .conflict(let payload) = error else { return XCTFail("Unexpected \(error)") }
            XCTAssertEqual(payload.message, "duplicate")
        }
        XCTAssertEqual(attempts.value, 2)
        XCTAssertEqual(delegate.received.map(\.statusCode), [409])
        XCTAssertEqual(delegate.received.first?.data, body)
    }

    func testFileUploadDecodesSuccessAndRejectsHTTPFailures() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data([0, 1, 2]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let pet = Pet(id: 1, name: "Milo")
        let client = MockURLProtocol.makeClient()
        let request = Request<Pet, PetError>(path: "/pets", method: .put)
        MockURLProtocol.responder = { _ in .success(.init(statusCode: 201, data: jsonData(pet))) }
        let response = try await client.upload(for: request, fromFile: url)
        XCTAssertEqual(response.value, pet)
        MockURLProtocol.responder = { _ in .success(.init(statusCode: 503, data: jsonData(pet))) }
        do {
            try await client.upload(for: request, fromFile: url)
            XCTFail("A decodable payload must not hide the failure status")
        } catch {
            XCTAssertEqual(error.statusCode, 503)
        }
    }

    #if !os(Linux)
    func testDownloadRetriesAndDecodesTerminalErrorBody() async throws {
        let attempts = Counter()
        let body = jsonData(APIErrorBody(message: "duplicate"))
        MockURLProtocol.responder = { _ in
            .success(.init(statusCode: attempts.increment() == 1 ? 401 : 409, data: body))
        }
        let delegate = RecordingErrorResponseDelegate(retryOn401: true)
        let client = MockURLProtocol.makeClient(delegate: delegate)
        do {
            _ = try await client.download(for: Request<Data, PetError>(path: "/pets"))
            XCTFail("Expected the download to fail")
        } catch {
            guard case .conflict(let value) = error else { return XCTFail("Unexpected \(error)") }
            XCTAssertEqual(value.message, "duplicate")
        }
        XCTAssertEqual(delegate.received.map(\.statusCode), [409])
        XCTAssertEqual(delegate.received.first?.data, body)
    }

    func testSuccessfulDownloadReturnsFile() async throws {
        let bytes = Data([1, 2, 3])
        MockURLProtocol.responder = { _ in .success(.init(statusCode: 200, data: bytes)) }
        let client = MockURLProtocol.makeClient()
        let result = try await client.download(for: Request<Data, PetError>(path: "/pets"))
        defer { try? FileManager.default.removeItem(at: result.value) }
        XCTAssertEqual(try Data(contentsOf: result.value), bytes)
    }
    #endif

    func testPathEscapesArePreservedWhenJoiningBaseURL() async throws {
        let client = MockURLProtocol.makeClient(baseURL: URL(string: "https://example.com/api%20v1/"))
        for path in ["/pets/River Otter", "pets/River%20Otter"] {
            let request = Request<Void, PetError>(path: path, query: [("name", "a&b")])
            let url = try await client.makeURLRequest(for: request).url
            XCTAssertEqual(url?.absoluteString, "https://example.com/api%20v1/pets/River%20Otter?name=a%26b")
        }
        let escaped = try await client.makeURLRequest(for: Request<Void, PetError>(path: "/pets/a%2Fb?q=x%20y"))
        XCTAssertEqual(escaped.url?.absoluteString, "https://example.com/api%20v1/pets/a%2Fb?q=x%20y")
    }

    func testQueryItemsPreserveEmbeddedQueriesAndEscapeLiteralPlus() async throws {
        let client = MockURLProtocol.makeClient(baseURL: URL(string: "https://example.com/api?region=eu%2Fwest"))
        let request = Request<Void, PetError>(
            path: "/pets?cursor=a%2Bb&tag=first#section",
            query: [("tag", "A+B & C"), ("a+b", "100%"), ("flag", nil)]
        )
        let built = try await client.makeURLRequest(for: request)
        XCTAssertEqual(built.url?.absoluteString, "https://example.com/api/pets?region=eu%2Fwest&cursor=a%2Bb&tag=first&tag=A%2BB%20%26%20C&a%2Bb=100%25&flag#section")

        let absolute = Request<Void, PetError>(path: "https://other.example/items?item=one", query: [("item", "two")])
        let other = try await client.makeURLRequest(for: absolute)
        XCTAssertEqual(other.url?.absoluteString, "https://other.example/items?item=one&item=two")
    }

    func testSessionMediaHeadersAreCaseInsensitive() async throws {
        let client = APIClient(baseURL: URL(string: "https://example.com")) {
            $0.sessionConfiguration.httpAdditionalHeaders = ["content-type": "text/plain", "accept": "text/plain"]
        }
        let request = Request<Void, PetError>(path: "/echo", method: .post, body: "plain")
        let built = try await client.makeURLRequest(for: request)
        XCTAssertEqual(built.httpBody, Data("plain".utf8))
        XCTAssertEqual(built.value(forHTTPHeaderField: "Content-Type"), "text/plain")
        XCTAssertNil(built.value(forHTTPHeaderField: "Accept"), "Leave the session's Accept header in effect")
    }

    func testStringCodingRespectsMediaType() async throws {
        let client = MockURLProtocol.makeClient()
        let value = "say \"hi\"\n"
        let json = Request<String, PetError>(path: "/echo", method: .post, body: value)
        let built = try await client.makeURLRequest(for: json)
        XCTAssertEqual(built.httpBody, jsonData(value))
        MockURLProtocol.responder = { _ in
            .success(.init(statusCode: 200, data: jsonData(value), headers: ["Content-Type": "application/json; charset=utf-8"]))
        }
        let response = try await client.send(json)
        XCTAssertEqual(response.value, value)

        let text = Request<String, PetError>(path: "/echo", method: .post, body: value, headers: ["Content-Type": "text/plain"])
        let plain = try await client.makeURLRequest(for: text)
        XCTAssertEqual(plain.httpBody, Data(value.utf8))
        MockURLProtocol.responder = { _ in
            .success(.init(statusCode: 200, data: Data(value.utf8), headers: ["Content-Type": "text/plain"]))
        }
        let echoed = try await client.send(text)
        XCTAssertEqual(echoed.value, value)
    }

    func testStringEncodingTracksRequestHooksAndRespectsBodyOverrides() async throws {
        MockURLProtocol.responder = { _ in .success(.init(statusCode: 204)) }
        let value = "say \"hi\"\n"
        let request = Request<Void, PetError>(path: "/echo", method: .post, body: value)
        let client = MockURLProtocol.makeClient()
        try await client.send(request) {
            $0.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        }
        XCTAssertEqual(MockURLProtocol.lastRequest?.resolvedBody, Data(value.utf8))

        let delegated = MockURLProtocol.makeClient(delegate: JSONHeaderDelegate())
        try await delegated.send(request) {
            $0.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        }
        XCTAssertEqual(MockURLProtocol.lastRequest?.resolvedBody, jsonData(value))
        var text = request
        text.headers = ["Content-Type": "text/plain"]
        try await delegated.send(text)
        XCTAssertEqual(MockURLProtocol.lastRequest?.resolvedBody, jsonData(value))

        try await delegated.send(text) { $0.httpBody = Data("custom".utf8) }
        XCTAssertEqual(MockURLProtocol.lastRequest?.resolvedBody, Data("custom".utf8))
        try await delegated.send(text) { $0.httpBody = nil }
        XCTAssertNil(MockURLProtocol.lastRequest?.resolvedBody)
    }

    func testPathSegmentEncodingPreservesSuffixAndQuery() async throws {
        let client = MockURLProtocol.makeClient()
        let segment = URLPathSegment.encode("A#1?x/y %2F🐾")
        let request = Request<Void, PetError>(path: "/pets/\(segment)/prices", query: [("limit", "2")])
        let built = try await client.makeURLRequest(for: request)
        XCTAssertEqual(built.url?.absoluteString, "https://example.com/pets/A%231%3Fx%2Fy%20%252F%F0%9F%90%BE/prices?limit=2")
    }

    func testOptionalMultipartAndPartMediaTypes() throws {
        let empty = MultipartFormData(optionalParts: [.text("meta", nil), .files("files", [])])
        let request = Request<Void, PetError>(path: "/photo", method: .post, multipart: empty)
        XCTAssertNil(request.body)
        XCTAssertNil(request.headers)
        let file = MultipartFile(data: Data("image".utf8), fileName: "file", mimeType: "image/jpeg")
        let form = try XCTUnwrap(MultipartFormData(optionalParts: [
            .texts("meta", ["say \"hi\"", "ok"], contentType: "application/json"),
            .scalar("count", "2", contentType: "application/json"),
            .file("file", file, contentType: "image/png")
        ]))
        let body = String(decoding: form.body, as: UTF8.self)
        XCTAssertTrue(body.contains("Content-Type: application/json\r\n\r\n\"say \\\"hi\\\"\"\r\n"))
        XCTAssertTrue(body.contains("Content-Type: application/json\r\n\r\n\"ok\"\r\n"))
        XCTAssertTrue(body.contains("Content-Type: application/json\r\n\r\n2\r\n"))
        XCTAssertTrue(body.contains("Content-Type: image/png\r\n\r\nimage\r\n"))
    }

    func testCancellationBeforeSendDoesNotStartOrRetryATask() async throws {
        let attempts = Counter()
        MockURLProtocol.responder = { _ in
            attempts.increment()
            return .success(.init(statusCode: 401))
        }
        let client = MockURLProtocol.makeClient(delegate: RetryOn401Delegate())
        let cancelled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                try await client.send(Request<Void, PetError>(path: "/pets"))
                return false
            } catch {
                return (error as? PetError)?.underlyingError is CancellationError
            }
        }.value
        XCTAssertTrue(cancelled)
        XCTAssertEqual(attempts.value, 0)
    }

    func testMultipartPreservesBytesAndQuotesHeaderValues() throws {
        let bytes = Data([0, 1, 0xff])
        let file = MultipartFile(data: bytes, fileName: "a\"\r\nb", mimeType: "image/png\r\n")
        let form = MultipartFormData([.text("caption", "🌳"), .file("image", file)])
        let boundary = try XCTUnwrap(form.contentType.split(separator: "=").last)
        var expected = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"caption\"\r\n\r\n🌳\r\n".utf8)
        expected.append(contentsOf: "--\(boundary)\r\nContent-Disposition: form-data; name=\"image\"; filename=\"a%22%0D%0Ab\"\r\n".utf8)
        expected.append(contentsOf: "Content-Type: application/octet-stream\r\n\r\n".utf8)
        expected.append(bytes)
        expected.append(contentsOf: "\r\n--\(boundary)--\r\n".utf8)
        XCTAssertEqual(form.body, expected)
    }

    // MARK: Retry

    func testDelegateCanRetry() async throws {
        let attempts = Counter()
        MockURLProtocol.responder = { _ in
            let n = attempts.increment()
            if n == 1 {
                return .success(.init(statusCode: 401))
            }
            return .success(.init(statusCode: 200, data: jsonData(Pet(id: 7, name: "Rex"))))
        }

        let client = MockURLProtocol.makeClient(delegate: RetryOn401Delegate())
        let request = Request<Pet, PetError>(path: "/pets/7")
        let response = try await client.send(request)

        XCTAssertEqual(response.value, Pet(id: 7, name: "Rex"))
        XCTAssertEqual(attempts.value, 2, "Expected exactly one retry")
    }

    // MARK: Error-response hook

    func testDelegateReceivesErrorResponseBodyOnTerminalFailure() async throws {
        let body = APIErrorBody(message: "already exists")
        MockURLProtocol.responder = { _ in .success(.init(statusCode: 409, data: jsonData(body))) }

        let delegate = RecordingErrorResponseDelegate(retryOn401: false)
        let client = MockURLProtocol.makeClient(delegate: delegate)
        let request = Request<Pet, PetError>(path: "/pets", method: .post)

        do {
            _ = try await client.send(request)
            XCTFail("Expected a typed error to be thrown")
        } catch {
            // The hook is observational — the typed error is still thrown.
        }

        XCTAssertEqual(delegate.received.count, 1, "Expected the hook to fire exactly once")
        let received = try XCTUnwrap(delegate.received.first)
        XCTAssertEqual(received.statusCode, 409)
        XCTAssertEqual(try JSONDecoder().decode(APIErrorBody.self, from: received.data), body)
    }

    func testDelegateDoesNotReceiveErrorResponseOnSuccess() async throws {
        MockURLProtocol.responder = { _ in .success(.init(statusCode: 200, data: jsonData(Pet(id: 1, name: "Fido")))) }

        let delegate = RecordingErrorResponseDelegate(retryOn401: false)
        let client = MockURLProtocol.makeClient(delegate: delegate)
        _ = try await client.send(Request<Pet, PetError>(path: "/pets/1"))

        XCTAssertTrue(delegate.received.isEmpty, "The hook must not fire on a 2xx response")
    }

    func testDelegateDoesNotReceiveErrorResponseForRetriedThenSucceeded() async throws {
        let attempts = Counter()
        MockURLProtocol.responder = { _ in
            let n = attempts.increment()
            if n == 1 {
                return .success(.init(statusCode: 401))
            }
            return .success(.init(statusCode: 200, data: jsonData(Pet(id: 7, name: "Rex"))))
        }

        let delegate = RecordingErrorResponseDelegate(retryOn401: true)
        let client = MockURLProtocol.makeClient(delegate: delegate)
        let response = try await client.send(Request<Pet, PetError>(path: "/pets/7"))

        XCTAssertEqual(response.value, Pet(id: 7, name: "Rex"))
        XCTAssertTrue(delegate.received.isEmpty, "An intermediate retried 401 must not fire the error-response hook")
    }

    // MARK: Request building

    func testRequestIsBuiltFromBaseURLPathQueryAndHeaders() async throws {
        MockURLProtocol.responder = { _ in .success(.init(statusCode: 200, data: jsonData(Pet(id: 1, name: "Fido")))) }

        let client = MockURLProtocol.makeClient(baseURL: URL(string: "https://api.example.com"))
        let request = Request<Pet, PetError>(
            path: "/pets",
            method: .get,
            query: [("limit", "10")],
            headers: ["X-Test": "abc"]
        )
        _ = try await client.send(request)

        let sent = try XCTUnwrap(MockURLProtocol.lastRequest)
        XCTAssertEqual(sent.httpMethod, "GET")
        XCTAssertEqual(sent.url?.absoluteString, "https://api.example.com/pets?limit=10")
        XCTAssertEqual(sent.value(forHTTPHeaderField: "X-Test"), "abc")
        XCTAssertEqual(sent.value(forHTTPHeaderField: "Accept"), "application/json")
    }

    func testPOSTBodyIsEncodedAsJSON() async throws {
        MockURLProtocol.responder = { _ in .success(.init(statusCode: 201, data: jsonData(Pet(id: 2, name: "Milo")))) }

        let client = MockURLProtocol.makeClient()
        let newPet = Pet(id: 2, name: "Milo")
        let request = Request<Pet, PetError>(path: "/pets", method: .post, body: newPet)
        _ = try await client.send(request)

        let sent = try XCTUnwrap(MockURLProtocol.lastRequest)
        XCTAssertEqual(sent.httpMethod, "POST")
        XCTAssertEqual(sent.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let bodyData = try XCTUnwrap(sent.resolvedBody)
        XCTAssertEqual(try JSONDecoder().decode(Pet.self, from: bodyData), newPet)
    }

    func testDelegateCanModifyOutgoingRequest() async throws {
        MockURLProtocol.responder = { _ in .success(.init(statusCode: 200, data: jsonData(Pet(id: 1, name: "Fido")))) }

        let client = MockURLProtocol.makeClient(delegate: AuthHeaderDelegate())
        let request = Request<Pet, PetError>(path: "/pets/1")
        _ = try await client.send(request)

        let sent = try XCTUnwrap(MockURLProtocol.lastRequest)
        XCTAssertEqual(sent.value(forHTTPHeaderField: "Authorization"), "Bearer token")
    }
}

// MARK: - Test helpers

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    @discardableResult
    func increment() -> Int {
        lock.lock(); defer { lock.unlock() }
        count += 1
        return count
    }

    var value: Int {
        lock.lock(); defer { lock.unlock() }
        return count
    }
}

final class RetryOn401Delegate: APIClientDelegate {
    func client(_ client: APIClient, shouldRetry task: URLSessionTask, response: HTTPURLResponse?, error: Error, attempts: Int) async throws -> Bool {
        response?.statusCode == 401 && attempts == 1
    }
}

final class JSONHeaderDelegate: APIClientDelegate {
    func client(_ client: APIClient, willSendRequest request: inout URLRequest) async throws {
        request.setValue("application/problem+json", forHTTPHeaderField: "Content-Type")
    }
}

final class AuthHeaderDelegate: APIClientDelegate {
    func client(_ client: APIClient, willSendRequest request: inout URLRequest) async throws {
        request.setValue("Bearer token", forHTTPHeaderField: "Authorization")
    }
}

final class RecordingErrorResponseDelegate: APIClientDelegate, @unchecked Sendable {
    struct Received { let statusCode: Int?; let data: Data }

    private let retryOn401: Bool
    private let lock = NSLock()
    private var _received: [Received] = []

    init(retryOn401: Bool) { self.retryOn401 = retryOn401 }

    var received: [Received] {
        lock.lock(); defer { lock.unlock() }
        return _received
    }

    func client(_ client: APIClient, shouldRetry task: URLSessionTask, response: HTTPURLResponse?, error: Error, attempts: Int) async throws -> Bool {
        retryOn401 && response?.statusCode == 401 && attempts == 1
    }

    func client(_ client: APIClient, didReceiveErrorResponse response: HTTPURLResponse?, data: Data, for request: URLRequest?) async {
        lock.withLock { _received.append(Received(statusCode: response?.statusCode, data: data)) }
    }
}
