#if !os(watchOS)
import ExprsnCore
import ExprsnDesign
import SwiftUI
import UniformTypeIdentifiers

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The authenticator: every account's current code.
struct AuthenticatorView: View {
    @Environment(AppModel.self) private var model

    @State private var isAdding = false
    @State private var accountToRemove: OTPAccount?
    @State private var copiedID: OTPAccount.ID?

    var body: some View {
        Group {
            if model.accounts.isEmpty {
                ContentUnavailableView {
                    Label("No Codes Yet", systemImage: "key.fill")
                } description: {
                    Text("Add an account to generate its sign-in codes here.")
                } actions: {
                    Button("Add Account") { isAdding = true }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                list
            }
        }
        .navigationTitle("Codes")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add Account", systemImage: "plus") { isAdding = true }
            }
        }
        .sheet(isPresented: $isAdding) {
            AddAccountView()
        }
    }

    private var list: some View {
        List {
            ForEach(model.accounts) { account in
                Button {
                    copy(account)
                } label: {
                    CodeRow(account: account)
                        .overlay(alignment: .topTrailing) {
                            if copiedID == account.id {
                                Text("Copied")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Theme.Palette.success.opacity(0.16), in: Capsule())
                                    .foregroundStyle(Theme.Palette.success)
                                    .offset(x: -44)
                                    .transition(.opacity)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Copies the code")
                .swipeActions {
                    Button("Remove", role: .destructive) { accountToRemove = account }
                }
                .contextMenu {
                    Button("Copy Code", systemImage: "doc.on.doc") { copy(account) }
                    Button("Remove…", systemImage: "trash", role: .destructive) { accountToRemove = account }
                }
            }
        }
        .confirmationDialog(
            "Remove \(accountToRemove?.issuer ?? "this account")?",
            isPresented: Binding(
                get: { accountToRemove != nil },
                set: { if !$0 { accountToRemove = nil } }
            ),
            titleVisibility: .visible,
            presenting: accountToRemove
        ) { account in
            Button("Remove", role: .destructive) { model.removeAccount(id: account.id) }
        } message: { _ in
            Text("This doesn't turn off two-factor for the account. Without these codes you could be locked out of it.")
        }
    }

    private func copy(_ account: OTPAccount) {
        Clipboard.copy(account.code(at: .now), sensitive: true)
        withAnimation { copiedID = account.id }
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if copiedID == account.id {
                withAnimation { copiedID = nil }
            }
        }
    }
}

enum Clipboard {
    /// Copies text. Sensitive text stays off Universal Clipboard and, on iOS,
    /// expires from the pasteboard after a minute.
    @MainActor
    static func copy(_ text: String, sensitive: Bool = false) {
        #if canImport(UIKit)
        var options: [UIPasteboard.OptionsKey: Any] = [:]
        if sensitive {
            options[.localOnly] = true
            options[.expirationDate] = Date.now.addingTimeInterval(60)
        }
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]], options: options)
        #elseif canImport(AppKit)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        if sensitive {
            // The nspasteboard.org convention clipboard managers honor.
            pasteboard.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        }
        #endif
    }

    @MainActor
    static var string: String? {
        #if canImport(UIKit)
        UIPasteboard.general.string
        #elseif canImport(AppKit)
        NSPasteboard.general.string(forType: .string)
        #endif
    }
}

/// Adds an account by QR code, setup link, or typed-in key.
struct AddAccountView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var issuer = ""
    @State private var accountName = ""
    @State private var secret = ""
    @State private var link = ""
    @State private var problem: String?
    @State private var isScanning = false

    private var decodedSecret: Data? { Base32.decode(secret) }

    private var canAdd: Bool {
        !accountName.trimmingCharacters(in: .whitespaces).isEmpty && decodedSecret != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                if let problem {
                    Banner(problem)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }

                #if os(iOS)
                if QRScannerView.isSupported {
                    SwiftUI.Section {
                        Button {
                            isScanning = true
                        } label: {
                            Label("Scan QR Code", systemImage: "qrcode.viewfinder")
                        }
                    }
                }
                #endif

                SwiftUI.Section {
                    TextField("otpauth://…", text: $link)
                        .literalInput()
                    Button("Paste From Clipboard", systemImage: "doc.on.clipboard") {
                        if let pasted = Clipboard.string {
                            link = pasted
                            add(link: pasted)
                        }
                    }
                } header: {
                    Text("Setup Link")
                } footer: {
                    Text("The link behind the QR code, if the site shows one.")
                }

                SwiftUI.Section {
                    TextField("Service", text: $issuer, prompt: Text("Exprsn"))
                        .autocorrectionDisabled()
                    TextField("Account", text: $accountName, prompt: Text("you@example.com"))
                        .literalInput()
                    TextField("Secret Key", text: $secret, prompt: Text("JBSW Y3DP EHPK 3PXP"))
                        .literalInput()
                        .font(.body.monospaced())
                } header: {
                    Text("Or Enter Details")
                } footer: {
                    if !secret.isEmpty, decodedSecret == nil {
                        Text("Secret keys use the letters A–Z and the digits 2–7.")
                            .foregroundStyle(Theme.Palette.danger)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Add Account")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { addManually() }
                        .disabled(!canAdd && link.isEmpty)
                }
            }
            #if os(iOS)
            .fullScreenCover(isPresented: $isScanning) {
                QRScannerSheet { scanned in
                    isScanning = false
                    add(link: scanned)
                }
            }
            #endif
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 460)
        #endif
    }

    private func add(link: String) {
        if model.addAccount(fromURL: link) {
            dismiss()
        } else {
            problem = model.errorMessage
        }
    }

    private func addManually() {
        guard canAdd, let decodedSecret else {
            add(link: link)
            return
        }
        model.addAccount(OTPAccount(
            issuer: issuer.trimmingCharacters(in: .whitespaces),
            accountName: accountName.trimmingCharacters(in: .whitespaces),
            secret: decodedSecret
        ))
        dismiss()
    }
}
#endif
