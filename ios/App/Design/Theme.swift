import SwiftUI

/// Freeman Nav's design system. Glass is only for controls that float over the map; content inside
/// a glass surface is never glass again. Corners are continuous and concentric: an inner shape's
/// radius is the outer radius minus the padding between them.
enum Theme {
    enum Space {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
    }

    enum Radius {
        /// Cards floating over the map, inset from the screen edge by `Space.m`.
        static let card: CGFloat = 32
        /// Rows and tiles inside a card (card radius minus its padding).
        static let inner: CGFloat = 32 - 16
        static let small: CGFloat = 10
    }

    /// Tap targets: Apple's minimum is 44 pt. Driving controls are bigger, for a glance and a thumb.
    static let minTarget: CGFloat = 44
    static let drivingTarget: CGFloat = 60

    /// Highway-sign green: the guidance banner and the primary action. Darker at night so it doesn't glare.
    static let signGreen = Color(light: Color(red: 0.0, green: 0.42, blue: 0.25), dark: Color(red: 0.0, green: 0.33, blue: 0.20))
    /// Text, icons and controls in the brand color. Brighter at night so it stays readable on dark glass.
    static let accent = Color(light: Color(red: 0.0, green: 0.42, blue: 0.25), dark: Color(red: 0.36, green: 0.86, blue: 0.56))
    /// The lane band under the banner.
    static let signGreenDeep = Color(light: Color(red: 0.0, green: 0.33, blue: 0.19), dark: Color(red: 0.0, green: 0.25, blue: 0.15))
    /// The route on the map: a strong blue that stays clear of parks, water and traffic colors.
    static let route = Color(light: Color(red: 0.05, green: 0.42, blue: 1.0), dark: Color(red: 0.25, green: 0.56, blue: 1.0))
    static let routeCasing = Color(light: Color(red: 0.02, green: 0.22, blue: 0.62), dark: Color(red: 0.02, green: 0.16, blue: 0.45))
    static let alternate = Color(light: Color(red: 0.55, green: 0.67, blue: 0.85), dark: Color(red: 0.36, green: 0.45, blue: 0.60))
    static let traveled = Color(light: Color(white: 0.55), dark: Color(white: 0.45))
}

extension Color {
    init(light: Color, dark: Color) {
        self.init(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light) })
    }
}

/// The card shape used everywhere over the map.
struct CardShape: Shape {
    var radius: CGFloat = Theme.Radius.card
    func path(in rect: CGRect) -> Path { RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect) }
}

// MARK: glass with fallbacks

/// Liquid Glass on iOS 26; a system material on iOS 17-25; an opaque surface when Reduce
/// Transparency is on (iOS 26's glass handles that setting itself).
struct GlassSurface<S: Shape>: ViewModifier {
    var shape: S
    var interactive = false
    var tint: Color?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.glassEffect(glass, in: shape)
        } else if reduceTransparency {
            content.background(tint ?? Color(uiColor: .secondarySystemBackground), in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
                .background(tint.map { AnyShapeStyle($0.opacity(0.25)) } ?? AnyShapeStyle(.clear), in: shape)
                .overlay(shape.stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
        }
    }

    @available(iOS 26, *)
    private var glass: Glass {
        var g = Glass.regular
        if let tint { g = g.tint(tint) }
        return interactive ? g.interactive() : g
    }
}

extension View {
    func glassSurface<S: Shape>(in shape: S, interactive: Bool = false, tint: Color? = nil) -> some View {
        modifier(GlassSurface(shape: shape, interactive: interactive, tint: tint))
    }

    func glassCard() -> some View { glassSurface(in: CardShape()) }

    /// Groups nearby glass shapes so they blend and morph together on iOS 26.
    @ViewBuilder func glassGroup(spacing: CGFloat = Theme.Space.s) -> some View {
        if #available(iOS 26, *) { GlassEffectContainer(spacing: spacing) { self } } else { self }
    }
}

/// Round floating map button (Recenter, Settings…): glass, 44 pt or larger, with a label for VoiceOver.
struct GlassIconButton: View {
    let symbol: String
    let label: String
    var size: CGFloat = Theme.minTarget + 4
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title3.weight(.semibold))
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .glassSurface(in: Circle(), interactive: true)
        .accessibilityLabel(label)
    }
}

/// The big primary action (Go, Done, Build): solid sign green, full width, at least 56 pt tall.
struct PrimaryButtonStyle: ButtonStyle {
    var tint: Color = Theme.signGreen
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.title3.weight(.bold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(tint.opacity(isEnabled ? 1 : 0.4), in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

/// Secondary action inside a card: a quiet filled capsule (never glass inside glass).
struct SecondaryButtonStyle: ButtonStyle {
    var tint: Color = .primary
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, Theme.Space.l)
            .frame(minHeight: Theme.minTarget)
            .background(Color.primary.opacity(configuration.isPressed ? 0.16 : 0.08), in: Capsule())
    }
}

extension ButtonStyle where Self == PrimaryButtonStyle {
    static var primary: PrimaryButtonStyle { PrimaryButtonStyle() }
    static func primary(_ tint: Color) -> PrimaryButtonStyle { PrimaryButtonStyle(tint: tint) }
}
extension ButtonStyle where Self == SecondaryButtonStyle {
    static var secondary: SecondaryButtonStyle { SecondaryButtonStyle() }
    static func secondary(_ tint: Color) -> SecondaryButtonStyle { SecondaryButtonStyle(tint: tint) }
}
