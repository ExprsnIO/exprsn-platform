// swift-tools-version: 6.0
import PackageDescription

// ExprsnKit holds everything the Exprsn apps share. The app targets under
// apple/Apps are thin shells over these libraries:
//
//   ExprsnCore    no UI: API client, device key, keychain, TOTP, app state
//   ExprsnDesign  design tokens + small components, every platform incl. watchOS
//   ExprsnUI      the iOS / iPadOS / macOS screens
let package = Package(
    name: "ExprsnKit",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
        .watchOS(.v11),
    ],
    products: [
        .library(name: "ExprsnCore", targets: ["ExprsnCore"]),
        .library(name: "ExprsnDesign", targets: ["ExprsnDesign"]),
        .library(name: "ExprsnUI", targets: ["ExprsnUI"]),
    ],
    targets: [
        .target(name: "ExprsnCore"),
        .target(name: "ExprsnDesign", dependencies: ["ExprsnCore"]),
        .target(name: "ExprsnUI", dependencies: ["ExprsnCore", "ExprsnDesign"]),
        .testTarget(name: "ExprsnCoreTests", dependencies: ["ExprsnCore"]),
    ]
)
