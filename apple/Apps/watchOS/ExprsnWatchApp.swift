import ExprsnCore
import ExprsnDesign
import Observation
import SwiftUI

/// Exprsn for Apple Watch: the authenticator's codes on your wrist.
///
/// The watch has no Face ID and does not sign in. It mirrors the accounts the
/// iPhone publishes and relies on the watch's own passcode and wrist detection
/// to keep them private.
@main
struct ExprsnWatchApp: App {
    @State private var model = WatchModel()

    var body: some Scene {
        WindowGroup {
            WatchCodesView()
                .environment(model)
                .tint(Theme.Palette.primary)
        }
    }
}

@MainActor
@Observable
final class WatchModel {
    private(set) var accounts: [OTPAccount] = []

    @ObservationIgnored
    private let vault = OTPVault(secrets: KeychainStore(service: "io.exprsn.authenticator.watch"))

    init() {
        accounts = (try? vault.accounts()) ?? []
        WatchLink.shared.activate { [weak self] accounts in
            Task { @MainActor in
                self?.receive(accounts)
            }
        }
    }

    private func receive(_ accounts: [OTPAccount]) {
        try? vault.replaceAll(with: accounts)
        self.accounts = accounts
    }
}

struct WatchCodesView: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        NavigationStack {
            Group {
                if model.accounts.isEmpty {
                    ScrollView {
                        VStack(spacing: Theme.Spacing.xs) {
                            Image(systemName: "iphone.and.arrow.forward")
                                .font(.title2)
                                .foregroundStyle(Theme.Palette.primary)
                                .accessibilityHidden(true)
                            Text("No Codes Yet")
                                .font(.headline)
                            Text("Unlock Exprsn on your iPhone to send your codes here.")
                                .font(.footnote)
                                .foregroundStyle(Theme.Palette.textMuted)
                                .multilineTextAlignment(.center)
                        }
                        .padding(.horizontal, Theme.Spacing.xs)
                    }
                } else {
                    List(model.accounts) { account in
                        CodeRow(account: account, compact: true)
                    }
                }
            }
            .navigationTitle("Codes")
        }
    }
}
