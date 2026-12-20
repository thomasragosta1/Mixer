import SwiftUI

/// Favourite animals, saved with the bookmark under the "more" button at the top right of any article.
struct BookmarksView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Two cards across; one at accessibility text sizes, where two leave the captions a few letters wide.
    private var columns: [GridItem] {
        dynamicTypeSize.isAccessibilitySize
            ? [GridItem(.flexible())]
            : [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.bookmarkedAnimals.isEmpty {
                    ContentUnavailableView {
                        Label("No bookmarks yet", systemImage: "bookmark")
                    } description: {
                        Text("Tap the dots at the top right of any article, then the bookmark, to keep your favourite animals here.")
                    }
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 14) {
                            ForEach(store.bookmarkedAnimals) { animal in
                                NavigationLink(value: animal) {
                                    BookmarkCard(animal: animal)
                                }
                                .buttonStyle(PressableStyle())
                                .contextMenu {
                                    Button(role: .destructive) {
                                        withAnimation(.smooth) { store.toggleBookmark(animal) }
                                    } label: {
                                        Label("Remove bookmark", systemImage: "bookmark.slash")
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.top, 8)
                        .padding(.bottom, 32)
                    }
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Bookmarks")
            .navigationDestination(for: Animal.self) { AnimalArticleView(animal: $0, mode: .journal) }
        }
    }
}

private struct BookmarkCard: View {
    let animal: Animal
    /// At accessibility text sizes the grid has one column: the card is about twice as wide, so
    /// it takes the larger photo, and the name grows with the text so it stays above the caption.
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.legibilityWeight) private var legibilityWeight
    @State private var cardWidth: CGFloat = 0

    var body: some View {
        AnimalPhoto(animal: animal, size: dynamicTypeSize.isAccessibilitySize ? .hero : .card)
            .aspectRatio(0.78, contentMode: .fit)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { cardWidth = $0 }
            .overlay {
                LinearGradient(colors: [.clear, .clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(animal.name)
                        .font(nameFont)
                        .foregroundStyle(.white)
                        // Room for the longest names ("Christmas Island Forest Skink"), and a
                        // long name draws a little smaller rather than being cut short ("Rabbs'
                        // Fringe-limbed Treefrog" on a 320-point screen needs about three quarters).
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 3)
                        .minimumScaleFactor(0.7)
                        .multilineTextAlignment(.leading)
                    Text(animal.group.title)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.75))
                }
                .padding(14)
            }
            .overlay(alignment: .topTrailing) {
                Image(systemName: "bookmark.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.faunaGold)
                    .padding(8)
                    .background(.ultraThinMaterial, in: Circle())
                    .environment(\.colorScheme, .dark)
                    .padding(10)
            }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .shadow(color: .black.opacity(0.12), radius: 10, y: 6)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(animal.name), bookmarked")
    }

    /// The title style at accessibility sizes, else 19 points; smaller when the name's longest word
    /// is wider than the card, so no name breaks mid-word. Two columns on a 320-point screen leave
    /// 107 points, and "Hippopotamus" is 134 at 19 points; at AX4 and AX5 the one column is too
    /// narrow for it too.
    private var nameFont: Font {
        let ax = dynamicTypeSize.isAccessibilitySize
        let standard = ax ? FaunaFont.display(.title3) : FaunaFont.display(19)
        let room = cardWidth - 28
        guard room > 0 else { return standard }
        let full: CGFloat = ax ? UIFont.preferredFont(forTextStyle: .title3, compatibleWith:
            UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))).pointSize : 19
        let words = animal.name.replacingOccurrences(of: "-", with: "- ").split(separator: " ").map(String.init)
        func widest(_ size: CGFloat) -> CGFloat {
            let base = UIFont.systemFont(ofSize: size, weight: legibilityWeight == .bold ? .heavy : .bold)
            let font = base.fontDescriptor.withDesign(.serif).map { UIFont(descriptor: $0, size: size) } ?? base
            return words.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        }
        guard widest(full) > room else { return standard }
        // Scaled down with a point of slack, then a point at a time while still too wide: the serif
        // is drawn a little wider at smaller sizes (optical size, tracking).
        var size = floor(full * (room - 1) / widest(full))
        while size > 11, widest(size) > room { size -= 1 }
        return FaunaFont.display(size)
    }
}
