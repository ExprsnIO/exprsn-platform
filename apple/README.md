# Exprsn for Apple platforms

Native Swift apps for iPhone, iPad, Mac, and Apple Watch. Today they sign in to
Exprsn with Face ID or Touch ID and act as the account's authenticator; they are
the foundation the rest of the Exprsn features will be built on.

Tickets: FEAT-103 (these apps), FEAT-104 (the auth endpoints they need).
Protocol: [`docs/adr/0006-device-bound-key-sign-in.md`](../docs/adr/0006-device-bound-key-sign-in.md).

## Requirements

- Xcode 27 (iOS 27, macOS 27, watchOS 27 SDKs). Deployment targets are iOS 18,
  macOS 15, watchOS 11.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`

## Getting started

```bash
cd apple
cp Config/Local.xcconfig.example Config/Local.xcconfig   # then set DEVELOPMENT_TEAM
xcodegen                                                  # writes Exprsn.xcodeproj
open Exprsn.xcodeproj
```

`Exprsn.xcodeproj` is generated and not checked in. `project.yml` is the source
of truth: change targets and build settings there, then re-run `xcodegen`.

If `xcodebuild` reports that it "requires Xcode", your command line tools are
selected instead of Xcode. Either run `sudo xcode-select -s /Applications/Xcode.app`
or prefix commands with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.

| Scheme | Builds |
|---|---|
| `Exprsn` | The iPhone and iPad app, with the watch app embedded |
| `ExprsnMac` | The Mac app: main window plus menu bar codes |
| `ExprsnWatch` | The watch app alone |

## Running against a local gateway

A debug build points at `https://localhost:8443`. Start the platform as usual
(`npm start` from the repo root, with `CA_BASE_URL=https://localhost:8443/ca`)
and run `npm run db:migrate` once so the `auth.device_credentials` table exists.

- **Simulator and Mac** reach the gateway on the loopback directly.
- **A real iPhone** cannot: `localhost` is the phone. Tap the server name under
  the Sign In button and enter an address the phone can reach. That address
  needs a certificate the phone trusts, because the self-signed exception below
  only covers loopback hosts.

The auth module limits sign-in attempts to 10 per 15 minutes per address, shared
by password and Face ID sign-in. When that limit is hit the app still opens the
authenticator, offline.

### Simulator notes

- **Build signed.** `CODE_SIGNING_ALLOWED=NO` produces an app the Keychain
  rejects ("A required entitlement isn't present"). A normal build is fine.
- **Enroll Face ID before launching the app.** In Device Hub, or:

  ```bash
  xcrun simctl spawn booted notifyutil -s com.apple.BiometricKit.enrollmentChanged 1
  xcrun simctl spawn booted notifyutil -p com.apple.BiometricKit.enrollmentChanged
  ```

  Then answer a prompt with a matching or non-matching face:

  ```bash
  xcrun simctl spawn booted notifyutil -p com.apple.BiometricKit_Sim.pearl.match
  xcrun simctl spawn booted notifyutil -p com.apple.BiometricKit_Sim.pearl.nomatch
  ```

- **The Simulator uses a software key.** It reports a Secure Enclave but
  rejects keys that carry a biometric access control, so `DeviceKeyStore` falls
  back to a Keychain-stored key there and enrolls it as `hardwareBacked: false`.
  The Secure Enclave path only runs on real hardware.

## Tests

```bash
cd apple/Packages/ExprsnKit
swift test
```

The suite needs no device, simulator, or server. It drives the whole sign-in
flow against `FakeServer`, an in-memory implementation of the ADR-0006 contract
that verifies real ECDSA signatures, with `FakeAuthorizer` standing in for the
biometric prompt.

## Layout

```
apple/
  project.yml                 XcodeGen spec
  Config/                     build settings; Local.xcconfig holds your team id
  Apps/
    iOS/ macOS/ watchOS/      thin app shells: entry point, icon, Info.plist
    Shared/                   the accent color
  Packages/ExprsnKit/
    Sources/ExprsnCore/       no UI: API client, device key, Keychain, TOTP, AppModel
    Sources/ExprsnDesign/     design tokens and small components, every platform
    Sources/ExprsnUI/         the iPhone, iPad, and Mac screens
  scripts/make-icons.swift    renders the placeholder icon
```

All behavior lives in `AppModel` (`ExprsnCore/App`). The views are a function of
it and hold no logic, which is why the flows can be tested without a UI.

New Exprsn features should follow the same split: an API type and any state in
`ExprsnCore`, screens in `ExprsnUI`, and tokens from `ExprsnDesign`.

## How sign-in works

1. **First time on a device:** email and password, plus a code if the account
   has two-factor on.
2. **Turn on Face ID:** the device generates a P-256 key pair, in the Secure
   Enclave where there is one, and registers the public key with the server.
   The private key can only sign after Face ID or Touch ID succeeds.
3. **Every time after:** the app asks the server for a challenge, signs it with
   one biometric prompt, and receives the same `{ user, token }` a password
   sign-in returns.

The app locks after 60 seconds in the background, and on **Lock Now**. Locking
ends the server session. The lock screen prompts on its own after a launch or a
return from the background, but not after Lock Now, where the owner's face would
unlock it again immediately.

## Security properties

- **Nothing that can sign in is stored on disk.** The bearer token and session
  cookie are held in memory (`URLSessionConfiguration.ephemeral`). The Keychain
  holds the device key, which is useless without the biometric, and the
  authenticator's secrets.
- **Keychain items never leave the device.** They are
  `WhenUnlockedThisDeviceOnly` and not synchronized to iCloud.
- **Changing the enrolled biometrics invalidates the key**
  (`biometryCurrentSet`), so someone who learns the passcode cannot add their
  own face and sign in.
- **TLS trust is the system's.** The one exception accepts an untrusted
  certificate from `localhost`, `127.0.0.1`, or `::1`, and is compiled only into
  debug builds: `ServerTrustPolicy.allowUntrustedLoopback` does not exist in a
  release build.
- **Copied codes stay local.** On iOS they skip Universal Clipboard and expire
  after a minute; on the Mac they carry the marker clipboard managers honor.

### Known limits

- **The watch holds the authenticator's secrets.** The phone mirrors its
  accounts to the watch over WatchConnectivity, and the watch stores them in its
  own Keychain. The watch has no biometric gate of its own; it relies on its
  passcode and wrist detection. A watch with no passcode exposes the codes.
- **Signing out while offline cannot revoke the credential on the server.** The
  private key is deleted, so the credential can never be used again, but it
  stays listed until it is revoked from another device.
- **`hardwareBacked` and `protection` are self-reported.** The server cannot
  verify them without App Attest, which is not implemented.

## Not done yet

- The logo is a placeholder drawn in code (`BrandMark`, `scripts/make-icons.swift`).
- There is no UI for trusting a private certificate authority, so a real device
  can only reach servers with a publicly trusted certificate.
- The release server address (`AppModel.defaultServerURL`) is a guess:
  `https://exprsn.io`.
- No CI job builds or tests `apple/`.
- Authenticator accounts cannot be renamed or reordered.
