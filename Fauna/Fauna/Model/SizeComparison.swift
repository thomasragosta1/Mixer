import Foundation

/// Turns an animal's length or weight fact into a comparison with something familiar:
/// "about 1.3 times as long as a car", "as heavy as about 3 adult people".
struct SizeComparison: Equatable, Identifiable {
    enum Kind: Equatable { case length, weight }

    /// A familiar object of known size, drawn with an SF Symbol.
    struct Reference: Equatable {
        let name: String        // "a car"
        let plural: String      // "cars"
        let symbol: String
        /// Metres (lengths) or kilograms (weights).
        let size: Double
        /// True when the size is a height (a person standing), so it's drawn upright.
        var upright = false
        /// Width over height of the drawn symbol.
        var aspect: Double = 1
        /// A coin's size is its diameter.
        var measuresAcross = false
        /// What the size measures: "long", "tall", "across".
        var measure: String { upright ? "tall" : measuresAcross ? "across" : "long" }
    }

    let kind: Kind
    /// How the length is measured, for the wording: "as long as", "as tall as", "wingspan".
    enum Dimension: Equatable { case long, tall, wingspan }
    var dimension: Dimension = .long
    /// The animal's size: metres or kilograms (the upper end of a range).
    let value: Double
    let reference: Reference
    /// The length is a shell's, not the whole animal's.
    var isShell = false
    /// Said first where the number isn't the whole animal as its picture shows it ("Not counting its
    /// tail"): the arrow stops where the tail starts, so without it the sentence and the picture disagree.
    var opening: String? = nil

    private static let openings: [(sign: String, words: String)] = [
        ("head and body", "Not counting its tail"), ("+ tail", "Not counting its tail"),
        ("snout–vent", "Not counting its tail"), ("+ tusk", "Not counting its tusk"),
        ("plus tentacles", "Not counting its tentacles"), ("without bill", "Not counting its bill"),
        ("without claws", "Not counting its claws"), ("upright", "Standing upright"),
    ]

    /// Things whose length (end to end) is familiar. All lie along the same axis as the animal.
    static let lengthReferences: [Reference] = [
        Reference(name: "a credit card", plural: "credit cards", symbol: "creditcard.fill", size: 0.086, aspect: 1.5),
        Reference(name: "a phone", plural: "phones", symbol: "iphone.landscape", size: 0.15, aspect: 2),
        Reference(name: "a house cat", plural: "house cats", symbol: "cat.fill", size: 0.46, aspect: 1.1),
        Reference(name: "a bicycle", plural: "bicycles", symbol: "bicycle", size: 1.75, aspect: 1.7),
        Reference(name: "a car", plural: "cars", symbol: "car.side.fill", size: 4.5, aspect: 2.2),
        Reference(name: "a truck", plural: "trucks", symbol: "truck.box.fill", size: 12, aspect: 1.9),
        Reference(name: "an airliner", plural: "airliners", symbol: "airplane", size: 38, aspect: 1.1),
    ]

    /// Things whose height is familiar, standing up, for heights and shoulder heights.
    static let heightReferences: [Reference] = [
        Reference(name: "a phone", plural: "phones", symbol: "iphone", size: 0.15, upright: true, aspect: 0.5),
        Reference(name: "a house cat", plural: "house cats", symbol: "cat.fill", size: 0.25, upright: true, aspect: 1.1),
        Reference(name: "a big dog", plural: "big dogs", symbol: "dog.fill", size: 0.6, upright: true, aspect: 1.1),
        Reference(name: "an adult person", plural: "adult people", symbol: "figure.stand", size: 1.7, upright: true, aspect: 0.45),
        Reference(name: "a truck", plural: "trucks", symbol: "truck.box.fill", size: 3.5, upright: true, aspect: 1.9),
        Reference(name: "a two-storey house", plural: "two-storey houses", symbol: "house.fill", size: 8, upright: true, aspect: 1.1),
    ]

    static let weightReferences: [Reference] = [
        Reference(name: "a phone", plural: "phones", symbol: "iphone", size: 0.2),
        // A litre of water is exactly a kilogram, and everyone knows how one feels in the hand.
        Reference(name: "a 1-litre bottle of water", plural: "one-litre bottles of water", symbol: "waterbottle.fill", size: 1, aspect: 0.5),
        Reference(name: "a house cat", plural: "house cats", symbol: "cat.fill", size: 4.5),
        // Things whose weight hardly varies, rather than people or dogs, which vary too much to
        // picture. A suitcase packed to the usual airline limit for a checked bag (23 kg, about 51 lb).
        Reference(name: "a full suitcase", plural: "full suitcases", symbol: "suitcase.fill", size: 23),
        Reference(name: "a washing machine", plural: "washing machines", symbol: "washer.fill", size: 70),
        Reference(name: "a car", plural: "cars", symbol: "car.side.fill", size: 1500),
        Reference(name: "a bus", plural: "buses", symbol: "bus.fill", size: 12000),
    ]

    /// A coin people actually carry where the phone is set up: its diameter and weight.
    struct Coin { let name: String; let plural: String; let symbol: String; let diameter: Double; let mass: Double }

    static func coin(region: String?) -> Coin {
        let euro: Set<String> = ["AT", "BE", "CY", "DE", "EE", "ES", "FI", "FR", "GR", "HR", "IE", "IT", "LT", "LU",
                                 "LV", "MT", "NL", "PT", "SI", "SK"]
        switch region ?? "" {
        case "CA": return Coin(name: "a Canadian quarter", plural: "Canadian quarters", symbol: "centsign.circle.fill",
                               diameter: 0.02388, mass: 0.0044)
        // Plurals spelled out where the coin's name starts with a number, so a count never sits
        // next to it ("3 one-pound coins", not "3 £1 coins").
        case "GB": return Coin(name: "a £1 coin", plural: "one-pound coins", symbol: "sterlingsign.circle.fill",
                               diameter: 0.02343, mass: 0.00875)
        case "AU": return Coin(name: "an Australian $1 coin", plural: "Australian $1 coins", symbol: "dollarsign.circle.fill",
                               diameter: 0.025, mass: 0.009)
        case "NZ": return Coin(name: "an NZ $1 coin", plural: "NZ $1 coins", symbol: "dollarsign.circle.fill",
                               diameter: 0.023, mass: 0.008)
        case let r where euro.contains(r):
            return Coin(name: "a €1 coin", plural: "one-euro coins", symbol: "eurosign.circle.fill", diameter: 0.02325, mass: 0.0075)
        default: return Coin(name: "a US quarter", plural: "US quarters", symbol: "centsign.circle.fill",
                             diameter: 0.02426, mass: 0.00567)
        }
    }

    static func references(_ kind: Kind, region: String?) -> [Reference] {
        let c = coin(region: region)
        if kind == .length {
            return [Reference(name: c.name, plural: c.plural, symbol: c.symbol, size: c.diameter, measuresAcross: true)]
                + lengthReferences
        }
        // American spelling where the phone is set up in the US.
        let weights = region == "US" ? weightReferences.map { r in
            Reference(name: r.name.replacingOccurrences(of: "litre", with: "liter"),
                      plural: r.plural.replacingOccurrences(of: "litre", with: "liter"),
                      symbol: r.symbol, size: r.size, upright: r.upright, aspect: r.aspect, measuresAcross: r.measuresAcross)
        } : weightReferences
        return [Reference(name: c.name, plural: c.plural, symbol: c.symbol, size: c.mass)] + weights
    }

    private static let lengthLabels: Set<String> = ["length", "body length", "wingspan", "height", "shoulder height",
                                                     "standing height", "shell length", "total length", "size",
                                                     "head-body length", "head and body"]

    /// A comparison for a fact, or nil when it isn't a length or weight with a readable number.
    /// `fact` must be the original, metric fact. `standing`: the animal's length can only be drawn
    /// upright (a perched bird), so it's set against things standing up and their heights.
    static func make(for fact: Fact, region: String? = Locale.current.region?.identifier,
                     standing: Bool = false) -> SizeComparison? {
        let label = fact.label.lowercased()
        let kind: Kind
        if label == "weight" { kind = .weight } else if lengthLabels.contains(label) { kind = .length } else { return nil }
        guard let value = parse(fact.value, kind: kind), value > 0 else { return nil }
        let dimension: Dimension = label.contains("height") ? .tall : label == "wingspan" ? .wingspan : .long
        // American spelling where the phone is set up in the US, as for the weights.
        let heights = region == "US" ? heightReferences.map { r in
            Reference(name: r.name.replacingOccurrences(of: "storey", with: "story"),
                      plural: r.plural.replacingOccurrences(of: "storey", with: "story"),
                      symbol: r.symbol, size: r.size, upright: r.upright, aspect: r.aspect, measuresAcross: r.measuresAcross)
        } : heightReferences
        // Like with like: a height against heights, a length against lengths, and a length drawn
        // upright against heights, so both arrows run up the picture.
        let upright = dimension == .tall || (standing && dimension == .long)
        let refs = kind == .length && upright ? heights : references(kind, region: region)
        // The familiar object closest in size, so the picture stays readable.
        let reference = refs.min { abs(log($0.size / value)) < abs(log($1.size / value)) }!
        var made = SizeComparison(kind: kind, dimension: dimension, value: value, reference: reference)
        if kind == .length {
            made.isShell = label == "shell length"
            let text = label + " " + fact.value.lowercased()
            made.opening = openings.first { text.contains($0.sign) }?.words
        }
        return made
    }

    /// The biggest number in the first measurement, in metres or kilograms.
    static func parse(_ text: String, kind: Kind) -> Double? {
        let number = #"\d[\d,]*(?:\.\d+)?"#
        let pattern = "(\(number))(?:\\s?(?:–|-|to)\\s?(\(number)))?\\s?(mm|cm|km|m|kg|g|tonnes|tonne|t)(?![A-Za-z])"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let unit = ns.substring(with: match.range(at: 3))
            let factor: Double
            switch (kind, unit) {
            case (.length, "mm"): factor = 0.001
            case (.length, "cm"): factor = 0.01
            case (.length, "m"): factor = 1
            case (.length, "km"): factor = 1000
            case (.weight, "g"): factor = 0.001
            case (.weight, "kg"): factor = 1
            case (.weight, "tonne"), (.weight, "tonnes"), (.weight, "t"): factor = 1000
            default: continue
            }
            func value(_ i: Int) -> Double? {
                let r = match.range(at: i)
                guard r.location != NSNotFound else { return nil }
                return Double(ns.substring(with: r).replacingOccurrences(of: ",", with: ""))
            }
            guard let a = value(1) else { continue }
            return max(a, value(2) ?? a) * factor
        }
        return nil
    }

    var id: String { "\(kind)-\(value)" }

    /// How many of the reference the animal measures.
    var ratio: Double { value / reference.size }

    /// "The Saltwater Crocodile is about 1.3 times as long as a car."
    func sentence(animal: String) -> String {
        let r = ratio
        let close = r >= 0.85 && r <= 1.2
        switch (kind, dimension) {
        case (.length, .wingspan):
            if close { return "The \(animal)'s wingspan is about the length of \(reference.name)." }
            if r > 1.2 { return "The \(animal)'s wingspan is about \(Self.times(r)) times the length of \(reference.name)." }
            return "The \(animal)'s wingspan is about \(Self.fraction(r)) the length of \(reference.name)."
        case (.length, _):
            let adjective = dimension == .tall ? "tall" : "long"
            // A length set against a height says so: "as long as a house cat is tall".
            let other = dimension == .long && reference.upright ? "\(reference.name) is tall" : reference.name
            let who = isShell ? "\(animal)'s shell" : animal
            let start = opening.map { "\($0), the \(who)" } ?? "The \(who)"
            if close { return "\(start) is about as \(adjective) as \(other)." }
            if r > 1.2 { return "\(start) is about \(Self.times(r)) times as \(adjective) as \(other)." }
            return "\(start) is about \(Self.fraction(r)) as \(adjective) as \(other)."
        case (.weight, _):
            if close { return "The \(animal) is about as heavy as \(reference.name)." }
            if r > 1.2 {
                if r < 1.5 { return "The \(animal) is a little heavier than \(reference.name)." }
                // A count that rounds far from the ratio ("2" for 1.5) would contradict the bars.
                if !Self.countFits(r) { return "The \(animal) is about \(Self.times(r)) times as heavy as \(reference.name)." }
                return "The \(animal) weighs about as much as \(Self.count(r)) \(reference.plural)."
            }
            return "The \(animal) is about \(Self.fraction(r)) as heavy as \(reference.name)."
        }
    }

    static func times(_ r: Double) -> String {
        if r >= 10 { return Int(r.rounded()).formatted() }
        return trimmed(String(format: "%.1f", r))
    }

    private static func trimmed(_ s: String) -> String { s.hasSuffix(".0") ? String(s.dropLast(2)) : s }

    static func count(_ r: Double) -> String { Int(countNear(r)).formatted() }

    /// Whole numbers, then fives from 20 on.
    private static func countNear(_ r: Double) -> Double { r < 20 ? r.rounded() : (r / 5).rounded() * 5 }

    /// Whether "about N" is within 15% of the ratio, so a whole count can stand for it.
    static func countFits(_ r: Double) -> Bool {
        let n = countNear(r)
        return n > 0 && max(n / r, r / n) <= 1.15
    }

    static func fraction(_ r: Double) -> String {
        switch r {
        case 0.72...: "three-quarters"
        case 0.6..<0.72: "two-thirds"
        case 0.4..<0.6: "half"
        case 0.29..<0.4: "a third"
        case 0.22..<0.29: "a quarter"
        default: "1/\(Int((1 / r).rounded()))"
        }
    }

    // MARK: Drawing the animal to scale

    /// Which way a measurement runs across a silhouette.
    enum Measure: Equatable, Decodable {
        /// Side to side: the picture's width is the measurement (a side view, wings spread level).
        case across
        /// Top to bottom, drawn as it is: a perched bird, a penguin, a tube worm.
        case upright
        /// Top to bottom, but drawn turned on its side: an animal seen from above, nose up.
        case turned
        /// The picture's width is only this share of the measurement: a coiled snake, an animal
        /// seen head-on, wings half open. Drawn beside the arrow rather than fitted to it.
        case loose(Double)
        /// Turned on its side as `turned`, then only this share of the measurement wide: an insect,
        /// frog or lobster seen from above, whose antennae, legs or claws reach past the body the
        /// measurement covers. Written `{"turn": share}`.
        case turnedLoose(Double)

        /// Drawn a quarter turn round.
        var isTurned: Bool {
            switch self {
            case .turned, .turnedLoose: true
            default: false
            }
        }

        /// Drawn beside the arrow, its ends not the arrow's ends.
        var isLoose: Bool {
            switch self {
            case .loose, .turnedLoose: true
            default: false
            }
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let share = try? container.decode(Double.self) {
                guard share > 0 else {
                    throw DecodingError.dataCorruptedError(in: container, debugDescription: "share must be positive")
                }
                self = .loose(share)
                return
            }
            if let turned = try? container.decode([String: Double].self) {
                guard turned.count == 1, let share = turned["turn"], share > 0 else {
                    throw DecodingError.dataCorruptedError(in: container, debugDescription: "expected {\"turn\": share}")
                }
                self = .turnedLoose(share)
                return
            }
            switch try container.decode(String.self) {
            case "h": self = .across
            case "v": self = .upright
            case "turn": self = .turned
            case let other:
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "unknown measure \(other)")
            }
        }
    }

    /// The animal's silhouette laid against its measuring arrow, in metres.
    struct Figure: Equatable {
        /// The silhouette's drawn size.
        var width: Double
        var height: Double
        /// What the arrow covers.
        var span: Double
        /// The arrow runs up the side instead of underneath.
        var vertical = false
        /// The silhouette is drawn turned a quarter turn (its top to the right).
        var turned = false
        /// The silhouette's two ends are the arrow's two ends.
        var guides = true
        /// How far in from the silhouette's left end the arrow starts, for one drawn beside it.
        var arrowStart = 0.0
    }

    /// How to draw the animal for this (length) comparison so the arrow measures what the fact
    /// says, whatever pose the silhouette is in.
    /// - aspect: width over height of the silhouette as bundled.
    /// - bodyLength, wingspan: the animal's other facts in metres, where it has them. They keep a
    ///   bird at its true size when the picture's pose doesn't match the fact (a perched bird's
    ///   wingspan, a soaring bird's length).
    func figure(aspect: Double, pose: Silhouettes.Pose = .init(), bodyLength: Double? = nil, wingspan: Double? = nil) -> Figure {
        let a = aspect > 0 ? aspect : 1
        let v = value
        /// The drawn size when `size` runs along the silhouette as `measure` says.
        func drawn(_ measure: Measure, _ size: Double) -> (width: Double, height: Double) {
            switch measure {
            case .across: return (size, size / a)
            case .upright: return (size * a, size)
            case .turned: return (size, size * a)
            case .loose(let share): return (size * share, size * share / a)
            case .turnedLoose(let share): return (size * share, size * share * a)
            }
        }

        switch dimension {
        case .tall:
            if case .loose(let share)? = pose.height {
                // Drawn beside a full-height arrow, standing on the same ground.
                return Figure(width: v * share * a, height: v * share, span: v, vertical: true, guides: false)
            }
            return Figure(width: v * a, height: v, span: v, vertical: true)
        case .long:
            var measure = pose.length
            if measure == nil, let wings = pose.wingspan, let wingspan, wingspan > 0, v > 0 {
                // Drawn with its wings open: keep it at its true size and let the arrow show the body.
                switch wings {
                case .across: measure = .loose(min(wingspan / v, 3))
                case .loose(let share): measure = .loose(min(share * wingspan / v, 3))
                case .upright, .turned, .turnedLoose: break
                }
            }
            // With no pose recorded, a picture much taller than it is wide is an animal standing
            // up or seen nose-up, so its length runs up the picture rather than across it.
            let m = measure ?? (a < 0.7 ? .upright : .across)
            let size = drawn(m, v)
            // Under the part it measures, and never past the picture's right end.
            let start = m.isLoose ? min(max(0, (pose.arrow ?? 0) * size.width), max(0, size.width - v)) : 0
            return Figure(width: size.width, height: size.height, span: v, vertical: m == .upright,
                          turned: m.isTurned, guides: !m.isLoose, arrowStart: start)
        case .wingspan:
            if let m = pose.wingspan {
                let size = drawn(m, v)
                return Figure(width: size.width, height: size.height, span: v, vertical: m == .upright,
                              turned: m.isTurned, guides: !m.isLoose)
            }
            // Wings folded: the bird at its true size (from its length) beside the arrow.
            var size: (width: Double, height: Double)
            if let bodyLength, bodyLength > 0 {
                let posed = pose.length ?? .across
                // Not turned here: its length runs up the picture.
                switch posed {
                case .turned: size = drawn(.upright, bodyLength)
                case .turnedLoose(let share): size = drawn(.upright, bodyLength * share)
                default: size = drawn(posed, bodyLength)
                }
            } else {
                // No length to go on: a bird at rest is a little under half its wingspan.
                size = drawn(a >= 1 ? .across : .upright, v * 0.45)
            }
            let longest = max(size.width, size.height)
            if longest > v {
                size = (width: size.width * v / longest, height: size.height * v / longest)
            }
            return Figure(width: size.width, height: size.height, span: v, guides: false)
        }
    }

    /// The animal's size and the familiar thing's as metric text ("6 m", "35 g"), for the
    /// reader's units to convert. Both in the same unit, the one that suits the bigger of the
    /// two, so they read against each other: never "30 oz" beside "2.2 lb", or "85 cm" beside "1.8 m".
    /// The animal's keeps the digits of the fact it was opened from: "1.15 m", not "1.1 m".
    var valueText: String { Self.text(value, kind: kind, scale: max(value, reference.size), asInFact: true) }
    var referenceText: String { Self.text(reference.size, kind: kind, scale: max(value, reference.size)) }

    /// - scale: the size that picks the unit (by default, the size itself).
    /// - asInFact: up to two decimals below 10 and one below 100, as in the articles' facts ("16.5 cm").
    static func text(_ v: Double, kind: Kind, scale: Double? = nil, asInFact: Bool = false) -> String {
        let s = scale ?? v
        func n(_ x: Double) -> String {
            // Below 1 (the smaller of two sizes in the bigger one's unit): two significant figures.
            if x > 0, x < 1 { return x.formatted(.number.precision(.significantDigits(1...2)).locale(Locale(identifier: "en_US"))) }
            if x >= 100 { return Int(x.rounded()).formatted() }
            if asInFact {
                return x.formatted(.number.precision(.fractionLength(0...(x < 10 ? 2 : 1))).locale(Locale(identifier: "en_US")))
            }
            return trimmed(String(format: x < 10 ? "%.1f" : "%.0f", x))
        }
        // The steps sit a little below 1 m and 1 kg: in US units, inches turn to feet at 36 (91 cm)
        // and ounces to pounds at 32 (907 g), and both sizes must stay on the same side of that.
        switch kind {
        case .length:
            if s < 0.01 { return "\(n(v * 1000)) mm" }
            if s < 0.9 { return "\(n(v * 100)) cm" }
            return "\(n(v)) m"
        case .weight:
            if s < 0.85 { return "\(n(v * 1000)) g" }
            if s < 1000 { return "\(n(v)) kg" }
            let t = n(v / 1000)
            return t == "1" ? "1 tonne" : "\(t) tonnes"
        }
    }
}
