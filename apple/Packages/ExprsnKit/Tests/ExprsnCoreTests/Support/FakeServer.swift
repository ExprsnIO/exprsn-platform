import CryptoKit
import Foundation
@testable import ExprsnCore

/// An in-memory stand-in for the auth module that implements the ADR-0006 wire
/// contract for real: it stores public keys and verifies actual ECDSA
/// signatures, so a client that signs the wrong bytes fails here too.
final class FakeServer: HTTPTransport, @unchecked Sendable {
    struct Account {
        var user: ExprsnUser
        var password: String
        var totpSecret: Data?
        var pendingTOTPSecret: Data?
    }

    struct Device {
        let id: String
        let userId: String
        let name: String
        let publicKey: P256.Signing.PublicKey
        let fingerprint: String
        var revoked = false
    }

    private let lock = NSLock()
    private var accounts: [String: Account] = [:] // by email
    private var devices: [String: Device] = [:]
    private var tokens: [String: String] = [:] // token -> userId
    private var challenges: [String: String] = [:] // challenge -> deviceId
    private var mfaTokens: [String: String] = [:] // mfaToken -> email
    private var requests: [String] = []
    private var counter = 0

    /// When true every request fails as if the network were down.
    var isUnreachable: Bool {
        get { lock.withLock { _unreachable } }
        set { lock.withLock { _unreachable = newValue } }
    }
    private var _unreachable = false

    /// When set, `/devices/authenticate` answers with this instead of checking
    /// the signature: `(status, code, message)`.
    var authenticateFailure: (Int, String, String)? {
        get { lock.withLock { _authenticateFailure } }
        set { lock.withLock { _authenticateFailure = newValue } }
    }
    private var _authenticateFailure: (Int, String, String)?

    /// `METHOD path` of every request received, in order.
    var log: [String] { lock.withLock { requests } }

    var deviceCount: Int { lock.withLock { devices.values.filter { !$0.revoked }.count } }
    var liveTokenCount: Int { lock.withLock { tokens.count } }

    func addAccount(email: String, password: String, totpSecret: Data? = nil) -> ExprsnUser {
        let user = ExprsnUser(
            id: UUID().uuidString.lowercased(),
            email: email,
            displayName: "Test User",
            status: "active",
            roles: [],
            mfaEnabled: totpSecret != nil
        )
        lock.withLock {
            accounts[email] = Account(user: user, password: password, totpSecret: totpSecret)
        }
        return user
    }

    func revokeAllDevices() {
        lock.withLock {
            for id in devices.keys { devices[id]?.revoked = true }
        }
    }

    func expireAllTokens() {
        lock.withLock { tokens.removeAll() }
    }

    // MARK: HTTPTransport

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let method = request.httpMethod ?? "GET"
        let path = request.url?.path ?? ""
        let (status, body): (Int, [String: Any]) = try lock.withLock {
            requests.append("\(method) \(path)")
            if _unreachable { throw APIError.transport("offline") }
            return route(method, path, request)
        }
        let data = try JSONSerialization.data(withJSONObject: body)
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil
        )!
        return (data, response)
    }

    // MARK: Routing (called with the lock held)

    private func route(_ method: String, _ path: String, _ request: URLRequest) -> (Int, [String: Any]) {
        let json = request.httpBody
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let bearer = request.value(forHTTPHeaderField: "Authorization")?
            .replacingOccurrences(of: "Bearer ", with: "")
        let caller = bearer.flatMap { tokens[$0] }.flatMap { id in
            accounts.values.first { $0.user.id == id }
        }

        switch (method, path) {
        case ("POST", "/auth/api/auth/login"):
            return login(json)
        case ("POST", "/auth/api/auth/mfa/verify"):
            return verifyMFA(json)
        case ("POST", "/auth/api/auth/logout"):
            guard caller != nil, let bearer else { return unauthenticated }
            tokens[bearer] = nil
            return (200, ["message": "Logout successful"])
        case ("POST", "/auth/api/mfa/setup"):
            guard let caller else { return unauthenticated }
            let secret = Data((0..<20).map { _ in UInt8.random(in: 0...255) })
            accounts[caller.user.email]?.pendingTOTPSecret = secret
            return (200, ["secret": Base32.encode(secret), "backupCodes": ["AAAA-1111", "BBBB-2222"]])
        case ("POST", "/auth/api/mfa/verify"):
            guard let caller else { return unauthenticated }
            guard let secret = caller.pendingTOTPSecret,
                  let code = json["token"] as? String,
                  code == TOTP.code(secret: secret, at: .now)
            else { return failure(400, "INVALID_MFA_TOKEN", "Invalid MFA token") }
            accounts[caller.user.email]?.totpSecret = secret
            accounts[caller.user.email]?.user.mfaEnabled = true
            return (200, ["message": "MFA enabled"])
        case ("GET", "/auth/api/sessions"):
            guard caller != nil else { return unauthenticated }
            return (200, ["sessions": [[
                "id": "session-1",
                "ipAddress": "127.0.0.1",
                "userAgent": "Exprsn/1.0",
                "lastActivityAt": "2026-09-28T12:00:00.123Z",
                "expiresAt": "2026-09-28T13:00:00.000Z",
                "isCurrent": true,
            ]]])
        case ("POST", "/auth/api/devices"):
            guard let caller else { return unauthenticated }
            return enroll(json, caller: caller)
        case ("GET", "/auth/api/devices"):
            guard let caller else { return unauthenticated }
            let own = devices.values.filter { $0.userId == caller.user.id && !$0.revoked }
            return (200, ["devices": own.map(describe)])
        case ("POST", "/auth/api/devices/challenge"):
            // Non-enumerating: any deviceId gets a challenge.
            let deviceId = json["deviceId"] as? String ?? ""
            let challenge = Data((0..<32).map { _ in UInt8.random(in: 0...255) }).base64URLEncoded
            challenges[challenge] = deviceId
            return (200, ["challenge": challenge, "expiresAt": "2026-09-28T12:01:00.000Z", "expiresIn": 60])
        case ("POST", "/auth/api/devices/authenticate"):
            if let (status, code, message) = _authenticateFailure {
                return failure(status, code, message)
            }
            return authenticate(json)
        default:
            if method == "DELETE", path.hasPrefix("/auth/api/devices/") {
                guard let caller else { return unauthenticated }
                let id = String(path.dropFirst("/auth/api/devices/".count))
                guard let device = devices[id], device.userId == caller.user.id, !device.revoked else {
                    return failure(404, "DEVICE_NOT_FOUND", "Device not found")
                }
                devices[id]?.revoked = true
                return (200, ["message": "Device revoked"])
            }
            return failure(404, "NOT_FOUND", "No route for \(method) \(path)")
        }
    }

    private func login(_ json: [String: Any]) -> (Int, [String: Any]) {
        guard let email = json["email"] as? String,
              let account = accounts[email],
              account.password == json["password"] as? String
        else { return failure(401, "AUTH_FAILED", "Invalid email or password") }

        if account.totpSecret != nil {
            let mfaToken = "mfa-\(next())"
            mfaTokens[mfaToken] = email
            return (200, ["mfaRequired": true, "mfaToken": mfaToken, "rememberDeviceDays": 0])
        }
        return (200, success(for: account))
    }

    private func verifyMFA(_ json: [String: Any]) -> (Int, [String: Any]) {
        guard let mfaToken = json["mfaToken"] as? String,
              let email = mfaTokens[mfaToken],
              let account = accounts[email],
              let secret = account.totpSecret
        else { return failure(401, "INVALID_MFA_TOKEN", "Invalid or expired MFA token") }
        guard json["code"] as? String == TOTP.code(secret: secret, at: .now) else {
            return failure(401, "INVALID_MFA_CODE", "Invalid MFA code")
        }
        mfaTokens[mfaToken] = nil
        return (200, success(for: account))
    }

    private func enroll(_ json: [String: Any], caller: Account) -> (Int, [String: Any]) {
        guard let encoded = json["publicKey"] as? String,
              let raw = Data(base64Encoded: encoded),
              raw.count == 65,
              let key = try? P256.Signing.PublicKey(x963Representation: raw)
        else { return failure(400, "INVALID_PUBLIC_KEY", "Invalid public key") }

        let message = Data("exprsn-device-enroll:v1:\(caller.user.id):\(encoded)".utf8)
        guard verify(json["proof"], of: message, with: key) else {
            return failure(400, "INVALID_PROOF", "Invalid proof")
        }

        let fingerprint = SHA256.hash(data: raw).map { String(format: "%02x", $0) }.joined()
        if devices.values.contains(where: { $0.fingerprint == fingerprint && !$0.revoked }) {
            return failure(409, "DEVICE_ALREADY_ENROLLED", "Device already enrolled")
        }
        let device = Device(
            id: UUID().uuidString.lowercased(),
            userId: caller.user.id,
            name: json["name"] as? String ?? "Device",
            publicKey: key,
            fingerprint: fingerprint
        )
        devices[device.id] = device
        return (201, ["device": describe(device)])
    }

    private func authenticate(_ json: [String: Any]) -> (Int, [String: Any]) {
        let denied = failure(401, "DEVICE_AUTH_FAILED", "Device authentication failed")
        guard let deviceId = json["deviceId"] as? String,
              let challenge = json["challenge"] as? String
        else { return denied }

        // Single use: consumed before any other check.
        let issuedFor = challenges.removeValue(forKey: challenge)
        guard issuedFor == deviceId,
              let device = devices[deviceId], !device.revoked,
              let account = accounts.values.first(where: { $0.user.id == device.userId })
        else { return denied }

        let message = Data("exprsn-device-auth:v1:\(deviceId):\(challenge)".utf8)
        guard verify(json["signature"], of: message, with: device.publicKey) else { return denied }

        var body = success(for: account)
        body["device"] = ["id": deviceId]
        return (200, body)
    }

    private func verify(_ encoded: Any?, of message: Data, with key: P256.Signing.PublicKey) -> Bool {
        guard let encoded = encoded as? String,
              let der = Data(base64Encoded: encoded),
              let signature = try? P256.Signing.ECDSASignature(derRepresentation: der)
        else { return false }
        return key.isValidSignature(signature, for: message)
    }

    private func success(for account: Account) -> [String: Any] {
        let token = "token-\(next())"
        tokens[token] = account.user.id
        return [
            "message": "Login successful",
            "token": token,
            "user": [
                "id": account.user.id,
                "email": account.user.email,
                "displayName": account.user.displayName ?? "",
                "status": "active",
                "roles": [String](),
                "mfaEnabled": account.totpSecret != nil,
                "createdAt": "2026-01-01T00:00:00.000Z",
            ],
        ]
    }

    private func describe(_ device: Device) -> [String: Any] {
        [
            "id": device.id,
            "name": device.name,
            "platform": "ios",
            "protection": "biometry",
            "hardwareBacked": true,
            "keyFingerprint": device.fingerprint,
            "createdAt": "2026-09-28T12:00:00.123Z",
            "lastUsedAt": NSNull(),
        ]
    }

    private var unauthenticated: (Int, [String: Any]) {
        failure(401, "NOT_AUTHENTICATED", "Authentication required")
    }

    private func failure(_ status: Int, _ code: String, _ message: String) -> (Int, [String: Any]) {
        (status, ["error": code, "message": message, "correlationId": "test"])
    }

    private func next() -> Int {
        counter += 1
        return counter
    }
}

extension Data {
    var base64URLEncoded: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

#if !os(watchOS)
/// Stands in for Face ID and the Secure Enclave with a software key. The
/// signatures are real; only the prompt is simulated.
final class FakeAuthorizer: DeviceAuthorizing, @unchecked Sendable {
    /// `keyRefused` is what the hardware does after a biometric change: the
    /// prompt succeeds, and only using the key fails.
    enum Response { case approve, cancel, invalidated, keyRefused }

    private let lock = NSLock()
    private var key: P256.Signing.PrivateKey?
    private var protection: KeyProtection = .biometry
    private var _response: Response = .approve
    private var _prompts: [String] = []
    private var _available: Bool

    init(biometricsAvailable: Bool = true) {
        _available = biometricsAvailable
    }

    /// Whether biometrics are set up. Can change while the app is running.
    var available: Bool {
        get { lock.withLock { _available } }
        set { lock.withLock { _available = newValue } }
    }

    var response: Response {
        get { lock.withLock { _response } }
        set { lock.withLock { _response = newValue } }
    }

    /// The reason string of every prompt shown.
    var prompts: [String] { lock.withLock { _prompts } }
    var hasKey: Bool { lock.withLock { key != nil } }

    func capability() -> BiometricCapability {
        BiometricCapability(
            kind: available ? .faceID : .none,
            biometryAvailable: available,
            userPresenceAvailable: available
        )
    }

    func keyInfo() throws -> DeviceKeyInfo? {
        lock.withLock { key.map(info) }
    }

    func createKey(protection: KeyProtection) throws -> DeviceKeyInfo {
        lock.withLock {
            let created = P256.Signing.PrivateKey()
            key = created
            self.protection = protection
            return info(created)
        }
    }

    func deleteKey() throws {
        lock.withLock { key = nil }
    }

    func authorize(reason: String) async throws -> any AuthorizedSigner {
        let key = try prompt(reason)
        guard let key else { throw BiometricError.keyInvalidated }
        return Signer(key: key, refuses: response == .keyRefused)
    }

    func confirmPresence(reason: String) async throws {
        _ = try prompt(reason)
    }

    private func prompt(_ reason: String) throws -> P256.Signing.PrivateKey? {
        try lock.withLock {
            _prompts.append(reason)
            switch _response {
            case .approve, .keyRefused: return key
            case .cancel: throw BiometricError.cancelled
            case .invalidated: throw BiometricError.keyInvalidated
            }
        }
    }

    private func info(_ key: P256.Signing.PrivateKey) -> DeviceKeyInfo {
        DeviceKeyInfo(
            publicKeyBase64: key.publicKey.x963Representation.base64EncodedString(),
            protection: protection,
            isHardwareBacked: false
        )
    }

    private struct Signer: AuthorizedSigner {
        let key: P256.Signing.PrivateKey
        let refuses: Bool

        func sign(_ message: Data) throws -> Data {
            if refuses { throw BiometricError.keyInvalidated }
            return try key.signature(for: message).derRepresentation
        }
    }
}
#endif
