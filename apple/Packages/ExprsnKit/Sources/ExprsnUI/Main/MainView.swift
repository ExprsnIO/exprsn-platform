#if !os(watchOS)
import ExprsnCore
import ExprsnDesign
import SwiftUI

/// The signed-in app. A tab bar on iPhone, a sidebar on iPad and Mac.
struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: Section = .codes

    enum Section: Hashable {
        case codes, security, account
    }

    var body: some View {
        TabView(selection: $selection) {
            Tab("Codes", systemImage: "key.fill", value: Section.codes) {
                NavigationStack { AuthenticatorView() }
            }
            Tab("Security", systemImage: "lock.shield.fill", value: Section.security) {
                NavigationStack { SecurityView() }
            }
            Tab("Account", systemImage: "person.crop.circle.fill", value: Section.account) {
                NavigationStack { AccountView() }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .safeAreaInset(edge: .top, spacing: 0) {
            if model.connection == .offline {
                OfflineBar()
            }
        }
        #if os(macOS)
        .frame(minWidth: 640, minHeight: 480)
        #endif
    }
}

/// Shown while the vault is open but the server was not reached.
private struct OfflineBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: Theme.Spacing.xs) {
            Image(systemName: "wifi.slash")
                .accessibilityHidden(true)
            Text("Offline. Your codes still work.")
                .lineLimit(2)
            Spacer(minLength: Theme.Spacing.xs)
            Button("Reconnect") { model.reconnect() }
                .font(.footnote.weight(.semibold))
                .buttonStyle(.plain)
                .foregroundStyle(Theme.Palette.primary)
        }
        .font(.footnote)
        .foregroundStyle(Theme.Palette.textPrimary)
        .padding(.horizontal, Theme.Spacing.md)
        .padding(.vertical, Theme.Spacing.xs)
        .background(Theme.Palette.warning.opacity(0.18))
        .background(.bar)
    }
}

/// Devices that can sign in as this account, and where it is signed in now.
struct SecurityView: View {
    @Environment(AppModel.self) private var model
    @State private var deviceToRevoke: DeviceCredential?
    @State private var sessionToRevoke: ExprsnSession?

    var body: some View {
        Group {
            if model.connection == .offline {
                ContentUnavailableView(
                    "You're Offline",
                    systemImage: "wifi.slash",
                    description: Text("Reconnect to see your devices and sessions.")
                )
            } else {
                list
            }
        }
        .navigationTitle("Security")
        .task { await model.refreshSecurityOverview() }
    }

    private var list: some View {
        List {
            if let message = model.errorMessage {
                Banner(message)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }

            SwiftUI.Section {
                if model.devices.isEmpty {
                    Text(model.isWorking ? "Loading…" : "No devices are set up for biometric sign-in.")
                        .foregroundStyle(Theme.Palette.textMuted)
                }
                ForEach(model.devices) { device in
                    DeviceRow(device: device, isThisDevice: model.isThisDevice(device))
                        .swipeActions {
                            Button("Revoke", role: .destructive) { deviceToRevoke = device }
                        }
                        .contextMenu {
                            Button("Revoke…", role: .destructive) { deviceToRevoke = device }
                        }
                }
            } header: {
                Text("Devices")
            } footer: {
                Text("These devices can sign in to your account with Face ID or Touch ID.")
            }

            SwiftUI.Section("Active Sessions") {
                if model.sessions.isEmpty {
                    Text(model.isWorking ? "Loading…" : "No active sessions.")
                        .foregroundStyle(Theme.Palette.textMuted)
                }
                ForEach(model.sessions) { session in
                    SessionRow(session: session)
                        .swipeActions {
                            if session.isCurrent != true {
                                Button("End", role: .destructive) { sessionToRevoke = session }
                            }
                        }
                        .contextMenu {
                            if session.isCurrent != true {
                                Button("End Session…", role: .destructive) { sessionToRevoke = session }
                            }
                        }
                }
            }
        }
        .refreshable { await model.refreshSecurityOverview() }
        .confirmationDialog(
            "Revoke \(deviceToRevoke?.name ?? "this device")?",
            isPresented: Binding(
                get: { deviceToRevoke != nil },
                set: { if !$0 { deviceToRevoke = nil } }
            ),
            titleVisibility: .visible,
            presenting: deviceToRevoke
        ) { device in
            Button("Revoke", role: .destructive) {
                Task { await model.revokeDevice(id: device.id) }
            }
        } message: { device in
            Text(
                model.isThisDevice(device)
                    ? "Biometric sign-in will be turned off on this device. You'll need your password next time."
                    : "It won't be able to sign in with biometrics again until it is set up with your password."
            )
        }
        .confirmationDialog(
            "End this session?",
            isPresented: Binding(
                get: { sessionToRevoke != nil },
                set: { if !$0 { sessionToRevoke = nil } }
            ),
            titleVisibility: .visible,
            presenting: sessionToRevoke
        ) { session in
            Button("End Session", role: .destructive) {
                Task { await model.revokeSession(id: session.id) }
            }
        } message: { _ in
            Text("That browser or device will be signed out.")
        }
    }
}

private struct DeviceRow: View {
    let device: DeviceCredential
    let isThisDevice: Bool

    private var symbol: String {
        switch device.platform {
        case "macos": "laptopcomputer"
        case "ipados": "ipad"
        case "watchos": "applewatch"
        case "visionos": "visionpro"
        default: "iphone"
        }
    }

    private var detail: String {
        var parts: [String] = []
        if let model = device.model { parts.append(model) }
        if let used = device.lastUsedAt {
            parts.append("Used \(used.formatted(.relative(presentation: .named)))")
        } else if let created = device.createdAt {
            parts.append("Added \(created.formatted(.relative(presentation: .named)))")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: Theme.Spacing.sm) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(Theme.Palette.primary)
                .frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Theme.Spacing.xs) {
                    Text(device.name)
                        .font(.body.weight(.medium))
                    if isThisDevice {
                        Text("This Device")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Theme.Palette.primary.opacity(0.14), in: Capsule())
                            .foregroundStyle(Theme.Palette.primary)
                    }
                }
                if !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(Theme.Palette.textMuted)
                }
            }
            Spacer(minLength: 0)
            if device.hardwareBacked == true {
                Image(systemName: "cpu")
                    .font(.footnote)
                    .foregroundStyle(Theme.Palette.success)
                    .help("Key stored in the Secure Enclave")
                    .accessibilityLabel("Hardware-backed key")
            }
        }
        .padding(.vertical, 2)
    }
}

private struct SessionRow: View {
    let session: ExprsnSession

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: Theme.Spacing.xs) {
                Text(session.clientName)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                if session.isCurrent == true {
                    Text("Current")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.Palette.success.opacity(0.16), in: Capsule())
                        .foregroundStyle(Theme.Palette.success)
                }
            }
            Text(
                [
                    session.ipAddress,
                    session.lastActivityAt.map { "Active \($0.formatted(.relative(presentation: .named)))" },
                ]
                .compactMap { $0 }
                .joined(separator: " · ")
            )
            .font(.caption)
            .foregroundStyle(Theme.Palette.textMuted)
        }
        .padding(.vertical, 2)
    }
}
#endif
