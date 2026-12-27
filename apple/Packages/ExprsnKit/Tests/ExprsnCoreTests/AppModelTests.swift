#if !os(watchOS)
import Foundation
import Testing
@testable import ExprsnCore

/// One install of the app talking to one server.
@MainActor
struct Harness {
    let server = FakeServer()
    let secrets = InMemorySecretStore()
    let authorizer: FakeAuthorizer
    let email = "rick@example.com"
    let password = "Correct-Horse-1!"

    init(biometricsAvailable: Bool = true) {
        authorizer = FakeAuthorizer(biometricsAvailable: biometricsAvailable)
    }

    /// A fresh model over the same storage — what relaunching the app does.
    func launch() -> AppModel {
        let server = server
        return AppModel(secrets: secrets, authorizer: authorizer, makeTransport: { server })
    }

    /// Signs in with the password and enrolls the device.
    func enrolledModel() async -> AppModel {
        _ = server.addAccount(email: email, password: password)
        let model = launch()
        await model.signIn(email: email, password: password)
        await model.enableBiometricSignIn(deviceName: "Test iPhone", platform: .ios)
        return model
    }
}

@MainActor
@Suite("Password sign-in")
struct PasswordSignInTests {
    @Test("A fresh install starts signed out")
    func freshInstall() {
        let model = Harness().launch()
        #expect(model.phase == .signedOut)
        #expect(model.enrollment == nil)
        #expect(model.user == nil)
    }

    @Test("Signing in offers biometric setup")
    func offersEnrollment() async {
        let harness = Harness()
        let user = harness.server.addAccount(email: harness.email, password: harness.password)
        let model = harness.launch()

        await model.signIn(email: harness.email, password: harness.password)

        #expect(model.phase == .offerEnrollment)
        #expect(model.user?.id == user.id)
        #expect(model.errorMessage == nil)
    }

    @Test("Email is trimmed and lowercased before it is sent")
    func normalizesEmail() async {
        let harness = Harness()
        _ = harness.server.addAccount(email: harness.email, password: harness.password)
        let model = harness.launch()

        await model.signIn(email: "  Rick@Example.COM ", password: harness.password)

        #expect(model.phase == .offerEnrollment)
    }

    @Test("A wrong password stays signed out and says why")
    func wrongPassword() async {
        let harness = Harness()
        _ = harness.server.addAccount(email: harness.email, password: harness.password)
        let model = harness.launch()

        await model.signIn(email: harness.email, password: "nope")

        #expect(model.phase == .signedOut)
        #expect(model.user == nil)
        #expect(model.errorMessage == "Invalid email or password")
    }

    @Test("A device without biometrics goes straight in")
    func noBiometrics() async {
        let harness = Harness(biometricsAvailable: false)
        _ = harness.server.addAccount(email: harness.email, password: harness.password)
        let model = harness.launch()

        await model.signIn(email: harness.email, password: harness.password)

        #expect(model.phase == .ready)
    }

    @Test("Face ID set up after launch is noticed at the next sign-in")
    func biometricsEnabledAfterLaunch() async {
        let harness = Harness(biometricsAvailable: false)
        _ = harness.server.addAccount(email: harness.email, password: harness.password)
        let model = harness.launch()
        #expect(model.capability.strongestProtection == nil)

        harness.authorizer.available = true
        await model.signIn(email: harness.email, password: harness.password)

        #expect(model.phase == .offerEnrollment)
        #expect(model.capability.kind == .faceID)
    }

    @Test("An unreachable server is reported, not crashed on")
    func unreachable() async {
        let harness = Harness()
        harness.server.isUnreachable = true
        let model = harness.launch()

        await model.signIn(email: harness.email, password: harness.password)

        #expect(model.phase == .signedOut)
        #expect(model.errorMessage?.contains("Can't reach") == true)
    }
}

@MainActor
@Suite("Two-factor")
struct TwoFactorTests {
    static let secret = Data("12345678901234567890".utf8)

    @Test("An MFA account is challenged, then admitted with the right code")
    func challengeAndVerify() async {
        let harness = Harness()
        _ = harness.server.addAccount(
            email: harness.email, password: harness.password, totpSecret: Self.secret
        )
        let model = harness.launch()

        await model.signIn(email: harness.email, password: harness.password)
        guard case .mfaChallenge = model.phase else {
            Issue.record("Expected an MFA challenge, got \(model.phase)")
            return
        }
        #expect(model.user == nil)

        await model.submitMFACode("000000")
        #expect(model.errorMessage == "Invalid MFA code")

        let code = TOTP.code(secret: Self.secret, at: .now)
        await model.submitMFACode(code.groupedForDisplay) // "123 456", as displayed
        #expect(model.phase == .offerEnrollment)
        #expect(model.user?.mfaEnabled == true)
    }

    @Test("Cancelling the challenge returns to sign-in")
    func cancel() async {
        let harness = Harness()
        _ = harness.server.addAccount(
            email: harness.email, password: harness.password, totpSecret: Self.secret
        )
        let model = harness.launch()
        await model.signIn(email: harness.email, password: harness.password)

        model.cancelMFA()

        #expect(model.phase == .signedOut)
    }

    @Test("The code can come from this device's own vault, behind a prompt")
    func fillsFromVault() async throws {
        let harness = Harness()
        _ = harness.server.addAccount(
            email: harness.email, password: harness.password, totpSecret: Self.secret
        )
        try OTPVault(secrets: harness.secrets).add(
            OTPAccount(issuer: "Exprsn", accountName: harness.email, secret: Self.secret)
        )
        let model = harness.launch()
        await model.signIn(email: harness.email, password: harness.password)
        #expect(model.canFillMFACodeFromVault)

        harness.authorizer.response = .cancel
        #expect(await model.codeFromVaultForPendingSignIn() == nil)

        harness.authorizer.response = .approve
        let code = await model.codeFromVaultForPendingSignIn()
        #expect(code == TOTP.code(secret: Self.secret, at: .now))
        #expect(harness.authorizer.prompts.count == 2)
    }

    @Test("Turning on two-factor stores the secret and returns backup codes")
    func enable() async {
        let harness = Harness()
        _ = harness.server.addAccount(email: harness.email, password: harness.password)
        let model = harness.launch()
        await model.signIn(email: harness.email, password: harness.password)
        model.skipEnrollment()

        let backupCodes = await model.enableTwoFactor()

        #expect(backupCodes == ["AAAA-1111", "BBBB-2222"])
        #expect(model.user?.mfaEnabled == true)
        #expect(model.accounts.count == 1)
        #expect(model.accounts.first?.isExprsnAccount(email: harness.email) == true)
    }
}

@MainActor
@Suite("Biometric sign-in")
struct BiometricSignInTests {
    @Test("Enrolling registers a key the server can verify")
    func enroll() async {
        let harness = Harness()
        let model = await harness.enrolledModel()

        #expect(model.phase == .ready)
        #expect(model.errorMessage == nil)
        #expect(model.enrollment?.deviceName == "Test iPhone")
        #expect(harness.server.deviceCount == 1)
        #expect(harness.authorizer.hasKey)
    }

    @Test("Cancelling the prompt during setup leaves no key behind")
    func enrollCancelled() async {
        let harness = Harness()
        _ = harness.server.addAccount(email: harness.email, password: harness.password)
        let model = harness.launch()
        await model.signIn(email: harness.email, password: harness.password)

        harness.authorizer.response = .cancel
        await model.enableBiometricSignIn(deviceName: "Test iPhone", platform: .ios)

        #expect(model.phase == .offerEnrollment)
        #expect(model.enrollment == nil)
        #expect(model.errorMessage == nil) // a cancel is not an error
        #expect(!harness.authorizer.hasKey)
        #expect(harness.server.deviceCount == 0)
    }

    @Test("A relaunch starts locked and unlocks with one prompt, no password")
    func unlockAfterRelaunch() async {
        let harness = Harness()
        _ = await harness.enrolledModel()
        let promptsBefore = harness.authorizer.prompts.count

        let relaunched = harness.launch()
        #expect(relaunched.phase == .locked)
        #expect(relaunched.user == nil)

        await relaunched.unlock()

        #expect(relaunched.phase == .ready)
        #expect(relaunched.connection == .online)
        #expect(relaunched.user?.email == harness.email)
        #expect(harness.authorizer.prompts.count == promptsBefore + 1)
        #expect(!harness.server.log.suffix(2).contains("POST /auth/api/auth/login"))
        #expect(harness.server.log.suffix(2) == [
            "POST /auth/api/devices/challenge",
            "POST /auth/api/devices/authenticate",
        ])
    }

    @Test("Cancelling the prompt stays locked")
    func unlockCancelled() async {
        let harness = Harness()
        _ = await harness.enrolledModel()
        let model = harness.launch()

        harness.authorizer.response = .cancel
        await model.unlock()

        #expect(model.phase == .locked)
        #expect(model.errorMessage == nil)
        #expect(model.enrollment != nil)
    }

    @Test("With the server down the vault still opens, offline")
    func offlineUnlock() async throws {
        let harness = Harness()
        _ = await harness.enrolledModel()
        try OTPVault(secrets: harness.secrets).add(
            OTPAccount(issuer: "GitHub", accountName: "octocat", secret: Data([1, 2, 3, 4]))
        )
        let model = harness.launch()

        harness.server.isUnreachable = true
        await model.unlock()

        #expect(model.phase == .ready)
        #expect(model.connection == .offline)
        #expect(model.accounts.count == 1)
        #expect(model.user?.email == harness.email) // from the cached profile
        #expect(model.notice?.contains("Can't reach") == true)
    }

    @Test("A rate-limited sign-in still opens the vault, and keeps the enrollment")
    func rateLimitedUnlock() async throws {
        let harness = Harness()
        _ = await harness.enrolledModel()
        try OTPVault(secrets: harness.secrets).add(
            OTPAccount(issuer: "GitHub", accountName: "octocat", secret: Data([1, 2, 3, 4]))
        )
        let model = harness.launch()

        harness.server.authenticateFailure = (429, "RATE_LIMIT_EXCEEDED", "Too many requests")
        await model.unlock()

        #expect(model.phase == .ready)
        #expect(model.connection == .offline)
        #expect(model.accounts.count == 1)
        #expect(model.enrollment != nil)
        #expect(harness.authorizer.hasKey)
        #expect(model.notice?.contains("Too many attempts") == true)
    }

    @Test("A server error during sign-in does not forget the device")
    func serverErrorUnlock() async {
        let harness = Harness()
        _ = await harness.enrolledModel()
        let model = harness.launch()

        harness.server.authenticateFailure = (500, "INTERNAL_ERROR", "Internal server error")
        await model.unlock()

        #expect(model.phase == .ready)
        #expect(model.connection == .offline)
        #expect(harness.launch().phase == .locked)
    }

    @Test("A short trip to the background does not lock; a long one does")
    func backgroundGrace() async {
        let harness = Harness()
        let model = await harness.enrolledModel()
        let start = Date(timeIntervalSince1970: 1_000_000)

        model.didEnterBackground(at: start)
        model.willEnterForeground(at: start.addingTimeInterval(AppModel.backgroundLockGrace - 1))
        #expect(model.phase == .ready)

        model.didEnterBackground(at: start)
        model.willEnterForeground(at: start.addingTimeInterval(AppModel.backgroundLockGrace))
        #expect(model.phase == .locked)
    }

    @Test("The lock screen prompts after a launch, but not after Lock Now")
    func lockScreenPrompt() async {
        let harness = Harness()
        let model = await harness.enrolledModel()

        let relaunched = harness.launch()
        #expect(relaunched.takeLockScreenPrompt())
        #expect(!relaunched.takeLockScreenPrompt()) // once only

        model.lock()
        #expect(model.phase == .locked)
        #expect(!model.takeLockScreenPrompt())
    }

    @Test("The lock screen prompts after a long background, and on reconnect")
    func lockScreenPromptAfterBackground() async {
        let harness = Harness()
        let model = await harness.enrolledModel()
        _ = model.takeLockScreenPrompt()
        let start = Date(timeIntervalSince1970: 1_000_000)

        model.didEnterBackground(at: start)
        model.willEnterForeground(at: start.addingTimeInterval(AppModel.backgroundLockGrace))
        #expect(model.phase == .locked)
        #expect(model.takeLockScreenPrompt())

        await model.unlock()
        model.reconnect()
        #expect(model.phase == .locked)
        #expect(model.takeLockScreenPrompt())
    }

    @Test("Coming to the foreground without having left does nothing")
    func foregroundWithoutBackground() async {
        let harness = Harness()
        let model = await harness.enrolledModel()

        model.willEnterForeground(at: .distantFuture)

        #expect(model.phase == .ready)
    }

    @Test("A credential revoked elsewhere stops working and is forgotten")
    func revokedElsewhere() async {
        let harness = Harness()
        _ = await harness.enrolledModel()
        harness.server.revokeAllDevices()
        let model = harness.launch()

        await model.unlock()

        #expect(model.phase == .signedOut)
        #expect(model.enrollment == nil)
        #expect(!harness.authorizer.hasKey)
        #expect(model.errorMessage?.contains("no longer set up") == true)
        #expect(harness.launch().phase == .signedOut)
    }

    @Test("Changed biometrics invalidate the key and force a password sign-in")
    func keyInvalidated() async {
        let harness = Harness()
        _ = await harness.enrolledModel()
        let model = harness.launch()

        harness.authorizer.response = .invalidated
        await model.unlock()

        #expect(model.phase == .signedOut)
        #expect(model.enrollment == nil)
        #expect(model.errorMessage?.contains("settings changed") == true)
    }

    @Test("Changed biometrics do not open the vault offline")
    func keyInvalidatedOffline() async throws {
        let harness = Harness()
        _ = await harness.enrolledModel()
        try OTPVault(secrets: harness.secrets).add(
            OTPAccount(issuer: "GitHub", accountName: "octocat", secret: Data([1, 2, 3, 4]))
        )
        let model = harness.launch()

        harness.server.isUnreachable = true
        harness.authorizer.response = .keyRefused
        await model.unlock()

        #expect(model.phase == .signedOut)
        #expect(model.enrollment == nil)
        #expect(model.accounts.isEmpty)
        #expect(model.errorMessage?.contains("settings changed") == true)
    }

    @Test("An enrollment whose key is missing is ignored at launch")
    func missingKey() async throws {
        let harness = Harness()
        _ = await harness.enrolledModel()
        try harness.authorizer.deleteKey()

        #expect(harness.launch().phase == .signedOut)
    }

    @Test("Locking ends the server session")
    func lockEndsSession() async throws {
        let harness = Harness()
        let model = await harness.enrolledModel()
        #expect(harness.server.liveTokenCount == 1)

        model.lock()

        #expect(model.phase == .locked)
        #expect(model.user == nil)
        #expect(model.accounts.isEmpty)
        // The logout is fire-and-forget; give it a moment to land.
        try await Task.sleep(for: .milliseconds(200))
        #expect(harness.server.liveTokenCount == 0)
    }

    @Test("Password sign-in from the lock screen keeps the enrollment")
    func passwordFallbackKeepsEnrollment() async {
        let harness = Harness()
        _ = await harness.enrolledModel()
        let model = harness.launch()

        model.usePasswordInstead()
        #expect(model.phase == .signedOut)
        await model.signIn(email: harness.email, password: harness.password)

        #expect(model.phase == .ready) // no second enrollment offer
        #expect(model.enrollment != nil)
        #expect(harness.server.deviceCount == 1)
    }

    @Test("A different account signing in replaces the old enrollment")
    func differentAccount() async {
        let harness = Harness()
        _ = await harness.enrolledModel()
        _ = harness.server.addAccount(email: "other@example.com", password: "Other-Pass-1!")
        let model = harness.launch()

        model.usePasswordInstead()
        await model.signIn(email: "other@example.com", password: "Other-Pass-1!")

        #expect(model.phase == .offerEnrollment)
        #expect(model.enrollment == nil)
        #expect(model.user?.email == "other@example.com")
    }

    @Test("An expired session locks the app")
    func expiredSession() async {
        let harness = Harness()
        let model = await harness.enrolledModel()
        harness.server.expireAllTokens()

        await model.refreshSecurityOverview()

        #expect(model.phase == .locked)
        #expect(model.errorMessage == "Your session ended. Sign in again.")
    }
}

@MainActor
@Suite("Sign out and devices")
struct SignOutTests {
    @Test("Signing out revokes the credential and keeps the vault")
    func signOut() async throws {
        let harness = Harness()
        let model = await harness.enrolledModel()
        model.addAccount(OTPAccount(issuer: "GitHub", accountName: "octocat", secret: Data([9, 9, 9])))

        await model.signOut()

        #expect(model.phase == .signedOut)
        #expect(model.enrollment == nil)
        #expect(model.accounts.isEmpty) // hidden while signed out...
        #expect(try OTPVault(secrets: harness.secrets).accounts().count == 1) // ...but kept
        #expect(harness.server.deviceCount == 0)
        #expect(harness.server.liveTokenCount == 0)
        #expect(!harness.authorizer.hasKey)
        #expect(harness.launch().phase == .signedOut)
    }

    @Test("Forgetting a locked device works without the server")
    func forget() async {
        let harness = Harness()
        _ = await harness.enrolledModel()
        let model = harness.launch()
        harness.server.isUnreachable = true

        model.forgetThisDevice()

        #expect(model.phase == .signedOut)
        #expect(!harness.authorizer.hasKey)
    }

    @Test("The security overview lists devices and sessions, with dates decoded")
    func overview() async {
        let harness = Harness()
        let model = await harness.enrolledModel()

        await model.refreshSecurityOverview()

        #expect(model.errorMessage == nil)
        #expect(model.devices.count == 1)
        #expect(model.devices.first.map(model.isThisDevice) == true)
        #expect(model.devices.first?.createdAt != nil)
        #expect(model.devices.first?.lastUsedAt == nil)
        #expect(model.sessions.first?.isCurrent == true)
        #expect(model.sessions.first?.lastActivityAt != nil)
    }

    @Test("Revoking this device's own credential turns biometric sign-in off")
    func revokeOwn() async throws {
        let harness = Harness()
        let model = await harness.enrolledModel()
        let id = try #require(model.enrollment?.deviceId)

        await model.revokeDevice(id: id)

        #expect(model.enrollment == nil)
        #expect(model.phase == .ready) // still signed in for this session
        #expect(!harness.authorizer.hasKey)
        #expect(harness.launch().phase == .signedOut)
    }
}

@MainActor
@Suite("Server address")
struct ServerAddressTests {
    @Test("Accepts an https origin and strips any path")
    func accepts() {
        let model = Harness().launch()
        #expect(model.setServerURL(" https://exprsn.example.com:8443/auth/api "))
        #expect(model.serverURL.absoluteString == "https://exprsn.example.com:8443")
    }

    @Test("Refuses anything that is not https")
    func refuses() {
        let model = Harness().launch()
        let original = model.serverURL
        #expect(!model.setServerURL("http://exprsn.example.com"))
        #expect(!model.setServerURL("exprsn.example.com"))
        #expect(!model.setServerURL(""))
        #expect(model.serverURL == original)
    }

    @Test("The address survives a relaunch")
    func persists() {
        let harness = Harness()
        #expect(harness.launch().setServerURL("https://exprsn.example.com"))
        #expect(harness.launch().serverURL.absoluteString == "https://exprsn.example.com")
    }

    @Test("Cannot change while a device is enrolled")
    func lockedWhileEnrolled() async {
        let harness = Harness()
        _ = await harness.enrolledModel()
        let model = harness.launch()
        model.usePasswordInstead()
        #expect(!model.setServerURL("https://evil.example.com"))
    }
}

@Suite("Wire format")
struct WireFormatTests {
    @Test("Signed messages match ADR-0006 byte for byte")
    func messages() {
        #expect(
            String(decoding: DeviceAuthMessage.enroll(userId: "u-1", publicKeyBase64: "BAAA"), as: UTF8.self)
                == "exprsn-device-enroll:v1:u-1:BAAA"
        )
        #expect(
            String(decoding: DeviceAuthMessage.authenticate(deviceId: "d-1", challenge: "abc_-"), as: UTF8.self)
                == "exprsn-device-auth:v1:d-1:abc_-"
        )
    }

    @Test("Login responses decode into the right case")
    func loginShapes() throws {
        let decoder = JSONDecoder()
        let user = #"{"id":"1","email":"a@b.c"}"#

        let success = try decoder.decode(
            LoginResult.self, from: Data(#"{"message":"ok","token":"t","user":\#(user)}"#.utf8)
        )
        guard case let .success(value) = success else {
            Issue.record("Expected success")
            return
        }
        #expect(value.token == "t")

        // A soft nudge carries a token, so it is still a success.
        let nudge = try decoder.decode(LoginResult.self, from: Data(
            #"{"token":"t","user":\#(user),"mfaEnrollmentRequired":true,"enforced":false,"allowedMethods":["totp"]}"#.utf8
        ))
        guard case .success = nudge else {
            Issue.record("A soft nudge must decode as success")
            return
        }

        let challenge = try decoder.decode(
            LoginResult.self, from: Data(#"{"mfaRequired":true,"mfaToken":"m","rememberDeviceDays":0}"#.utf8)
        )
        #expect(challenge == .mfaChallenge(MFAChallenge(mfaToken: "m", rememberDeviceDays: 0)))

        let gate = try decoder.decode(LoginResult.self, from: Data(
            #"{"mfaEnrollmentRequired":true,"enforced":true,"allowedMethods":["totp"],"message":"Required"}"#.utf8
        ))
        guard case let .mfaEnrollmentRequired(value) = gate else {
            Issue.record("Expected the hard gate")
            return
        }
        #expect(value.allowedMethods == ["totp"])
    }

    @Test("The User-Agent has one parenthesised group, whatever the model string")
    func userAgent() {
        let agent = ClientInfo.userAgent(
            version: "0.1.0", build: "1", system: "iOS", osVersion: "27.0.0", model: "iPhone18,3 (Simulator)"
        )
        #expect(agent == "Exprsn/0.1.0 (iOS 27.0.0; iPhone18,3 Simulator; build 1)")
        #expect(agent.filter { $0 == "(" }.count == 1)
    }

    @Test("Sessions are named after what opened them", arguments: [
        ("Exprsn/0.1.0 (iOS 27.0.0; iPhone18,3; build 1)", "Exprsn on iOS"),
        ("Exprsn/0.1.0 (macOS 27.0.0; Mac15,6; build 1)", "Exprsn on macOS"),
        ("Exprsn/0.1.0", "Exprsn app"),
        ("Mozilla/5.0 (Macintosh) AppleWebKit/605.1.15 Version/27.0 Safari/605.1.15", "Safari"),
        ("Mozilla/5.0 (X11) AppleWebKit/537.36 Chrome/140.0 Safari/537.36", "Chrome"),
        ("Mozilla/5.0 (Windows) AppleWebKit/537.36 Chrome/140.0 Safari/537.36 Edg/140.0", "Edge"),
        ("Mozilla/5.0 (X11; rv:140.0) Gecko/20100101 Firefox/140.0", "Firefox"),
        ("curl/8.7.1", "curl/8.7.1"),
        ("", "Unknown client"),
    ])
    func clientName(agent: String, expected: String) {
        let session = ExprsnSession(
            id: "s", ipAddress: nil, userAgent: agent, lastActivityAt: nil, expiresAt: nil, isCurrent: nil
        )
        #expect(session.clientName == expected)
    }

    @Test("Dates parse with and without fractional seconds")
    func dates() {
        #expect(ISO8601.parse("2026-09-28T12:34:56.789Z") != nil)
        #expect(ISO8601.parse("2026-09-28T12:34:56Z") != nil)
        #expect(ISO8601.parse("yesterday") == nil)
    }
}
#endif
