import Foundation

/// The auth module's endpoints (`/auth/api/...`), as documented in API_SURFACE.md.
public struct AuthAPI: Sendable {
    let client: APIClient

    public init(client: APIClient) {
        self.client = client
    }

    // MARK: Sign-in

    public func login(email: String, password: String) async throws -> LoginResult {
        struct Body: Encodable, Sendable { let email: String; let password: String }
        return try await client.post("/auth/api/auth/login", body: Body(email: email, password: password))
    }

    /// Completes an MFA-gated login with a TOTP or backup code.
    public func verifyMFA(mfaToken: String, code: String) async throws -> LoginSuccess {
        struct Body: Encodable, Sendable { let mfaToken: String; let code: String }
        return try await client.post("/auth/api/auth/mfa/verify", body: Body(mfaToken: mfaToken, code: code))
    }

    /// Re-mints the bearer from the live session cookie.
    public func remint() async throws -> LoginSuccess {
        try await client.post("/auth/api/auth/token")
    }

    public func me() async throws -> ExprsnUser {
        struct Response: Decodable { let user: ExprsnUser }
        let response: Response = try await client.get("/auth/api/auth/me")
        return response.user
    }

    /// Revokes the current session's CA token server-side.
    public func logout() async throws {
        let _: Acknowledged = try await client.post("/auth/api/auth/logout")
    }

    // MARK: Two-factor

    public func mfaStatus() async throws -> MFAStatus {
        try await client.get("/auth/api/mfa/status")
    }

    /// Starts TOTP enrollment. Not active until `enableMFA(code:)` succeeds.
    public func beginMFASetup() async throws -> MFASetup {
        try await client.post("/auth/api/mfa/setup")
    }

    public func enableMFA(code: String) async throws {
        struct Body: Encodable, Sendable { let token: String }
        let _: Acknowledged = try await client.post("/auth/api/mfa/verify", body: Body(token: code))
    }

    // MARK: Sessions

    public func sessions() async throws -> [ExprsnSession] {
        struct Response: Decodable { let sessions: [ExprsnSession] }
        let response: Response = try await client.get("/auth/api/sessions")
        return response.sessions
    }

    public func revokeSession(id: String) async throws {
        let _: Acknowledged = try await client.delete("/auth/api/sessions/\(id)")
    }
}

/// Device credential endpoints (`/auth/api/devices`, ADR-0006).
public struct DeviceAPI: Sendable {
    let client: APIClient

    public init(client: APIClient) {
        self.client = client
    }

    public struct Enrollment: Encodable, Sendable {
        public let name: String
        public let platform: DevicePlatform
        /// X9.63 uncompressed P-256 public key, base64.
        public let publicKey: String
        /// DER ECDSA signature over the enrollment message, base64.
        public let proof: String
        public let protection: KeyProtection
        public let hardwareBacked: Bool
        public let model: String
        public let osVersion: String
        public let appVersion: String
    }

    public struct Challenge: Decodable, Sendable, Equatable {
        /// 32 random bytes, base64url.
        public let challenge: String
        public let expiresAt: Date?
        public let expiresIn: Int?
    }

    public func enroll(_ enrollment: Enrollment) async throws -> DeviceCredential {
        struct Response: Decodable { let device: DeviceCredential }
        let response: Response = try await client.post("/auth/api/devices", body: enrollment)
        return response.device
    }

    public func list() async throws -> [DeviceCredential] {
        struct Response: Decodable { let devices: [DeviceCredential] }
        let response: Response = try await client.get("/auth/api/devices")
        return response.devices
    }

    public func revoke(id: String) async throws {
        let _: Acknowledged = try await client.delete("/auth/api/devices/\(id)")
    }

    public func challenge(deviceId: String) async throws -> Challenge {
        struct Body: Encodable, Sendable { let deviceId: String }
        return try await client.post("/auth/api/devices/challenge", body: Body(deviceId: deviceId))
    }

    public func authenticate(deviceId: String, challenge: String, signature: Data) async throws -> LoginSuccess {
        struct Body: Encodable, Sendable { let deviceId: String; let challenge: String; let signature: String }
        return try await client.post(
            "/auth/api/devices/authenticate",
            body: Body(deviceId: deviceId, challenge: challenge, signature: signature.base64EncodedString())
        )
    }
}

/// The exact byte strings a device key signs. Domain-separated so a signature
/// made for one purpose can never be replayed for the other (ADR-0006).
public enum DeviceAuthMessage {
    public static func enroll(userId: String, publicKeyBase64: String) -> Data {
        Data("exprsn-device-enroll:v1:\(userId):\(publicKeyBase64)".utf8)
    }

    public static func authenticate(deviceId: String, challenge: String) -> Data {
        Data("exprsn-device-auth:v1:\(deviceId):\(challenge)".utf8)
    }

    /// Signed to prove the key still works when there is no server challenge.
    /// The signature is discarded; the server accepts no message of this form.
    public static func offlineUnlock(deviceId: String) -> Data {
        Data("exprsn-device-offline-unlock:v1:\(deviceId)".utf8)
    }
}
