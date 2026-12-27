import Foundation

/// The seam between the API client and the network, so tests can stand in for it.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// `URLSession`-backed transport.
///
/// The session is ephemeral: cookies (the passport session cookie) and caches
/// live in memory and vanish with the process, so nothing replayable against
/// the server is written to disk.
public final class URLSessionTransport: HTTPTransport {
    private let session: URLSession

    public init(trustPolicy: ServerTrustPolicy = .default, timeout: TimeInterval = 15) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.waitsForConnectivity = false
        configuration.httpCookieAcceptPolicy = .always
        configuration.httpShouldSetCookies = true
        session = URLSession(
            configuration: configuration,
            delegate: ServerTrustDelegate(policy: trustPolicy),
            delegateQueue: nil
        )
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw APIError.transport("Non-HTTP response")
            }
            return (data, http)
        } catch let error as APIError {
            throw error
        } catch {
            throw APIError.transport(error.localizedDescription)
        }
    }
}

/// JSON client for the platform gateway. Every module is reached through the
/// one origin, at `<module prefix>/<route>` — e.g. `/auth/api/auth/login`.
public actor APIClient {
    public nonisolated let baseURL: URL
    private let transport: any HTTPTransport
    private var bearerToken: String?

    public init(baseURL: URL, transport: any HTTPTransport) {
        self.baseURL = baseURL
        self.transport = transport
    }

    public func setBearerToken(_ token: String?) {
        bearerToken = token
    }

    public var hasBearerToken: Bool { bearerToken != nil }

    public func get<Response: Decodable>(_ path: String, as type: Response.Type = Response.self) async throws -> Response {
        try decode(await perform("GET", path, body: nil))
    }

    public func post<Response: Decodable>(
        _ path: String,
        body: (any Encodable & Sendable)? = nil,
        as type: Response.Type = Response.self
    ) async throws -> Response {
        try decode(await perform("POST", path, body: body))
    }

    public func delete<Response: Decodable>(_ path: String, as type: Response.Type = Response.self) async throws -> Response {
        try decode(await perform("DELETE", path, body: nil))
    }

    // MARK: - Internals

    private func perform(_ method: String, _ path: String, body: (any Encodable)?) async throws -> Data {
        guard let url = URL(string: path, relativeTo: baseURL) else { throw APIError.invalidURL }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(ClientInfo.userAgent, forHTTPHeaderField: "User-Agent")
        if let bearerToken {
            request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        } else if method == "POST" {
            // express.json() is happier with an explicit empty object than no body.
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data("{}".utf8)
        }

        let (data, response) = try await transport.send(request)
        guard (200..<300).contains(response.statusCode) else {
            let parsed = try? JSONDecoder().decode(ServerErrorBody.self, from: data)
            throw APIError.server(
                status: response.statusCode,
                code: parsed?.error ?? "HTTP_\(response.statusCode)",
                message: parsed?.message ?? "The server returned an error (\(response.statusCode)).",
                correlationId: parsed?.correlationId
            )
        }
        return data
    }

    private func decode<Response: Decodable>(_ data: Data) throws -> Response {
        do {
            return try Self.decoder.decode(Response.self, from: data)
        } catch {
            throw APIError.decoding(String(describing: error))
        }
    }

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let raw = try decoder.singleValueContainer().decode(String.self)
            if let date = ISO8601.parse(raw) { return date }
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "Not an ISO 8601 date: \(raw)"
            ))
        }
        return decoder
    }()
}

/// Sequelize serializes dates with fractional seconds (`2026-09-28T12:34:56.789Z`),
/// which `JSONDecoder`'s built-in `.iso8601` strategy rejects.
enum ISO8601 {
    static func parse(_ raw: String) -> Date? {
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(raw) {
            return date
        }
        return try? Date.ISO8601FormatStyle().parse(raw)
    }
}

/// A success response whose body the caller doesn't need.
public struct Acknowledged: Decodable, Sendable {
    public let message: String?
}
