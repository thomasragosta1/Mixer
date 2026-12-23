import UIKit

/// Silhouettes from PhyloPic (phylopic.org), bundled as `sil-<id>.png` with their credits in
/// `silhouettes.json`. Some animals use a close relative's silhouette.
enum Silhouettes {
    struct Credit: Decodable, Hashable {
        let author: String
        let license: String
        let licenseURL: String
        let page: String
        let taxon: String
        let match: String
        /// Retouched after download (a stray mark erased), which the CC BY licences ask to be said.
        var edited: Bool? = nil
    }

    static let credits: [String: Credit] = {
        guard let url = Bundle.main.url(forResource: "silhouettes", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: Credit].self, from: data)) ?? [:]
    }()

    /// How a silhouette is posed, where it isn't a plain side view (`silhouette-poses.json`).
    /// PhyloPic's drawings come nose-up, perched, coiled or in flight, so which way an animal's
    /// length or wingspan runs across its picture has to be recorded for each.
    struct Pose: Decodable, Equatable {
        var length: SizeComparison.Measure?
        var wingspan: SizeComparison.Measure?
        /// For a height: the picture's height as a share of it, where the picture can't stand at
        /// the measured height (arms raised or horns above the shoulder, over 1; on all fours,
        /// under 1). Only a share is read; any other height is the whole picture, upright.
        var height: SizeComparison.Measure?
        /// For a length drawn as a share: where its arrow starts across the picture, as a share of
        /// the picture's width, when what it measures doesn't start at the picture's left end (a cat
        /// facing right with its tail out behind, a bat's body between its wings). 1 ends the arrow
        /// at the picture's right end. With none, the arrow starts at the left end.
        var arrow: Double?
    }

    static let poses: [String: Pose] = {
        guard let url = Bundle.main.url(forResource: "silhouette-poses", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: Pose].self, from: data)) ?? [:]
    }()

    static func pose(for id: String) -> Pose { poses[id] ?? Pose() }

    /// A second picture of a bird, bat or butterfly with its wings open (`sil-<id>-wings`), for its
    /// wingspan: the main one is usually perched or folded, which can't show a wingspan.
    static func wingsID(for id: String) -> String { id + "-wings" }

    /// A second picture of a snake or lizard stretched out (`sil-<id>-long`), for its length: a coiled
    /// one is drawn far smaller than the thing it's said to be longer than.
    static func longID(for id: String) -> String { id + "-long" }

    static func image(for id: String) -> UIImage? {
        guard let url = Bundle.main.url(forResource: "sil-\(id)", withExtension: "png"),
              let image = UIImage(contentsOfFile: url.path) else { return nil }
        return image.withRenderingMode(.alwaysTemplate)
    }

    /// "Silhouette: Jagged Fang Designs, CC0, via PhyloPic" (noting when it's a relative's).
    static func creditLine(for id: String) -> String? {
        guard let c = credits[id] else { return nil }
        let relative = c.match.hasPrefix("species") ? "" : " (\(c.taxon))"
        return "Silhouette\(relative): \(c.author), \(c.license), via PhyloPic\(edited(c))."
    }

    private static func edited(_ c: Credit) -> String { c.edited == true ? ", edited" : "" }

    /// The same credit, with the licence's name linking to its terms and "PhyloPic" to the
    /// silhouette's own page there: the CC BY licences ask for both.
    static func credit(for id: String) -> AttributedString? {
        guard let c = credits[id] else { return nil }
        let relative = c.match.hasPrefix("species") ? "" : " (\(c.taxon))"
        var license = AttributedString(c.license)
        license.link = URL(string: c.licenseURL)
        var source = AttributedString("PhyloPic")
        source.link = URL(string: c.page)
        var line = AttributedString("Silhouette\(relative): \(c.author), ")
        line += license
        line += AttributedString(", via ")
        line += source
        line += AttributedString("\(edited(c)).")
        return line
    }
}
