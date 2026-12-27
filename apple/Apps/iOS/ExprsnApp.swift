import ExprsnCore
import ExprsnUI
import SwiftUI

/// Exprsn for iPhone and iPad.
@main
struct ExprsnApp: App {
    @State private var model: AppModel

    init() {
        let model = AppModel.live()
        // The phone owns the authenticator's accounts; the watch mirrors them.
        WatchLink.shared.activate()
        model.onAccountsChanged = { accounts in
            WatchLink.shared.publish(accounts)
        }
        _model = State(initialValue: model)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
        }
    }
}
