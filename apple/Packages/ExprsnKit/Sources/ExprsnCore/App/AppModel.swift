#if !os(watchOS)
import Foundation
import Observation

/// This device's standing with the server: which credential it holds, and
/// enough of the profile to greet the user before they have unlocked.
public struct DeviceEnrollment: Codable, Sendable, Equatable {
    public let deviceId: String
    public let serverURL: URL
    public var user: ExprsnUser
    public let protection: KeyProtection
    public let deviceName: String
}

/// The app's state and every action that changes it. The views are a function
/// of this object and hold no logic of their own.
@MainActor
@Observable
public final class AppModel {
    public enum Phase: Sendable, Equatable {
        /// No session. Password sign-in is the only way forward.
        case signedOut
        /// Password accepted; a second factor is owed.
        case mfaChallenge(MFAChallenge)
        /// Signed in, and the device can be set up for biometric sign-in.
        case offerEnrollment
        /// Enrolled, waiting for Face ID / Touch ID.
        case locked
        case ready
    }

    public enum Connection: Sendable, Equatable {
        case online
        /// Unlocked locally but not signed in: codes work, account features don't.
        case offline
    }

    // MARK: State

    public private(set) var phase: Phase
    public private(set) var connection: Connection = .online
    public private(set) var user: ExprsnUser?
    public private(set) var enrollment: DeviceEnrollment?
    public private(set) var accounts: [OTPAccount] = []
    public private(set) var devices: [DeviceCredential] = []
    public private(set) var sessions: [ExprsnSession] = []
    public private(set) var isWorking = false
    public private(set) var serverURL: URL

    /// A failure the current screen should show. Cleared when the next action starts.
    public var errorMessage: String?
    /// Context that is not a failure, such as why the app is offline.
    public private(set) var notice: String?

    /// Called whenever the vault's contents change, so the phone can mirror
    /// them to the watch.
    @ObservationIgnored public var onAccountsChanged: (@MainActor ([OTPAccount]) -> Void)?

    /// What the device's biometrics can do. Re-read whenever it could have
    /// changed, since Face ID can be set up in Settings while the app is open.
    public private(set) var capability: BiometricCapability

    // MARK: Dependencies

    @ObservationIgnored private let secrets: any SecretStore
    @ObservationIgnored private let authorizer: any DeviceAuthorizing
    @ObservationIgnored private let makeTransport: @Sendable () -> any HTTPTransport
    @ObservationIgnored private let vault: OTPVault
    @ObservationIgnored private var client: APIClient
    @ObservationIgnored private var pendingEmail: String?
    @ObservationIgnored private var backgroundedAt: Date?
    @ObservationIgnored private var promptsOnLockScreen = true

    /// How long the app may sit in the background before it locks. Long enough
    /// to switch apps and paste a code; short enough that a phone left on a
    /// desk is locked when someone else picks it up.
    public static let backgroundLockGrace: TimeInterval = 60

    private var auth: AuthAPI { AuthAPI(client: client) }
    private var deviceAPI: DeviceAPI { DeviceAPI(client: client) }

    private enum StorageKey {
        static let enrollment = "enrollment.v1"
        static let serverURL = "server-url.v1"
    }

    public static var defaultServerURL: URL {
        #if DEBUG
        URL(string: "https://localhost:8443")!
        #else
        URL(string: "https://exprsn.io")!
        #endif
    }

    public init(
        secrets: any SecretStore,
        authorizer: any DeviceAuthorizing,
        makeTransport: @escaping @Sendable () -> any HTTPTransport
    ) {
        self.secrets = secrets
        self.authorizer = authorizer
        self.makeTransport = makeTransport
        vault = OTPVault(secrets: secrets)
        capability = authorizer.capability()

        let savedEnrollment = try? secrets.value(DeviceEnrollment.self, for: StorageKey.enrollment)
        let savedURL = (try? secrets.value(URL.self, for: StorageKey.serverURL)) ?? nil
        let url = savedEnrollment?.serverURL ?? savedURL ?? Self.defaultServerURL

        // An enrollment without its key is unusable: treat it as absent.
        let hasKey = ((try? authorizer.keyInfo()) ?? nil) != nil
        let usable = hasKey ? savedEnrollment : nil

        enrollment = usable
        serverURL = url
        phase = usable == nil ? .signedOut : .locked
        client = APIClient(baseURL: url, transport: makeTransport())
    }

    /// The app wired to the real Keychain, network, and biometric hardware.
    public static func live() -> AppModel {
        let secrets = KeychainStore()
        return AppModel(
            secrets: secrets,
            authorizer: LiveDeviceAuthorizer(secrets: secrets),
            makeTransport: { URLSessionTransport() }
        )
    }

    // MARK: Server address

    /// Points the app at a different server. Only possible while signed out,
    /// because an enrollment belongs to the server that issued it.
    public func setServerURL(_ string: String) -> Bool {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard phase == .signedOut, enrollment == nil,
              let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              var url = components.url
        else { return false }

        // Keep only the origin; every module is reached by path from there.
        if var origin = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            origin.path = ""
            origin.query = nil
            origin.fragment = nil
            url = origin.url ?? url
        }
        serverURL = url
        try? secrets.set(url, for: StorageKey.serverURL)
        resetClient()
        return true
    }

    // MARK: Password sign-in

    public func signIn(email: String, password: String) async {
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        await run {
            switch try await self.auth.login(email: email, password: password) {
            case let .success(success):
                await self.adopt(success)
            case let .mfaChallenge(challenge):
                self.pendingEmail = email
                self.phase = .mfaChallenge(challenge)
            case let .mfaEnrollmentRequired(gate):
                self.errorMessage = gate.message
                    ?? "Your organization requires two-factor authentication. Set it up on the web, then sign in here."
            }
        }
    }

    public func submitMFACode(_ code: String) async {
        guard case let .mfaChallenge(challenge) = phase else { return }
        let digits = code.filter { !$0.isWhitespace }
        await run {
            let success = try await self.auth.verifyMFA(mfaToken: challenge.mfaToken, code: digits)
            await self.adopt(success)
        }
    }

    public func cancelMFA() {
        guard case .mfaChallenge = phase else { return }
        pendingEmail = nil
        errorMessage = nil
        phase = .signedOut
    }

    /// The current code for the account being signed in to, if this device's
    /// authenticator holds it. Asks for Face ID / passcode first.
    public func codeFromVaultForPendingSignIn() async -> String? {
        guard case .mfaChallenge = phase, let email = pendingEmail else { return nil }
        guard let account = (try? vault.accounts())?.first(where: { $0.isExprsnAccount(email: email) }) else {
            errorMessage = "This device has no authenticator code for \(email)."
            return nil
        }
        do {
            try await authorizer.confirmPresence(reason: "Use your Exprsn code from this device")
            return account.code(at: .now)
        } catch {
            present(error)
            return nil
        }
    }

    /// Whether this device's authenticator can supply the code being asked for.
    public var canFillMFACodeFromVault: Bool {
        guard case .mfaChallenge = phase, let email = pendingEmail else { return false }
        return (try? vault.accounts())?.contains { $0.isExprsnAccount(email: email) } ?? false
    }

    // MARK: Device enrollment

    /// Creates this device's key and registers its public half with the server.
    public func enableBiometricSignIn(deviceName: String, platform: DevicePlatform) async {
        guard let user, connection == .online else { return }
        guard let protection = capability.strongestProtection else {
            errorMessage = BiometricError.unavailable.errorDescription
            return
        }
        let name = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)

        await run {
            let key = try self.authorizer.createKey(protection: protection)
            do {
                let signer = try await self.authorizer.authorize(
                    reason: "Turn on \(self.capability.kind.displayName) sign-in for Exprsn"
                )
                let proof = try signer.sign(
                    DeviceAuthMessage.enroll(userId: user.id, publicKeyBase64: key.publicKeyBase64)
                )
                let device = try await self.deviceAPI.enroll(.init(
                    name: name.isEmpty ? "My device" : name,
                    platform: platform,
                    publicKey: key.publicKeyBase64,
                    proof: proof.base64EncodedString(),
                    protection: key.protection,
                    hardwareBacked: key.isHardwareBacked,
                    model: ClientInfo.model,
                    osVersion: ClientInfo.osVersion,
                    appVersion: ClientInfo.appVersion
                ))
                let enrollment = DeviceEnrollment(
                    deviceId: device.id,
                    serverURL: self.serverURL,
                    user: user,
                    protection: key.protection,
                    deviceName: device.name
                )
                try self.secrets.set(enrollment, for: StorageKey.enrollment)
                self.enrollment = enrollment
                self.phase = .ready
            } catch {
                // Never leave a key behind that the server doesn't know about.
                try? self.authorizer.deleteKey()
                throw error
            }
        }
    }

    public func skipEnrollment() {
        guard phase == .offerEnrollment else { return }
        errorMessage = nil
        phase = .ready
    }

    // MARK: Lock and unlock

    /// Face ID / Touch ID sign-in (ADR-0006).
    ///
    /// One prompt does two jobs: it opens the local vault, and it authorizes
    /// the device key to answer the server's challenge. If the server cannot
    /// be reached the vault still opens, so codes work without a connection.
    public func unlock() async {
        guard phase == .locked, let enrollment else { return }
        await run {
            // Ask for the challenge first: it costs nothing if the server is
            // down, and leaves the whole 60-second window for the prompt.
            var challenge: DeviceAPI.Challenge?
            var offlineReason: String?
            do {
                challenge = try await self.deviceAPI.challenge(deviceId: enrollment.deviceId)
            } catch let error as APIError {
                offlineReason = error.errorDescription
            }

            let signer = try await self.authorizer.authorize(reason: "Sign in to Exprsn")

            guard let challenge else {
                // The prompt alone accepts any face or fingerprint enrolled
                // now. Only using the key fails if that set has changed.
                _ = try signer.sign(DeviceAuthMessage.offlineUnlock(deviceId: enrollment.deviceId))
                self.user = enrollment.user
                self.connection = .offline
                self.notice = offlineReason
                self.reloadAccounts()
                self.phase = .ready
                return
            }

            let signature = try signer.sign(
                DeviceAuthMessage.authenticate(deviceId: enrollment.deviceId, challenge: challenge.challenge)
            )
            do {
                let success = try await self.deviceAPI.authenticate(
                    deviceId: enrollment.deviceId,
                    challenge: challenge.challenge,
                    signature: signature
                )
                await self.adopt(success)
            } catch let error as APIError where error.code != "DEVICE_AUTH_FAILED" {
                // The user proved who they are; a rate limit or an outage must
                // not keep them from their codes. Only a refused credential does.
                self.user = enrollment.user
                self.connection = .offline
                self.notice = error.errorDescription
                self.reloadAccounts()
                self.phase = .ready
            }
        }
    }

    /// Drops the session and returns to the lock screen. Without an
    /// enrollment there is nothing to unlock with, so this signs out instead.
    ///
    /// The lock screen does not prompt after this: someone who has just asked
    /// for a lock is looking at the device, and Face ID would undo it at once.
    public func lock() {
        guard phase == .ready || phase == .offerEnrollment else { return }
        endSession()
        promptsOnLockScreen = false
        phase = enrollment == nil ? .signedOut : .locked
    }

    /// Locks and asks for Face ID again straight away, to retry signing in
    /// after working offline.
    public func reconnect() {
        lock()
        promptsOnLockScreen = true
    }

    /// Whether the lock screen should prompt as soon as it appears: true once
    /// after a launch, a return from the background, or an expired session.
    public func takeLockScreenPrompt() -> Bool {
        defer { promptsOnLockScreen = false }
        return promptsOnLockScreen
    }

    public func didEnterBackground(at date: Date = .now) {
        backgroundedAt = date
    }

    /// Locks if the app was away for longer than `backgroundLockGrace`.
    public func willEnterForeground(at date: Date = .now) {
        capability = authorizer.capability()
        defer { backgroundedAt = nil }
        guard let backgroundedAt,
              date.timeIntervalSince(backgroundedAt) >= Self.backgroundLockGrace
        else { return }
        lock()
        promptsOnLockScreen = true
    }

    /// From the lock screen: give up on biometrics and use the password.
    /// The enrollment is kept, so Face ID works again next time.
    public func usePasswordInstead() {
        guard phase == .locked else { return }
        errorMessage = nil
        phase = .signedOut
    }

    /// Back to the lock screen from password sign-in, if this device is enrolled.
    public func returnToLockScreen() {
        guard phase == .signedOut, enrollment != nil else { return }
        errorMessage = nil
        phase = .locked
    }

    // MARK: Sign out

    /// Signs out and removes this device's credential, here and on the server.
    /// The authenticator's accounts are kept.
    public func signOut() async {
        isWorking = true
        defer { isWorking = false }

        if connection == .online, await client.hasBearerToken {
            if let enrollment {
                try? await deviceAPI.revoke(id: enrollment.deviceId)
            }
            try? await auth.logout()
        }
        forgetEnrollment()
        clearSessionState()
        resetClient()
        phase = .signedOut
    }

    /// Removes this device's key without contacting the server. For a locked
    /// device whose owner cannot or does not want to unlock it.
    public func forgetThisDevice() {
        forgetEnrollment()
        clearSessionState()
        resetClient()
        errorMessage = nil
        phase = .signedOut
    }

    // MARK: Authenticator

    public func addAccount(_ account: OTPAccount) {
        do {
            try vault.add(account)
            reloadAccounts()
        } catch {
            present(error)
        }
    }

    /// Adds an account from a scanned or pasted `otpauth://` URL.
    @discardableResult
    public func addAccount(fromURL string: String) -> Bool {
        do {
            try vault.add(try OTPAuthURL.parse(string))
            reloadAccounts()
            errorMessage = nil
            return true
        } catch {
            present(error)
            return false
        }
    }

    public func removeAccount(id: OTPAccount.ID) {
        do {
            try vault.remove(id: id)
            reloadAccounts()
        } catch {
            present(error)
        }
    }

    // MARK: Two-factor

    /// Turns on two-factor for the signed-in account, with this device as the
    /// authenticator. Returns the one-time backup codes to show the user.
    public func enableTwoFactor() async -> [String]? {
        guard let user, connection == .online else { return nil }
        var backupCodes: [String]?
        await run {
            let setup = try await self.auth.beginMFASetup()
            guard let secret = Base32.decode(setup.secret) else {
                throw APIError.decoding("MFA secret is not Base32")
            }
            // Store the secret before the server starts requiring it: the
            // reverse order could lock the user out if the save failed.
            let account = try self.vault.add(
                OTPAccount(issuer: "Exprsn", accountName: user.email, secret: secret)
            )
            do {
                try await self.auth.enableMFA(code: account.code(at: .now))
            } catch {
                try? self.vault.remove(id: account.id)
                throw error
            }
            self.user?.mfaEnabled = true
            self.reloadAccounts()
            backupCodes = setup.backupCodes
        }
        return backupCodes
    }

    // MARK: Devices and sessions

    public func refreshSecurityOverview() async {
        guard phase == .ready, connection == .online else { return }
        await run {
            async let devices = self.deviceAPI.list()
            async let sessions = self.auth.sessions()
            self.devices = try await devices
            self.sessions = try await sessions
        }
    }

    public func revokeDevice(id: String) async {
        await run {
            try await self.deviceAPI.revoke(id: id)
            self.devices.removeAll { $0.id == id }
            if id == self.enrollment?.deviceId {
                self.forgetEnrollment()
            }
        }
    }

    public func revokeSession(id: String) async {
        await run {
            try await self.auth.revokeSession(id: id)
            self.sessions.removeAll { $0.id == id }
        }
    }

    public func isThisDevice(_ device: DeviceCredential) -> Bool {
        device.id == enrollment?.deviceId
    }

    // MARK: - Internals

    private func adopt(_ success: LoginSuccess) async {
        capability = authorizer.capability()
        await client.setBearerToken(success.token)
        user = success.user
        connection = .online
        notice = nil
        pendingEmail = nil
        reloadAccounts()

        if var enrollment, enrollment.user.id == success.user.id {
            // Keep the cached profile fresh for the lock screen.
            enrollment.user = success.user
            try? secrets.set(enrollment, for: StorageKey.enrollment)
            self.enrollment = enrollment
            phase = .ready
            return
        }

        // Someone else signed in on a device enrolled for another account.
        // That enrollment cannot be used or revoked from here; drop it locally.
        if enrollment != nil {
            forgetEnrollment()
        }
        phase = capability.strongestProtection == nil ? .ready : .offerEnrollment
    }

    /// Runs one user action: shows progress, clears the previous error, and
    /// turns whatever goes wrong into state the views can show.
    private func run(_ action: @MainActor () async throws -> Void) async {
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        do {
            try await action()
        } catch {
            handle(error)
        }
    }

    private func handle(_ error: any Error) {
        if let error = error as? BiometricError {
            if error == .keyInvalidated {
                forgetEnrollment()
                clearSessionState()
                resetClient()
                phase = .signedOut
            }
            errorMessage = error.errorDescription
            return
        }

        if let error = error as? APIError, case let .server(status, code, _, _) = error {
            if code == "DEVICE_AUTH_FAILED" {
                // Revoked from another device, or unknown to this server.
                forgetEnrollment()
                clearSessionState()
                resetClient()
                phase = .signedOut
                errorMessage = "This device is no longer set up for \(capability.kind.displayName) sign-in. Sign in with your password."
                return
            }
            if status == 401, phase == .ready || phase == .offerEnrollment {
                // The bearer expired or was revoked.
                endSession()
                promptsOnLockScreen = true
                phase = enrollment == nil ? .signedOut : .locked
                errorMessage = "Your session ended. Sign in again."
                return
            }
        }
        present(error)
    }

    private func present(_ error: any Error) {
        if let error = error as? BiometricError, error == .cancelled { return }
        errorMessage = (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    private func reloadAccounts() {
        accounts = (try? vault.accounts()) ?? []
        onAccountsChanged?(accounts)
    }

    /// Ends the server session in the background and forgets everything held
    /// in memory. The retiring client takes its token and cookies with it, so
    /// a slow logout can never clear a newer session.
    private func endSession() {
        let retiring = client
        let wasOnline = connection == .online
        resetClient()
        clearSessionState()
        guard wasOnline else { return }
        Task {
            if await retiring.hasBearerToken {
                try? await AuthAPI(client: retiring).logout()
            }
        }
    }

    private func clearSessionState() {
        user = nil
        accounts = []
        devices = []
        sessions = []
        notice = nil
        pendingEmail = nil
        connection = .online
    }

    private func forgetEnrollment() {
        try? authorizer.deleteKey()
        try? secrets.remove(StorageKey.enrollment)
        enrollment = nil
    }

    private func resetClient() {
        client = APIClient(baseURL: serverURL, transport: makeTransport())
    }
}
#endif
