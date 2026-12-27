import Foundation

/// Everything that can go wrong talking to the platform.
public enum APIError: Error, Sendable, Equatable {
    /// The server answered with a non-2xx status. `code` is the platform's
    /// machine-readable error code (`AUTH_FAILED`, `DEVICE_AUTH_FAILED`, ...).
    case server(status: Int, code: String, message: String, correlationId: String?)
    /// The request never got an answer (offline, timeout, TLS failure).
    case transport(String)
    /// A 2xx answer that did not decode into the expected shape.
    case decoding(String)
    case invalidURL

    public var code: String? {
        if case let .server(_, code, _, _) = self { return code }
        return nil
    }

    public var status: Int? {
        if case let .server(status, _, _, _) = self { return status }
        return nil
    }

    /// True when the server could not be reached at all, as opposed to having
    /// refused the request. Drives the offline-unlock path.
    public var isUnreachable: Bool {
        if case .transport = self { return true }
        return false
    }
}

extension APIError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .server(status, _, message, _):
            if status == 429 {
                return "Too many attempts. Wait a few minutes, then try again."
            }
            return message
        case .transport:
            return "Can't reach the Exprsn server. Check your connection and the server address."
        case .decoding:
            return "The server sent a response this version of the app doesn't understand."
        case .invalidURL:
            return "That server address isn't valid."
        }
    }
}

/// The platform's error envelope (`shared/middleware/errorHandler.js`).
struct ServerErrorBody: Decodable {
    let error: String?
    let message: String?
    let correlationId: String?
}
