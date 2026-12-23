import SwiftUI

extension AnimalGroup {
    /// iOS system colors, so the palette adapts to dark mode and increased contrast.
    var color: Color {
        switch self {
        case .mammal: .orange
        case .bird: .blue
        case .reptile: .green
        case .amphibian: .teal
        case .fish: .indigo
        case .insect: .yellow
        case .marineInvertebrate: .pink
        }
    }

    /// For a label or symbol drawn on top of `color`: white, except on yellow, where white
    /// can hardly be read.
    var onColor: Color { self == .insect ? .black : .white }

    /// The group's colour for text on the page: in light mode a deeper shade of the same hue,
    /// since system yellow, orange, green and teal can hardly be read as text on white (the
    /// insects' yellow was about 1.5:1). Dark mode keeps `color` as it is. Fills keep `color`.
    var textColor: Color {
        let deepen: CGFloat = switch self {
        case .insect: 0.45
        case .mammal, .reptile: 0.35
        case .amphibian: 0.3
        default: 0
        }
        return color.deepenedInLightMode(by: deepen)
    }

    /// Two tones used for placeholder art while a photo loads.
    var gradient: [Color] {
        [color.blended(with: .black, by: 0.25), color.blended(with: .black, by: 0.5)]
    }
}

extension ConservationStatus {
    var color: Color {
        switch self {
        case .LC: .green
        case .NT: .mint
        case .VU: .yellow
        case .EN: .orange
        case .CR: .red
        case .EW: .purple
        case .EX: Color(.systemGray)
        case .DD, .NE: Color(.systemGray2)
        }
    }

    /// The category's colour for text on a light background: in light mode a deeper shade of
    /// the same hue, since system yellow, mint and green can hardly be read as text there
    /// (Vulnerable in yellow was about 1.4:1). Dark mode keeps `color` as it is.
    var textColor: Color {
        let deepen: CGFloat = switch self {
        case .VU: 0.45
        case .NT: 0.4
        case .LC, .EN: 0.35
        default: 0
        }
        return color.deepenedInLightMode(by: deepen)
    }

    /// For a label drawn on top of `color`: white, except on yellow, where white can hardly be
    /// read (the same rule as `AnimalGroup.onColor`).
    var onColor: Color { self == .VU ? .black : .white }
}

extension Color {
    /// In light mode, the same hue made darker by `deepen` (0...1), for text on a light
    /// background; in dark mode, unchanged.
    func deepenedInLightMode(by deepen: CGFloat) -> Color {
        guard deepen > 0 else { return self }
        let base = UIColor(self)
        return Color(UIColor { traits in
            let resolved = base.resolvedColor(with: traits)
            guard traits.userInterfaceStyle != .dark else { return resolved }
            var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
            resolved.getRed(&r, green: &g, blue: &b, alpha: &a)
            return UIColor(red: r * (1 - deepen), green: g * (1 - deepen), blue: b * (1 - deepen), alpha: a)
        })
    }

    /// Blend toward another color (works on iOS 17, unlike `mix(with:by:)`).
    func blended(with other: Color, by amount: Double) -> Color {
        let a = UIColor(self), b = UIColor(other)
        var (r1, g1, b1, a1): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        var (r2, g2, b2, a2): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        a.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        b.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        let t = CGFloat(amount)
        return Color(red: r1 + (r2 - r1) * t, green: g1 + (g2 - g1) * t,
                     blue: b1 + (b2 - b1) * t, opacity: a1 + (a2 - a1) * t)
    }

    /// Near-black surfaces for the onboarding and unlock card.
    static let faunaInk = Color(white: 0.06)
    static let faunaForest = Color(white: 0.12)
    /// The app's green: close to iOS system green, a touch calmer.
    static let faunaMoss = Color(red: 0.20, green: 0.68, blue: 0.37)
    static let faunaGold = Color(red: 0.96, green: 0.78, blue: 0.42)
}

enum FaunaFont {
    /// A fixed size: for decoration (the logo, big numerals), which shouldn't grow with text.
    static func display(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }
    /// The same face following the reader's text size: for anything that carries content.
    /// At the default setting .largeTitle is 34 pt, .title 28, .title2 22, .title3 20.
    static func display(_ style: Font.TextStyle, weight: Font.Weight = .bold) -> Font {
        .system(style, design: .serif, weight: weight)
    }
    static let eyebrow = Font.system(.caption, design: .rounded).weight(.bold)
    static let body = Font.system(.body, design: .serif)
    static let lede = Font.system(.title3, design: .serif)
}

/// Keeps words whole. A word wider than its line is broken in the middle ("Hippopotamu/s"), so
/// where large text or a narrow screen leaves too little room for one, the text is drawn a little
/// smaller or laid out another way. Measured with the fonts the screen uses, bold when Bold Text is on.
enum WholeWords {
    /// A text style's point size at the reader's text size.
    static func pointSize(_ style: UIFont.TextStyle, at textSize: DynamicTypeSize) -> CGFloat {
        UIFont.preferredFont(forTextStyle: style, compatibleWith:
            UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(textSize))).pointSize
    }

    static func font(_ size: CGFloat, _ weight: UIFont.Weight, _ design: UIFontDescriptor.SystemDesign = .default) -> UIFont {
        let plain = UIFont.systemFont(ofSize: size, weight: weight)
        guard design != .default else { return plain }
        return plain.fontDescriptor.withDesign(design).map { UIFont(descriptor: $0, size: size) } ?? plain
    }

    /// The width of the longest word. Lines break after spaces, hyphens and dashes, so each piece
    /// between them has to fit on a line of its own.
    static func widest(_ texts: [String], font: UIFont, kern: CGFloat = 0) -> CGFloat {
        var attributes: [NSAttributedString.Key: Any] = [.font: font]
        // Set only when asked for: a kern of 0 turns the font's own kerning off.
        if kern != 0 { attributes[.kern] = kern }
        return texts
            .flatMap { $0.replacingOccurrences(of: "-", with: "- ").replacingOccurrences(of: "–", with: "– ").split(separator: " ") }
            .map { (String($0) as NSString).size(withAttributes: attributes).width }
            .max() ?? 0
    }

    /// The size to draw texts at so that every word fits the room, or nil when they fit at full size.
    static func size(_ texts: [String], full: CGFloat, room: CGFloat, kern: CGFloat = 0,
                     font: (CGFloat) -> UIFont) -> CGFloat? {
        let width = widest(texts, font: font(full), kern: kern)
        guard room > 0, width > room else { return nil }
        // Scaled down with a point of slack, then a point at a time while still too wide: letters
        // are drawn and spaced a little wider at smaller sizes.
        var size = max(11, floor(full * (room - 1) / width))
        while size > 11, widest(texts, font: font(size), kern: kern) > room { size -= 1 }
        return size
    }
}

/// The display face at an exact size that still follows the reader's text size: it is `size`
/// points at the default setting and grows or shrinks from there along with `style`.
private struct ScaledDisplayFont: ViewModifier {
    @ScaledMetric private var size: CGFloat
    private let weight: Font.Weight

    init(size: CGFloat, weight: Font.Weight, relativeTo style: Font.TextStyle) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: style)
        self.weight = weight
    }

    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: weight, design: .serif))
    }
}

extension View {
    /// Use in place of `.font(FaunaFont.display(size))` for text that carries content, so the
    /// design is unchanged at the default text size but larger settings are respected.
    func displayFont(_ size: CGFloat, weight: Font.Weight = .bold,
                     relativeTo style: Font.TextStyle = .title) -> some View {
        modifier(ScaledDisplayFont(size: size, weight: weight, relativeTo: style))
    }
}

/// Uppercase, tracked label used above headings.
struct Eyebrow: View {
    let text: String
    var color: Color = .secondary
    init(_ text: String, color: Color = .secondary) {
        self.text = text
        self.color = color
    }
    var body: some View {
        Text(text.uppercased())
            .font(FaunaFont.eyebrow)
            .tracking(1.4)
            .foregroundStyle(color)
    }
}

/// Gentle press-down scale for tappable cards.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// The big, pill-shaped primary action.
struct ProminentPillStyle: ButtonStyle {
    var tint: Color = .accentColor
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.headline, design: .rounded))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 17)
            .background(
                Capsule().fill(tint)
            )
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

enum Haptics {
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func error() { UINotificationFeedbackGenerator().notificationOccurred(.error) }
    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func select() { UISelectionFeedbackGenerator().selectionChanged() }
}
