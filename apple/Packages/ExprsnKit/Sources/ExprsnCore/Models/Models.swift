import Foundation

/// The auth module's "safe user" projection (`User.toSafeObject()` plus `roles`).
/// Unknown keys are ignored, so new server fields never break decoding.
public struct ExprsnUser: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let email: String
    public var displayName: String?
    public var firstName: String?
    public var lastName: String?
    public var bio: String?
    public var avatarUrl: String?
    public var status: String?
    public var roles: [String]?
    public var mfaEnabled: Bool?

    public init(
        id: String,
        email: String,
        displayName: String? = nil,
        firstName: String? = nil,
        lastName: String? = nil,
        bio: String? = nil,
        avatarUrl: String? = nil,
        status: String? = nil,
        roles: [String]? = nil,
        mfaEnabled: Bool? = nil
    ) {
        self.id = id
        self.email = email
        self.displayName = displayName
        self.firstName = firstName
        self.lastName = lastName
        self.bio = bio
        self.avatarUrl = avatarUrl
        self.status = status
        self.roles = roles
        self.mfaEnabled = mfaEnabled
    }

    /// Best available name to show for this user.
    public var preferredName: String {
        if let displayName, !displayName.isEmpty { return displayName }
        let full = [firstName, lastName].compactMap { $0 }.joined(separator: " ")
        return full.isEmpty ? email : full
    }

    public var isAdmin: Bool { roles?.contains("admin") ?? false }
}

/// `{ user, token }` — what every successful sign-in path returns.
public struct LoginSuccess: Decodable, Sendable, Equatable {
    public let user: ExprsnUser
    /// The CA bearer token. Held in memory only; never persisted.
    public let token: String
    /// Soft org-policy nudge: 2FA enrollment is required but still in its grace window.
    public let mfaEnrollmentRequired: Bool?
    public let allowedMethods: [String]?

    public init(
        user: ExprsnUser,
        token: String,
        mfaEnrollmentRequired: Bool? = nil,
        allowedMethods: [String]? = nil
    ) {
        self.user = user
        self.token = token
        self.mfaEnrollmentRequired = mfaEnrollmentRequired
        self.allowedMethods = allowedMethods
    }
}

/// Password accepted, second factor still owed.
public struct MFAChallenge: Decodable, Sendable, Equatable {
    public let mfaToken: String
    /// Greater than zero when org policy lets this device skip future prompts.
    public let rememberDeviceDays: Int?

    public init(mfaToken: String, rememberDeviceDays: Int? = nil) {
        self.mfaToken = mfaToken
        self.rememberDeviceDays = rememberDeviceDays
    }
}

/// Hard org-policy gate: the session exists but no bearer is issued until the
/// user enrolls a second factor.
public struct MFAEnrollmentGate: Decodable, Sendable, Equatable {
    public let allowedMethods: [String]
    public let message: String?
}

/// `POST /auth/api/auth/login` answers with one of three shapes.
public enum LoginResult: Decodable, Sendable, Equatable {
    case success(LoginSuccess)
    case mfaChallenge(MFAChallenge)
    case mfaEnrollmentRequired(MFAEnrollmentGate)

    private enum Keys: String, CodingKey {
        case mfaRequired, mfaEnrollmentRequired, enforced, token
    }

    public init(from decoder: Decoder) throws {
        let keys = try decoder.container(keyedBy: Keys.self)
        if try keys.decodeIfPresent(Bool.self, forKey: .mfaRequired) == true {
            self = .mfaChallenge(try MFAChallenge(from: decoder))
            return
        }
        // Discriminate the hard gate on the missing token, not on `enforced`
        // alone: a soft nudge carries a token and must count as a success.
        if keys.contains(.token) {
            self = .success(try LoginSuccess(from: decoder))
            return
        }
        if try keys.decodeIfPresent(Bool.self, forKey: .mfaEnrollmentRequired) == true {
            self = .mfaEnrollmentRequired(try MFAEnrollmentGate(from: decoder))
            return
        }
        throw DecodingError.dataCorrupted(.init(
            codingPath: decoder.codingPath,
            debugDescription: "Login response matched no known shape"
        ))
    }
}

public enum DevicePlatform: String, Codable, Sendable {
    case ios, ipados, macos, watchos, visionos
}

/// The local gate guarding a device key (ADR-0006).
public enum KeyProtection: String, Codable, Sendable {
    /// Face ID / Touch ID. Re-enrolling biometrics invalidates the key.
    case biometry
    /// Biometrics or the device passcode.
    case userPresence
}

/// A device credential as the server reports it. The public key is never returned.
public struct DeviceCredential: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let name: String
    public let platform: String
    public let protection: String?
    public let hardwareBacked: Bool?
    public let keyFingerprint: String?
    public let model: String?
    public let osVersion: String?
    public let appVersion: String?
    public let createdAt: Date?
    public let lastUsedAt: Date?
}

/// An active sign-in session (`GET /auth/api/sessions`).
public struct ExprsnSession: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let ipAddress: String?
    public let userAgent: String?
    public let lastActivityAt: Date?
    public let expiresAt: Date?
    public let isCurrent: Bool?
}

public extension ExprsnSession {
    /// A readable name for whatever opened this session: "Exprsn on iOS" for
    /// these apps, the browser's name for the web, else the raw User-Agent.
    var clientName: String {
        guard let agent = userAgent, !agent.isEmpty else { return "Unknown client" }
        if agent.hasPrefix("Exprsn/") {
            guard let open = agent.firstIndex(of: "("),
                  let system = agent[agent.index(after: open)...].split(separator: " ").first
            else { return "Exprsn app" }
            return "Exprsn on \(system)"
        }
        // Order matters: Edge and Chrome both also claim to be Safari.
        for (token, name) in [("Edg", "Edge"), ("Firefox", "Firefox"), ("Chrome", "Chrome"), ("Safari", "Safari")]
        where agent.contains(token) {
            return name
        }
        return agent
    }
}

public struct MFAStatus: Codable, Sendable, Equatable {
    public let mfaEnabled: Bool
    public let backupCodesRemaining: Int?
}

/// `POST /auth/api/mfa/setup`. `backupCodes` are shown once; the server keeps hashes.
public struct MFASetup: Decodable, Sendable, Equatable {
    public let secret: String
    public let backupCodes: [String]
}
