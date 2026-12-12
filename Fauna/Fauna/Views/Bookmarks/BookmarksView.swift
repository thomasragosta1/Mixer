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

    var body: some View {
        AnimalPhoto(animal: animal, size: dynamicTypeSize.isAccessibilitySize ? .hero : .card)
            .aspectRatio(0.78, contentMode: .fit)
            .overlay {
                LinearGradient(colors: [.clear, .clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(animal.name)
                        .font(dynamicTypeSize.isAccessibilitySize ? FaunaFont.display(.title3) : FaunaFont.display(19))
                        .foregroundStyle(.white)
                        // Room for the longest names ("Christmas Island Forest Skink"), and a
                        // long word draws a little smaller rather than being cut short.
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 3)
                        .minimumScaleFactor(0.85)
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
}
