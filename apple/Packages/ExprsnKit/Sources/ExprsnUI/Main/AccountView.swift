#if !os(watchOS)
import ExprsnCore
import ExprsnDesign
import SwiftUI

/// Who is signed in, and how they sign in.
struct AccountView: View {
    @Environment(AppModel.self) private var model

    @State private var backupCodes: BackupCodes?
    @State private var confirmsSignOut = false

    private var biometry: String { model.capability.kind.displayName }
    private var isOnline: Bool { model.connection == .online }

    var body: some View {
        List {
            if let user = model.user {
                SwiftUI.Section {
                    ProfileHeader(user: user)
                }
            }

            if let message = model.errorMessage {
                Banner(message)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }

            SwiftUI.Section {
                biometricRow
                twoFactorRow
            } header: {
                Text("Sign-In")
            } footer: {
                if !isOnline {
                    Text("Reconnect to change how you sign in.")
                }
            }

            SwiftUI.Section {
                LabeledContent("Server", value: model.serverURL.host() ?? model.serverURL.absoluteString)
                LabeledContent("Version", value: ClientInfo.appVersion)
            }

            SwiftUI.Section {
                if model.enrollment != nil {
                    Button {
                        model.lock()
                    } label: {
                        Label("Lock Now", systemImage: "lock.fill")
                    }
                }
                Button(role: .destructive) {
                    confirmsSignOut = true
                } label: {
                    Label("Sign Out", systemImage: "rectangle.portrait.and.arrow.right")
                }
            }
        }
        .navigationTitle("Account")
        .disabled(model.isWorking)
        .confirmationDialog("Sign out of Exprsn?", isPresented: $confirmsSignOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) {
                Task { await model.signOut() }
            }
        } message: {
            Text(
                model.enrollment == nil
                    ? "Your authenticator codes stay on this device."
                    : "\(biometry) sign-in will be turned off on this device. Your authenticator codes stay here."
            )
        }
        .sheet(item: $backupCodes) { codes in
            BackupCodesView(codes: codes.values)
        }
    }

    @ViewBuilder
    private var biometricRow: some View {
        if let enrollment = model.enrollment {
            LabeledContent {
                Text("On")
                    .foregroundStyle(Theme.Palette.success)
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(biometry) Sign-In")
                        Text(enrollment.deviceName)
                            .font(.caption)
                            .foregroundStyle(Theme.Palette.textMuted)
                    }
                } icon: {
                    Image(systemName: model.capability.kind.symbolName)
                }
            }
        } else if model.capability.strongestProtection != nil {
            Button {
                Task {
                    await model.enableBiometricSignIn(
                        deviceName: ClientInfo.defaultDeviceName,
                        platform: ClientInfo.platform
                    )
                }
            } label: {
                Label("Turn On \(biometry) Sign-In", systemImage: model.capability.kind.symbolName)
            }
            .disabled(!isOnline)
        } else {
            Label("Biometric sign-in isn't available on this device", systemImage: "lock.slash")
                .foregroundStyle(Theme.Palette.textMuted)
        }
    }

    @ViewBuilder
    private var twoFactorRow: some View {
        if model.user?.mfaEnabled == true {
            LabeledContent {
                Text("On")
                    .foregroundStyle(Theme.Palette.success)
            } label: {
                Label("Two-Factor Authentication", systemImage: "lock.rotation")
            }
        } else {
            Button {
                Task {
                    if let codes = await model.enableTwoFactor() {
                        backupCodes = BackupCodes(values: codes)
                    }
                }
            } label: {
                Label("Turn On Two-Factor Authentication", systemImage: "lock.rotation")
            }
            .disabled(!isOnline)
        }
    }
}

private struct BackupCodes: Identifiable {
    let id = UUID()
    let values: [String]
}

private struct ProfileHeader: View {
    let user: ExprsnUser

    private var initials: String {
        let words = user.preferredName.split(whereSeparator: { $0 == " " || $0 == "@" || $0 == "." })
        return words.prefix(2).compactMap(\.first).map { String($0).uppercased() }.joined()
    }

    var body: some View {
        HStack(spacing: Theme.Spacing.md) {
            Circle()
                .fill(Theme.Palette.brandGradient)
                .frame(width: 56, height: 56)
                .overlay {
                    Text(initials)
                        .font(.system(.title3, design: .rounded).weight(.semibold))
                        .foregroundStyle(.white)
                }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(user.preferredName)
                    .font(.headline)
                Text(user.email)
                    .font(.subheadline)
                    .foregroundStyle(Theme.Palette.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if user.isAdmin {
                    Text("Administrator")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.Palette.secondary.opacity(0.16), in: Capsule())
                        .foregroundStyle(Theme.Palette.secondary)
                }
            }
        }
        .padding(.vertical, Theme.Spacing.xxs)
        .accessibilityElement(children: .combine)
    }
}

/// Shown once, right after two-factor is turned on. The server keeps only
/// hashes, so these cannot be shown again.
private struct BackupCodesView: View {
    @Environment(\.dismiss) private var dismiss
    let codes: [String]
    @State private var didCopy = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Theme.Spacing.lg) {
                    AuthHeader(
                        title: "Two-factor is on",
                        subtitle: "This device now generates your Exprsn codes. Save these backup codes somewhere safe. Each works once, and they won't be shown again.",
                        symbol: "checkmark.shield.fill"
                    )

                    LazyVGrid(
                        columns: [GridItem(.flexible()), GridItem(.flexible())],
                        spacing: Theme.Spacing.sm
                    ) {
                        ForEach(codes, id: \.self) { code in
                            Text(code)
                                .font(.system(.callout, design: .monospaced).weight(.medium))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, Theme.Spacing.xs)
                                .background(
                                    Theme.Palette.backgroundTertiary,
                                    in: RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous)
                                )
                        }
                    }

                    Button {
                        Clipboard.copy(codes.joined(separator: "\n"), sensitive: true)
                        didCopy = true
                    } label: {
                        Label(didCopy ? "Copied" : "Copy All", systemImage: didCopy ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(.exprsnLink)
                }
                .frame(maxWidth: Theme.formWidth)
                .padding(Theme.Spacing.lg)
                .frame(maxWidth: .infinity)
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .interactiveDismissDisabled()
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 540)
        #endif
    }
}
#endif
