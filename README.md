# Swift Typed API

Generate a Swift 6 client from an OpenAPI 3.1 document. Each request carries its response type and its error type, so Swift knows what you can catch at the call site.

```swift
import NotesAPI
import TypedAPI

func renameNote(id: String, title: String, using client: APIClient) async {
    let request = Paths.notes.id(id).patch(.init(title: .value(title)))

    do {
        let note = try await client.send(request).value
        print(note.title)
    } catch {
        print(error.message ?? "Couldn’t rename the note.")
    }
}
```

Swift infers `Note` on success and `Paths.Notes.WithID.PatchError` in the `catch` block. Read `error.message` to display the server’s message, or match `case .notFound(let body)` to handle a missing note separately.

## Installation

With Swift 6 or later, clone the repository and run the `create-api` executable directly. The [Notes example](./Examples/Notes/openapi.yaml) generates a Swift package in a sibling directory.

```bash
git clone https://github.com/jfd02/swift-typed-api.git
cd swift-typed-api
swift run create-api generate Examples/Notes/openapi.yaml \
  --config Examples/Notes/config.yaml \
  --output ../NotesAPI
swift build --package-path ../NotesAPI
```

Add the generated `NotesAPI` package to your app. It depends on the `TypedAPI` runtime, which provides `APIClient`. Pass your server’s base URL to `APIClient(baseURL:)`. To send requests, you’ll need a server that implements the example endpoint.

On macOS, `make install` installs `create-api` in `/usr/local/bin`. Run `swift run create-api generate --help` from the clone to see all generator options.

## Typed errors

The [example configuration](./Examples/Notes/config.yaml) tells the generator which fields in an error response hold the code and message. Both settings are optional.

```yaml
module: NotesAPI
paths:
  errorCodeProperty: code
  errorMessageProperty: message
```

For a `404` response with this body, the client throws `.notFound`.

```json
{"code": "note_not_found", "message": "This note has been deleted."}
```

You can read `error.statusCode`, `error.code`, and `error.message` directly. The schema specifies `note_not_found` as the only valid code for this response. A different code at the same status produces `.unhandled` and preserves the status and code. Only a decoded, documented error supplies a message.

## PATCH requests

For an optional, nullable field, `PatchField` preserves the difference between leaving a value alone, clearing it, and setting it.

| Swift | JSON body |
| --- | --- |
| `NotePatch()` | `{}` |
| `NotePatch(title: .null)` | `{"title":null}` |
| `NotePatch(title: .value("Ideas"))` | `{"title":"Ideas"}` |

## Using your own API

Replace the example schema with your OpenAPI 3.1 YAML or JSON file. Bundle external references first. Set `module` to your package name and choose the error fields that match your API.

- [Configuration options](./Docs/ConfigOptions.md) cover naming, model types, and path generation.
- [Request guide](./Docs/Requests.md) covers uploads, downloads, URL encoding, and decoding failures.
- [Dependency guide](./Docs/Dependencies.md) lists the libraries needed when generating files for an existing target.
- [OpenAPI support](./Docs/OpenAPISupport.md) describes current limitations.

## Project

[Changelog](./CHANGELOG.md) · [Contributing](./CONTRIBUTING.md) · [MIT license](./LICENSE)

Swift Typed API builds on the [CreateAPI](https://github.com/CreateAPI/CreateAPI) generator and adapts the client design from [Get](https://github.com/kean/Get).
