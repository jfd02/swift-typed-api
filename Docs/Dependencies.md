# Dependencies

Swift Typed API adds dependencies to the generated `Package.swift` automatically. If you generate Swift files for an existing target, add the libraries those files import to your target.

| Library | Generated package requirement | Used for |
| --- | --- | --- |
| [TypedAPI](https://github.com/jfd02/swift-typed-api) | [Revision db402964](https://github.com/jfd02/swift-typed-api/commit/db40296454263526d5347392678349ea0b78179f) | Requests, typed errors, and the HTTP client |
| [URLQueryEncoder](https://github.com/CreateAPI/URLQueryEncoder) | From 0.2.0 | Query parameter encoding |
| [HTTPHeaders](https://github.com/CreateAPI/HTTPHeaders) | From 0.1.0 | [Typed response headers](./ConfigOptions.md#pathsincluderesponseheaders) |
| [NaiveDate](https://github.com/CreateAPI/NaiveDate) | From 1.0.0 | [Dates without a time component](./ConfigOptions.md#usenaivedate) |

For a custom runtime, see [Using a different API client](./AdvancedSetup.md#using-a-different-api-client).
