import Foundation

/// How the app decides whether to trust a server's TLS certificate.
public enum ServerTrustPolicy: Sendable, Equatable {
    /// The operating system's trust store. The only policy a release build uses.
    case system

    #if DEBUG
    /// System trust, except that loopback hosts may present a certificate the
    /// system doesn't trust. Exists only so a debug build can reach the dev
    /// gateway's self-signed certificate on `https://localhost:8443`. This case
    /// does not exist in release builds, so it cannot be selected by mistake.
    case allowUntrustedLoopback
    #endif

    /// The policy a fresh install starts with.
    public static var `default`: ServerTrustPolicy {
        #if DEBUG
        .allowUntrustedLoopback
        #else
        .system
        #endif
    }

    static let loopbackHosts: Set<String> = ["localhost", "127.0.0.1", "::1"]

    /// Whether this policy overrides system trust for `host`.
    func bypassesSystemTrust(for host: String) -> Bool {
        switch self {
        case .system:
            return false
        #if DEBUG
        case .allowUntrustedLoopback:
            return Self.loopbackHosts.contains(host.lowercased())
        #endif
        }
    }
}

/// Applies a `ServerTrustPolicy` to a `URLSession`.
final class ServerTrustDelegate: NSObject, URLSessionDelegate, Sendable {
    let policy: ServerTrustPolicy

    init(policy: ServerTrustPolicy) {
        self.policy = policy
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = space.serverTrust,
              policy.bypassesSystemTrust(for: space.host)
        else {
            return (.performDefaultHandling, nil)
        }
        return (.useCredential, URLCredential(trust: trust))
    }
}
