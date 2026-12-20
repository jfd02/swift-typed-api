# Requests and responses

## Response errors and downloads

An HTTP response that fails to decode throws the request’s `unhandled` case with
`APIError.invalidResponse`. It preserves the status, the configured error code
when available, and the underlying decoding failure for diagnostics. Use
`RequestError.message` for a documented message. A malformed response has none.

Downloads started with a request decode its documented errors. Resuming from
opaque URLSession data uses `DefaultRequestError` because no request type is
available. Only successful downloads publish a file.

## Multipart requests

Set [`paths.useDataForMultipartFormDataRequestBody`](./ConfigOptions.md#pathsusedataformultipartformdatarequestbody)
to `false` to generate parameters for files and individual form fields.
The [upload example](../Tests/Support/Specs/multipart.yaml) declares an optional
multipart body with one required PNG file and a separate query parameter named `multipart`.

```swift
let file = MultipartFile(data: png, fileName: "photo.png", mimeType: "image/png")
let photos = Paths.albums.slug("summer").photos
try await client.send(photos.post(multipart: "yes", file: file))
```

The generated request supplies the form boundary and headers. To omit the
optional body, call `photos.post(multipart: "yes")`. An explicit part content
type in the schema takes precedence over the file's MIME type. Binary arrays
accept `[MultipartFile]` and use the same field name for each file. Use raw
`Data` for custom headers or nested multipart objects.

## Path and query parameters

Pass unescaped values to generated paths. For example, a slug of `A#1/B`
becomes `A%231%2FB` in the URL. A literal percent sign becomes `%25`.
A manually constructed `Request(path:)` still accepts an already escaped path.

For a component like `{base}...{head}`, REST-style clients take both values
in one call, such as `Paths.compare.base("main", head: "feature")`.
In operations style, a query parameter that shares a path parameter's Swift
name gets a `Query` suffix. Its wire name stays the same.

Pass raw query keys and values. For relative URLs the client keeps the base
URL's query, then the path's query, then appends the request's query items
in order. Repeated keys are preserved. A literal `+` becomes `%2B` in both
query items and URL-encoded forms.

## Nullable PATCH fields

See the [Notes example](../README.md#patch-requests) for the JSON produced by each field state.

Optional nullable fields use `PatchField<Value>`, defaulting to `.omitted`. This
works for inline request bodies and component schemas referenced by PATCH
operations, including schemas shared with other operations. Optional non-nullable
fields remain `Value?`, where `nil` means omitted and decoding null fails.
Required nullable fields remain `Value?`, where `nil` encodes null. Nested objects
are ordinary replacement values rather than recursive patches.

`PatchField` represents a keyed field, so the generated keyed coding helpers
handle it instead of giving the enum a standalone JSON representation. Its
`Equatable`, `Hashable`, and `Sendable` conformances are conditional on `Value`.
