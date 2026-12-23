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
    var onColor: Color { self == .insect ? .black : .onSystemColor }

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
    var onColor: Color { self == .VU ? .black : .onSystemColor }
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

    /// For a label on a system colour: white, except in dark mode with Increase Contrast on, which
    /// makes those colours too pale for it.
    static let onSystemColor = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark && traits.accessibilityContrast == .high ? .black : .white
    })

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

    static func font(_ size: CGFloat, _ weight: UIFont.Weight, _ design: UIFontDescriptor.SystemDesign = .default,
                     italic: Bool = false) -> UIFont {
        let plain = UIFont.systemFont(ofSize: size, weight: weight)
        var drawn = plain.fontDescriptor
        if design != .default, let designed = drawn.withDesign(design) { drawn = designed }
        if italic, let slanted = drawn.withSymbolicTraits(drawn.symbolicTraits.union(.traitItalic)) { drawn = slanted }
        return design == .default && !italic ? plain : UIFont(descriptor: drawn, size: size)
    }

    /// The weight to measure a SwiftUI weight with. Bold Text draws text heavier: measured a step
    /// heavier than that, it fits either way.
    static func measuring(_ weight: Font.Weight, bold: Bool) -> UIFont.Weight {
        if weight == .bold { return bold ? .heavy : .bold }
        if bold { return .bold }
        if weight == .semibold { return .semibold }
        return weight == .medium ? .medium : .regular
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

    /// For running text: draws each word that is wider than the room a little smaller and leaves the
    /// rest as it is. Such a word fills its line, so it never sits beside full-size ones. One that would
    /// need less than 45% of the size (a web address) stays as it is and wraps.
    static func shrinkWideWords(in text: inout AttributedString, full: CGFloat, room: CGFloat, weight: Font.Weight = .regular,
                                design: Font.Design = .default, bold: Bool) {
        guard room > 0 else { return }
        let system: UIFontDescriptor.SystemDesign = design == .serif ? .serif : .default
        func measure(_ size: CGFloat) -> UIFont { font(size, measuring(weight, bold: bold), system) }
        let standard = measure(full)
        let pieces = String(text.characters).replacingOccurrences(of: "-", with: "- ").replacingOccurrences(of: "–", with: "– ")
        // Letters average less than the text size in width, so only a word long enough to pass the room
        // at that width is measured.
        let parts: [Substring] = pieces.split { $0.isWhitespace }
        let words = Set(parts.filter { CGFloat($0.count) * full > room }.map { String($0) })
        // Shortest first: a word found inside a longer one ("conservation" in "conservationists") then
        // takes the longer one's size.
        for word in words.sorted(by: { $0.count < $1.count }) where widest([word], font: standard) > room {
            guard let smaller = size([word], full: full, room: room, font: measure), smaller >= full * 0.45 else { continue }
            var start = text.startIndex
            while start < text.endIndex, let found = text[start...].range(of: word) {
                text[found].font = Font.system(size: smaller, weight: weight, design: design)
                start = found.upperBound
            }
        }
    }
}

/// Text that keeps its words whole at accessibility sizes, where a long one can be wider than the
/// line. At every other size it is a plain `Text` in `font`.
struct WholeWordsText: View {
    let text: String
    /// The text style as UIKit measures it, and the font as SwiftUI draws it.
    let style: UIFont.TextStyle
    let font: Font
    var weight: Font.Weight = .regular
    var design: Font.Design = .default
    var italic = false
    /// Every word drawn smaller alike, for a name or a heading; otherwise only the word that's too wide.
    var evenly = false
    /// Where the text sits in the width it is offered.
    var alignment: Alignment = .leading
    @State private var room: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.legibilityWeight) private var legibilityWeight

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            fitted
                // As wide as it is offered, so this measures the room and not the words.
                .frame(maxWidth: .infinity, alignment: alignment)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { room = $0 }
        } else {
            Text(text).font(font)
        }
    }

    private var fitted: Text {
        let full = WholeWords.pointSize(style, at: dynamicTypeSize)
        let bold = legibilityWeight == .bold
        if evenly {
            let size = WholeWords.size([text], full: full, room: room) {
                WholeWords.font($0, WholeWords.measuring(weight, bold: bold), design == .serif ? .serif : .default, italic: italic)
            }
            guard let size else { return Text(text).font(font) }
            let smaller = Font.system(size: size, weight: weight, design: design)
            return Text(text).font(italic ? smaller.italic() : smaller)
        }
        var shown = AttributedString(text)
        WholeWords.shrinkWideWords(in: &shown, full: full, room: room, weight: weight, design: design, bold: bold)
        return Text(shown).font(font)
    }
}

/// The display face at an exact size that still follows the reader's text size: it is `size`
/// points at the default setting and grows or shrinks from there along with `style`.
private struct ScaledDisplayFont: ViewModifier {
    @ScaledMetric private var size: CGFloat
    @Environment(\.legibilityWeight) private var legibilityWeight
    private let weight: Font.Weight
    /// The text whose words are kept whole, and the width it has (0 before that is known).
    private let words: String
    private let room: CGFloat

    init(size: CGFloat, weight: Font.Weight, relativeTo style: Font.TextStyle, words: String, room: CGFloat) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: style)
        self.weight = weight
        self.words = words
        self.room = room
    }

    func body(content: Content) -> some View {
        content.font(.system(size: fitted ?? size, weight: weight, design: .serif))
    }

    private var fitted: CGFloat? {
        guard room > 0 else { return nil }
        return WholeWords.size([words], full: size, room: room) {
            WholeWords.font($0, WholeWords.measuring(weight, bold: legibilityWeight == .bold), .serif)
        }
    }
}

extension View {
    /// Use in place of `.font(FaunaFont.display(size))` for text that carries content, so the
    /// design is unchanged at the default text size but larger settings are respected. Given the
    /// text and the width it has, it is drawn a little smaller where a word would break mid-word.
    func displayFont(_ size: CGFloat, weight: Font.Weight = .bold, relativeTo style: Font.TextStyle = .title,
                     wholeWords words: String = "", in room: CGFloat = 0) -> some View {
        modifier(ScaledDisplayFont(size: size, weight: weight, relativeTo: style, words: words, room: room))
    }
}

/// Uppercase, tracked label used above headings.
struct Eyebrow: View {
    let text: String
    var color: Color = .secondary
    /// The width the label has, given where a word in it can be too long for the line.
    var room: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.legibilityWeight) private var legibilityWeight
    init(_ text: String, color: Color = .secondary, room: CGFloat = 0) {
        self.text = text
        self.color = color
        self.room = room
    }
    var body: some View {
        Text(text.uppercased())
            .font(labelFont)
            .tracking(1.4)
            .foregroundStyle(color)
    }
    /// A little smaller at accessibility sizes where a word is wider than the room ("HIPPOPOTAMUS").
    private var labelFont: Font {
        guard room > 0, dynamicTypeSize.isAccessibilitySize else { return FaunaFont.eyebrow }
        let fitted = WholeWords.size([text.uppercased()], full: WholeWords.pointSize(.caption1, at: dynamicTypeSize), room: room, kern: 1.4) {
            WholeWords.font($0, WholeWords.measuring(.bold, bold: legibilityWeight == .bold), .rounded)
        }
        return fitted.map { Font.system(size: $0, weight: .bold, design: .rounded) } ?? FaunaFont.eyebrow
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

/// A capsule whose corners stop at `largest` points. Around a label that large text has wrapped onto
/// more lines, a capsule's round ends would cut across its words.
struct WrappingCapsule: Shape {
    var largest: CGFloat = 26

    func path(in rect: CGRect) -> Path {
        min(rect.width, rect.height) / 2 <= largest
            ? Capsule().path(in: rect)
            : RoundedRectangle(cornerRadius: largest, style: .continuous).path(in: rect)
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
                WrappingCapsule(largest: 32).fill(tint)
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
