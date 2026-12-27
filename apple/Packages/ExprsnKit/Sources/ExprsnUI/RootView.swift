#if !os(watchOS)
import ExprsnCore
import ExprsnDesign
import SwiftUI

/// The whole app: one screen per `AppModel.Phase`.
public struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    public init() {}

    public var body: some View {
        ZStack {
            Theme.Palette.backgroundSecondary.ignoresSafeArea()

            switch model.phase {
            case .signedOut:
                SignInView()
                    .transition(.opacity)
            case .mfaChallenge:
                MFAChallengeView()
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            case .offerEnrollment:
                EnrollDeviceView()
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            case .locked:
                LockedView()
                    .transition(.opacity)
            case .ready:
                MainView()
                    .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.3), value: model.phase)
        .tint(Theme.Palette.primary)
        #if os(iOS)
        .overlay {
            // Keep codes out of the app switcher's snapshot.
            if scenePhase != .active, model.phase == .ready {
                PrivacyCover()
            }
        }
        .onChange(of: scenePhase) { previous, phase in
            if phase == .background {
                model.didEnterBackground()
            } else if previous == .background {
                // Decide while the privacy cover is still up, so the codes
                // never flash on screen before the lock screen replaces them.
                model.willEnterForeground()
            }
        }
        #endif
    }
}

private struct PrivacyCover: View {
    var body: some View {
        ZStack {
            Theme.Palette.backgroundSecondary.ignoresSafeArea()
            BrandMark(size: 88)
        }
    }
}

/// The centered column every signed-out screen is built on. It scrolls, so the
/// keyboard and the largest Dynamic Type sizes never clip the form.
struct AuthScaffold<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: Theme.Spacing.lg) {
                    content
                }
                .frame(maxWidth: Theme.formWidth)
                .padding(.horizontal, Theme.Spacing.lg)
                .padding(.vertical, Theme.Spacing.xl)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        #if os(macOS)
        // Tall enough for the longest of these screens (device setup) to show
        // its last button without scrolling.
        .frame(minWidth: 460, minHeight: 680)
        #endif
    }
}

/// Title and supporting line under the brand mark.
struct AuthHeader: View {
    let title: String
    let subtitle: String?
    var symbol: String?

    var body: some View {
        VStack(spacing: Theme.Spacing.sm) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 52, weight: .light))
                    .foregroundStyle(Theme.Palette.primary)
                    .symbolRenderingMode(.hierarchical)
                    .frame(height: 72)
                    .accessibilityHidden(true)
            } else {
                BrandMark()
            }
            Text(title)
                .font(.title2.weight(.bold))
                .foregroundStyle(Theme.Palette.textPrimary)
                .multilineTextAlignment(.center)
                .padding(.top, Theme.Spacing.xs)
            if let subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(Theme.Palette.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The bordered text field used on the signed-out screens.
struct FieldChrome: ViewModifier {
    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(.body)
            .padding(.horizontal, Theme.Spacing.sm)
            .padding(.vertical, Theme.Spacing.sm)
            .background(
                Theme.Palette.surface,
                in: RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous)
                    .strokeBorder(Theme.Palette.border)
            }
    }
}

extension View {
    func fieldChrome() -> some View {
        modifier(FieldChrome())
    }

    /// An entry field for identifiers: no autocorrect, no capitalization.
    func literalInput() -> some View {
        autocorrectionDisabled()
        #if os(iOS)
            .textInputAutocapitalization(.never)
        #endif
    }
}

/// The label of a primary button, swapped for a spinner while working.
struct WorkingLabel: View {
    let title: String
    let isWorking: Bool

    var body: some View {
        ZStack {
            Text(title).opacity(isWorking ? 0 : 1)
            if isWorking {
                ProgressView()
                    .controlSize(.small)
                    .tint(Theme.Palette.onPrimary)
            }
        }
    }
}
#endif
