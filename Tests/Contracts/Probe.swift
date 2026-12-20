import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import ContractClient
import TypedAPI

struct Mismatch: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

@main
struct Probe {
    let client: APIClient

    static func main() async {
        let base = URL(string: CommandLine.arguments[1])!
        let client = APIClient(baseURL: base) {
            $0.sessionConfiguration = .ephemeral
            $0.sessionConfiguration.timeoutIntervalForRequest = 10
            $0.sessionConfiguration.urlCache = nil
        }
        do {
            try await Probe(client: client).runCases()
        } catch {
            print("Contract failure: \(error)")
            exit(1)
        }
    }

    // Preserve the generic typed throw across the actor boundary before
    // combining it with the probe's own assertion errors.
    func send<Value: Decodable & Sendable, Failure: RequestError>(
        _ request: Request<Value, Failure>
    ) async throws(Failure) -> Response<Value> {
        try await client.send(request)
    }

    // Every generated call must compile with the declared success type. Exercise
    // the same request against each response, including invalid server payloads.
    func check<Value: Equatable & Decodable & Sendable, Failure: RequestError>(
        _ id: Int, _ request: Request<Value?, Failure>, expected: Value
    ) async throws {
        do {
            let populated = try await send(request)
            guard populated.statusCode == 200, populated.value == expected else {
                throw Mismatch("expected 200 and \(expected), got \(String(describing: populated.value))")
            }
            let empty = try await send(request)
            guard empty.statusCode == 204, empty.value == nil else {
                throw Mismatch("expected 204 and nil")
            }

            for outcome in ["documented", "unknown", "malformed"] {
                do {
                    _ = try await send(request)
                } catch {
                    guard error.statusCode == 409 else { throw Mismatch("\(outcome): \(error)") }
                    switch outcome {
                    case "documented":
                        guard error.underlyingError == nil, error.code == "bad_input", error.message == "Try again" else {
                            throw Mismatch("lost documented error: \(error)")
                        }
                    case "unknown":
                        guard case .unacceptableStatusCode(409, "other") = error.underlyingError as? APIError,
                              error.code == "other", error.message == nil else {
                            throw Mismatch("unknown code was misclassified: \(error)")
                        }
                    default:
                        guard case .invalidResponse(409, "bad_input", _) = error.underlyingError as? APIError,
                              error.message == nil else {
                            throw Mismatch("malformed body was misclassified: \(error)")
                        }
                    }
                    continue
                }
                throw Mismatch("accepted \(outcome) error as success")
            }
        } catch {
            throw Mismatch("case \(id): \(error)")
        }
    }
}
