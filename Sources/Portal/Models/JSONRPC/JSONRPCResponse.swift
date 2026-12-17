import Foundation

/// Inbound JSON-RPC 2.0 response (for method call replies).
struct JSONRPCResponse: Decodable {
    let jsonrpc: String
    let id: Int?
    let result: AnyCodable?
    let error: JSONRPCError?
}

/// JSON-RPC error object.
struct JSONRPCError: Decodable, Equatable {
    let code: Int
    let message: String
    /// Optional structured payload (e.g. `wiki.update`'s 409 carries the
    /// server's latest page under `data.latest`). Untyped on purpose.
    internal let data: AnyCodable?

    internal init(code: Int, message: String, data: AnyCodable? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }

    static let methodNotFound = JSONRPCError(code: -32601, message: "method not found")
}
