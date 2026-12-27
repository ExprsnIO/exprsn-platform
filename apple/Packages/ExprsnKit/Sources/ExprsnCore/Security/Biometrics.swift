#if !os(watchOS)
import Foundation
import LocalAuthentication

/// The biometric sensor this device offers, if any.
public enum BiometryKind: Sendable, Equatable {
    case none
    case faceID
    case touchID
    case opticID

    /// "Face ID", "Touch ID", ... — for button titles and prompts.
    public var displayName: String {
        switch self {
        case .none: "Passcode"
        case .faceID: "Face ID"
        case .touchID: "Touch ID"
        case .opticID: "Optic ID"
        }
    }

    /// SF Symbol name.
    public var symbolName: String {
        switch self {
        case .none: "lock.fill"
        case .faceID: "faceid"
        case .touchID: "touchid"
        case .opticID: "opticid"
        }
    }
}

public enum BiometricError: Error, Sendable, Equatable, LocalizedError {
    /// The user dismissed the prompt. Not worth an error message.
    case cancelled
    /// Too many failed attempts; the device wants its passcode.
    case lockedOut
    /// No biometrics enrolled and no passcode set.
    case unavailable
    /// The face or fingerprint set changed since the key was made, so the key is gone.
    case keyInvalidated
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .cancelled:
            nil
        case .lockedOut:
            "Biometrics are locked after too many attempts. Unlock your device with its passcode, then try again."
        case .unavailable:
            "This device has no Face ID, Touch ID, or passcode set up."
        case .keyInvalidated:
            "Your Face ID or Touch ID settings changed, so this device needs to be set up again. Sign in with your password."
        case let .failed(message):
            message
        }
    }

    init(_ error: any Error) {
        guard let error = error as? LAError else {
            self = .failed(error.localizedDescription)
            return
        }
        switch error.code {
        case .userCancel, .appCancel, .systemCancel, .userFallback:
            self = .cancelled
        case .biometryLockout:
            self = .lockedOut
        case .biometryNotAvailable, .biometryNotEnrolled, .passcodeNotSet:
            self = .unavailable
        default:
            self = .failed(error.localizedDescription)
        }
    }
}

/// What the device can do, read without prompting the user.
public struct BiometricCapability: Sendable, Equatable {
    public let kind: BiometryKind
    /// Biometrics are enrolled and usable right now.
    public let biometryAvailable: Bool
    /// A passcode (or biometrics) can confirm the user's presence.
    public let userPresenceAvailable: Bool

    /// The strongest gate this device can put on a key, if any.
    public var strongestProtection: KeyProtection? {
        if biometryAvailable { return .biometry }
        if userPresenceAvailable { return .userPresence }
        return nil
    }

    public static func current() -> BiometricCapability {
        let context = LAContext()
        var error: NSError?
        let biometry = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        let presence = LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)

        // `biometryType` is only meaningful after canEvaluatePolicy has run.
        let kind: BiometryKind = switch context.biometryType {
        case .faceID: .faceID
        case .touchID: .touchID
        case .opticID: .opticID
        default: .none
        }
        return BiometricCapability(
            kind: biometry ? kind : .none,
            biometryAvailable: biometry,
            userPresenceAvailable: presence
        )
    }

    public init(kind: BiometryKind, biometryAvailable: Bool, userPresenceAvailable: Bool) {
        self.kind = kind
        self.biometryAvailable = biometryAvailable
        self.userPresenceAvailable = userPresenceAvailable
    }
}

extension KeyProtection {
    var policy: LAPolicy {
        switch self {
        case .biometry: .deviceOwnerAuthenticationWithBiometrics
        case .userPresence: .deviceOwnerAuthentication
        }
    }
}

extension LAContext {
    /// Prompts the user. On success the context stays authenticated, so a key
    /// used through it straight afterwards does not prompt a second time.
    func authenticate(_ protection: KeyProtection, reason: String) async throws {
        do {
            try await evaluatePolicy(protection.policy, localizedReason: reason)
        } catch {
            throw BiometricError(error)
        }
    }
}
#endif
