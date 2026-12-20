import Foundation
import XCTest
import CreateOptions
import OpenAPIKit
import Yams
@testable import create_api

/// `paths.errorCodeProperty`: generated error types decode a documented error
/// only from a body carrying one of its codes, and keep the code of any other.
final class ErrorCodeTests: XCTestCase {
    private let spec = """
    openapi: '3.1.0'
    info: {title: Test, version: '1'}
    paths:
      /teams/{id}/leave:
        post:
          operationId: leaveTeam
          parameters: [{name: id, in: path, required: true, schema: {type: string}}]
          responses:
            '204': {description: Left}
            '403':
              description: Forbidden
              content:
                application/json:
                  schema:
                    oneOf:
                      - $ref: '#/components/schemas/OwnerCannotLeave'
                      - $ref: '#/components/schemas/ReadOnlyToken'
                    discriminator:
                      propertyName: code
                      mapping:
                        owner_cannot_leave: '#/components/schemas/OwnerCannotLeave'
                        read_only_token: '#/components/schemas/ReadOnlyToken'
            '404':
              description: Not found
              content:
                application/json:
                  schema: {$ref: '#/components/schemas/TeamNotFound'}
            '409':
              description: Conflict
              content:
                application/json:
                  schema: {$ref: '#/components/schemas/ReadOnlyToken'}
            '422':
              description: Invalid
              content:
                application/json:
                  schema: {$ref: '#/components/schemas/Problem'}
      /teams:
        get:
          operationId: listTeams
          responses:
            '200':
              description: OK
              content:
                application/json:
                  schema: {type: array, items: {type: string}}
    components:
      schemas:
        OwnerCannotLeave:
          type: object
          required: [code, message]
          properties:
            code: {const: owner_cannot_leave, type: string}
            message: {type: string}
        ReadOnlyToken:
          type: object
          required: [code, message]
          properties:
            code: {const: read_only_token, type: string}
            message: {type: string}
        TeamNotFound:
          type: object
          required: [code]
          properties:
            code: {$ref: '#/components/schemas/NotFoundCode'}
        NotFoundCode: {type: string, enum: [team_not_found, member_not_found]}
        Problem:
          type: object
          required: [code]
          properties:
            code: {type: string}
    """

    func testDocumentedErrorsDecodeOnlyTheirCodesAndOthersKeepTheirs() throws {
        let options = try GenerateOptions(data: nil) {
            $0.module = "ErrorCodes"
            $0.entities.protocols = ["Codable"]
            $0.entities.openEnums = true
            $0.paths.includeResponseHeaders = false
            $0.paths.errorCodeProperty = "code"
            $0.paths.errorMessageProperty = "message"
        }
        try run(generate(spec, options: options), assertions: ##"""
        typealias LeaveError = Paths.Teams.WithID.Leave.PostError
        typealias ListError = Paths.Teams.GetError

        func received<E: RequestError>(_: E.Type, _ status: Int, _ body: String) -> E {
            do { return try E.decode(statusCode: status, data: Data(body.utf8), decoder: JSONDecoder()) }
            catch { return E.unhandled(error) }
        }
        func unhandled(_ error: some RequestError) -> APIError? {
            error.underlyingError as? APIError
        }

        // The accessors work through the protocol, including nested unions.
        let owner: any RequestError = received(LeaveError.self, 403, #"{"code":"owner_cannot_leave","message":"Owner only"}"#)
        precondition(owner.code == "owner_cannot_leave" && owner.message == "Owner only")
        let direct = LeaveError.conflict(ReadOnlyToken(code: .readOnlyToken, message: "Read only"))
        precondition(direct.code == "read_only_token" && direct.message == "Read only")

        // A union decodes each of its codes.
        guard case .forbidden(.ownerCannotLeave) = received(LeaveError.self, 403, #"{"code":"owner_cannot_leave","message":"m"}"#) else {
            fatalError("owner_cannot_leave wasn't decoded")
        }
        guard case .forbidden(.readOnlyToken) = received(LeaveError.self, 403, #"{"code":"read_only_token","message":"m"}"#) else {
            fatalError("read_only_token wasn't decoded")
        }
        // A code the union doesn't list is kept rather than failing to decode.
        let unlisted = received(LeaveError.self, 403, #"{"code":"not_a_member","message":"m"}"#)
        precondition(unhandled(unlisted)?.statusCode == 403)
        precondition(unhandled(unlisted)?.code == "not_a_member")
        precondition(unlisted.statusCode == 403)
        precondition(unlisted.code == "not_a_member" && unlisted.message == nil)

        // A single schema decodes only its own code: another one isn't taken
        // for it, which its open `code` enum would otherwise accept.
        guard case .conflict = received(LeaveError.self, 409, #"{"code":"read_only_token","message":"m"}"#) else {
            fatalError("read_only_token wasn't decoded at 409")
        }
        precondition(unhandled(received(LeaveError.self, 409, #"{"code":"not_a_member","message":"m"}"#))?.code == "not_a_member")

        // A code property referencing an enum allows each of its values.
        for code in ["team_not_found", "member_not_found"] {
            let error = received(LeaveError.self, 404, #"{"code":"\#(code)"}"#)
            precondition(error.code == code && error.message == nil)
            guard case .notFound = error else {
                fatalError("\(code) wasn't decoded")
            }
        }
        precondition(unhandled(received(LeaveError.self, 404, #"{"code":"gone"}"#))?.code == "gone")

        // A schema that doesn't pin the code accepts any.
        guard case .unprocessableEntity(let problem) = received(LeaveError.self, 422, #"{"code":"anything"}"#) else {
            fatalError("An unpinned code wasn't decoded")
        }
        precondition(problem.code == "anything")
        precondition(LeaveError.unprocessableEntity(problem).code == "anything")
        precondition(LeaveError.unhandled(URLError(.timedOut)).message == nil)

        // Undocumented statuses keep the code, when there is one.
        precondition(unhandled(received(LeaveError.self, 500, #"{"code":"boom"}"#))?.code == "boom")
        let html = received(LeaveError.self, 502, "<html>Bad gateway</html>")
        precondition(unhandled(html)?.statusCode == 502)
        precondition(unhandled(html)?.code == nil)

        // An operation that documents no errors gets an error type that keeps it.
        precondition(unhandled(received(ListError.self, 403, #"{"code":"not_a_member"}"#))?.code == "not_a_member")
        precondition(APIError.unacceptableStatusCode(403, code: "not_a_member").errorDescription == "Response status code was unacceptable: 403 (not_a_member).")
        """##)
    }

    func testAnOperationWithoutDocumentedErrorsGetsAnErrorTypeWithoutDeadCode() throws {
        let options = try GenerateOptions(data: nil) {
            $0.module = "ErrorCodes"
            $0.paths.includeResponseHeaders = false
            $0.paths.errorCodeProperty = "code"
        }
        let list = try XCTUnwrap(generate(spec, options: options).paths.files.first { $0.contents.contains("listTeams") })
        XCTAssertTrue(list.contents.contains("Request<[String], GetError>"))
        XCTAssertTrue(list.contents.contains("case .unhandled(let error): return error\n"))
        XCTAssertFalse(list.contents.contains("default: return nil"), "A default after the only case never runs")
    }

    func testMessageOnlySupportsRenamedOptionalFieldsRangesAndEmptyBodies() throws {
        let yaml = """
        openapi: '3.1.0'
        info: {title: Test, version: '1'}
        paths:
          /example:
            get:
              responses:
                '204': {description: Success}
                '401': {description: Unauthorized}
                '4XX':
                  description: Invalid
                  content:
                    application/json:
                      schema:
                        type: object
                        properties:
                          detail_text: {type: string}
                default:
                  description: Other
                  content:
                    application/json:
                      schema:
                        type: object
                        properties:
                          detail_text: {type: integer}
        """
        let options = try GenerateOptions(data: nil) {
            $0.module = "ErrorCodes"
            $0.paths.includeResponseHeaders = false
            $0.paths.errorMessageProperty = "detail_text"
            $0.rename.properties = ["detail_text": "descriptionText"]
        }
        try run(generate(yaml, options: options), assertions: #"""
        typealias Failure = Paths.Example.GetError
        func decode(_ status: Int, _ body: String) throws -> Failure {
            try Failure.decode(statusCode: status, data: Data(body.utf8), decoder: JSONDecoder())
        }
        let unauthorized = try decode(401, "")
        let invalid = try decode(400, #"{"detail_text":"check input"}"#)
        let empty = try decode(404, "{}")
        let other = try decode(500, #"{"detail_text":42}"#)
        precondition(unauthorized.message == nil && other.message == nil)
        precondition(invalid.message == "check input" && invalid.code == nil)
        precondition(empty.message == nil)
        """#)
    }

    func testResponsePrecedenceAndWireFormats() throws {
        let yaml = """
        openapi: '3.1.0'
        info: {title: Responses, version: '1'}
        paths:
          /files:
            get:
              responses:
                default:
                  description: Unexpected
                  content:
                    application/json:
                      schema: {$ref: '#/components/schemas/Failure'}
                '4XX': {description: Other}
                '404':
                  description: Missing
                  content:
                    text/plain: {schema: {type: string}}
                '500':
                  description: Binary
                  content:
                    application/octet-stream: {schema: {type: string, format: binary}}
                '400':
                  description: Bad input
                  content:
                    application/problem+json:
                      schema: {$ref: '#/components/schemas/Failure'}
                '200':
                  description: Body
                  content:
                    text/plain: {schema: {type: string}}
                '204': {description: Nothing}
            post:
              responses:
                '2XX': {description: No content}
                '201':
                  description: Created
                  content:
                    application/json: {schema: {type: string}}
        components:
          schemas:
            Failure:
              type: object
              required: [code, message]
              properties:
                code: {type: string, enum: [invalid]}
                message: {type: string}
        """
        let options = try GenerateOptions(data: nil) {
            $0.module = "ErrorCodes"
            $0.paths.includeResponseHeaders = false
            $0.paths.errorCodeProperty = "code"
            $0.paths.errorMessageProperty = "message"
        }
        try run(generate(yaml, options: options), assertions: #"""
        typealias FailureType = Paths.Files.GetError
        let _: Request<String?, FailureType> = Paths.files.get
        precondition(Paths.files.get.ignoredResponseStatuses == [204])
        precondition(Paths.files.post.ignoredResponseStatuses == Set(200..<300).subtracting([201]))
        func decode(_ status: Int, _ data: Data) throws -> FailureType {
            try FailureType.decode(statusCode: status, data: data, decoder: JSONDecoder())
        }
        let known = Data(#"{"code":"invalid","message":"Check the file"}"#.utf8)
        let unknown = Data(#"{"code":"unknown","message":"Other"}"#.utf8)
        let invalid = try decode(400, known)
        guard case .badRequest = invalid else { fatalError("Expected a typed problem") }
        precondition(invalid.message == "Check the file" && invalid.code == "invalid")
        let bytes = Data([0, 0xff, 42])
        guard case .internalServerError(bytes) = try decode(500, bytes) else { fatalError("Expected raw bytes") }
        guard case .notFound("Missing") = try decode(404, Data("Missing".utf8)) else { fatalError("Expected plain text") }
        guard case .clientError(405) = try decode(405, Data()) else { fatalError("Expected range") }
        guard case .default(502, _) = try decode(502, known) else { fatalError("Expected default") }
        for status in [400, 502] {
            let other = try decode(status, unknown)
            precondition(other.statusCode == status && other.code == "unknown" && other.message == nil)
            guard case .unhandled = other else { fatalError("Unknown code matched a broader response") }
        }
        """#)
    }

    func testWithoutTheOptionAnyBodyAtADocumentedStatusIsDecoded() throws {
        let options = try GenerateOptions(data: nil) {
            $0.module = "ErrorCodes"
            $0.entities.protocols = ["Codable"]
            $0.entities.openEnums = true
            $0.paths.includeResponseHeaders = false
        }
        let output = try generate(spec, options: options)
        let paths = output.paths.files.map(\.contents).joined(separator: "\n")
        XCTAssertFalse(paths.contains("responseCode"))
        XCTAssertFalse(paths.contains("errorDetails"))
        XCTAssertTrue(paths.contains("Request<[String], DefaultRequestError>"))
        try run(output, assertions: #"""
        let error = try Paths.Teams.WithID.Leave.PostError.decode(
            statusCode: 409, data: Data(#"{"code":"not_a_member","message":"m"}"#.utf8), decoder: JSONDecoder()
        )
        guard case .conflict(let body) = error else { fatalError("409 wasn't decoded") }
        precondition(body.code == .unknown("not_a_member"))
        """#)
    }

    func testMultipartAndTextRequestBodiesCompileAndMatchTheirMediaTypes() throws {
        let yaml = """
        openapi: '3.1.0'
        info: {title: Test, version: '1'}
        paths:
          /photos:
            post:
              requestBody:
                required: true
                content:
                  multipart/form-data:
                    schema: {$ref: '#/components/schemas/Photos'}
              responses:
                '204': {description: Success}
          /caption:
            put:
              requestBody:
                required: true
                content:
                  text/plain:
                    schema: {type: string}
              responses:
                '204': {description: Success}
        components:
          schemas:
            Photos:
              type: object
              required: [cover, files]
              properties:
                cover: {type: string, format: binary}
                files:
                  type: array
                  items: {type: string, format: binary}
                caption_text: {type: string}
                page: {type: integer}
        """
        let options = try GenerateOptions(data: nil) {
            $0.module = "ErrorCodes"
            $0.paths.includeResponseHeaders = false
            $0.paths.useDataForMultipartFormDataRequestBody = false
        }
        try run(generate(yaml, options: options), assertions: #"""
        let file = MultipartFile(data: Data("image".utf8), fileName: "a.jpg", mimeType: "image/jpeg")
        let request = Paths.photos.post(cover: file, files: [file, file], page: 3)
        let header = request.headers!["Content-Type"]!
        precondition(header.hasPrefix("multipart/form-data; boundary="))
        let boundary = header.split(separator: "=").last!
        let body = String(decoding: request.body as! Data, as: UTF8.self)
        precondition(body.components(separatedBy: "name=\"files\"").count == 3)
        precondition(body.contains("name=\"cover\"; filename=\"a.jpg\""))
        precondition(body.contains("name=\"page\"\r\n\r\n3\r\n"))
        precondition(!body.contains("caption_text"))
        precondition(body.hasSuffix("--\(boundary)--\r\n"))
        precondition(Paths.caption.put("plain").headers?["Content-Type"] == "text/plain")
        """#)
    }

    func testBinaryRequestsKeepTheDeclaredMediaType() throws {
        let yaml = """
        openapi: '3.1.0'
        info: {title: Files, version: '1'}
        paths:
          /files:
            post:
              requestBody:
                required: true
                content:
                  application/octet-stream:
                    schema: {type: string, format: binary}
              responses:
                '204': {description: Success}
            put:
              requestBody:
                content:
                  image/png:
                    schema: {type: string, format: binary}
              responses:
                '204': {description: Success}
        """
        let options = try GenerateOptions(data: nil) { $0.module = "ErrorCodes" }
        try run(generate(yaml, options: options), assertions: #"""
        let bytes = Data([0, 255, 42])
        let file = Paths.files.post(bytes)
        precondition(file.headers?["Content-Type"] == "application/octet-stream")
        precondition(file.body as? Data == bytes)
        precondition(Paths.files.put(bytes).headers?["Content-Type"] == "image/png")
        precondition(Paths.files.put().headers == nil)
        """#)
    }

    func testVendorJSONRequestsKeepTheMediaTypeAndCanOmitAnOptionalBody() throws {
        let yaml = """
        openapi: '3.1.0'
        info: {title: Test, version: '1'}
        paths:
          /pets:
            post:
              requestBody:
                content:
                  application/vnd.pets+json:
                    schema:
                      type: object
                      required: [name]
                      properties:
                        name: {type: string}
              responses:
                '204': {description: Success}
            put:
              requestBody:
                required: true
                content:
                  application/vnd.pets+json:
                    schema:
                      type: object
                      required: [name]
                      properties:
                        name: {type: string}
              responses:
                '204': {description: Success}
        """
        let options = try GenerateOptions(data: nil) {
            $0.module = "ErrorCodes"
            $0.paths.includeResponseHeaders = false
        }
        try run(generate(yaml, options: options), assertions: #"""
        let omitted = Paths.pets.post()
        precondition(omitted.body == nil && omitted.headers == nil)
        let supplied = Paths.pets.post(.init(name: "Otter"))
        precondition(supplied.body != nil && supplied.headers?["Content-Type"] == "application/vnd.pets+json")
        let required = Paths.pets.put(name: "Otter")
        precondition(required.headers?["Content-Type"] == "application/vnd.pets+json")
        """#)
    }

    func testPathAndQueryArgumentsKeepTheirOwnWireValuesInBothStyles() throws {
        let yaml = """
        openapi: '3.1.0'
        info: {title: Routing, version: '1'}
        paths:
          /files/{path}:
            get:
              operationId: findFile
              parameters:
                - {in: path, name: path, required: true, schema: {type: string}}
                - {in: query, name: path, required: true, schema: {type: string}}
              responses:
                '204': {description: OK}
          /compare/{base}...{head}:
            get:
              operationId: compare
              parameters:
                - {in: path, name: base, required: true, schema: {type: string}}
                - {in: path, name: head, required: true, schema: {type: string}}
              responses:
                '204': {description: OK}
          /echo:
            post:
              operationId: echo
              parameters:
                - {in: query, name: body, required: true, schema: {type: string}}
              requestBody:
                required: true
                content:
                  text/plain:
                    schema: {type: string}
              responses:
                '204': {description: OK}
          /mirror/{id}/{id}:
            get:
              operationId: mirror
              parameters:
                - {in: path, name: id, required: true, schema: {type: string}}
              responses:
                '204': {description: OK}
          /search:
            get:
              operationId: search
              parameters:
                - {in: query, name: sort_order, required: true, schema: {type: string}}
                - {in: query, name: sort-order, required: true, schema: {type: string}}
              responses:
                '204': {description: OK}
        """
        for operations in [false, true] {
            let options = try GenerateOptions(data: nil) {
                $0.module = "ErrorCodes"
                $0.paths.includeResponseHeaders = false
                $0.paths.style = operations ? .operations : .rest
            }
            let calls = operations ? """
            let file = Paths.findFile(path: "a/b", pathQuery: "filter")
            let diff = Paths.compare(base: "old#1", head: "new?2")
            let echo = Paths.echo(body: "query", "payload")
            let mirror = Paths.mirror(id: "x/y")
            let search = Paths.search(sortOrder: "first", sortOrderQuery: "second")
            """ : """
            let file = Paths.files.path("a/b").get(path: "filter")
            let diff = Paths.compare.base("old#1", head: "new?2").get
            let echo = Paths.echo.post(body: "query", "payload")
            let mirror = Paths.mirror.id("x/y").id("x/y").get
            let search = Paths.search.get(sortOrder: "first", sortOrderQuery: "second")
            """
            try run(generate(yaml, options: options), assertions: #"""
            \#(calls)
            precondition(file.url?.absoluteString == "/files/a%2Fb")
            precondition(file.query?.first?.1 == "filter")
            precondition(diff.url?.absoluteString == "/compare/old%231...new%3F2")
            precondition(echo.query?.first?.1 == "query" && echo.body as? String == "payload")
            precondition(mirror.url?.absoluteString == "/mirror/x%2Fy/x%2Fy")
            precondition(search.query?.map(\.0) == ["sort_order", "sort-order"])
            precondition(search.query?.compactMap(\.1) == ["first", "second"])
            """#)
        }
    }

    func testReferencedFormUsesURLEncoding() throws {
        let yaml = """
        openapi: '3.1.0'
        info: {title: Forms, version: '1'}
        paths:
          /submit:
            post:
              operationId: sendForm
              requestBody:
                required: true
                content:
                  application/x-www-form-urlencoded:
                    schema: {$ref: '#/components/schemas/DisplayName'}
              responses:
                '204': {description: OK}
        components:
          schemas:
            DisplayName:
              type: object
              required: [user_name]
              properties:
                user_name: {type: string}
        """
        let options = try GenerateOptions(data: nil) { $0.module = "ErrorCodes" }
        let code = try generate(yaml, options: options).paths.files.map(\.contents).joined()
        XCTAssertTrue(code.contains("body: URLQueryString.encode(URLQueryEncoder.encode(body).items)"))
        XCTAssertTrue(code.contains("application/x-www-form-urlencoded"))
    }

    func testOptionalMultipartAndEscapedPathsInBothStyles() throws {
        let yaml = try String(contentsOfFile: SpecFixture.multipart.path, encoding: .utf8)
        for operations in [false, true] {
            let options = try GenerateOptions(data: nil) {
                $0.module = "ErrorCodes"
                $0.paths.includeResponseHeaders = false
                $0.paths.style = operations ? .operations : .rest
                $0.paths.useDataForMultipartFormDataRequestBody = false
            }
            let calls = operations ? """
            let empty = Paths.addPhoto(slug: slug, multipart: "query")
            let request = Paths.addPhoto(slug: slug, multipart: "query", file: file, meta: meta, count: 3)
            let absent = Paths.editNote(multipart: slug)
            let present = Paths.editNote(multipart: slug, note: "message")
            let caption = Paths.setCaption("plain")
            """ : """
            let photos = Paths.albums.slug(slug).photos
            let empty = photos.post(multipart: "query")
            let request = photos.post(multipart: "query", file: file, meta: meta, count: 3)
            let absent = Paths.notes.multipart(slug).put()
            let present = Paths.notes.multipart(slug).put(note: "message")
            let caption = Paths.caption.put("plain")
            """
            try run(generate(yaml, options: options), assertions: #"""
            let slug = "a#b?c/d%2F"
            let meta = "a\"b"
            let file = MultipartFile(data: Data("image".utf8), fileName: "test", mimeType: "application/octet-stream")
            \#(calls)
            precondition(empty.body == nil && empty.headers == nil && empty.id == "addPhoto")
            precondition(empty.query?.first?.1 == "query")
            precondition(empty.url?.absoluteString == "/albums/a%23b%3Fc%2Fd%252F/photos")
            precondition(request.query?.first?.1 == "query")
            let body = String(decoding: request.body as! Data, as: UTF8.self)
            precondition(body.contains("Content-Type: image/png\r\n\r\nimage\r\n"))
            precondition(body.contains("Content-Type: application/json\r\n\r\n\"a\\\"b\"\r\n"))
            precondition(body.contains("Content-Type: application/json\r\n\r\n3\r\n"))
            precondition(absent.body == nil && absent.headers == nil)
            precondition(present.url?.absoluteString == "/notes/a%23b%3Fc%2Fd%252F")
            precondition(present.body is Data)
            precondition(caption.headers?["Content-Type"] == "text/html")
            """#)
        }
    }

    func testUnsupportedMultipartEncodingReportsTheField() throws {
        let yaml = try String(contentsOfFile: SpecFixture.multipart.path, encoding: .utf8)
            .replacingOccurrences(of: "meta: {contentType: application/json}", with: "meta: {explode: false}")
        let options = try GenerateOptions(data: nil) {
            $0.module = "ErrorCodes"
            $0.paths.useDataForMultipartFormDataRequestBody = false
        }
        XCTAssertThrowsError(try generate(yaml, options: options)) { error in
            XCTAssertTrue(String(describing: error).contains("Unsupported encoding for multipart field 'meta'"))
        }
    }

    // MARK: Helpers

    private struct Output {
        let schemas: GeneratorOutput
        let paths: GeneratorOutput
    }

    private func generate(_ yaml: String, options: GenerateOptions) throws -> Output {
        let document = try YAMLDecoder().decode(OpenAPI.Document.self, from: Data(yaml.utf8))
        let generator = Generator(
            spec: document,
            options: options,
            arguments: GenerateArguments(isVerbose: false, isParallel: false, isStrict: true, isIgnoringErrors: false)
        )
        let paths = try generator.paths()
        return Output(schemas: try generator.schemas(), paths: paths)
    }

    /// Compiles the generated entities and paths with the TypedAPI sources into
    /// one module named after `options.module`, and runs `assertions` in it.
    private func run(_ output: Output, assertions: String) throws {
        let temporary = TemporaryDirectory()
        defer { temporary.remove() }

        let typedAPI = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("../../Sources/TypedAPI")
            .standardizedFileURL
        var sources: [URL] = []
        for file in try FileManager.default.contentsOfDirectory(at: typedAPI, includingPropertiesForKeys: nil) where file.pathExtension == "swift" {
            let copy = temporary.url.appendingPathComponent("TypedAPI\(file.lastPathComponent)")
            try FileManager.default.copyItem(at: file, to: copy)
            sources.append(copy)
        }
        let generated = (output.schemas.files + output.schemas.extensions + output.paths.files + output.paths.extensions)
            .map(\.contents)
        for (index, contents) in generated.enumerated() {
            let file = temporary.url.appendingPathComponent("Generated\(index).swift")
            try ("import Foundation\n" + contents).write(to: file, atomically: true, encoding: .utf8)
            sources.append(file)
        }
        let main = temporary.url.appendingPathComponent("main.swift")
        try ("import Foundation\n" + assertions).write(to: main, atomically: true, encoding: .utf8)
        sources.append(main)

        let binary = temporary.url.appendingPathComponent("ErrorCodes")
        try XCTAssertSucceeds("swiftc", ["-module-name", "ErrorCodes", "-o", binary.path] + sources.map(\.path))
        try XCTAssertSucceeds(binary.path, [])
    }

    private func XCTAssertSucceeds(_ command: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [command] + arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let diagnostics = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, String(decoding: diagnostics, as: UTF8.self))
    }
}
