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

        // A single schema decodes only its own code: another one isn't taken
        // for it, which its open `code` enum would otherwise accept.
        guard case .conflict = received(LeaveError.self, 409, #"{"code":"read_only_token","message":"m"}"#) else {
            fatalError("read_only_token wasn't decoded at 409")
        }
        precondition(unhandled(received(LeaveError.self, 409, #"{"code":"not_a_member","message":"m"}"#))?.code == "not_a_member")

        // A code property referencing an enum allows each of its values.
        for code in ["team_not_found", "member_not_found"] {
            guard case .notFound = received(LeaveError.self, 404, #"{"code":"\#(code)"}"#) else {
                fatalError("\(code) wasn't decoded")
            }
        }
        precondition(unhandled(received(LeaveError.self, 404, #"{"code":"gone"}"#))?.code == "gone")

        // A schema that doesn't pin the code accepts any.
        guard case .unprocessableEntity(let problem) = received(LeaveError.self, 422, #"{"code":"anything"}"#) else {
            fatalError("An unpinned code wasn't decoded")
        }
        precondition(problem.code == "anything")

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
        XCTAssertTrue(paths.contains("Request<[String], DefaultRequestError>"))
        try run(output, assertions: #"""
        let error = try Paths.Teams.WithID.Leave.PostError.decode(
            statusCode: 409, data: Data(#"{"code":"not_a_member","message":"m"}"#.utf8), decoder: JSONDecoder()
        )
        guard case .conflict(let body) = error else { fatalError("409 wasn't decoded") }
        precondition(body.code == .unknown("not_a_member"))
        """#)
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
        return Output(schemas: try generator.schemas(), paths: try generator.paths())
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
