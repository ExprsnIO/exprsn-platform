import ExprsnCore
import SwiftUI

/// The Exprsn mark. A stand-in drawn in code until the real logo is supplied as
/// an asset; replacing this one view updates every screen.
public struct BrandMark: View {
    private let size: CGFloat

    public init(size: CGFloat = 72) {
        self.size = size
    }

    public var body: some View {
        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
            .fill(Theme.Palette.brandGradient)
            .frame(width: size, height: size)
            .overlay {
                Text("e")
                    .font(.system(size: size * 0.62, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .offset(y: -size * 0.03)
            }
            .shadow(color: Color(hex: 0x0066FF).opacity(0.25), radius: size * 0.16, y: size * 0.08)
            .accessibilityHidden(true)
    }
}

/// The solid, full-width call to action. One per screen.
public struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(Theme.Palette.onPrimary)
            .frame(maxWidth: .infinity, minHeight: 28)
            .padding(.vertical, Theme.Spacing.sm)
            .padding(.horizontal, Theme.Spacing.md)
            .background(
                Theme.Palette.primary,
                in: RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous)
            )
            .opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1) : 0.45)
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous))
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// A quiet text button for secondary actions.
public struct LinkButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Theme.Palette.primary)
            .padding(.vertical, Theme.Spacing.xs)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
    }
}

public extension ButtonStyle where Self == PrimaryButtonStyle {
    static var exprsnPrimary: PrimaryButtonStyle { PrimaryButtonStyle() }
}

public extension ButtonStyle where Self == LinkButtonStyle {
    static var exprsnLink: LinkButtonStyle { LinkButtonStyle() }
}

/// An inline message: an error, a warning, or a note.
public struct Banner: View {
    public enum Kind {
        case error, warning, info

        var color: Color {
            switch self {
            case .error: Theme.Palette.danger
            case .warning: Theme.Palette.warning
            case .info: Theme.Palette.primary
            }
        }

        var symbol: String {
            switch self {
            case .error: "exclamationmark.circle.fill"
            case .warning: "wifi.slash"
            case .info: "info.circle.fill"
            }
        }
    }

    private let kind: Kind
    private let message: String

    public init(_ message: String, kind: Kind = .error) {
        self.message = message
        self.kind = kind
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.xs) {
            Image(systemName: kind.symbol)
                .foregroundStyle(kind.color)
            Text(message)
                .font(.footnote)
                .foregroundStyle(Theme.Palette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(Theme.Spacing.sm)
        .background(
            kind.color.opacity(0.12),
            in: RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous)
        )
        .accessibilityElement(children: .combine)
    }
}

/// The ring that drains as a code approaches its rollover.
public struct CountdownRing: View {
    private let remaining: TimeInterval
    private let period: TimeInterval
    private let lineWidth: CGFloat

    public init(remaining: TimeInterval, period: Int, lineWidth: CGFloat = 3) {
        self.remaining = remaining
        self.period = TimeInterval(max(1, period))
        self.lineWidth = lineWidth
    }

    /// The last five seconds are flagged so nobody starts typing a dying code.
    private var isExpiring: Bool { remaining <= 5 }

    public var body: some View {
        ZStack {
            Circle()
                .stroke(Theme.Palette.border, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0, min(1, remaining / period)))
                .stroke(
                    isExpiring ? Theme.Palette.danger : Theme.Palette.primary,
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
            Text("\(Int(remaining.rounded(.up)))")
                .font(.system(.caption2, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(isExpiring ? Theme.Palette.danger : Theme.Palette.textSecondary)
        }
        .accessibilityLabel("\(Int(remaining.rounded(.up))) seconds left")
    }
}

/// One account's current code, ticking. Shared by every platform.
public struct CodeRow: View {
    private let account: OTPAccount
    private let compact: Bool

    public init(account: OTPAccount, compact: Bool = false) {
        self.account = account
        self.compact = compact
    }

    public var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let code = account.code(at: timeline.date)
            let remaining = account.secondsRemaining(at: timeline.date)

            HStack(spacing: Theme.Spacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.issuer.isEmpty ? account.accountName : account.issuer)
                        .font(compact ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
                        .foregroundStyle(Theme.Palette.textPrimary)
                        .lineLimit(1)
                    if !account.issuer.isEmpty, !compact {
                        Text(account.accountName)
                            .font(.caption)
                            .foregroundStyle(Theme.Palette.textMuted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Text(code.groupedForDisplay)
                        .font(.system(compact ? .title3 : .title, design: .monospaced).weight(.semibold))
                        .foregroundStyle(remaining <= 5 ? Theme.Palette.danger : Theme.Palette.primary)
                        .contentTransition(.numericText())
                        .animation(.default, value: code)
                }
                Spacer(minLength: Theme.Spacing.xs)
                CountdownRing(remaining: remaining, period: account.period)
                    .frame(width: compact ? 26 : 32, height: compact ? 26 : 32)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(account.issuer) \(account.accountName)")
            .accessibilityValue(
                "Code \(code.map(String.init).joined(separator: " ")), \(Int(remaining)) seconds left"
            )
        }
    }
}
