import SwiftUI
import MapKit

/// An animal's Wikipedia lead photo, filling its frame. Shows tinted art while loading or offline.
struct AnimalPhoto: View {
    let animal: Animal
    var size: WikiImages.Size = .card
    @State private var image: UIImage?
    /// The animal and size `image` was loaded for.
    @State private var loadedKey: String?
    /// Bumped to try a failed load again when the app comes back to the foreground.
    @State private var retry = 0
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Rectangle()
            .fill(LinearGradient(colors: animal.group.gradient, startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        // A photo keeps its true colours under Smart Invert.
                        .accessibilityIgnoresInvertColors()
                        // A photo scaled to fill spills past its frame; it must never take taps,
                        // or a wide photo steals them from the card beside it.
                        .allowsHitTesting(false)
                        .transition(.opacity.animation(.easeOut(duration: 0.45)))
                } else {
                    Image(systemName: animal.group.symbol)
                        .font(.system(size: 64, weight: .regular))
                        .foregroundStyle(.white.opacity(0.18))
                }
            }
            .clipped()
            // clipped() only trims the drawing: a wide photo scaled to fill still takes taps
            // beyond the frame, stealing them from neighbouring cards. Limit taps to the frame.
            .contentShape(Rectangle())
            .task(id: animal.id + "\(size.rawValue)#\(retry)") {
                // This runs again every time the view comes back on screen (a tab switch, a
                // swipe back), not only for a new animal: keep the photo that's already there
                // rather than flashing the placeholder.
                let key = animal.id + "\(size.rawValue)"
                if loadedKey == key, image != nil { return }
                if loadedKey != key { image = nil }
                let loaded = await WikiImages.shared.image(for: animal.wikipediaTitle, size: size)
                // Moved on to another animal while this one loaded: its photo isn't wanted.
                guard !Task.isCancelled else { return }
                loadedKey = key
                withAnimation(.easeOut(duration: 0.45)) { image = loaded }
            }
            // Loaded while offline: try again when the connection returns, and on coming back to
            // the app, when it may have returned meanwhile.
            .onChange(of: scenePhase) { _, phase in
                if phase == .active, loadedKey != nil, image == nil { retry += 1 }
            }
            .onChange(of: Connectivity.shared.isOnline) { _, online in
                if online, loadedKey != nil, image == nil { retry += 1 }
            }
            .accessibilityHidden(true)
    }
}

/// Lays out children left to right, wrapping onto new lines.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.reduce(0) { $0 + $1.height } + CGFloat(max(0, rows.count - 1)) * lineSpacing
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = measure(subviews[index], within: bounds.width)
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2),
                                      proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    /// A child's natural, one-line size, unless that is wider than a whole row (as a long chip
    /// is at large text sizes): then it is offered the row's width, so its text wraps instead
    /// of running off the edge.
    private func measure(_ view: LayoutSubview, within width: CGFloat) -> CGSize {
        let ideal = view.sizeThatFits(.unspecified)
        guard width.isFinite, width > 0, ideal.width > width else { return ideal }
        return view.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for (i, view) in subviews.enumerated() {
            let size = measure(view, within: width)
            let extra = rows[rows.count - 1].indices.isEmpty ? size.width : size.width + spacing
            if rows[rows.count - 1].width + extra > width, !rows[rows.count - 1].indices.isEmpty {
                rows.append(Row())
            }
            let added = rows[rows.count - 1].indices.isEmpty ? size.width : size.width + spacing
            rows[rows.count - 1].indices.append(i)
            rows[rows.count - 1].width += added
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height)
        }
        return rows.filter { !$0.indices.isEmpty }
    }
}

/// A selectable capsule with an SF Symbol, used for focus filters.
struct SelectChip: View {
    let title: String
    let symbol: String
    let tint: Color
    /// The label's colour on the tint once selected. White reads on every fill but yellow.
    var onTint: Color = .white
    /// The text size the chip stops growing at.
    var largest: DynamicTypeSize = .accessibility2
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        // A capsule for a one-line label, as ever. A label that large text has wrapped onto
        // more lines gets corners that stop at 26 pt, so they don't cut into the words.
        let shape = RoundedRectangle(cornerRadius: 26, style: .circular)
        Button {
            Haptics.select()
            action()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isOn ? "checkmark" : symbol)
                    .font(.footnote.weight(.bold))
                    .contentTransition(.symbolEffect(.replace))
                    // Decoration: being chosen is said by the selected trait.
                    .accessibilityHidden(true)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.leading)
            }
            // Beyond AX2, "Invertebrates" (and at AX5 "Amphibians") no longer fits a line of the Focus
            // card, even alone, and breaks mid-word; the chips stop growing there, like the highlight pill
            // (and at AX1 where the row is narrower still).
            .dynamicTypeSize(...largest)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .foregroundStyle(isOn ? onTint : .primary)
            .background {
                shape
                    .fill(isOn ? AnyShapeStyle(tint) : AnyShapeStyle(Material.thinMaterial))
                shape
                    .strokeBorder(isOn ? .clear : Color.primary.opacity(0.08))
            }
            .contentShape(shape)
        }
        .buttonStyle(PressableStyle())
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: isOn)
    }
}

/// Compact IUCN label like "EN · Endangered".
struct StatusPill: View {
    let status: ConservationStatus
    var onDark = false

    var body: some View {
        if onDark {
            label
                .foregroundStyle(.white)
                .background(.ultraThinMaterial, in: Capsule())
                .environment(\.colorScheme, .dark)
        } else {
            label
                .foregroundStyle(.primary)
                .background(status.color.opacity(0.14), in: WrappingCapsule())
        }
    }

    private var label: some View {
        HStack(spacing: 6) {
            Circle().fill(status.color).frame(width: 8, height: 8)
            Text(status.title)
                .font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Conservation status: \(status.title)")
    }
}

struct GroupPill: View {
    let group: AnimalGroup
    var body: some View {
        Label(group.singular, systemImage: group.symbol)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .foregroundStyle(.white)
            .background(.ultraThinMaterial, in: Capsule())
            .environment(\.colorScheme, .dark)
    }
}

/// The seven-step Red List scale with the animal's category raised and labeled.
struct ConservationScale: View {
    let status: ConservationStatus
    /// A family or genus rather than one species (its scientific name is a single word).
    var isGroup = false
    /// The step being held down: its name shows in place of this animal's until it's let go.
    /// Gesture state, so it also clears when the system takes the touch away mid-hold (a call,
    /// a swipe to another app), which never reports the drag as ended.
    @GestureState private var held: ConservationStatus? = nil
    /// The step VoiceOver has moved to by swiping up or down, the same as holding it down.
    /// Cleared once VoiceOver moves on, so the heading goes back to this animal's own category.
    @State private var explored: ConservationStatus? = nil
    @AccessibilityFocusState private var voiceOverHere: Bool
    @State private var rowWidth: CGFloat = 1
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.legibilityWeight) private var legibilityWeight

    /// The headline, or at accessibility sizes a little smaller where a category ("Endangered" at AX4 on
    /// a 320-point screen) is wider than the card: sized for all of them, so it doesn't change as the
    /// finger slides.
    private var titleFont: Font {
        // The row's width is 1 until it has been measured.
        guard dynamicTypeSize.isAccessibilitySize, rowWidth > 1 else { return .headline }
        let fitted = WholeWords.size(ConservationStatus.scale.map(\.title) + [status.title],
                                     full: WholeWords.pointSize(.headline, at: dynamicTypeSize), room: rowWidth) {
            WholeWords.font($0, WholeWords.measuring(.semibold, bold: legibilityWeight == .bold))
        }
        return fitted.map { Font.system(size: $0, weight: .semibold) } ?? .headline
    }

    /// "Least concern" and "Extinct" share a line, which at AX5 a 320-point screen can't fit whole.
    private var endsLargest: DynamicTypeSize { rowWidth > 1 && rowWidth < 290 ? .accessibility3 : .accessibility5 }

    /// The step being held, else this animal's own category (on the scale or not).
    private var shown: ConservationStatus { held ?? explored ?? status }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // The full name of this animal's category (or of the step being held). Categories off
            // the scale, like Not Evaluated, show in plain black.
            Text(shown.title)
                .font(titleFont)
                .foregroundStyle(shown.scaleIndex == nil ? Color.primary : shown.textColor)
                .contentTransition(.opacity)
                .animation(.easeInOut(duration: 0.15), value: shown)
                .accessibilityIdentifier("status.name")
            HStack(spacing: 4) {
                ForEach(ConservationStatus.scale, id: \.self) { step in
                    let current = step == status
                    let pressed = step == held
                    VStack(spacing: 6) {
                        Text(step.rawValue)
                            .font(.system(size: current ? 13 : 11, weight: .bold, design: .rounded))
                            .foregroundStyle(current ? step.onColor : step.textColor)
                            .frame(maxWidth: .infinity)
                            .frame(height: current ? 34 : 26)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(current ? AnyShapeStyle(step.color) : AnyShapeStyle(step.color.opacity(pressed ? 0.35 : 0.15)))
                            )
                            .shadow(color: current ? step.color.opacity(0.45) : .clear, radius: 8, y: 4)
                            .scaleEffect(pressed ? 1.08 : 1)
                            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: pressed)
                    }
                    .frame(height: 34, alignment: .bottom)
                    .accessibilityIdentifier("scale.\(step.rawValue)")
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowWidth = $0 }
            .contentShape(Rectangle())
            // Touch anywhere on the row and slide: the step under the finger lights up and its
            // name shows above. Only left-right position matters, so it stays lit if the finger
            // drifts below the row, and the row never scrolls the page.
            .highPriorityGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .updating($held) { value, state, _ in
                        let steps = ConservationStatus.scale
                        let i = Int((value.location.x / max(rowWidth, 1)) * CGFloat(steps.count))
                        let step = steps[min(max(i, 0), steps.count - 1)]
                        if step != state { Haptics.select(); state = step }
                    }
            )
            HStack {
                Text("Least concern")
                Spacer()
                Text("Extinct")
            }
            .font(.caption2)
            .dynamicTypeSize(...endsLargest)
            .foregroundStyle(.secondary)
            if status.scaleIndex == nil {
                Text(isGroup ? "The IUCN has not placed this group on the scale."
                             : "The IUCN has not placed this species on the scale.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("IUCN Red List: \(status.title)")
        .accessibilityValue(explored.map { $0 == status ? "" : "Showing \($0.title)" } ?? "")
        .accessibilityHint("Swipe up or down to hear the other categories.")
        .accessibilityAdjustableAction { direction in
            let steps = ConservationStatus.scale
            let from = steps.firstIndex(of: explored ?? status)
            let next: Int
            switch direction {
            case .increment: next = from.map { $0 + 1 } ?? 0
            case .decrement: next = from.map { $0 - 1 } ?? steps.count - 1
            @unknown default: return
            }
            guard steps.indices.contains(next) else { return }
            explored = steps[next]
        }
        .accessibilityFocused($voiceOverHere)
        .onChange(of: voiceOverHere) { _, here in
            if !here { explored = nil }
        }
    }
}

/// A satellite picture of the animal's home range with a marker in the middle.
///
/// A live 3D map loads slowly (especially zoomed out to a whole ocean), so this renders a flat
/// snapshot and keeps it on disk for a month; meanwhile it appears instantly.
struct RangeMap: View {
    let animal: Animal
    @State private var image: UIImage?
    @State private var unavailable = false
    /// Bumped to try again when the app comes back to the foreground after an offline attempt.
    @State private var retry = 0
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        // Offline at an accessibility text size, the notice needs the whole card: the marker and
        // the Maps credit (there's no map to credit) would be drawn over its lines.
        let bare = unavailable && image == nil && dynamicTypeSize.isAccessibilitySize
        return GeometryReader { geo in
            ZStack {
                Rectangle().fill(Color(red: 0.12, green: 0.16, blue: 0.2))
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        // Satellite imagery is a photo too: no negative under Smart Invert.
                        .accessibilityIgnoresInvertColors()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .transition(.opacity)
                } else if unavailable {
                    // Offline with no saved map: say so instead of spinning forever.
                    Label("Map appears when you're online", systemImage: "wifi.slash")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.7))
                        // Wraps inside the card, and stops growing before it would outgrow it.
                        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
                        .padding(.horizontal, 16)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .padding(.top, 14)
                } else {
                    ProgressView().tint(.white)
                }
                if !bare {
                    marker
                    // Apple requires its maps to be credited.
                    Text("\u{F8FF}Maps")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.3), in: Capsule())
                        .padding(8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .accessibilityLabel("Apple Maps")
                }
            }
            .task(id: "\(animal.id)#\(retry)") {
                let size = CGSize(width: max(geo.size.width, 1), height: max(geo.size.height, 1))
                let loaded = await RangeSnapshots.shared.image(for: animal, size: size)
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.3)) { image = loaded }
                unavailable = loaded == nil
            }
        }
        // Offline the first time: try again when the connection returns, and on coming back to
        // the app, when it may have returned meanwhile.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, unavailable { retry += 1 }
        }
        .onChange(of: Connectivity.shared.isOnline) { _, online in
            if online, unavailable { retry += 1 }
        }
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Map of the \(animal.name)'s range: \(animal.range)")
    }

    private var marker: some View {
        ZStack {
            Circle().fill(animal.group.color.opacity(0.3)).frame(width: 54, height: 54)
            Circle().fill(animal.group.color).frame(width: 30, height: 30)
                .overlay(Circle().strokeBorder(.white, lineWidth: 2))
            Image(systemName: animal.group.symbol)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(animal.group.onColor)
        }
        .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
    }
}

/// Renders range map snapshots and keeps them for a while.
actor RangeSnapshots {
    static let shared = RangeSnapshots()
    /// How long a saved map may be used. Apple's terms allow map data to be stored only
    /// temporarily, so an older one is deleted and drawn again when it's next needed.
    static let lifetime: TimeInterval = 30 * 24 * 60 * 60
    /// A reader looks at one map at a time; a few are kept for going back and forth.
    private let memory: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 12
        return cache
    }()
    /// Like the photos, maps are kept in Application Support (not Caches, which iOS may empty,
    /// taking the offline maps with it) and left out of backups, since they can be drawn again.
    private let dir: URL? = {
        let files = FileManager.default
        guard let support = try? files.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                           appropriateFor: nil, create: true) else { return nil }
        var d = support.appendingPathComponent("RangeMaps", isDirectory: true)
        // Maps drawn by earlier versions sat in Caches: bring them along rather than lose them.
        // (Fails, harmlessly, once there's nothing left to move.)
        if let caches = files.urls(for: .cachesDirectory, in: .userDomainMask).first {
            try? files.moveItem(at: caches.appendingPathComponent("RangeMaps", isDirectory: true), to: d)
        }
        try? files.createDirectory(at: d, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? d.setResourceValues(values)
        return d
    }()

    /// Whether a map saved then may still be shown. One dated well ahead of now was saved while
    /// the clock was wrong: its age can't be known, so it isn't kept either.
    static func isFresh(savedAt: Date, now: Date = .now) -> Bool {
        let age = now.timeIntervalSince(savedAt)
        return age < lifetime && age > -24 * 60 * 60
    }

    /// Deletes the saved maps that are too old to keep, whichever animal and size they're for.
    func removeExpired(now: Date = .now) {
        guard let dir, let files = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for file in files where !Self.isFresh(file, now: now) {
            try? FileManager.default.removeItem(at: file)
            memory.removeObject(forKey: file.deletingPathExtension().lastPathComponent as NSString)
        }
    }

    private static func isFresh(_ file: URL, now: Date = .now) -> Bool {
        guard let saved = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        else { return false }
        return isFresh(savedAt: saved, now: now)
    }

    /// The map saved under this key, unless it's too old to use.
    private func saved(_ key: String) -> UIImage? {
        guard let file = file(key), Self.isFresh(file), let data = try? Data(contentsOf: file) else { return nil }
        return UIImage(data: data)
    }

    /// Renders maps ahead of time so they're there offline. They go to disk only: keeping each
    /// one in memory as well would hold bitmaps nobody is looking at.
    func prefetch(_ animals: [Animal], size: CGSize) async {
        for animal in animals {
            if Task.isCancelled { return }
            let key = Self.key(animal, size)
            if let file = file(key), Self.isFresh(file) { continue }
            _ = await render(animal, size: size, key: key)
        }
    }

    func image(for animal: Animal, size: CGSize) async -> UIImage? {
        let key = Self.key(animal, size)
        if let hit = memory.object(forKey: key as NSString) { return hit }
        if let img = saved(key) {
            memory.setObject(img, forKey: key as NSString)
            return img
        }
        guard let img = await render(animal, size: size, key: key, current: true) else {
            // Offline, with the map saved only under the earlier key (from before an app update):
            // shown until it can be drawn again, rather than no map at all.
            return saved(Self.earlierKey(animal, size))
        }
        memory.setObject(img, forKey: key as NSString)
        return img
    }

    /// Where the map is centred and how much it shows are part of the key, so a content update
    /// that moves an animal's map draws it again instead of showing the old one for good.
    static func key(_ animal: Animal, _ size: CGSize) -> String {
        let c = animal.coordinate
        return "\(animal.id)@\(c.latitude),\(c.longitude),\(animal.mapSpan)-\(Int(size.width))x\(Int(size.height))-v1"
    }

    /// The key maps were saved under before it said where the map is centred.
    private static func earlierKey(_ animal: Animal, _ size: CGSize) -> String {
        "\(animal.id)-\(Int(size.width))x\(Int(size.height))-v1"
    }

    /// Maps of an animal at this size that won't be shown again once the new one is saved: the
    /// one under the earlier key, and, when `animal` is known to be current (it's on screen),
    /// any drawn before its location changed. A prefetch run may still hold the animal as it was
    /// before a content update, so it never takes those: it could take the new map.
    private func dropOlderMaps(of animal: Animal, size: CGSize, keeping key: String, current: Bool) {
        guard let dir, let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        let tail = "-\(Int(size.width))x\(Int(size.height))-v1.jpg"
        for name in names where name.hasSuffix(tail) && name != key + ".jpg"
            && (name == Self.earlierKey(animal, size) + ".jpg" || (current && name.hasPrefix(animal.id + "@"))) {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    private func file(_ key: String) -> URL? { dir?.appendingPathComponent(key + ".jpg") }

    /// Draws the map and saves it to disk. Nil when it can't be drawn, as when offline.
    private func render(_ animal: Animal, size: CGSize, key: String, current: Bool = false) async -> UIImage? {
        let options = MKMapSnapshotter.Options()
        let lat = animal.coordinate.latitude
        // Keep the region inside the valid latitude range so wide ocean views still render.
        let latSpan = max(1, min(animal.mapSpan, 170 - 2 * abs(lat)))
        options.region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: lat, longitude: animal.coordinate.longitude),
            span: MKCoordinateSpan(latitudeDelta: latSpan, longitudeDelta: min(latSpan * 1.6, 359)))
        options.size = size
        options.mapType = .satellite
        options.pointOfInterestFilter = .excludingAll
        guard let snapshot = try? await MKMapSnapshotter(options: options).start() else { return nil }
        let img = snapshot.image
        // Atomic, so a map cut short by the app closing is never left behind to be shown forever.
        if let file = file(key), let data = img.jpegData(compressionQuality: 0.8),
           (try? data.write(to: file, options: .atomic)) != nil {
            dropOlderMaps(of: animal, size: size, keeping: key, current: current)
        }
        return img
    }
}

/// "Photo: Jane Smith, CC BY-SA 4.0", loaded from Wikimedia Commons; taps open the file's page.
struct PhotoCreditLine: View {
    let animal: Animal
    var onDark = false
    /// The most lines the credit may take: nil for as many as it needs. The licence comes last,
    /// so a credit cut short loses it; only the full-screen photo, where it shares the bottom
    /// with the animal's name, keeps to a few lines.
    var lineLimit: Int? = nil
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var credit: PhotoCredit?
    /// The credit couldn't be looked up (offline); bumping `retry` tries again.
    @State private var missing = false
    @State private var retry = 0

    var body: some View {
        // Always render something: SwiftUI doesn't run .task on a view with no content,
        // so an empty placeholder would never load the credit.
        Button {
            if let credit { openURL(credit.pageURL) }
        } label: {
            WholeWordsText(text: credit?.line ?? "Photo: Wikimedia Commons", style: .caption2, font: .caption2)
                .lineLimit(lineLimit)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(onDark ? Color.white.opacity(0.85) : Color.secondary)
        }
        .buttonStyle(.plain)
        .disabled(credit == nil)
        .accessibilityHint("Opens the photo's page on Wikimedia Commons")
        .task(id: "\(animal.id)#\(retry)") {
            let found = await WikiImages.shared.credit(for: animal.wikipediaTitle)
            guard !Task.isCancelled else { return }
            credit = found
            missing = found == nil
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, missing { retry += 1 }
        }
        .onChange(of: Connectivity.shared.isOnline) { _, online in
            if online, missing { retry += 1 }
        }
    }
}

/// Lays content out to fill the space it's given, but scrolls when it can't fit, as with the
/// largest accessibility text sizes; otherwise buttons end up off screen and unreachable.
struct ScrollIfNeeded<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
                .scrollIndicators(.hidden)
        }
    }
}
