import ExprsnCore
import ExprsnDesign
import ExprsnUI
import SwiftUI

/// Exprsn for Mac: the main window, plus the codes in the menu bar.
@main
struct ExprsnMacApp: App {
    @State private var model = AppModel.live()

    var body: some Scene {
        Window("Exprsn", id: WindowID.main) {
            RootView()
                .environment(model)
        }
        .defaultSize(width: 820, height: 700)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .appSettings) {
                Button("Lock") { model.lock() }
                    .keyboardShortcut("l", modifiers: [.command, .shift])
                    .disabled(model.phase != .ready)
            }
        }

        MenuBarExtra("Exprsn", systemImage: "key.fill") {
            MenuBarCodes()
                .environment(model)
        }
        .menuBarExtraStyle(.window)
    }
}

enum WindowID {
    static let main = "main"
}

/// The menu bar popover: click a code to copy it.
private struct MenuBarCodes: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var copiedID: OTPAccount.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.phase == .ready, !model.accounts.isEmpty {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(model.accounts) { account in
                            Button {
                                copy(account)
                            } label: {
                                CodeRow(account: account, compact: true)
                                    .padding(.horizontal, Theme.Spacing.sm)
                                    .padding(.vertical, Theme.Spacing.xs)
                                    .background(
                                        copiedID == account.id
                                            ? Theme.Palette.success.opacity(0.14)
                                            : Color.clear
                                    )
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Copy code")
                            Divider()
                        }
                    }
                }
                .frame(maxHeight: 320)
            } else {
                VStack(spacing: Theme.Spacing.xs) {
                    Image(systemName: model.phase == .ready ? "key" : "lock.fill")
                        .font(.title2)
                        .foregroundStyle(Theme.Palette.textMuted)
                    Text(model.phase == .ready ? "No codes yet" : "Exprsn is locked")
                        .font(.subheadline.weight(.medium))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Theme.Spacing.lg)
                Divider()
            }

            HStack {
                Button("Open Exprsn") {
                    openWindow(id: WindowID.main)
                    NSApplication.shared.activate()
                }
                Spacer()
                if model.phase == .ready {
                    Button("Lock") { model.lock() }
                }
                Button("Quit") { NSApplication.shared.terminate(nil) }
            }
            .buttonStyle(.borderless)
            .font(.footnote)
            .padding(Theme.Spacing.sm)
        }
        .frame(width: 280)
    }

    private func copy(_ account: OTPAccount) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(account.code(at: .now), forType: .string)
        // Ask clipboard managers not to keep it (nspasteboard.org convention).
        pasteboard.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))

        copiedID = account.id
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            if copiedID == account.id { copiedID = nil }
        }
    }
}
