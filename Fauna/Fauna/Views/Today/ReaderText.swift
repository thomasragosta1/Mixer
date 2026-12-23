import NaturalLanguage
import SwiftUI

/// One place a search term was found: which section, which paragraph in it, and which
/// occurrence within that paragraph.
struct FindMatch: Equatable {
    let section: String
    let paragraph: Int
    let occurrence: Int
    var paragraphID: String { FindMatch.paragraphID(section, paragraph) }
    static func paragraphID(_ section: String, _ paragraph: Int) -> String { "para-\(section)-\(paragraph)" }
}

/// Reading tools for one open article: highlighting mode and find in page.
@MainActor
@Observable
final class ArticleReader {
    /// The article being read. A content update can swap in the same animal with corrected text.
    var animal: Animal
    var highlighting = false { didSet { if !highlighting { showingTip = false } } }
    /// The one-time highlighting tip is on screen. Closing it leaves highlighting on.
    var showingTip = false
    var finding = false
    var query = ""
    private(set) var matches: [FindMatch] = []
    var index = 0
    var current: FindMatch? { matches.indices.contains(index) ? matches[index] : nil }
    /// Goes up each time the page should scroll to the current match: on every step and every
    /// recount that finds something, even when the match itself is the same one as before.
    private(set) var scrollRequest = 0
    /// Where each match starts in its paragraph's text, from 0 (first character) to 1.
    private(set) var positions: [Double] = []
    var position: Double { positions.indices.contains(index) ? positions[index] : 0.5 }
    /// Each paragraph's height on screen, by scroll id. Only read when scrolling to a match.
    @ObservationIgnored var paragraphHeights: [String: CGFloat] = [:]

    init(animal: Animal) { self.animal = animal }

    /// The article's text sections, in the order they appear on screen.
    static func sections(of animal: Animal) -> [(key: String, text: String)] {
        [("lede", animal.lede), ("home", animal.home), ("anatomy", animal.anatomy ?? ""), ("life", animal.life),
         ("family", animal.family ?? ""), ("remarkable", animal.remarkable), ("didYouKnow", animal.didYouKnow),
         ("relatives", animal.relatives ?? ""), ("people", animal.people ?? ""), ("outlook", animal.outlook)]
            .filter { !$0.1.isEmpty }
    }

    /// Recounts the matches for the current query. Keeps the current match when it still exists.
    func refresh(measured: (String) -> String) {
        let term = query.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else { matches = []; positions = []; index = 0; return }
        var found: [FindMatch] = []
        var spots: [Double] = []
        for section in Self.sections(of: animal) {
            for (p, paragraph) in ReaderText.paragraphs(section.text).enumerated() {
                let shown = AttributedString(ReaderText.sentences(paragraph).map(measured).joined())
                let ranges = ReaderText.ranges(of: term, in: shown)
                found += ranges.indices.map { FindMatch(section: section.key, paragraph: p, occurrence: $0) }
                let length = Double(max(shown.characters.count, 1))
                spots += ranges.map { Double(shown.characters.distance(from: shown.startIndex, to: $0.lowerBound)) / length }
            }
        }
        let keep = current
        matches = found
        positions = spots
        index = keep.flatMap { found.firstIndex(of: $0) } ?? 0
        if !found.isEmpty { scrollRequest += 1 }
    }

    func next() {
        guard !matches.isEmpty else { return }
        index = (index + 1) % matches.count
        scrollRequest += 1
    }

    func previous() {
        guard !matches.isEmpty else { return }
        index = (index - 1 + matches.count) % matches.count
        scrollRequest += 1
    }

    func endFind() {
        finding = false
        query = ""
        matches = []
        positions = []
        index = 0
    }
}

/// Article text that can be highlighted a sentence at a time and searched. Paragraphs are
/// separated by a blank line in the content.
struct ReaderText: View {
    @Environment(AppStore.self) private var store
    @Environment(ArticleReader.self) private var reader
    let section: String
    let text: String
    var font: Font = FaunaFont.body
    var color: Color = Color.primary.opacity(0.88)
    var lineSpacing: CGFloat = 5
    var highlight: Color = Color.yellow.opacity(0.4)
    /// Find's marks: the current match, and every other one.
    var match: Color = .orange
    var otherMatch: Color = Color.orange.opacity(0.3)
    /// The font again as UIKit measures it, to draw a word a little smaller where large text makes it
    /// wider than the line: its text style, or its size where that isn't a style's own, and its weight.
    var style: UIFont.TextStyle = .body
    var size: CGFloat? = nil
    var weight: Font.Weight = .regular
    /// How wide a line is.
    @State private var room: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.legibilityWeight) private var legibilityWeight

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(Self.paragraphs(text).enumerated()), id: \.offset) { i, paragraph in
                let sentences = Self.sentences(paragraph)
                Text(attributed(sentences, paragraph: i))
                    .font(font)
                    .lineSpacing(lineSpacing)
                    .foregroundStyle(color)
                    .tint(color)
                    .fixedSize(horizontal: false, vertical: true)
                    .environment(\.openURL, OpenURLAction { url in
                        toggle(url, sentences)
                        return .handled
                    })
                    .accessibilityCustomContent(AccessibilityCustomContentKey("Highlighted"), highlightedText(sentences))
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                        reader.paragraphHeights[FindMatch.paragraphID(section, i)] = $0
                    }
                    .id(FindMatch.paragraphID(section, i))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { room = $0 }
    }

    private func attributed(_ sentences: [String], paragraph: Int) -> AttributedString {
        var result = AttributedString()
        let showHighlights = store.state.showHighlights
        for (i, sentence) in sentences.enumerated() {
            var piece = AttributedString(store.measured(sentence))
            // "conservationists" is wider than the line at AX4 on a 393-point screen, and would break mid-word.
            if dynamicTypeSize > .large {
                WholeWords.shrinkWideWords(in: &piece, full: size ?? WholeWords.pointSize(style, at: dynamicTypeSize), room: room,
                                           weight: weight, design: .serif, bold: legibilityWeight == .bold)
            }
            if showHighlights, store.isHighlighted(reader.animal, section: section, sentence: sentence),
               !sentence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                piece.backgroundColor = highlight
            }
            if reader.highlighting {
                // Each sentence is a link while highlighting, so a tap says which one.
                piece.link = URL(string: "faunahighlight://sentence/\(i)")
                piece.underlineStyle = Text.LineStyle(pattern: .dot, color: Color.faunaGold)
            }
            result += piece
        }
        let term = reader.query.trimmingCharacters(in: .whitespaces)
        if reader.finding, !term.isEmpty {
            for (n, range) in Self.ranges(of: term, in: result).enumerated() {
                let isCurrent = reader.current == FindMatch(section: section, paragraph: paragraph, occurrence: n)
                result[range].backgroundColor = isCurrent ? match : otherMatch
                if isCurrent { result[range].foregroundColor = .black }
            }
        }
        return result
    }

    private func toggle(_ url: URL, _ sentences: [String]) {
        guard url.scheme == "faunahighlight", let i = Int(url.lastPathComponent), sentences.indices.contains(i) else { return }
        Haptics.tap()
        withAnimation(.easeOut(duration: 0.2)) {
            store.toggleHighlight(reader.animal, section: section, sentence: sentences[i])
        }
        // VoiceOver can't see the colour, so say what the tap did.
        let said: String = store.isHighlighted(reader.animal, section: section, sentence: sentences[i])
            ? "Highlighted" : "Highlight removed"
        AccessibilityNotification.Announcement(said).post()
    }

    /// The paragraph's highlighted sentences, for VoiceOver's More Content.
    private func highlightedText(_ sentences: [String]) -> Text? {
        guard store.state.showHighlights else { return nil }
        let marked = sentences.filter {
            store.isHighlighted(reader.animal, section: section, sentence: $0)
                && !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return marked.isEmpty ? nil : Text(marked.map(store.measured).joined())
    }

    // MARK: Text helpers

    static func paragraphs(_ text: String) -> [String] {
        text.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// The paragraph cut into sentences. Joined back together they give the paragraph exactly.
    static func sentences(_ paragraph: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = paragraph
        var starts: [String.Index] = []
        tokenizer.enumerateTokens(in: paragraph.startIndex..<paragraph.endIndex) { range, _ in
            starts.append(range.lowerBound)
            return true
        }
        if starts.first != paragraph.startIndex { starts.insert(paragraph.startIndex, at: 0) }
        var out: [String] = []
        for (n, start) in starts.enumerated() {
            let end = n + 1 < starts.count ? starts[n + 1] : paragraph.endIndex
            if start < end { out.append(String(paragraph[start..<end])) }
        }
        return out.isEmpty ? [paragraph] : out
    }

    /// Every place the term appears, ignoring case and accents. The ʻokina, which keyboards
    /// don't have, is skipped; the two apostrophes count as one, and so do the dashes.
    static func ranges(of term: String, in text: AttributedString) -> [Range<AttributedString.Index>] {
        func fold(_ c: Character) -> Character? {
            switch c {
            case "\u{02BB}": return nil
            case "\u{2019}", "\u{2018}", "\u{02BC}": return "'"
            case "\u{2013}", "\u{2212}": return "-"
            default: return c
            }
        }
        let needle = String(term.compactMap(fold))
        guard !needle.isEmpty else { return [] }
        // The text with those characters folded, and where each of its characters came from.
        var folded: [Character] = []
        var at: [AttributedString.Index] = []
        var i = text.characters.startIndex
        while i < text.characters.endIndex {
            if let c = fold(text.characters[i]) { folded.append(c); at.append(i) }
            i = text.characters.index(after: i)
        }
        let plain = String(folded)
        // Positions only line up while every character stays its own; if folding ever joined two, search as written.
        guard plain.count == at.count else { return literalRanges(of: term, in: text) }
        var found: [Range<AttributedString.Index>] = []
        var from = plain.startIndex
        while from < plain.endIndex,
              let r = plain.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive], range: from..<plain.endIndex),
              !r.isEmpty {
            let lo = plain.distance(from: plain.startIndex, to: r.lowerBound)
            let hi = plain.distance(from: plain.startIndex, to: r.upperBound)
            if lo < hi, hi <= at.count {
                found.append(at[lo]..<text.characters.index(after: at[hi - 1]))
            }
            from = r.upperBound
        }
        return found
    }

    private static func literalRanges(of term: String, in text: AttributedString) -> [Range<AttributedString.Index>] {
        var found: [Range<AttributedString.Index>] = []
        var start = text.startIndex
        while start < text.endIndex,
              let r = text[start...].range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) {
            found.append(r)
            start = r.upperBound
        }
        return found
    }
}
