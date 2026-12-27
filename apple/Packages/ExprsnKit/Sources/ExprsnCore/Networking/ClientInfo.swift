import Foundation

#if canImport(UIKit) && !os(watchOS)
import UIKit
#endif

/// What this install reports about itself: the User-Agent the server records on
/// each session row, and the descriptive fields of a device credential.
public enum ClientInfo {
    public static var shortVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0"
    }

    public static var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
    }

    /// "0.1.0 (1)", for display.
    public static var appVersion: String {
        "\(shortVersion) (\(build))"
    }

    public static var osVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }

    @MainActor
    public static var platform: DevicePlatform {
        #if os(macOS)
        .macos
        #elseif os(watchOS)
        .watchos
        #elseif os(visionOS)
        .visionos
        #else
        UIDevice.current.userInterfaceIdiom == .pad ? .ipados : .ios
        #endif
    }

    /// Hardware identifier such as `iPhone17,1` or `Mac15,6`.
    public static var model: String {
        #if targetEnvironment(simulator)
        let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? "Simulator"
        return "\(simulated) (Simulator)"
        #else
        #if os(macOS)
        let key = "hw.model"
        #else
        let key = "hw.machine"
        #endif
        var size = 0
        sysctlbyname(key, nil, &size, nil, 0)
        guard size > 0 else { return "Unknown" }
        var buffer = [CChar](repeating: 0, count: size)
        sysctlbyname(key, &buffer, &size, nil, 0)
        return String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
        #endif
    }

    /// A sensible default name for this device's credential.
    @MainActor
    public static var defaultDeviceName: String {
        #if os(macOS)
        Host.current().localizedName ?? "Mac"
        #elseif os(watchOS)
        "Apple Watch"
        #else
        // Since iOS 16 this is the generic model name ("iPhone") unless the app
        // holds the user-assigned-device-name entitlement. The user can edit it.
        UIDevice.current.name
        #endif
    }

    static var userAgent: String {
        #if os(macOS)
        let system = "macOS"
        #elseif os(watchOS)
        let system = "watchOS"
        #elseif os(visionOS)
        let system = "visionOS"
        #else
        let system = "iOS"
        #endif
        return userAgent(version: shortVersion, build: build, system: system, osVersion: osVersion, model: model)
    }

    /// `Exprsn/0.1.0 (iOS 27.0.0; iPhone17,1; build 1)`. A single
    /// parenthesised group, which `ExprsnSession.clientName` relies on.
    static func userAgent(version: String, build: String, system: String, osVersion: String, model: String) -> String {
        let model = model.replacingOccurrences(of: "(", with: "").replacingOccurrences(of: ")", with: "")
        return "Exprsn/\(version) (\(system) \(osVersion); \(model); build \(build))"
    }
}
