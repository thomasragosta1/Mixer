import Foundation

extension Animal {
    /// What most people would call it: "ant", "bear", "frog". Two different ants are the same
    /// kind; so are two animals of one genus. Used to avoid showing two of a kind in a row.
    var kind: String { Self.kind(name: name, group: group) }

    var genus: String { scientificName.split(separator: " ").first.map(String.init) ?? scientificName }

    func isSameKind(as other: Animal) -> Bool {
        id != other.id && (kind == other.kind || genus == other.genus)
    }

    private static let synonyms: [String: String] = [
        "tortoise": "turtle", "toad": "frog", "bullfrog": "frog", "peeper": "frog", "newt": "salamander",
        "hawkmoth": "moth", "eagle-owl": "owl", "flies": "fly", "mayfly": "fly", "butterflies": "butterfly",
        "morpho": "butterfly", "lady": "butterfly", "cloak": "butterfly", "oakleaf": "butterfly",
        "darner": "dragonfly", "glider": "dragonfly", "snails": "snail", "antlions": "antlion",
        "bee-eaters": "bee-eater", "orca": "whale", "hammerhead": "shark",
    ]

    static func kind(name: String, group: AnimalGroup) -> String {
        let last = name.lowercased().split(separator: " ").last.map(String.init) ?? name.lowercased()
        let word = synonyms[last] ?? last
        // The group keeps a Komodo dragon apart from a blue dragon (a sea slug), and a sugar
        // glider (a possum) apart from a wandering glider (a dragonfly).
        return "\(group.rawValue):\(word)"
    }
}
