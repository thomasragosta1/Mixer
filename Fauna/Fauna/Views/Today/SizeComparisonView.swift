import SwiftUI

/// "How big is it?": the animal's silhouette beside something familiar.
/// Lengths: both drawn to the same scale on one ground line, each with an arrow showing what's
/// measured. Weights: bars, so a lighter animal never looks bigger.
struct SizeComparisonView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// Read outside the length picture's cap, so it still tells the reader's own text size.
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Bold Text widens every word; a label's minimum width is measured with it.
    @Environment(\.legibilityWeight) private var legibilityWeight
    /// How wide the weight picture is, to tell whether a name and its weight fit side by side.
    @State private var weightsWidth: CGFloat = 0
    /// How wide the sheet is, to keep the words of its sentence whole.
    @State private var sheetWidth: CGFloat = 0
    let animal: Animal
    let comparison: SizeComparison

    private var tint: Color { animal.group.color }
    private var silhouetteID: String { comparison.silhouetteID(for: animal) }
    private var silhouette: UIImage? { Silhouettes.image(for: silhouetteID) }
    /// The silhouette's credit. At accessibility sizes a name wider than the line is drawn a little
    /// smaller, to stay whole.
    private var silhouetteCredit: AttributedString? {
        guard var credit = Silhouettes.credit(for: silhouetteID) else { return nil }
        if dynamicTypeSize.isAccessibilitySize {
            WholeWords.shrinkWideWords(in: &credit, full: WholeWords.pointSize(.footnote, at: dynamicTypeSize),
                                       room: sheetWidth - 44, bold: legibilityWeight == .bold)
        }
        return credit
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    let sentence = comparison.sentence(animal: animal.name)
                    Text(sentence)
                        .displayFont(26, wholeWords: sentence, in: sheetWidth - 44)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("size.sentence")
                    Group {
                        if comparison.kind == .length { lengthPicture } else { weightPicture }
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(pictureLabel)
                    VStack(spacing: 6) {
                        Text("Sizes are approximate, using the top of the usual range.")
                        if let credit = silhouetteCredit { Text(credit) }
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                }
                .padding(22)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { sheetWidth = $0 }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    /// The question the sheet answers. Heights are worded "as tall as", so they ask "How tall?".
    private var title: String {
        if comparison.kind == .weight { return "How heavy?" }
        return comparison.dimension == .tall ? "How tall?" : "How long?"
    }

    /// What the picture shows, for VoiceOver: the two measurements. (The sentence above it has
    /// only just been read out, so it isn't said again.)
    private var pictureLabel: String {
        let ref = comparison.reference
        let own = store.measured(comparison.valueText)
        let other = store.measured(comparison.referenceText)
        if comparison.kind == .weight {
            return "\(animal.name): \(own). \(capitalised(ref.name)): \(other)."
        }
        return "\(animal.name): \(own) \(animalMeasure). \(capitalised(ref.name)): \(other) \(ref.measure)."
    }

    // MARK: Length

    /// What the animal's figure measures, in words: "long", "shell", "tall", "wingspan".
    private var animalMeasure: String {
        switch comparison.dimension {
        case .long: comparison.isShell ? "shell" : "long"
        case .tall: "tall"
        case .wingspan: "wingspan"
        }
    }

    private var figure: SizeComparison.Figure { comparison.figure(for: animal) }

    /// The animal above the familiar object, both starting from the same edge at the same scale,
    /// each with a measuring arrow and its measurement on the right.
    private var lengthPicture: some View {
        GeometryReader { geo in
            let ref = comparison.reference
            let rs = CGFloat(ref.size)
            // Heights are measured upright and lengths end to end (bill to tail, nose to tail),
            // along whichever way the silhouette is posed.
            let figure = self.figure
            let animalVertical = figure.vertical
            // Drawn sizes in metres, and the span each measuring arrow covers.
            let aw = CGFloat(figure.width), ah = CGFloat(figure.height)
            let animalSpan = animalVertical ? aw : CGFloat(figure.span)
            let rw = ref.upright ? rs * CGFloat(ref.aspect) : rs
            let rh = ref.upright ? rs : rs / CGFloat(ref.aspect)
            // Upright animals stand side by side with the object on one ground line; the rest are
            // stacked from one edge.
            if animalVertical {
                let gap: CGFloat = 32
                // How high the animal's arrow reaches: its picture's height, except where the picture
                // can only be drawn at a share of it (arms raised, on all fours).
                let animalRise = CGFloat(figure.span)
                var sideScale = min((geo.size.width - gap - 70) / (max(aw, animalSpan) + rw), 170 / max(ah, rh, animalRise))
                // Each column still takes 90 points for its labels (standing's least width), so when one is held
                // there the other gets only what's left, or it runs off the card: a truck beside a tube worm,
                // an adult person's label beside a moose.
                let refArrow: CGFloat = ref.upright ? 22 : 0
                if max(aw, animalSpan) * sideScale + 22 < 90 {
                    sideScale = min(sideScale, (geo.size.width - gap - 90 - refArrow) / rw)
                } else if rw * sideScale + refArrow < 90 {
                    sideScale = min(sideScale, (geo.size.width - gap - 90 - 22) / max(aw, animalSpan))
                }
                return AnyView(HStack(alignment: .top, spacing: gap) {
                    standing(drawW: aw * sideScale, drawH: ah * sideScale, span: animalSpan * sideScale,
                             rise: animalRise * sideScale, vertical: animalVertical, guides: figure.guides,
                             value: "\(store.measured(comparison.valueText)) \(animalMeasure)", name: animal.name) {
                        animalShape
                    }
                    standing(drawW: rw * sideScale, drawH: rh * sideScale, span: rw * sideScale,
                             rise: rh * sideScale, vertical: ref.upright, guides: true,
                             value: "\(store.measured(comparison.referenceText)) \(ref.measure)", name: capitalised(ref.name)) {
                        Image(systemName: ref.symbol).resizable().foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .background(alignment: .topLeading) {
                    // The fixed-width columns (and the stack's spacing before its trailing Spacer) can make the
                    // stack wider than the card; the line ends at the content's edge.
                    Rectangle().fill(.tertiary).frame(height: 1.5).frame(maxWidth: geo.size.width).offset(y: 180)
                })
            }
            // Above the default sizes, at least the longest word of either name, so "Hippopotamus"
            // (xxxLarge and up) doesn't break mid-word; the drawing gives up the few points.
            let labelWidth = max(112, widestWord(animal.name), widestWord(capitalised(ref.name)))
            let drawWidth = geo.size.width - labelWidth - 12
            // Where both arrows start: in from the animal's left end when its arrow measures a part
            // of the picture further along (a tail laid out to the left).
            let lead = CGFloat(figure.arrowStart)
            let scale = min(drawWidth / max(aw, lead + animalSpan, lead + rw), 120 / max(ah, rh))
            let start = lead * scale
            let shorter = min(animalSpan, rw) * scale
            // Only meaningful when both are measured end to end.
            let showDash = !ref.upright
            return AnyView(VStack(alignment: .leading, spacing: 22) {
                row(drawW: aw * scale, drawH: ah * scale, span: animalSpan * scale, vertical: false,
                    guides: figure.guides, arrowLead: start, drawWidth: drawWidth, labelWidth: labelWidth,
                    value: "\(store.measured(comparison.valueText)) \(animalMeasure)", name: animal.name) {
                    if figure.turned { turnedAnimalShape } else { animalShape }
                }
                row(drawW: rw * scale, drawH: rh * scale, span: rw * scale, vertical: ref.upright,
                    guides: true, lead: start, drawWidth: drawWidth, labelWidth: labelWidth,
                    value: "\(store.measured(comparison.referenceText)) \(ref.measure)", name: capitalised(ref.name)) {
                    Image(systemName: ref.symbol)
                        .resizable()
                        .foregroundStyle(.secondary)
                }
            }
            .background(alignment: .topLeading) {
                // Both start on this line; the dashed one shows where the shorter one ends.
                Rectangle().fill(.tertiary).frame(width: 1.5).offset(x: start)
                if showDash {
                    Line()
                        .stroke(style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        .foregroundStyle(.tertiary)
                        .frame(width: 1)
                        .offset(x: start + shorter)
                }
            })
        }
        .frame(height: 300)
        // The drawing is a fixed size, so its labels stop growing at the largest ordinary text
        // size; any bigger and they would spill out of the card and over the note beneath it.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    /// An item standing on the shared ground line (side-by-side layout): the drawing with its
    /// measuring arrow, then the measurement and name underneath. `rise` is how high a vertical
    /// arrow reaches, which is the drawing's height unless the drawing is only a share of it.
    private func standing<S: View>(drawW: CGFloat, drawH: CGFloat, span: CGFloat, rise: CGFloat, vertical: Bool,
                                   guides: Bool, value: String, name: String,
                                   @ViewBuilder shape: () -> S) -> some View {
        let w = max(drawW, 4), h = max(drawH, 4), r = max(rise, 4)
        let dash = StrokeStyle(lineWidth: 1, dash: [3, 3])
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom, spacing: 0) {
                shape().frame(width: w, height: h)
                if vertical {
                    ZStack(alignment: .leading) {
                        if guides {
                            VStack(spacing: 0) {
                                Line(horizontal: true).stroke(style: dash).frame(height: 1)
                                Spacer(minLength: 0)
                                Line(horizontal: true).stroke(style: dash).frame(height: 1)
                            }
                            .frame(width: 14, height: r)
                        }
                        DimensionArrow(axis: .vertical).frame(width: 8, height: r).offset(x: 10)
                    }
                    .frame(width: 22, height: r, alignment: .leading)
                    .foregroundStyle(.secondary)
                }
            }
            .frame(height: 180, alignment: .bottomLeading)
            VStack(alignment: .leading, spacing: 4) {
                if !vertical {
                    ZStack(alignment: .topLeading) {
                        if guides {
                            HStack(spacing: 0) {
                                Line().stroke(style: dash).frame(width: 1)
                                Spacer(minLength: 0)
                                Line().stroke(style: dash).frame(width: 1)
                            }
                            .frame(width: max(span, 8), height: 10)
                        }
                        DimensionArrow(axis: .horizontal).frame(width: max(span, 8), height: 8).offset(y: 6)
                    }
                    .frame(height: 16, alignment: .topLeading)
                    .foregroundStyle(.secondary)
                }
                // Labels wrap at 90 points up to the default sizes, however wide the drawing above them; above
                // that they take the column's width, so long names (Chimpanzee, Hippopotamus) don't break mid-word.
                Group {
                    Text(value).font(.subheadline.weight(.semibold))
                    Text(name).font(.caption).foregroundStyle(.secondary).lineLimit(nameLines)
                }
                .frame(minWidth: widestWord(name), maxWidth: dynamicTypeSize > .large ? CGFloat.infinity : 90,
                       alignment: .leading)
            }
            .padding(.top, 6)
        }
        // A fixed width, never narrower than the drawing and its arrow: a frame with only a minimum width
        // takes a smaller offer (down to 90) as its own width, and the stack then draws the next column over it.
        .frame(width: max(90, vertical ? w + 22 : max(w, span, 8)), alignment: .leading)
    }

    /// One item with its measurement drawn on it: the shape spans exactly the measured length,
    /// with dashed guides from its two ends to the measuring arrow (beside it for heights).
    /// `lead` moves the whole drawing in from the left; `arrowLead` moves only the arrow under it.
    private func row<S: View>(drawW: CGFloat, drawH: CGFloat, span: CGFloat, vertical: Bool, guides: Bool,
                              lead: CGFloat = 0, arrowLead: CGFloat = 0, drawWidth: CGFloat, labelWidth: CGFloat,
                              value: String, name: String, @ViewBuilder shape: () -> S) -> some View {
        let w = max(drawW, 4), h = max(drawH, 4)
        let dash = StrokeStyle(lineWidth: 1, dash: [3, 3])
        return HStack(alignment: .bottom, spacing: 12) {
            Group {
                if vertical {
                    HStack(alignment: .bottom, spacing: 0) {
                        shape().frame(width: w, height: h)
                        ZStack(alignment: .leading) {
                            if guides {
                                // Guides from the top and bottom of the shape across to the arrow.
                                VStack(spacing: 0) {
                                    Line(horizontal: true).stroke(style: dash).frame(height: 1)
                                    Spacer(minLength: 0)
                                    Line(horizontal: true).stroke(style: dash).frame(height: 1)
                                }
                                .frame(width: 14, height: h)
                            }
                            DimensionArrow(axis: .vertical)
                                .frame(width: 8, height: h)
                                .offset(x: 10)
                        }
                        .frame(width: 22, height: h, alignment: .leading)
                        .foregroundStyle(.secondary)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        shape().frame(width: w, height: h)
                        ZStack(alignment: .topLeading) {
                            if guides {
                                // Guides down from the shape's two ends to the arrow.
                                HStack(spacing: 0) {
                                    Line().stroke(style: dash).frame(width: 1)
                                    Spacer(minLength: 0)
                                    Line().stroke(style: dash).frame(width: 1)
                                }
                                .frame(width: max(span, 8), height: 14)
                            }
                            DimensionArrow(axis: .horizontal)
                                .frame(width: max(span, 8), height: 8)
                                .offset(y: 10)
                        }
                        .frame(height: 20, alignment: .topLeading)
                        .foregroundStyle(.secondary)
                        .padding(.leading, arrowLead)
                    }
                }
            }
            .padding(.leading, lead)
            .frame(width: drawWidth, alignment: .bottomLeading)
            VStack(alignment: .leading, spacing: 2) {
                Text(value).font(.subheadline.weight(.semibold))
                // A fourth line above the default sizes, for a name that wraps at its hyphens
                // ("Rabbs' / Fringe- / limbed / Treefrog") rather than being cut short.
                Text(name).font(.caption).foregroundStyle(.secondary).lineLimit(dynamicTypeSize > .large ? 4 : nameLines)
            }
            .frame(width: labelWidth, alignment: .leading)
        }
    }

    // MARK: Weight

    private var weightPicture: some View {
        let ref = comparison.reference
        let heaviest = max(comparison.value, ref.size)
        return VStack(alignment: .leading, spacing: 18) {
            weightRow(name: animal.name, value: comparison.valueText, fraction: comparison.value / heaviest, color: tint) {
                if Silhouettes.pose(for: silhouetteID).length?.isTurned == true { turnedAnimalShape } else { animalShape }
            }
            weightRow(name: capitalised(ref.name), value: comparison.referenceText, fraction: ref.size / heaviest,
                      color: Color(.systemGray)) {
                Image(systemName: ref.symbol)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .foregroundStyle(.secondary)
            }
            if comparison.ratio >= 1.5, SizeComparison.countFits(comparison.ratio) {
                Text("That's about \(SizeComparison.count(comparison.ratio)) \(ref.plural).")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        // The bars always fill the picture, so its width doesn't depend on the words.
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { weightsWidth = $0 }
    }

    /// The room beside a weight's 56-point icon and the 14 points after it.
    private var weightRoom: CGFloat { weightsWidth - 70 }

    /// Both names and weights, as (name, weight) rows.
    private var weightLabels: [(name: String, value: String)] {
        [(animal.name, store.measured(comparison.valueText)),
         (capitalised(comparison.reference.name), store.measured(comparison.referenceText))]
    }

    /// Whether the names go above their weights: at accessibility sizes, and wherever beside its
    /// weight a name has too little room for its longest word. Both rows go the same way.
    private var stacksWeights: Bool {
        dynamicTypeSize.isAccessibilitySize || (weightRoom > 0 && weightLabels.contains {
            Self.breaksBesideWeight($0.name, weight: $0.value, room: weightRoom, at: dynamicTypeSize, bold: legibilityWeight == .bold)
        })
    }

    static func breaksBesideWeight(_ name: String, weight: String, room: CGFloat, at textSize: DynamicTypeSize, bold: Bool) -> Bool {
        let size = WholeWords.pointSize(.subheadline, at: textSize)
        let value = (weight as NSString).size(withAttributes: [.font: WholeWords.font(size, bold ? .bold : .regular)]).width
        // The weight keeps to one line; between them go the row's spacing and its Spacer, 24 points at most.
        return WholeWords.widest([name], font: WholeWords.font(size, bold ? .bold : .semibold)) + 24 + value > room
    }

    /// At accessibility sizes a word can be wider than the whole row ("Hippopotamus" from AX3 on a
    /// 393-point screen): both rows then draw a little smaller, alike. Nil for the usual size.
    private var weightTextSize: CGFloat? {
        guard dynamicTypeSize.isAccessibilitySize else { return nil }
        return WholeWords.size(weightLabels.flatMap { [$0.name, $0.value] },
                               full: WholeWords.pointSize(.subheadline, at: dynamicTypeSize), room: weightRoom) {
            WholeWords.font($0, legibilityWeight == .bold ? .bold : .semibold)
        }
    }

    /// Lines for a name under its bar: two hold every name at the default size, three at larger
    /// sizes (the picture's text stops growing at xxxLarge).
    private var nameLines: Int { dynamicTypeSize > .large ? 3 : 2 }

    /// Above the default sizes: the widest word of a name at the picture's caption size (capped at
    /// xxxLarge), so a column narrower than it doesn't break the word ("Hippopotamu/s" beside a big dog
    /// on a 320-point screen); the label runs a few points into the gap instead.
    private func widestWord(_ name: String) -> CGFloat {
        guard dynamicTypeSize > .large else { return 0 }
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(min(dynamicTypeSize, DynamicTypeSize.xxxLarge)))
        var font = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits)
        if legibilityWeight == .bold, let bold = font.fontDescriptor.withSymbolicTraits(.traitBold) {
            font = UIFont(descriptor: bold, size: 0)
        }
        return ceil(WholeWords.widest([name], font: font)) + 1
    }

    private func weightRow<S: View>(name: String, value: String, fraction: Double, color: Color,
                                    @ViewBuilder icon: () -> S) -> some View {
        HStack(spacing: 14) {
            icon()
                .frame(width: 56, height: 44)
            VStack(alignment: .leading, spacing: 6) {
                // Name and weight side by side; one under the other where side by side they would
                // break mid-word.
                let stacked = stacksWeights
                let row = stacked
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                    : AnyLayout(HStackLayout())
                let font = weightTextSize.map { Font.system(size: $0) } ?? .subheadline
                row {
                    Text(name).font(font.weight(.semibold))
                    if !stacked { Spacer() }
                    // The weight takes its one line first and the name wraps in what is left, as
                    // `breaksBesideWeight` counts on.
                    Text(store.measured(value)).font(font).foregroundStyle(.secondary).layoutPriority(1)
                }
                GeometryReader { geo in
                    Capsule().fill(Color(.tertiarySystemFill))
                        .overlay(alignment: .leading) {
                            Capsule().fill(color)
                                .frame(width: max(geo.size.width * CGFloat(fraction), 6))
                        }
                }
                .frame(height: 12)
            }
        }
    }

    // MARK: Shapes

    @ViewBuilder
    private var animalShape: some View {
        if let silhouette {
            Image(uiImage: silhouette)
                .renderingMode(.template)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .foregroundStyle(tint)
        } else {
            Image(systemName: animal.group.symbol)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .foregroundStyle(tint)
        }
    }

    /// The silhouette turned a quarter turn, its top to the right: an animal drawn nose-up
    /// (seen from above) laid out nose to tail like the thing it's compared with.
    private var turnedAnimalShape: some View {
        GeometryReader { geo in
            animalShape
                .frame(width: geo.size.height, height: geo.size.width)
                .rotationEffect(.degrees(90))
                .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    private func capitalised(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }
}

extension SizeComparison {
    /// The comparison for one of an animal's facts, as its sheet draws it. A length the animal's
    /// picture can only show upright (a perched bird, a tube worm) is set against things standing
    /// up, so both arrows run up the picture: a tester found a perched parrot's length, measured up
    /// its side, beside a cat's measured along the ground, made no sense.
    static func make(for fact: Fact, of animal: Animal) -> SizeComparison? {
        guard var made = make(for: fact), made.kind == .length, made.dimension != .wingspan else { return make(for: fact) }
        if made.dimension == .long, made.figure(for: animal).vertical { made = make(for: fact, standing: true) ?? made }
        guard made.opening == nil else { return made }
        // Where the picture and its arrow still disagree, say why.
        let drawn = made.figure(for: animal)
        if (drawn.vertical ? drawn.height : drawn.width) < drawn.span * 0.84 {
            // Curled up, perched or lying at a slant, it stops well short of its arrow.
            made.opening = "Stretched out"
        } else if made.dimension == .long, !drawn.guides, Silhouettes.pose(for: animal.id).wingspan != nil {
            // Its only picture has the wings open, reaching past the arrow under the body.
            made.opening = "Not counting its wings"
        }
        return made
    }

    /// The animal's picture: for a wingspan, one with its wings open where there is one, so the
    /// arrow runs from wingtip to wingtip; for a length, one stretched out where the main picture is
    /// coiled up (a tester, on a coiled adder "1.3 times as long as a house cat": "Makes no sense").
    func silhouetteID(for animal: Animal) -> String {
        let posed: String
        switch (kind, dimension) {
        case (.length, .wingspan): posed = Silhouettes.wingsID(for: animal.id)
        case (.length, .long): posed = Silhouettes.longID(for: animal.id)
        default: return animal.id
        }
        // Every bundled picture has its credit, so the credit list says whether there is one.
        return Silhouettes.credits[posed] != nil ? posed : animal.id
    }

    /// The animal's silhouette against its measuring arrow: which way it's posed decides the axis.
    func figure(for animal: Animal) -> Figure {
        func metres(_ labels: Set<String>) -> Double? {
            animal.facts.first { labels.contains($0.label.lowercased()) }
                .flatMap { SizeComparison.parse($0.value, kind: .length) }
        }
        let id = silhouetteID(for: animal)
        return figure(aspect: Self.aspect(of: animal, picture: id), pose: Silhouettes.pose(for: id),
                      bodyLength: metres(["length", "body length", "total length", "head-body length"]),
                      wingspan: metres(["wingspan"]))
    }

    /// Width over height of the animal's silhouette as bundled. Very long or thin ones are drawn
    /// in a slightly roomier frame so they stay visible.
    private static func aspect(of animal: Animal, picture id: String) -> Double {
        // No silhouette: the group's symbol stands in, so its own shape sets the frame, or the
        // guides and arrow would end in the empty margins beside it.
        guard let s = Silhouettes.image(for: id) ?? UIImage(systemName: animal.group.symbol), s.size.height > 0 else { return 1.6 }
        return Double(min(max(s.size.width / s.size.height, 0.125), 8))
    }
}

/// A line through the middle of its frame: vertical by default, or horizontal.
private struct Line: Shape {
    var horizontal = false

    func path(in r: CGRect) -> Path {
        var p = Path()
        if horizontal {
            p.move(to: CGPoint(x: r.minX, y: r.midY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
        } else {
            p.move(to: CGPoint(x: r.midX, y: r.minY))
            p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
        }
        return p
    }
}

/// A measuring line with arrowheads at both ends.
private struct DimensionArrow: Shape {
    let axis: Axis

    func path(in r: CGRect) -> Path {
        var p = Path()
        let head: CGFloat = 4
        if axis == .horizontal {
            let y = r.midY
            p.move(to: CGPoint(x: r.minX, y: y)); p.addLine(to: CGPoint(x: r.maxX, y: y))
            p.move(to: CGPoint(x: r.minX + head, y: y - head)); p.addLine(to: CGPoint(x: r.minX, y: y))
            p.addLine(to: CGPoint(x: r.minX + head, y: y + head))
            p.move(to: CGPoint(x: r.maxX - head, y: y - head)); p.addLine(to: CGPoint(x: r.maxX, y: y))
            p.addLine(to: CGPoint(x: r.maxX - head, y: y + head))
        } else {
            let x = r.midX
            p.move(to: CGPoint(x: x, y: r.minY)); p.addLine(to: CGPoint(x: x, y: r.maxY))
            p.move(to: CGPoint(x: x - head, y: r.minY + head)); p.addLine(to: CGPoint(x: x, y: r.minY))
            p.addLine(to: CGPoint(x: x + head, y: r.minY + head))
            p.move(to: CGPoint(x: x - head, y: r.maxY - head)); p.addLine(to: CGPoint(x: x, y: r.maxY))
            p.addLine(to: CGPoint(x: x + head, y: r.maxY - head))
        }
        return p.strokedPath(StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
    }
}
