import SwiftUI

/// The full reading experience for one animal: stretchy photo header, condensed article,
/// facts, range map, Red List status, ways to help, and (on Today) the quiz to unlock another.
struct AnimalArticleView: View {
    enum Mode { case today, journal }

    @Environment(AppStore.self) private var store
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @Environment(\.colorScheme) private var colorScheme
    /// The animal as the page was opened with it. A page pushed from the Journal, Bookmarks or a
    /// quiz card holds a copy that a content update doesn't reach, so the page reads `animal`.
    private let passed: Animal
    /// The library's current copy: corrected text and re-anchored highlights reach an open page.
    private var animal: Animal { store.animal(passed.id) ?? passed }
    var mode: Mode = .today
    /// Starts the unlock quiz; Today supplies it so the quiz outlives this view when the next animal arrives.
    var onStartQuiz: (() -> Void)? = nil
    /// True once the photo has scrolled away, to fade in a frosted bar behind the status bar.
    @State private var pastHero = false
    /// The photo's position before any scrolling.
    @State private var heroRestY: CGFloat?
    @State private var heroImage: UIImage?
    /// The photo couldn't be loaded (offline); bumping `heroRetry` tries again.
    @State private var heroMissing = false
    @State private var heroRetry = 0
    @Environment(\.scenePhase) private var scenePhase
    @State private var viewSize: CGSize = CGSize(width: 393, height: 852)
    @State private var topInset: CGFloat = 59
    /// The page's visible height and the find bar's, to place a match in a paragraph taller than the gap between them.
    @State private var scrollHeight: CGFloat = 0
    @State private var findBarHeight: CGFloat = 0
    @State private var showPhoto = false
    /// First tap on "Unlock it now" arms it; a second tap within a few seconds unlocks.
    @State private var unlockArmed = false
    /// How tall the floating "unlocks tomorrow" bar is, so the page can leave room for it.
    @State private var pillHeight: CGFloat = 60
    /// A length or weight tapped in the facts: shown against something familiar.
    @State private var comparison: SizeComparison?
    /// Highlighting and find in page.
    @State private var reader: ArticleReader
    /// An unquizzed animal picked at the end of a quiz, opened once the quiz closes.
    @State private var readNext: Animal?
    @FocusState private var findFocused: Bool
    /// The article's actions (highlight, find, share, bookmark) dropped down from the "more"
    /// button at the top right.
    @State private var moreOpen = false
    /// Where the "more" button sits on screen, so its actions drop from right under it.
    @State private var moreFrame = CGRect(x: 341, y: 60, width: 36, height: 36)
    /// The hide/show pill under the highlighter, opened by touching and holding it.
    @State private var highlightMenu = false
    /// The finger, still down after the hold, has slid onto the pill.
    @State private var menuHover = false
    @State private var holdOpenedMenu = false

    init(animal: Animal, mode: Mode = .today, onStartQuiz: (() -> Void)? = nil) {
        self.passed = animal
        self.mode = mode
        self.onStartQuiz = onStartQuiz
        _reader = State(initialValue: ArticleReader(animal: animal))
    }

    /// Tap twice to unlock early: the first tap asks for the second.
    private func tapUnlock() {
        if unlockArmed {
            unlockNow()
        } else {
            Haptics.tap()
            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { unlockArmed = true }
        }
    }

    /// Unlocks straight away: the second tap, or the one-step action offered to VoiceOver,
    /// Switch Control and Voice Control, where two quick taps are hard to do.
    private func unlockNow() {
        unlockArmed = false
        Haptics.success()
        withAnimation(.smooth) { _ = store.unlockReservedNow(after: animal) }
        Task { await Reminders.reschedule(store) }
        // The whole page is another animal's now, and the button that brought it is gone: VoiceOver
        // starts again from the top. Does nothing without it.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(700))
            UIAccessibility.post(notification: .screenChanged, argument: nil)
        }
    }

    /// On Today, once this animal's quiz is passed and the reader chose to wait: the next animal.
    private var waitingNext: Animal? {
        guard mode == .today, animal.id == store.currentAnimal?.id, store.isWaitingForTomorrow else { return nil }
        return store.reservedNext
    }

    /// The photo is shown whole: the header takes the photo's own shape (within sensible limits)
    /// and any leftover space is filled with a soft blur of the same photo.
    private var heroHeight: CGFloat {
        let w = viewSize.width
        let ratio = heroImage.map { $0.size.height / max($0.size.width, 1) } ?? 0.75
        let top = topInset + controlsHeight
        let natural = w * ratio + top
        return min(max(natural, w * 0.62 + top), viewSize.height * 0.75)
    }
    /// The row of toolbar buttons under the status bar. The photo starts below it, so the
    /// buttons sit on a soft blur of the photo instead of covering the animal.
    private let controlsHeight: CGFloat = 50
    private var accent: Color { animal.group.color }
    /// The width of the page's text, 22 points in from either edge.
    private var textWidth: CGFloat { viewSize.width - 44 }
    private var tagline: String { "“\(store.measured(animal.tagline))”" }
    /// The text size the pills and chips stop growing at: on a 320-point screen "invertebrate" and
    /// "Antarctica" are wider than their line at the largest sizes.
    private var pillsLargest: DynamicTypeSize { viewSize.width < 375 ? .accessibility3 : .accessibility5 }

    var body: some View {
        // No bar across the top: the photo runs up under the status bar, and the one button
        // over it carries its own frosted circle so it reads over photo and text alike.
        article
            .background(Color(.systemBackground))
            .ignoresSafeArea(edges: .top)
        // Once today's quiz is passed, the waiting animal can float: the article has been read.
        // An overlay, not a safe-area inset, so showing it never moves the page.
        .overlay(alignment: .bottom) {
            if reader.finding {
                findBar
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { findBarHeight = $0 }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            } else if reader.highlighting, reader.showingTip {
                highlightBanner
                    // Like the tomorrow bar: it grows with the text, but only so far, so the tip
                    // never covers the sentences it says to tap.
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            } else if let next = waitingNext {
                TomorrowPill(animal: next, armed: unlockArmed, tap: tapUnlock, unlockNow: unlockNow)
                    // A floating bar over the page: it grows with the text, but only so far, so it
                    // never hides the article it sits on. The card at the end of the page says it in full.
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    // The bar grows with the text size; the page leaves room for it as it is.
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pillHeight = $0 }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 10)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: waitingNext?.id)
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: reader.finding)
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: reader.highlighting)
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: reader.showingTip)
        .overlay(alignment: .topLeading) { moreMenu }
        .overlay(alignment: .topTrailing) { highlightMenuPill }
        // Coming back to the page (from another tab, say) finds the actions put away.
        .onDisappear { moreOpen = false; highlightMenu = false }
        // There's no back button on screen: the escape gesture (VoiceOver's two-finger scrub,
        // Switch Control's and Full Keyboard Access's escape) puts away find, or goes back from
        // a page opened from the Journal. (The open actions have their own escape.)
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { escape() }
        .environment(reader)
        .navigationDestination(item: $readNext) { AnimalArticleView(animal: $0, mode: .journal) }
        .onChange(of: reader.query) { reader.index = 0; reader.refresh(measured: store.measured) }
        // A content update can correct this animal's text while its page is open: find follows it.
        // Also on first appearance: a page opened from an older copy (a quiz's cards) reads the new one.
        .onChange(of: animal, initial: true) { _, new in
            guard reader.animal != new else { return }
            reader.animal = new
            reader.refresh(measured: store.measured)
        }
        // Matches are counted in the units on screen, so a change of units means a recount.
        .onChange(of: store.imperialKinds) { reader.refresh(measured: store.measured) }
        // A tapped reminder closes the photo and the size comparison, in whichever tab they're open.
        .onChange(of: store.dismissRequest) {
            comparison = nil
            showPhoto = false
        }
        .sheet(item: $comparison) { SizeComparisonView(animal: animal, comparison: $0).presentationDetents(Self.sizeDetents) }
        // Restarted when VoiceOver or Switch Control goes on or off too, so a bar armed with one
        // of them on starts its countdown as soon as neither is.
        .task(id: [unlockArmed, voiceOver, switchControl]) {
            // An armed button quietly resets if the second tap doesn't come. Not with VoiceOver
            // or Switch Control, where getting back to the button can take longer than that.
            guard unlockArmed, !voiceOver, !switchControl else { return }
            // Cancelled (VoiceOver coming on, say): the bar stays as it is.
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            withAnimation(.smooth) { unlockArmed = false }
        }
        .task(id: animal.id) {
            // A passed quiz from an earlier visit: make sure tomorrow's animal is chosen.
            if mode == .today, store.hasPassedQuiz(animal), store.reservedNext == nil { store.reserveNext() }
        }
        .scrollIndicators(.hidden)
        // No back arrow: swipe from the left edge (or tap the tab again) to go back.
        .navigationBarBackButtonHidden(true)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(pastHero ? nil : .dark, for: .navigationBar)
        .toolbar {
            // One button, so the photo keeps the top of the screen to itself.
            ToolbarItem(placement: .topBarTrailing) { moreButton }
        }
    }

    // MARK: The "more" button and its actions

    private var menuSpring: Animation { .spring(response: 0.3, dampingFraction: 0.8) }
    /// The actions hang this far under the "more" button.
    private let menuDrop: CGFloat = 10
    /// Where the highlighter sits on screen, so its pill drops from right under it: it is the
    /// first of the actions, each a 36-point circle in a 44-point square, 2 points inside the column.
    private var highlighterFrame: CGRect {
        CGRect(x: moreFrame.midX - 18, y: moreFrame.maxY + menuDrop + 6, width: 36, height: 36)
    }
    /// Whether the actions are drawn light on dark, as the bar's buttons are over the photo.
    /// From iOS 26 the bar's glass keeps the app's own light or dark look there too, so the
    /// actions under it do the same.
    private var actionsOnPhoto: Bool {
        if #available(iOS 26.0, *) { return false }
        return !pastHero
    }

    /// The one button over the article. A tap drops the four actions down from it.
    private var moreButton: some View {
        // Highlighting is a mode, and its own button is put away while it's on: the dots turn
        // highlighter-yellow to say so.
        let on = reader.highlighting
        return Button {
            Haptics.tap()
            withAnimation(menuSpring) {
                highlightMenu = false
                moreOpen.toggle()
            }
        } label: {
            // Three dots stacked vertically: the plain ellipsis turned on its side.
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .rotationEffect(.degrees(90))
                .foregroundStyle(on ? Color.black : (pastHero ? Color.primary : .white))
                // Capped like the column of actions under it: at the largest text sizes the
                // stacked dots would otherwise run out of the top and bottom of the circle.
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .frame(width: 36, height: 36)
                .background {
                    if on { Circle().fill(Color.yellow) } else { Circle().fill(.ultraThinMaterial) }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { moreFrame = $0 }
        }
        .accessibilityLabel(moreOpen ? "Close actions" : "More")
        .accessibilityValue(on ? "Highlighting is on" : "")
        .accessibilityHint(moreOpen ? "" : "Shows highlight, find, share and bookmark")
        .accessibilityIdentifier("article.more")
    }

    /// The four actions, in a column under the "more" button. Only there while they show, so
    /// nothing of them is left for VoiceOver to land on once they're put away.
    private var moreMenu: some View {
        ZStack(alignment: .topLeading) {
            // Fills the screen, so the column below is placed from the screen's own corner.
            Color.clear.allowsHitTesting(false)
            if moreOpen {
                // A touch anywhere else puts the actions away. The left edge is left alone, so
                // the swipe back still starts there.
                Color.black.opacity(0.001)
                    .padding(.leading, 28)
                    .gesture(DragGesture(minimumDistance: 0).onChanged { _ in closeMore() })
                    .accessibilityHidden(true)
            }
            // Placed by a holder that stays put, so the column scales from its own top, right
            // under the button. Empty while closed: nothing to touch, nothing for VoiceOver.
            ZStack(alignment: .topLeading) {
                if moreOpen {
                    moreColumn
                        // Drops open from the button; just fades with Reduce Motion.
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.6, anchor: .top).combined(with: .opacity))
                }
            }
            .padding(.top, moreFrame.maxY + menuDrop)
            .padding(.leading, moreFrame.midX - 24)
        }
        .ignoresSafeArea()
    }

    private var moreColumn: some View {
        let saved = store.isBookmarked(animal)
        return VStack(spacing: 0) {
            highlightButton
            Button {
                Haptics.tap()
                reader.highlighting = false
                closeMore()
                reader.finding = true
                findFocused = true
            } label: {
                toolbarIcon("magnifyingglass", active: reader.finding)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Find in article")
            .accessibilityIdentifier("article.find")
            // Not a ShareLink: its sheet would go with the column as it's put away.
            Button {
                closeMore()
                // "Today" only for an animal met today: the Journal, Bookmarks and quiz cards open older ones.
                let when = store.state.todayChain.contains(animal.id) ? " today" : ""
                ShareSheet.present(url: animal.wikipediaURL, subject: animal.name,
                                   message: "I met the \(animal.name) on Creaturely\(when). \(store.measured(animal.tagline)).")
            } label: {
                toolbarIcon("square.and.arrow.up")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Share")
            // A bookmark shows what it did on its own button, so the actions stay down for it.
            Button {
                Haptics.tap()
                withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { store.toggleBookmark(animal) }
            } label: {
                toolbarIcon(saved ? "bookmark.fill" : "bookmark", active: saved)
                    .symbolEffect(.bounce, value: saved)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(saved ? "Remove bookmark" : "Bookmark")
            .accessibilityIdentifier("article.bookmark")
        }
        .buttonStyle(.plain)
        .padding(2)
        .background(.ultraThinMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.22), radius: 12, y: 6)
        // The same look as the bar's own button above them.
        .environment(\.colorScheme, actionsOnPhoto ? .dark : colorScheme)
        // Round buttons of a fixed size: their symbols stop growing before they outgrow them.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        // One group for VoiceOver, read straight after the "more" button and ahead of the
        // article, and closed with the escape gesture.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Article actions")
        .accessibilitySortPriority(1)
        .accessibilityAction(.escape) { closeMore() }
    }

    private func closeMore() {
        guard moreOpen else { return }
        withAnimation(menuSpring) { moreOpen = false }
    }

    /// The escape gesture: whatever is open is put away first; then a Journal page goes back.
    private func escape() {
        if moreOpen {
            closeMore()
        } else if reader.finding {
            findFocused = false
            reader.endFind()
        } else if mode == .journal {
            dismiss()
        }
    }

    /// One of the actions' symbols in its own frosted circle, so it reads over the photo and the text alike.
    private func toolbarIcon(_ name: String, active: Bool = false) -> some View {
        Image(systemName: name)
            .font(.body.weight(.semibold))
            .foregroundStyle(active ? Color.faunaGold : (actionsOnPhoto ? .white : Color.primary))
            .frame(width: 36, height: 36)
            .background(.ultraThinMaterial, in: Circle())
    }

    // MARK: Highlights and find

    /// The highlighter, first of the actions under the "more" button. A tap turns highlighting on
    /// or off. Touching and holding drops a pill under it to hide or show every highlight: slide
    /// down onto it and let go, or let go and tap it.
    private var highlightButton: some View {
        let on = reader.highlighting
        let hold = LongPressGesture(minimumDuration: 0.35)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .onChanged { value in
                guard case .second(true, let drag) = value else { return }
                if !highlightMenu {
                    holdOpenedMenu = true
                    Haptics.tap()
                    withAnimation(menuSpring) { highlightMenu = true }
                }
                let over = (drag?.translation.height ?? 0) > 26
                if over != menuHover {
                    if over { Haptics.tap() }
                    withAnimation(.easeOut(duration: 0.12)) { menuHover = over }
                }
            }
            .onEnded { value in
                if case .second(true, let drag) = value, (drag?.translation.height ?? 0) > 26 {
                    toggleShowHighlights()
                }
                menuHover = false
                // If the button's own tap doesn't follow (the finger slid away), clear the flag.
                Task { try? await Task.sleep(for: .milliseconds(300)); holdOpenedMenu = false }
            }
        return Button {
            // A hold that opened the pill shouldn't also toggle highlighting when the finger lifts.
            if holdOpenedMenu { holdOpenedMenu = false; return }
            toggleHighlighting()
        } label: {
            Image(systemName: "highlighter")
                .font(.body.weight(.semibold))
                // Amber on light glass, bright yellow on dark, so it always reads.
                .foregroundStyle(on ? Color.black : (actionsOnPhoto ? Color.yellow : Color(red: 0.85, green: 0.6, blue: 0)))
                .frame(width: 36, height: 36)
                .background {
                    if on { Circle().fill(Color.yellow) } else { Circle().fill(.ultraThinMaterial) }
                }
                .scaleEffect(highlightMenu ? 1.12 : 1)
                .symbolEffect(.bounce, value: on)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .simultaneousGesture(hold)
        .accessibilityLabel(on ? "Stop highlighting" : "Highlight")
        .accessibilityAction(named: store.state.showHighlights ? "Hide all highlights" : "See all highlights") { toggleShowHighlights() }
        .accessibilityIdentifier("article.highlight")
    }

    private func toggleHighlighting() {
        Haptics.tap()
        reader.endFind()
        withAnimation(.easeOut(duration: 0.2)) {
            highlightMenu = false
            // Put away, so the sentences can be reached.
            moreOpen = false
            reader.highlighting.toggle()
            if reader.highlighting {
                // Highlighting shows what's already highlighted.
                store.state.showHighlights = true
                // The tip appears the first time only, ever.
                if !store.state.seenHighlightTip {
                    store.state.seenHighlightTip = true
                    reader.showingTip = true
                }
            }
        }
    }

    private func toggleShowHighlights() {
        Haptics.tap()
        withAnimation(.easeOut(duration: 0.2)) {
            store.state.showHighlights.toggle()
            highlightMenu = false
            menuHover = false
            moreOpen = false
        }
    }

    /// The pill that drops from the highlighter when it's held. Tapping anywhere else closes it.
    @ViewBuilder
    private var highlightMenuPill: some View {
        if highlightMenu {
            let shown = store.state.showHighlights
            ZStack(alignment: .topTrailing) {
                Color.black.opacity(0.001)
                    .ignoresSafeArea()
                    .onTapGesture { withAnimation(.easeOut(duration: 0.2)) { highlightMenu = false } }
                Button { toggleShowHighlights() } label: {
                    Label(shown ? "Hide all highlights" : "See all highlights", systemImage: shown ? "eye.slash.fill" : "eye.fill")
                        .font(.body.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .foregroundStyle(menuHover ? Color.black : .white)
                        .padding(.horizontal, 20)
                        .frame(height: 50)
                        .background(menuHover ? Color.yellow : Color.faunaForest, in: Capsule())
                        .shadow(color: .black.opacity(0.25), radius: 12, y: 6)
                        .scaleEffect(menuHover ? 1.06 : 1, anchor: .topTrailing)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("highlight.toggleShown")
                // Its right edge under the actions' own, so it stays on the screen.
                .padding(.top, highlighterFrame.maxY + 10)
                .padding(.trailing, max(12, viewSize.width - highlighterFrame.maxX - 6))
                .padding(.leading, 12)
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                .transition(reduceMotion ? .opacity : .scale(scale: 0.6, anchor: .topTrailing).combined(with: .opacity))
            }
            .ignoresSafeArea()
        }
    }

    /// The tip shown the first time highlighting starts. Closing it only hides the tip:
    /// highlighting stays on until the highlighter button is tapped again.
    private var highlightBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "highlighter")
                .font(.body.weight(.bold))
                .foregroundStyle(Color.faunaGold)
                .accessibilityHidden(true)
            Text("Tap a sentence to highlight it. Tap it again to remove it.")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button {
                Haptics.tap()
                reader.showingTip = false
            } label: {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(width: 30, height: 30)
                    .background(.white.opacity(0.15), in: Circle())
                    // A full-size touch target around the small circle...
                    .padding(7)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Close tip")
            .accessibilityIdentifier("highlight.close")
            // ...which takes no more room in the tip than the circle did.
            .padding(-7)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color.faunaForest, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 12, y: 6)
    }

    private var findBar: some View {
        @Bindable var bindable = reader
        let term = reader.query.trimmingCharacters(in: .whitespaces)
        // At the largest text sizes, and above the default size on a 320-point screen, the buttons drop
        // to a row of their own, so the field keeps its width, the count is whole and Done stays on screen.
        let layout = dynamicTypeSize.isAccessibilitySize || (dynamicTypeSize > .large && viewSize.width < 375)
            ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 0))
        return layout {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Find in article", text: $bindable.query)
                    .focused($findFocused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onSubmit { reader.next(); announceMatch(); findFocused = true }
                    .accessibilityIdentifier("find.field")
                if !term.isEmpty {
                    Text(reader.matches.isEmpty ? "None" : "\(reader.index + 1) of \(reader.matches.count)")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                        // Gives way before the field does when there's little room, and at the largest text
                        // sizes shrinks a long way rather than lose its total ("12 of 104").
                        .lineLimit(1)
                        .minimumScaleFactor(0.35)
                        .accessibilityIdentifier("find.count")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color(.tertiarySystemFill), in: Capsule())
            // Each button is a full-size touch target, not just its glyph.
            HStack(spacing: 0) {
                Button { Haptics.tap(); reader.previous(); announceMatch() } label: {
                    Image(systemName: "chevron.up")
                        .padding(.horizontal, 4)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .disabled(reader.matches.isEmpty)
                .accessibilityLabel("Previous match")
                .accessibilityIdentifier("find.previous")
                Button { Haptics.tap(); reader.next(); announceMatch() } label: {
                    Image(systemName: "chevron.down")
                        .padding(.horizontal, 4)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .disabled(reader.matches.isEmpty)
                .accessibilityLabel("Next match")
                .accessibilityIdentifier("find.next")
                Button {
                    findFocused = false
                    reader.endFind()
                } label: {
                    Text("Done")
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .font(.body.weight(.semibold))
                .accessibilityIdentifier("find.done")
            }
            // The targets are a little taller than the field: the bar keeps the field's height.
            .padding(.vertical, -1)
        }
        .font(.body.weight(.semibold))
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
    }

    /// VoiceOver stays on the button, so it's told where find has got to.
    private func announceMatch() {
        guard !reader.matches.isEmpty else { return }
        let said = "\(reader.index + 1) of \(reader.matches.count)"
        AccessibilityNotification.Announcement(said).post()
    }

    /// A paragraph that fits between the buttons at the top and the find bar is centred, as
    /// before. A taller one is placed so the match itself sits in the middle of that gap.
    private func findAnchor(for match: FindMatch) -> UnitPoint {
        let h = reader.paragraphHeights[match.paragraphID] ?? 0
        let top = topInset + controlsHeight
        let bottom = scrollHeight - findBarHeight - 8
        guard bottom > top, h > bottom - top, abs(scrollHeight - h) > 1 else { return .center }
        // The anchor's point in the paragraph meets the same point in the view, so solve for the
        // one that brings the match (a fraction `position` down the paragraph) to the gap's middle.
        let y = (top + bottom) / 2
        return UnitPoint(x: 0.5, y: (y - reader.position * h) / (scrollHeight - h))
    }

    private var article: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    hero
                    // The photo's credit sits just under it, like a caption, so nothing but the
                    // expand button covers the picture.
                    PhotoCreditLine(animal: animal)
                        .padding(.horizontal, 22)
                        .padding(.top, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    content
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { scrollHeight = $0 }
            .task { await scrollForScreenshot(proxy) }
            // Every step and every recount asks for the scroll, even when the match itself is
            // the one that was already current: the reader may have scrolled away from it.
            .onChange(of: reader.scrollRequest) {
                guard let match = reader.current else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) { proxy.scrollTo(match.paragraphID, anchor: findAnchor(for: match)) }
            }
        }
        // Measured as if the keyboard weren't there, so the photo keeps its height while find is open.
        .background {
            Color.clear
                .onGeometryChange(for: CGSize.self) { $0.size } action: { viewSize = $0 }
                .ignoresSafeArea(.keyboard)
        }
        .background {
            GeometryReader { geo in
                Color.clear.onAppear {
                    // The status bar's height, read from the window: the page ignores the top safe
                    // area, so the inset measured in here is 0 and the photo would slide under the
                    // button row.
                    let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
                    let window = scene?.windows.first(where: \.isKeyWindow) ?? scene?.windows.first
                    topInset = max(window?.safeAreaInsets.top ?? geo.safeAreaInsets.top, 20)
                }
            }
        }
        .task(id: "\(animal.id)#\(heroRetry)") {
            let loaded = await WikiImages.shared.image(for: animal.wikipediaTitle, size: .hero)
            guard !Task.isCancelled else { return }
            heroImage = loaded
            heroMissing = loaded == nil
        }
        // Opened offline: try the photo again when the connection returns, and on coming back to
        // the app, when it may have returned meanwhile. The range map and the credit do the same.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, heroMissing { heroRetry += 1 }
        }
        .onChange(of: Connectivity.shared.isOnline) { _, online in
            if online, heroMissing { heroRetry += 1 }
        }
        .fullScreenCover(isPresented: $showPhoto) {
            // The viewer asks for dark mode (for a light status bar over its black backdrop); the
            // page behind its swipe-to-close fade stays the colour it was.
            PhotoViewer(animal: animal, preview: heroImage)
                .presentationBackground(colorScheme == .dark ? Color.black : Color.white)
        }
    }

    /// The App Store's picture of a size comparison shows all of it.
    private static let sizeDetents: Set<PresentationDetent> =
        ProcessInfo.processInfo.arguments.contains("-FaunaSize") ? [.large] : [.medium, .large]

    /// `-FaunaScrollTo <section>` scrolls on launch, `-FaunaActions` opens the actions under the
    /// "more" button and `-FaunaSize <fact>` a size comparison, for App Store screenshots.
    private func scrollForScreenshot(_ proxy: ScrollViewProxy) async {
        let args = ProcessInfo.processInfo.arguments
        if mode == .today, args.contains("-FaunaDemo"), args.contains("-FaunaActions") {
            try? await Task.sleep(for: .seconds(1.5))
            moreOpen = true
        }
        if mode == .today, args.contains("-FaunaDemo"), let i = args.firstIndex(of: "-FaunaSize"), i + 1 < args.count {
            try? await Task.sleep(for: .seconds(1.5))
            comparison = animal.facts.first { $0.label == args[i + 1] }.flatMap { SizeComparison.make(for: $0, of: animal) }
        }
        guard mode == .today, let i = args.firstIndex(of: "-FaunaScrollTo"), i + 1 < args.count else { return }
        try? await Task.sleep(for: .seconds(1.5))
        proxy.scrollTo(args[i + 1], anchor: .top)
    }

    // MARK: Hero

    private var hero: some View {
        GeometryReader { geo in
            let minY = geo.frame(in: .scrollView).minY
            let stretch = max(0, minY)
            // The photo drifts a little slower than the page, unless Reduce Motion is on.
            let parallax = (minY < 0 && !reduceMotion) ? -minY * 0.3 : 0
            ZStack(alignment: .bottom) {
                // Backdrop: the same photo, blurred, filling whatever the photo doesn't.
                AnimalPhoto(animal: animal, size: .card)
                    .blur(radius: 30)
                    .scaleEffect(1.2)
                    .overlay(Color.black.opacity(0.15))
                if let heroImage {
                    Image(uiImage: heroImage)
                        .resizable()
                        .scaledToFit()
                        // A photo keeps its true colours under Smart Invert.
                        .accessibilityIgnoresInvertColors()
                        .frame(width: geo.size.width, height: heroHeight + stretch - topInset - controlsHeight,
                               alignment: .bottom)
                        // The top edge melts into the blur behind the buttons rather than cutting off.
                        .mask {
                            VStack(spacing: 0) {
                                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                                    .frame(height: 28)
                                Color.black
                            }
                        }
                        .transition(.opacity)
                }
                LinearGradient(colors: [.black.opacity(0.35), .clear], startPoint: .top, endPoint: .center)
                    .frame(height: topInset * 2)
                    .frame(maxHeight: .infinity, alignment: .top)
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.footnote.weight(.bold))
                    // A round badge of a fixed size: its symbol stops growing before it outgrows the circle.
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(.ultraThinMaterial, in: Circle())
                    .environment(\.colorScheme, .dark)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .accessibilityHidden(true)
            }
            .offset(y: parallax)
            .frame(width: geo.size.width, height: heroHeight + stretch)
            .clipped()
            .offset(y: -stretch)
            .contentShape(Rectangle())
            .onTapGesture { showPhoto = true }
            .accessibilityElement()
            .accessibilityLabel("Photo of the \(animal.name)")
            .accessibilityHint("Opens the photo full screen")
            .accessibilityAddTraits(.isButton)
        }
        .frame(height: heroHeight)
        .animation(.easeOut(duration: 0.35), value: heroImage == nil)
        .onGeometryChange(for: CGFloat.self) { geo in
            geo.frame(in: .scrollView).minY
        } action: { y in
            // Measured from where the photo rests when the page opens, so the page always
            // starts in its "over the photo" look until the reader actually scrolls.
            let rest = heroRestY ?? y
            if heroRestY == nil { heroRestY = y }
            let past = rest - y > heroHeight - topInset - 20
            if past != pastHero { withAnimation(.easeInOut(duration: 0.25)) { pastHero = past } }
        }
    }

    private var heroTitle: some View {
        VStack(alignment: .leading, spacing: 8) {
            Eyebrow(eyebrowText, color: animal.group.textColor, room: textWidth)
            Text(animal.name)
                .accessibilityIdentifier("article.title")
                // The page's main heading, so VoiceOver's headings rotor can jump back to the top.
                .accessibilityAddTraits(.isHeader)
                .displayFont(44, relativeTo: .largeTitle, wholeWords: animal.name, in: textWidth)
                // The animal's name is never cut short: at accessibility sizes it wraps as far as it needs.
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 3)
                .minimumScaleFactor(0.7)
            WholeWordsText(text: animal.scientificName, style: .title3, font: .system(.title3, design: .serif).italic(),
                           design: .serif, italic: true, evenly: true)
                .foregroundStyle(.secondary)
            // Side by side; at the largest text sizes the second goes under the first rather
            // than both being squeezed until their words break.
            FlowLayout(spacing: 8, lineSpacing: 8) {
                Label(animal.group.singular, systemImage: animal.group.symbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(animal.group.textColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(animal.group.color.opacity(0.13), in: WrappingCapsule())
                StatusPill(status: animal.status)
            }
            .dynamicTypeSize(...pillsLargest)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var eyebrowText: String {
        switch mode {
        case .today:
            let index = store.state.todayChain.firstIndex(of: animal.id) ?? 0
            let date = Date.now.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
            return index == 0 ? "Today · \(date)" : "Bonus animal · \(date)"
        case .journal:
            if let entry = store.state.journal.first(where: { $0.animalID == animal.id }) {
                return "Met " + entry.date.formatted(.dateTime.month(.wide).day().year())
            }
            // Reached after Reset journal, through a bookmark kept across it.
            return store.isBookmarked(animal) ? "From your bookmarks" : "From your journal"
        }
    }

    // MARK: Article

    private var content: some View {
        VStack(alignment: .leading, spacing: 36) {
            heroTitle

            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 6) {
                    Image(systemName: "book.pages")
                        .accessibilityHidden(true)
                    WholeWordsText(text: "\(animal.readingMinutes) min read · Condensed from Wikipedia", style: .footnote,
                                   font: .footnote.weight(.medium), weight: .medium)
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)

                Text(tagline)
                    .displayFont(27, weight: .semibold, wholeWords: tagline, in: textWidth)
                    .foregroundStyle(animal.group.textColor)
                    .fixedSize(horizontal: false, vertical: true)

                ReaderText(section: "lede", text: animal.lede, font: FaunaFont.lede, color: .primary, lineSpacing: 6,
                           style: .title3)
            }

            FactGrid(facts: animal.facts.map { Fact(label: $0.label, value: store.measured($0.value)) }, tint: accent,
                     comparisons: animal.facts.map { SizeComparison.make(for: $0, of: animal) }) { comparison = $0 }
                .id("facts")

            ArticleSection(title: "Where it lives", symbol: "map.fill", tint: accent) {
                VStack(alignment: .leading, spacing: 16) {
                    RangeMap(animal: animal)
                        .frame(height: 210)
                        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .overlay(alignment: .bottomLeading) {
                            if !dynamicTypeSize.isAccessibilitySize {
                                Label(store.measured(animal.range), systemImage: "location.fill")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(4)
                                    // Above the default size on a 320-point screen a long range needs five or six
                                    // lines: it draws a little smaller there rather than lose its end.
                                    .minimumScaleFactor(0.65)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .environment(\.colorScheme, .dark)
                                    .padding(10)
                            }
                        }
                        // One element for VoiceOver: the range is read once, in the reader's units.
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Map of the \(animal.name)'s range: \(store.measured(animal.range))")
                    // At the largest text sizes the caption can't fit on the map without being cut
                    // short and hiding it, so it sits under the map in full instead.
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 4) {
                            Image(systemName: "location.fill")
                                .font(.footnote.weight(.semibold))
                            WholeWordsText(text: store.measured(animal.range), style: .footnote,
                                           font: .footnote.weight(.semibold), weight: .semibold)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityHidden(true)
                    }
                    ReaderText(section: "home", text: animal.home)
                    FlowLayout(spacing: 6) {
                        ForEach(animal.regions) { region in
                            Label(region.title, systemImage: region.symbol)
                                .font(.caption.weight(.semibold))
                                .multilineTextAlignment(.leading)
                                .foregroundStyle(animal.group.textColor)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(accent.opacity(0.12), in: WrappingCapsule())
                        }
                    }
                    .dynamicTypeSize(...pillsLargest)
                }
            }

            if let anatomy = animal.anatomy, !anatomy.isEmpty {
                ArticleSection(title: "Body and senses", symbol: "eye.fill", tint: accent) {
                    ReaderText(section: "anatomy", text: anatomy)
                }
            }

            ArticleSection(title: "How it lives", symbol: "leaf.fill", tint: accent) {
                ReaderText(section: "life", text: animal.life)
            }

            if let family = animal.family, !family.isEmpty {
                ArticleSection(title: "Family life", symbol: "figure.2.and.child.holdinghands", tint: accent) {
                    ReaderText(section: "family", text: family)
                }
            }

            ArticleSection(title: "What makes it remarkable", symbol: "sparkles", tint: accent) {
                ReaderText(section: "remarkable", text: animal.remarkable)
            }

            DidYouKnowCard(text: animal.didYouKnow, tint: accent, onTint: animal.group.onColor)
                .id("didYouKnow")

            if let relatives = animal.relatives, !relatives.isEmpty {
                ArticleSection(title: "Relatives and origins", symbol: "tree.fill", tint: accent) {
                    ReaderText(section: "relatives", text: relatives)
                }
            }

            if let people = animal.people, !people.isEmpty {
                ArticleSection(title: "People and the \(animal.name)", symbol: "person.2.fill", tint: accent) {
                    ReaderText(section: "people", text: people)
                }
            }

            ArticleSection(title: "Its future", symbol: "heart.fill", tint: accent) {
                VStack(alignment: .leading, spacing: 20) {
                    ConservationScale(status: animal.status, isGroup: !animal.scientificName.contains(" "))
                        .padding(16)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    ReaderText(section: "outlook", text: animal.outlook)
                }
            }

            HelpSection(animal: animal)
                .id("help")

            // The quiz waits at the end, once the article has been read.
            if mode == .today, let onStartQuiz {
                Group {
                    if let next = waitingNext {
                        TomorrowCard(animal: next, armed: unlockArmed, tap: tapUnlock, unlockNow: unlockNow)
                    } else {
                        UnlockCard(animal: animal, start: onStartQuiz)
                    }
                }
                .id("unlock")
            } else if mode == .journal {
                QuizCard(animal: animal, passed: store.hasPassedQuiz(animal)) { readNext = $0 }
            }

            sourceFooter
        }
        .padding(.horizontal, 22)
        .padding(.top, 24)
        // Room for the floating "unlocks tomorrow" bar when it's showing, however tall large
        // text makes it.
        .padding(.bottom, waitingNext == nil ? 48 : max(110, pillHeight + 50))
    }

    private var sourceFooter: some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider()
            Button {
                openURL(animal.wikipediaURL)
            } label: {
                // Side by side, or the symbol above the words at accessibility sizes, where beside it
                // "contributors," breaks mid-word.
                let large = dynamicTypeSize.isAccessibilitySize
                let row = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout())
                row {
                    Image(systemName: "w.circle.fill")
                        .font(.title2)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Read the full article on Wikipedia")
                            .font(.subheadline.weight(.semibold))
                        WholeWordsText(text: "This article is adapted and condensed from the Wikipedia article \u{201C}\(animal.wikipediaTitle)\u{201D} by its contributors, under CC BY-SA 4.0. Changes were made. This text is available under the same license.",
                                       style: .caption1, font: .caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                    }
                    if !large {
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                }
                .foregroundStyle(.primary)
            }
            .buttonStyle(PressableStyle())
            // One under the other: side by side, a long photo credit had too little room.
            VStack(alignment: .leading, spacing: 6) {
                Link("CC BY-SA 4.0 license", destination: URL(string: "https://creativecommons.org/licenses/by-sa/4.0/")!)
                PhotoCreditLine(animal: animal)
            }
            .font(.caption2)
            .padding(.leading, dynamicTypeSize.isAccessibilitySize ? 0 : 36)
        }
    }
}

// MARK: - Pieces

/// A section's heading: its symbol on a small tile, then its words.
private struct SectionHeading: View {
    let title: String
    let symbol: String
    let tint: Color
    @State private var rowWidth: CGFloat = 0

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                // Black on the insects' yellow, where white can hardly be read (as on the map's marker).
                .foregroundStyle(tint == .yellow ? Color.black : .onSystemColor)
                .frame(width: 28, height: 28)
                .background(tint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                // Decoration: the heading is its words, not "Map, Where it lives".
                .accessibilityHidden(true)
            Text(title)
                // The room beside the 28-point tile and the 10 points after it.
                .displayFont(22, relativeTo: .title2, wholeWords: title, in: rowWidth - 38)
        }
        // One heading, not the icon and the words as a heading each.
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        // After the heading itself, so VoiceOver's outline stays around the words.
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowWidth = $0 }
    }
}

private struct ArticleSection<Content: View>: View {
    let title: String
    let symbol: String
    let tint: Color
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeading(title: title, symbol: symbol, tint: tint)
            content
        }
    }
}

struct FactGrid: View {
    let facts: [Fact]
    let tint: Color
    /// For each fact, a size comparison when it's a length or weight; those tiles can be tapped.
    var comparisons: [SizeComparison?] = []
    var onCompare: ((SizeComparison) -> Void)? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.legibilityWeight) private var legibilityWeight
    /// How wide the grid is, to tell which values fit their tile on two lines.
    @State private var gridWidth: CGFloat = 349

    var body: some View {
        // Two to a row, or one at the largest text sizes or when a word can't fit half the width
        // ("Phytoplankton", "CHROMOSOMES" above the default size, or on a 320-point screen), so
        // every value has the full width to itself. A row stands as tall as its taller tile: a value
        // that needs a third line makes both tiles of its row grow, and the grid stays even.
        let perRow = dynamicTypeSize.isAccessibilitySize || hasWordTooWideForHalf ? 1 : 2
        let rows = stride(from: 0, to: facts.count, by: perRow).map { Array($0..<min($0 + perRow, facts.count)) }
        VStack(spacing: 12) {
            ForEach(rows, id: \.first) { row in
                HStack(alignment: .top, spacing: 12) {
                    ForEach(row, id: \.self) { i in cell(i) }
                    // An odd tile out keeps to its own half.
                    if row.count < perRow { Color.clear.frame(maxWidth: .infinity).frame(height: 0) }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
    }

    /// Whether any value or label has a word wider than half the grid: two to a row it would break
    /// mid-word ("Phytoplankton" at the default size on a 320-point screen, more above it).
    private var hasWordTooWideForHalf: Bool {
        Self.hasWord(in: facts, widerThan: (gridWidth - 12) / 2 - 28, at: dynamicTypeSize, bold: legibilityWeight == .bold)
    }

    /// Whether any value or label, drawn in the tiles' fonts, has a word wider than a tile's text.
    static func hasWord(in facts: [Fact], widerThan room: CGFloat, at textSize: DynamicTypeSize, bold: Bool) -> Bool {
        let value = WholeWords.font(WholeWords.pointSize(.headline, at: textSize), bold ? .bold : .semibold, .rounded)
        let label = WholeWords.font(WholeWords.pointSize(.caption2, at: textSize), bold ? .bold : .semibold)
        return WholeWords.widest(facts.map(\.value), font: value) > room
            || WholeWords.widest(facts.map { $0.label.uppercased() }, font: label, kern: 0.8) > room
    }

    /// At accessibility sizes even a whole row can be too narrow for a word ("Phytoplankton" at AX4
    /// on a 375-point screen): that value draws a little smaller.
    private func valueFont(_ value: String) -> Font {
        let standard = Font.system(.headline, design: .rounded)
        guard dynamicTypeSize.isAccessibilitySize else { return standard }
        let fitted = WholeWords.size([value], full: WholeWords.pointSize(.headline, at: dynamicTypeSize), room: gridWidth - 28) {
            WholeWords.font($0, legibilityWeight == .bold ? .bold : .semibold, .rounded)
        }
        return fitted.map { Font.system(size: $0, weight: .semibold, design: .rounded) } ?? standard
    }

    /// The same for a label ("CHROMOSOMES" at AX5).
    private func labelFont(_ label: String) -> Font {
        let standard = Font.caption2.weight(.semibold)
        guard dynamicTypeSize.isAccessibilitySize else { return standard }
        let fitted = WholeWords.size([label], full: WholeWords.pointSize(.caption2, at: dynamicTypeSize), room: gridWidth - 28,
                                     kern: 0.8) {
            WholeWords.font($0, legibilityWeight == .bold ? .bold : .semibold)
        }
        return fitted.map { Font.system(size: $0, weight: .semibold) } ?? standard
    }

    /// At ordinary text sizes a value keeps to two lines, drawn up to a fifth smaller to fit.
    /// Only a value that does fit that way is held to two lines; a longer one, and every value
    /// at larger text sizes or in bold text, takes the lines it needs.
    private func keepsToTwoLines(_ value: String) -> Bool {
        guard dynamicTypeSize <= .large, legibilityWeight != .bold else { return false }
        let headline = UIFont.preferredFont(forTextStyle: .headline, compatibleWith:
            UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize)))
        // Two tiles to a row, 12 points apart, each with 14 points of padding either side.
        return Self.fitsTwoLines(value, width: (gridWidth - 12) / 2 - 28, headline: headline.pointSize)
    }

    /// Whether a value fits on two lines of the given width, drawn in the tiles' font at four
    /// fifths of the headline size (17 points at the default text size).
    static func fitsTwoLines(_ value: String, width: CGFloat, headline: CGFloat = 17) -> Bool {
        let size = headline * 0.8
        let plain = UIFont.systemFont(ofSize: size, weight: .semibold)
        let font = plain.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? plain
        // A point narrower than the tile, so a value that only just fits here is sure to fit on screen.
        let box = (value as NSString).boundingRect(with: CGSize(width: width - 1, height: .greatestFiniteMagnitude),
                                                   options: .usesLineFragmentOrigin, attributes: [.font: font], context: nil)
        return box.height < font.lineHeight * 2.5
    }

    @ViewBuilder
    private func cell(_ i: Int) -> some View {
        let fact = facts[i]
        if let c = comparisons.indices.contains(i) ? comparisons[i] : nil, let onCompare {
            Button { onCompare(c) } label: { tile(fact, comparable: true) }
                .buttonStyle(PressableStyle())
                .accessibilityHint(c.kind == .weight ? "Compares its weight with something familiar"
                                   : c.dimension == .tall ? "Compares its height with something familiar"
                                   : c.dimension == .wingspan ? "Compares its wingspan with something familiar"
                                   : "Compares its length with something familiar")
                .accessibilityIdentifier("fact.compare.\(fact.label.lowercased())")
        } else {
            tile(fact, comparable: false)
        }
    }

    private func tile(_ fact: Fact, comparable: Bool) -> some View {
        let twoLines = keepsToTwoLines(fact.value)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: fact.symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tint)
                Spacer()
                if comparable {
                    // A gold "?" badge: clearly tappable, and set apart from the tile's own colour.
                    Image(systemName: "questionmark")
                        .font(.system(size: 12, weight: .heavy))
                        .foregroundStyle(.black.opacity(0.75))
                        .frame(width: 24, height: 24)
                        .background(Color.faunaGold, in: Circle())
                        .shadow(color: Color.faunaGold.opacity(0.5), radius: 4)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(fact.value)
                    .font(valueFont(fact.value))
                    .foregroundStyle(.primary)
                    // Two lines, a touch smaller if need be, where the whole value fits that way;
                    // otherwise as many lines as it needs: a fact cut short isn't a fact.
                    .lineLimit(twoLines ? 2 : nil)
                    .minimumScaleFactor(twoLines ? 0.8 : 1)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                Text(fact.label.uppercased())
                    .font(labelFont(fact.label.uppercased()))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 96, maxHeight: .infinity, alignment: .topLeading)
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(tint.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(tint.opacity(comparable ? 0.3 : 0.12))
        )
        .accessibilityElement(children: .ignore)
        // "~" is read aloud as "tilde".
        .accessibilityLabel("\(fact.label): \(fact.value.replacingOccurrences(of: "~", with: "about "))")
    }
}

private struct DidYouKnowCard: View {
    let text: String
    let tint: Color
    /// The text colour: white, except black on the insects' yellow, where white can hardly be read.
    let onTint: Color
    /// 20 points at the default text size, growing with the reader's setting like the rest of the article.
    @ScaledMetric(relativeTo: .title3) private var textSize: CGFloat = 20
    /// Increase Contrast swaps the system hues for stronger ones (dark amber for yellow in light
    /// mode, pale teal in dark mode), which the usual text colour can't be read on: then the card
    /// is darkened further and every group gets white text.
    @Environment(\.colorSchemeContrast) private var contrast

    private var increased: Bool { contrast == .increased }
    private var textColor: Color { increased ? .white : onTint }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Did you know?", systemImage: "lightbulb.max.fill")
                .font(.system(.subheadline, design: .rounded).weight(.bold))
                .foregroundStyle(textColor.opacity(0.9))
            // Orange marks vanish on the orange and yellow cards: other matches show as a darker band.
            ReaderText(section: "didYouKnow", text: text, font: FaunaFont.display(textSize, weight: .medium),
                       color: textColor, lineSpacing: 4, highlight: Color.white.opacity(0.3),
                       otherMatch: Color.black.opacity(0.25), size: textSize, weight: .medium)
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(tint.blended(with: .black, by: increased ? 0.45 : 0.15))
            Image(systemName: "sparkles")
                .font(.system(size: 120))
                .foregroundStyle(.white.opacity(0.07))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .offset(x: 20, y: -20)
                .clipped()
                .accessibilityHidden(true)
        }
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
    }
}

/// Foundations working for this animal. Donations open in Safari.
private struct HelpSection: View {
    let animal: Animal
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.legibilityWeight) private var legibilityWeight
    /// How wide a charity row is: at accessibility sizes the words take all of it, under the letter tile.
    @State private var rowWidth: CGFloat = 0

    /// Many animals have a single group rather than two.
    private var introduction: String {
        let one = animal.charities.count == 1
        let who = animal.status == .EX
            ? "The \(animal.name) is gone, but \(one ? "this group protects" : "these groups protect") its surviving relatives and the places it lived."
            : "\(one ? "This group works" : "These groups work") to protect the \(animal.name) and its home."
        return who + " Creaturely takes no cut; donations go straight to \(one ? "the group" : "them")."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeading(title: animal.status == .EX ? "Help its relatives" : "Help the \(animal.name)",
                           symbol: "hands.and.sparkles.fill", tint: .pink)

            WholeWordsText(text: introduction, style: .subheadline, font: .subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ForEach(animal.charities) { charity in
                Button {
                    openURL(charity.url)
                } label: {
                    // Side by side, or the letter tile above the words at accessibility sizes, where
                    // beside it a word of the name ("Conservancy") breaks mid-word.
                    let row = dynamicTypeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                        : AnyLayout(HStackLayout(alignment: .top, spacing: 14))
                    row {
                        Text(String(charity.name.prefix(1)))
                            .font(FaunaFont.display(20))
                            .foregroundStyle(Color.onSystemColor)
                            .frame(width: 44, height: 44)
                            .background(Color.pink, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            // Decoration: the name follows.
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(charity.name)
                                .font(nameFont(charity.name))
                                .foregroundStyle(.primary)
                            WholeWordsText(text: charity.blurb, style: .subheadline, font: .subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 4) {
                                Text("Donate at \(charity.host)")
                                    // A web address is one word: rather than break it mid-word, the
                                    // line draws a little smaller, keeping to "Donate at" and the
                                    // address. Accessibility sizes still wrap.
                                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                                    .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 1 : 0.5)
                                Image(systemName: "arrow.up.right").accessibilityHidden(true)
                            }
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.pink)
                            .padding(.top, 4)
                        }
                        if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowWidth = $0 }
                    .padding(16)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                }
                .buttonStyle(PressableStyle())
                .accessibilityHint("Opens \(charity.host) in Safari")
            }
        }
    }

    /// The headline, or at accessibility sizes a little smaller for a name with a word wider than
    /// the row ("Conservancy" at AX5 on a 375-point screen), which would otherwise break mid-word.
    private func nameFont(_ name: String) -> Font {
        guard dynamicTypeSize.isAccessibilitySize else { return .headline }
        // Bold Text draws the name heavier: measured bold, it fits either way.
        let fitted = WholeWords.size([name], full: WholeWords.pointSize(.headline, at: dynamicTypeSize), room: rowWidth) {
            WholeWords.font($0, legibilityWeight == .bold ? .bold : .semibold)
        }
        return fitted.map { Font.system(size: $0, weight: .semibold) } ?? .headline
    }
}

/// End-of-article call to action: answer up to three questions to unlock the next animal.
/// The one place the quiz is offered on Today, so it's made to stand out.
private struct UnlockCard: View {
    @Environment(AppStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let animal: Animal
    let start: () -> Void

    var body: some View {
        let inFocus = store.canUnlockInFocus
        let anywhere = store.canUnlockAnywhere
        // With every animal met, today's (the last one unlocked, or a revisit) still has its quiz.
        let canQuiz = anywhere || !store.hasPassedQuiz(animal)
        VStack(spacing: 18) {
            Text(anywhere ? "YOU REACHED THE END" : "ALL MET")
                .font(.caption.weight(.bold))
                .tracking(1.6)
                .foregroundStyle(Color.faunaGold)
            // The same gold seal a passed quiz earns in the journal, with a question mark for now:
            // it breathes while the quiz is waiting.
            PassedSeal(symbol: canQuiz ? "questionmark" : "checkmark", size: 84, breathing: canQuiz)
            VStack(spacing: 8) {
                Text(anywhere ? "Ready for your quiz?" : "You've met them all")
                    .displayFont(30)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                WholeWordsText(text: message(inFocus: inFocus, anywhere: anywhere), style: .callout, font: .callout,
                               alignment: .center)
                    .foregroundStyle(.white.opacity(0.82))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if canQuiz {
                Button(action: start) {
                    QuizButtonLabel()
                }
                .buttonStyle(PressableStyle())
                .accessibilityIdentifier("unlock.quiz")
                .accessibilityHint(anywhere ? "Answer three questions about this animal to unlock another"
                                            : "Answer three questions about this animal")
            }
            // Widening only helps while something outside the focus is still to be met.
            if anywhere && !inFocus && store.hasFocus {
                Button { store.showSettings = true } label: {
                    Text("Widen my focus")
                        // A taller touch target than the words alone...
                        .padding(.vertical, 13)
                        .contentShape(Rectangle())
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.faunaGold)
                // ...which takes no more room on the card than they did.
                .padding(.vertical, -13)
            }
            if store.streak > 1 {
                Label("\(store.streak)-day streak", systemImage: "flame.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 30)
        .frame(maxWidth: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 32, style: .continuous)
                // Flat and dark, so the green quiz button is the one bright thing on it.
                .fill(Color.faunaForest)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 32, style: .continuous)
                .strokeBorder(Color.faunaGold.opacity(0.35), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.18), radius: 16, y: 8)
    }

    private func message(inFocus: Bool, anywhere: Bool) -> String {
        let count = min(3, animal.quiz.count)
        let questions = count == 1 ? "one quick question" : "\(count) quick questions"
        if !anywhere {
            if !store.hasPassedQuiz(animal) {
                return "You've discovered every animal in Creaturely. Answer \(questions) about the \(animal.name) to earn its gold seal, then come back tomorrow to revisit an old friend."
            }
            return "You've discovered every animal in Creaturely. Come back tomorrow to revisit an old friend."
        }
        if !inFocus {
            // A focus nothing matches yet (amphibians in Antarctica, say) hasn't been "met".
            let lead = store.focusPool.isEmpty ? "No animals match your focus yet." : "You've met every animal in your focus."
            return "\(lead) Answer \(questions) about the \(animal.name) to unlock one from anywhere in the world."
        }
        return "Answer \(questions) about the \(animal.name) to show you read it, and we'll introduce you to another."
    }
}

/// The green "Take the quiz" button. Calm and solid, like a system call-to-action: a soft
/// vertical gradient, a hairline highlight along the top edge, and every few seconds one faint
/// sheen passes across it. Nothing pulses or bounces. Still when Reduce Motion is on.
private struct QuizButtonLabel: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sheen: CGFloat = -0.4
    /// The label and its arrow: 19 and 15 points at the default text size, growing with larger settings.
    @ScaledMetric(relativeTo: .title3) private var labelSize: CGFloat = 19
    @ScaledMetric(relativeTo: .title3) private var arrowSize: CGFloat = 15
    private let top = Color(red: 0.17, green: 0.66, blue: 0.38)
    private let bottom = Color(red: 0.11, green: 0.53, blue: 0.29)
    private let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)

    var body: some View {
        HStack(spacing: 10) {
            Text("Take the quiz")
                .font(.system(size: labelSize, weight: .semibold))
                .multilineTextAlignment(.center)
            Image(systemName: "arrow.right")
                .font(.system(size: arrowSize, weight: .bold))
                .accessibilityHidden(true)
        }
        .foregroundStyle(.white)
        // 58 points tall as before, and taller when large text needs the room.
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .frame(minHeight: 58)
        .background(shape.fill(LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom)))
        .overlay {
            // One faint band of light, passing every few seconds. The gradient moves within a view that
            // stays put: a band slid past the edge stretched the button's outline in VoiceOver off the screen.
            shape.fill(LinearGradient(colors: [.clear, .white.opacity(0.22), .clear],
                                      startPoint: UnitPoint(x: sheen, y: 0.5), endPoint: UnitPoint(x: sheen + 0.3, y: 0.5)))
                .allowsHitTesting(false)
                .opacity(reduceMotion ? 0 : 1)
        }
        .overlay {
            // Hairline highlight on the top edge, fading out downwards.
            shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.35), .white.opacity(0.0)],
                                              startPoint: .top, endPoint: .center), lineWidth: 1)
        }
        .shadow(color: bottom.opacity(0.35), radius: 10, y: 5)
        .task {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2.8))
                withAnimation(.easeInOut(duration: 1.1)) { sheen = 1.1 }
                try? await Task.sleep(for: .seconds(1.2))
                sheen = -0.4
            }
        }
    }
}

/// End of a Journal article: take the animal's quiz, as often as you like. It never unlocks a
/// new animal (that happens on Today), but passing it marks the animal in your journal.
private struct QuizCard: View {
    @Environment(AppStore.self) private var store
    let animal: Animal
    let passed: Bool
    /// Opens another animal's article, picked from the quiz's results.
    let onRead: (Animal) -> Void
    @State private var showQuiz = false
    @State private var pendingRead: Animal?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button { showQuiz = true } label: {
            // Side by side, or the symbol above the words at accessibility sizes, as on the charity
            // rows: beside it "questions" breaks mid-word.
            let large = dynamicTypeSize.isAccessibilitySize
            let row = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 14))
            row {
                Image(systemName: passed ? "arrow.counterclockwise.circle.fill" : "questionmark.circle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(Color.faunaMoss)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(passed ? "Retake the quiz" : "Take the quiz")
                        .font(.headline)
                        .foregroundStyle(.primary)
                    WholeWordsText(text: passed ? "You passed this one. See if it stuck."
                                   : "\(min(3, animal.quiz.count)) quick questions about the \(animal.name).",
                                   style: .subheadline, font: .subheadline)
                        .foregroundStyle(.secondary)
                }
                if !large {
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .fullScreenCover(isPresented: $showQuiz, onDismiss: {
            if let next = pendingRead { pendingRead = nil; onRead(next) }
        }) {
            QuizView(animal: animal, practice: true) { pendingRead = $0 }
        }
        // A tapped reminder closes the quiz without opening the animal picked from its results.
        .onChange(of: store.dismissRequest) {
            pendingRead = nil
            showQuiz = false
        }
    }
}


/// The next animal, photo blurred so it stays a surprise. Its name is never shown or spoken.
struct HiddenAnimalTile: View {
    let animal: Animal
    let caption: String
    var height: CGFloat = 150

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "lock.fill")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 48, height: 48)
                .background(.ultraThinMaterial, in: Circle())
                // A dark disc, as on the Journal's locked cards: in light mode the light material
                // (opaque with Reduce Transparency) left the white lock unreadable.
                .environment(\.colorScheme, .dark)
            WholeWordsText(text: caption, style: .headline, font: .headline, weight: .semibold, evenly: true, alignment: .center)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        // `height` is the least it stands: large text makes the tile taller rather than clipping
        // the lock and the caption. The photo sits behind, filling whatever shape that gives.
        .frame(maxWidth: .infinity, minHeight: height)
        .background {
            AnimalPhoto(animal: animal, size: .card)
                .blur(radius: 22, opaque: true)
                .overlay(Color.black.opacity(0.25))
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(caption). It stays hidden until you meet it.")
    }
}

/// End of today's article once its quiz is passed: tomorrow's animal, blurred, with the
/// option to unlock it early.
private struct TomorrowCard: View {
    let animal: Animal
    let armed: Bool
    let tap: () -> Void
    /// Unlocks in one step, for anyone who can't tap twice in a few seconds.
    let unlockNow: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            HiddenAnimalTile(animal: animal, caption: "Unlocks tomorrow", height: 190)
            VStack(spacing: 8) {
                Text("Quiz passed")
                    .displayFont(26)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                Text("Your next animal arrives tomorrow. Can't wait? Tap twice to unlock it now.")
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.78))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(action: tap) {
                Label(armed ? "Tap again to unlock" : "Unlock it now",
                      systemImage: armed ? "lock.open.fill" : "lock.fill")
                    .contentTransition(.symbolEffect(.replace))
                    // Black on the gold, as on the floating bar: white can hardly be read there.
                    .foregroundStyle(armed ? Color.black : .white)
            }
            .buttonStyle(ProminentPillStyle(tint: armed ? .faunaGold : .faunaMoss))
            .accessibilityIdentifier("tomorrow.unlock")
            .accessibilityHint(armed ? "Unlocks your next animal" : "Tap twice to unlock your next animal now")
            // The same in one step, from VoiceOver's actions or Switch Control's menu.
            .accessibilityAction(named: "Unlock now") { unlockNow() }
            // One name for Voice Control, whichever of its two labels the button is showing.
            .accessibilityInputLabels([Text("Unlock"), Text("Unlock it now")])
        }
        .padding(22)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 30, style: .continuous).fill(Color.faunaForest))
        .overlay(RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(Color.white.opacity(0.08)))
    }
}

/// Floating bar on Today once the quiz is passed and the next animal waits for tomorrow.
/// Two taps unlock it early, like the button on the card at the end.
private struct TomorrowPill: View {
    let animal: Animal
    let armed: Bool
    let tap: () -> Void
    /// Unlocks in one step, for anyone who can't tap twice in a few seconds.
    let unlockNow: () -> Void

    var body: some View {
        Button(action: tap) {
            HStack(spacing: 12) {
                AnimalPhoto(animal: animal, size: .card)
                    .frame(width: 34, height: 34)
                    .blur(radius: 6, opaque: true)
                    .clipShape(Circle())
                    .overlay(Image(systemName: armed ? "lock.open.fill" : "lock.fill").font(.system(size: 12, weight: .bold)))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(armed ? "Tap again to unlock" : "Next animal unlocks tomorrow")
                        .font(.subheadline.weight(.bold))
                    Text(armed ? "Or wait for tomorrow" : "Tap twice to unlock it now")
                        .font(.caption)
                        .opacity(0.85)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.bold))
                    .opacity(0.8)
            }
            .foregroundStyle(armed ? Color.black : .white)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(armed ? Color.faunaGold : Color.faunaForest, in: Capsule())
            .shadow(color: .black.opacity(0.18), radius: 12, y: 6)
        }
        .buttonStyle(PressableStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(armed ? "Tap again to unlock" : "Next animal unlocks tomorrow")
        .accessibilityHint(armed ? "Unlocks your next animal" : "Tap twice to unlock it now")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("tomorrow.pill")
        // The same in one step, from VoiceOver's actions or Switch Control's menu.
        .accessibilityAction(named: "Unlock now") { unlockNow() }
        // One name for Voice Control, whichever of its two labels the bar is showing.
        .accessibilityInputLabels([Text("Unlock"), Text("Unlock it now")])
    }
}
