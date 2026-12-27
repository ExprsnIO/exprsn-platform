#if canImport(WatchConnectivity)
import Foundation
import WatchConnectivity

/// Mirrors the phone's authenticator accounts to the paired watch.
///
/// The phone is the source of truth: it publishes its full account list as the
/// WatchConnectivity application context, which the system delivers to the
/// watch the next time it can, keeping only the latest value. The watch stores
/// what it receives in its own Keychain and never sends anything back.
public final class WatchLink: NSObject, WCSessionDelegate, @unchecked Sendable {
    public static let shared = WatchLink()

    private static let contextKey = "accounts.v1"

    private let lock = NSLock()
    private var pending: [OTPAccount]?
    private var onReceive: (@Sendable ([OTPAccount]) -> Void)?

    public static var isSupported: Bool { WCSession.isSupported() }

    /// Starts the session. `onReceive` is called on the watch whenever the
    /// phone publishes a new list; it is never called on the phone.
    public func activate(onReceive: (@Sendable ([OTPAccount]) -> Void)? = nil) {
        guard WCSession.isSupported() else { return }
        lock.withLock { self.onReceive = onReceive }
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    /// Publishes the phone's accounts. Safe to call before the session is
    /// active; the latest list is sent once it is.
    public func publish(_ accounts: [OTPAccount]) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else {
            lock.withLock { pending = accounts }
            return
        }
        send(accounts, over: session)
    }

    private func send(_ accounts: [OTPAccount], over session: WCSession) {
        #if os(iOS)
        guard session.isPaired, session.isWatchAppInstalled else { return }
        #endif
        guard let data = try? JSONEncoder().encode(accounts) else { return }
        try? session.updateApplicationContext([Self.contextKey: data])
    }

    private func deliver(_ context: [String: Any]) {
        guard let data = context[Self.contextKey] as? Data,
              let accounts = try? JSONDecoder().decode([OTPAccount].self, from: data)
        else { return }
        lock.withLock { onReceive }?(accounts)
    }

    // MARK: WCSessionDelegate

    public func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: (any Error)?
    ) {
        guard activationState == .activated else { return }
        #if os(watchOS)
        // Pick up whatever the phone published while the watch app was closed.
        deliver(session.receivedApplicationContext)
        #endif
        if let accounts = lock.withLock({ () -> [OTPAccount]? in
            defer { pending = nil }
            return pending
        }) {
            send(accounts, over: session)
        }
    }

    public func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        deliver(applicationContext)
    }

    #if os(iOS)
    public func sessionDidBecomeInactive(_ session: WCSession) {}

    public func sessionDidDeactivate(_ session: WCSession) {
        // A different watch was paired; re-activate to talk to it.
        session.activate()
    }
    #endif
}
#endif
