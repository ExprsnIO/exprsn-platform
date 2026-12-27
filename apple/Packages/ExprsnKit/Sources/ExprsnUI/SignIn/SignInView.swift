#if !os(watchOS)
import ExprsnCore
import ExprsnDesign
import SwiftUI

/// Email and password. The only way in on a device that is not yet enrolled.
struct SignInView: View {
    @Environment(AppModel.self) private var model

    @State private var email = ""
    @State private var password = ""
    @State private var showsServer = false
    @State private var server = ""
    @State private var serverRejected = false
    @FocusState private var focus: Field?

    private enum Field { case email, password, server }

    private var canSubmit: Bool {
        !model.isWorking && email.contains("@") && !password.isEmpty
    }

    var body: some View {
        AuthScaffold {
            AuthHeader(title: "Sign in to Exprsn", subtitle: nil)

            VStack(spacing: Theme.Spacing.sm) {
                TextField("Email", text: $email)
                    .textContentType(.username)
                    #if os(iOS)
                    .keyboardType(.emailAddress)
                    #endif
                    .literalInput()
                    .submitLabel(.next)
                    .focused($focus, equals: .email)
                    .onSubmit { focus = .password }
                    .fieldChrome()

                SecureField("Password", text: $password)
                    .textContentType(.password)
                    .submitLabel(.go)
                    .focused($focus, equals: .password)
                    .onSubmit(submit)
                    .fieldChrome()
            }

            if let message = model.errorMessage {
                Banner(message)
            }

            Button(action: submit) {
                WorkingLabel(title: "Sign In", isWorking: model.isWorking)
            }
            .buttonStyle(.exprsnPrimary)
            .disabled(!canSubmit)
            .keyboardShortcut(.defaultAction)

            if let enrollment = model.enrollment {
                Button("Use \(model.capability.kind.displayName) as \(enrollment.user.preferredName)") {
                    model.returnToLockScreen()
                }
                .buttonStyle(.exprsnLink)
            } else {
                serverSection
            }
        }
        .onAppear {
            server = model.serverURL.absoluteString
            if let enrollment = model.enrollment {
                email = enrollment.user.email
                focus = .password
            }
        }
    }

    @ViewBuilder
    private var serverSection: some View {
        VStack(spacing: Theme.Spacing.xs) {
            Button {
                withAnimation(.smooth(duration: 0.2)) { showsServer.toggle() }
            } label: {
                HStack(spacing: Theme.Spacing.xxs) {
                    Text(model.serverURL.host() ?? model.serverURL.absoluteString)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(showsServer ? 180 : 0))
                }
                .font(.footnote)
                .foregroundStyle(Theme.Palette.textMuted)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Server: \(model.serverURL.absoluteString)")
            .accessibilityHint("Shows the server address field")

            if showsServer {
                TextField("https://exprsn.example.com", text: $server)
                    .textContentType(.URL)
                    #if os(iOS)
                    .keyboardType(.URL)
                    #endif
                    .literalInput()
                    .focused($focus, equals: .server)
                    .onSubmit(applyServer)
                    .onChange(of: focus) { previous, _ in
                        if previous == .server { applyServer() }
                    }
                    .fieldChrome()

                if serverRejected {
                    Text("Enter an address that starts with https://")
                        .font(.caption)
                        .foregroundStyle(Theme.Palette.danger)
                }
            }
        }
    }

    private func applyServer() {
        serverRejected = !model.setServerURL(server)
        if !serverRejected {
            server = model.serverURL.absoluteString
        }
    }

    private func submit() {
        guard canSubmit else { return }
        if showsServer {
            applyServer()
            guard !serverRejected else { return }
        }
        focus = nil
        let password = password
        Task {
            await model.signIn(email: email, password: password)
            // Never keep a password around once it has been used.
            if model.phase != .signedOut {
                self.password = ""
            }
        }
    }
}

/// The second factor, when the account has one.
struct MFAChallengeView: View {
    @Environment(AppModel.self) private var model

    @State private var code = ""
    @FocusState private var isFocused: Bool

    private var canSubmit: Bool {
        !model.isWorking && code.filter { !$0.isWhitespace }.count >= 6
    }

    var body: some View {
        AuthScaffold {
            AuthHeader(
                title: "Enter your code",
                subtitle: "Open your authenticator and enter the 6-digit code for Exprsn, or use a backup code.",
                symbol: "lock.rotation"
            )

            TextField("000 000", text: $code)
                .textContentType(.oneTimeCode)
                #if os(iOS)
                .keyboardType(.asciiCapable)
                #endif
                .literalInput()
                .font(.system(.title2, design: .monospaced).weight(.semibold))
                .multilineTextAlignment(.center)
                .focused($isFocused)
                .onSubmit(submit)
                .fieldChrome()
                .accessibilityLabel("Verification code")

            if let message = model.errorMessage {
                Banner(message)
            }

            Button(action: submit) {
                WorkingLabel(title: "Verify", isWorking: model.isWorking)
            }
            .buttonStyle(.exprsnPrimary)
            .disabled(!canSubmit)
            .keyboardShortcut(.defaultAction)

            VStack(spacing: 0) {
                if model.canFillMFACodeFromVault {
                    Button("Use the Code From This Device") {
                        Task {
                            if let filled = await model.codeFromVaultForPendingSignIn() {
                                code = filled
                                submit()
                            }
                        }
                    }
                    .buttonStyle(.exprsnLink)
                }
                Button("Back to Sign In") { model.cancelMFA() }
                    .buttonStyle(.exprsnLink)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .onAppear { isFocused = true }
    }

    private func submit() {
        guard canSubmit else { return }
        Task {
            await model.submitMFACode(code)
            if model.errorMessage != nil {
                code = ""
                isFocused = true
            }
        }
    }
}

/// Offered once after a password sign-in on a capable device.
struct EnrollDeviceView: View {
    @Environment(AppModel.self) private var model
    @State private var deviceName = ClientInfo.defaultDeviceName

    private var biometry: String { model.capability.kind.displayName }

    var body: some View {
        AuthScaffold {
            AuthHeader(
                title: "Sign in with \(biometry)",
                subtitle: "Next time, skip the password. This device gets its own key that only \(biometry) can unlock.",
                symbol: model.capability.kind.symbolName
            )

            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                Assurance(
                    symbol: "cpu",
                    title: "The key stays on this device",
                    detail: DeviceKeyStore.usesSecureEnclave
                        ? "It is created in the Secure Enclave and can't be copied off."
                        : "It is created here and stored in this device's keychain."
                )
                Assurance(
                    symbol: "person.badge.shield.checkmark",
                    title: "Your \(biometry == "Passcode" ? "passcode" : "biometrics") never leave it either",
                    detail: "Exprsn only ever sees a signature, never your face or fingerprint."
                )
                Assurance(
                    symbol: "xmark.shield",
                    title: "Revoke it any time",
                    detail: "Turn a lost device off from any other device you're signed in on."
                )
            }
            .padding(Theme.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Theme.Palette.surface,
                in: RoundedRectangle(cornerRadius: Theme.Radius.extraLarge, style: .continuous)
            )

            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text("Device name")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Theme.Palette.textSecondary)
                TextField("Device name", text: $deviceName)
                    .autocorrectionDisabled()
                    .fieldChrome()
            }

            if let message = model.errorMessage {
                Banner(message)
            }

            Button {
                Task {
                    await model.enableBiometricSignIn(deviceName: deviceName, platform: ClientInfo.platform)
                }
            } label: {
                WorkingLabel(title: "Turn On \(biometry)", isWorking: model.isWorking)
            }
            .buttonStyle(.exprsnPrimary)
            .disabled(model.isWorking)
            .keyboardShortcut(.defaultAction)

            Button("Not Now") { model.skipEnrollment() }
                .buttonStyle(.exprsnLink)
                .disabled(model.isWorking)
        }
    }
}

private struct Assurance: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.sm) {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(Theme.Palette.primary)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.Palette.textPrimary)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(Theme.Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// An enrolled device waiting for its owner.
struct LockedView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmsForget = false

    private var biometry: String { model.capability.kind.displayName }

    var body: some View {
        AuthScaffold {
            AuthHeader(
                title: "Welcome back",
                subtitle: model.enrollment.map { "\($0.user.preferredName)\n\($0.user.email)" }
            )

            if let message = model.errorMessage {
                Banner(message)
            }

            Button {
                Task { await model.unlock() }
            } label: {
                ZStack {
                    Label("Unlock with \(biometry)", systemImage: model.capability.kind.symbolName)
                        .opacity(model.isWorking ? 0 : 1)
                    if model.isWorking {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Theme.Palette.onPrimary)
                    }
                }
            }
            .buttonStyle(.exprsnPrimary)
            .disabled(model.isWorking)
            .keyboardShortcut(.defaultAction)

            VStack(spacing: 0) {
                Button("Use Password Instead") { model.usePasswordInstead() }
                    .buttonStyle(.exprsnLink)
                Button("Forget This Device", role: .destructive) { confirmsForget = true }
                    .buttonStyle(.exprsnLink)
                    .foregroundStyle(Theme.Palette.textMuted)
            }
            .disabled(model.isWorking)
        }
        .confirmationDialog(
            "Forget this device?",
            isPresented: $confirmsForget,
            titleVisibility: .visible
        ) {
            Button("Forget This Device", role: .destructive) { model.forgetThisDevice() }
        } message: {
            Text("\(biometry) sign-in will be turned off here. Your authenticator codes are kept. You'll need your password to sign in again.")
        }
        .task {
            // Prompt on arrival, except after "Lock Now": the button is there
            // for that, and for a second try.
            if model.takeLockScreenPrompt() {
                await model.unlock()
            }
        }
    }
}
#endif
