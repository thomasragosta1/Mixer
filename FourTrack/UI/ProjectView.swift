import SwiftUI
import UIKit
import FourTrackCore

/// One open project. Record mode shows four stacked lanes with a shared
/// playhead; Mix mode flips the same screen into four channel strips.
struct ProjectView: View {
    @State private var source: ModelSource
    private var model: ProjectViewModel { source.model }
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingExport = false
    @State private var showingSettings = false
    @State private var renamingProject = false
    @State private var renamingTrack: Int?
    @State private var draftName = ""
    @State private var scrubStart: Double?
    /// iOS 17's lane gestures are SwiftUI ones, which never call `onEnded` when
    /// a call or a scroll takes the touch away. These reset by themselves then.
    @GestureState private var isHoldingLane = false
    @GestureState private var isScrubbing = false
    @State private var laneDrag: LaneDrag?
    /// Where the held card is, per frame. Kept out of `laneDrag` so following
    /// the finger only redraws that one card, not the whole screen.
    @State private var laneMotion = LaneMotion()
    /// Wider than tall (landscape, or an unfolded inner display): the
    /// transport sits beside the tracks instead of under them.
    @State private var isWide = false
    /// How much of the bottom of the screen the transport takes (upright).
    @State private var transportHeight: CGFloat = 260
    @State private var tipHeight: CGFloat = 0
    /// Holding a card takes the tip away. The room it had stays until the card
    /// is let go, or the list would slide out from under the finger.
    @State private var heldTipRoom: CGFloat = 0
    @State private var pendingTrackDelete: Int?
    @State private var showingTrackBin = false
    @State private var confirmingSimpleMode = false
    @State private var showingDrumsBlockSimple = false
    private let onDelete: (Project) -> Void
    private let startRecordingOnAppear: Bool

    init(project: Project, store: ProjectStore, startRecording: Bool = false, onDelete: @escaping (Project) -> Void) {
        _source = State(wrappedValue: ModelSource { ProjectViewModel(project: project, store: store) })
        self.onDelete = onDelete
        startRecordingOnAppear = startRecording
    }

    /// For the in-app tests: a screen around an existing model.
    init(model: ProjectViewModel, onDelete: @escaping (Project) -> Void = { _ in }) {
        _source = State(wrappedValue: ModelSource { model })
        self.onDelete = onDelete
        startRecordingOnAppear = false
    }

    var body: some View {
        messageAlerts(recordingAlerts(trackAlerts(screen)))
            .sheet(isPresented: $showingTrackBin) {
                TrackBinView(model: model)
                    .presentationDetents([.medium, .large])
                    // Thick, like the other sheets: thin glass let the record button glow through its text.
                    .presentationBackground(.thickMaterial)
            }
            .sheet(isPresented: $showingExport) {
                ExportSheet(model: model)
                    .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: Bindable(model).showingMetronome) {
                MetronomeSheet(model: model)
            }
            .sheet(isPresented: $showingSettings, onDismiss: {
                model.developerModeChanged()
                // In case Show Tips Again was just tapped.
                if let hint = wantedHint { Hints.shared.request(hint) }
            }) {
                SettingsView(model: model, settings: model.settings)
            }
            // The system's own title, because it shortens to the room there
            // really is between the buttons on either side of it.
            .navigationTitle(model.project.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarTitleMenu {
                Button {
                    renameProject()
                } label: {
                    Label("Rename Project", systemImage: "pencil")
                }
            }
            .toolbar { toolbar }
            .onAppear {
                model.activate()
                if startRecordingOnAppear && !model.hasAnyAudio && !model.isRecording {
                    Task {
                        if UIAccessibility.isVoiceOverRunning {
                            // It reads out the screen that just opened, and
                            // the microphone would hear that.
                            try? await Task.sleep(for: .seconds(2))
                            guard !model.hasAnyAudio, !model.isRecording else { return }
                        }
                        await model.startRecording()
                    }
                }
            }
            .onDisappear {
                model.close()
                Hints.shared.screenDisappeared(Self.hints)
            }
            .onChange(of: wantedHint, initial: true) { _, hint in
                if let hint { Hints.shared.request(hint) } else { Hints.shared.cancelPending() }
            }
            // Nothing floats over a take or the mixer's sliders.
            .onChange(of: model.isRecording || model.mixMode) { _, busy in
                if busy { Hints.shared.screenDisappeared(Self.hints) }
            }
            .onChange(of: model.note) { _, note in
                // Not during a take: the microphone would hear it.
                guard let note, !model.isRecording, !model.isStartingRecording else { return }
                UIAccessibility.post(notification: .announcement, argument: note.text)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { model.enteredBackground() }
            }
    }

    // MARK: Layout

    private var screen: some View {
        VStack(spacing: 0) {
            // Simple projects have no mixer: just recording.
            if !model.isSimple {
                modePicker
            }
            layout
        }
        .onGeometryChange(for: Bool.self, of: { $0.size.width > $0.size.height * 1.1 }) { isWide = $0 }
        // Track cards, strips and pads have fixed sizes; past XXXL their text
        // would clip. Buttons there offer the Large Content Viewer instead,
        // and sheets and lists opened from here scale fully.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .background(Color(uiColor: .systemGroupedBackground))
        .overlay(alignment: floatingAlignment) { floatingMessages }
        // Beside the tracks when the transport is there, so it never comes up
        // under the finger that's holding a card.
        .overlay(alignment: isWide ? .bottomTrailing : .bottom) {
            if laneDrag != nil {
                TrackBinDropZone(isTargeted: laneDrag?.overBin == true)
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { laneMotion.binFrame = $0 }
                    .frame(width: isWide ? Self.sideColumn : nil)
                    .padding(.bottom, 24)
                    .transition(AnyTransition.moving(edge: .bottom, reduceMotion: reduceMotion))
            }
        }
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: laneDrag != nil)
        .animation(PadsDrawer.animation, value: model.showsDrumPads)
        // Only the rename boxes type here, and they float. On an iPhone SE
        // what the keyboard leaves is wider than tall: the screen would change
        // to its sideways layout and take the box with it.
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }

    private var modePicker: some View {
        Picker("Mode", selection: Bindable(model).mixMode) {
            Text("Record").tag(false)
            Text("Mixing").tag(true)
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 8)
        .disabled(!model.canEditTracks)
    }

    /// The transport's column when it sits beside the tracks.
    private static let sideColumn: CGFloat = 360

    @ViewBuilder
    private var layout: some View {
        if model.mixMode && !model.isSimple {
            MixView(model: model)
        } else if model.showsDrumPads {
            // Drum layout: slim lanes, big pads, one-row transport.
            DrumStudioView(model: model) { if model.canEditTracks { pendingTrackDelete = $0 } }
                .transition(AnyTransition.moving(edge: .bottom, reduceMotion: reduceMotion))
        } else if isWide {
            HStack(alignment: .top, spacing: 0) {
                lanes
                    .zIndex(laneDrag != nil ? 1 : 0)
                // The red button must be whole. With a drum track selected
                // there's a tab above the transport, which takes the room it
                // needs on a phone held sideways: a smaller button then, and
                // scrolling only when even that doesn't fit (large text).
                // Without the tab, some phones are only a few points short.
                ViewThatFits(in: .vertical) {
                    transport()
                    transport(recordSize: 70)
                    transport(recordSize: 50)
                    ScrollView { transport(recordSize: 50) }
                        .scrollBounceBehavior(.basedOnSize)
                }
                .frame(width: Self.sideColumn)
            }
            .transition(.opacity)
        } else {
            lanes
                .zIndex(laneDrag != nil ? 1 : 0)
                .transition(.opacity)
            transport()
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { transportHeight = $0 }
        }
    }

    private func transport(recordSize: CGFloat = 80) -> some View {
        VStack(spacing: 0) {
            if model.isDrumArmed { PadsPullTab(model: model) }
            TransportView(model: model, recordSize: recordSize)
                .padding(.vertical, 4)
                .glassPanel()
                .padding(.horizontal, 12)
                .padding(.bottom, 4)
        }
    }

    // MARK: Tips and notes

    /// The tips this screen shows.
    private static let hints: Set<HoldHint> = [
        .dragTrackToBin, .padSound, .metronomeHolds, .addSecondPart, .tryAgain,
        .cleanUpIsForVoices, .bluetoothDelay, .showPads, .pinchZoom,
    ]

    /// A tip, and the short line that says what just happened. Always clear of
    /// the transport: just above it, or beside it in landscape. On the drum
    /// screen they sit over the slim lanes instead, so every pad stays playable.
    private var floatingMessages: some View {
        VStack(spacing: 8) {
            CurrentHint(hints: Self.hints, edge: model.showsDrumPads ? .top : .bottom)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { tipHeight = $0 }
            if let note = model.note {
                BriefNoteView(note: note)
                    .id(note.id)
                    .transition(.opacity)
            }
        }
        // Bigger than the cards' text can go, but still short enough to fit.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        // Beside the pads, no wider than the column with the lanes.
        .frame(maxWidth: isWide && model.showsDrumPads && !model.mixMode ? 380 : 440)
        .padding(floatingInsets)
        .animation(.easeOut(duration: 0.2), value: model.note)
    }

    private var tipRoom: CGFloat {
        guard let tip = Hints.shared.current, Self.hints.contains(tip) else { return heldTipRoom }
        return max(heldTipRoom, tipHeight + 8)
    }

    private var floatingAlignment: Alignment {
        guard model.showsDrumPads, !model.mixMode else { return .bottom }
        return isWide ? .topLeading : .top
    }

    private var floatingInsets: EdgeInsets {
        if model.mixMode { return EdgeInsets(top: 0, leading: 0, bottom: 12, trailing: 0) }
        // Below the Record / Mixing switch.
        if model.showsDrumPads { return EdgeInsets(top: model.isSimple ? 4 : 48, leading: 0, bottom: 0, trailing: 0) }
        if isWide { return EdgeInsets(top: 0, leading: 0, bottom: 8, trailing: Self.sideColumn) }
        return EdgeInsets(top: 0, leading: 0, bottom: transportHeight + 8, trailing: 0)
    }

    /// The tip worth showing for what's on screen now, most useful first.
    private var wantedHint: HoldHint? {
        guard !model.isRecording, !model.isStartingRecording, !model.isSaving, !model.mixMode, laneDrag == nil else { return nil }
        let hints = Hints.shared
        // Only any use before the take, so it doesn't wait for another tip.
        if model.bluetoothOverdubAhead && !hints.hasSeen(.bluetoothDelay) { return .bluetoothDelay }
        guard hints.current == nil else { return nil }
        let pads = model.showsDrumPads
        let takes = model.visibleLanes.filter { !model.project.tracks[$0].isEmpty }.count
        var candidates: [HoldHint] = []
        if takes == 1 && model.visibleTrackCount == 1 { candidates.append(.addSecondPart) }
        if pads { candidates.append(.padSound) }
        if model.isDrumArmed && !pads { candidates.append(.showPads) }
        if !model.isSimple && model.project.metronome.enabled { candidates.append(.metronomeHolds) }
        if model.undoLabel == "Recording" { candidates.append(.tryAgain) }
        // Deleting comes up once there is more than one take to lose.
        if takes > 1 && !pads { candidates.append(.dragTrackToBin) }
        if takes > 0 && !model.isSimple && !pads { candidates.append(.pinchZoom) }
        return candidates.first { !hints.hasSeen($0) }
    }

    // MARK: Questions and messages

    private func renameProject() {
        draftName = model.project.name
        renamingProject = true
    }

    private func renameTrack(_ i: Int) {
        draftName = model.project.tracks[i].name
        renamingTrack = i
    }

    private func trackAlerts(_ content: some View) -> some View {
        content
            .alert(
                "Are you sure you want to delete this track?",
                isPresented: Binding(get: { pendingTrackDelete != nil }, set: { if !$0 { pendingTrackDelete = nil } })
            ) {
                Button("Delete", role: .destructive) {
                    if let i = pendingTrackDelete { model.deleteTrack(i) }
                    pendingTrackDelete = nil
                }
                Button("Cancel", role: .cancel) { pendingTrackDelete = nil }
            } message: {
                if let i = pendingTrackDelete {
                    Text("\u{201C}\(model.project.tracks[i].name)\u{201D} will move to Deleted Tracks in this project's \u{22EF} menu.")
                }
            }
            .alert("Switch to Simple Mode?", isPresented: $confirmingSimpleMode) {
                Button("Switch") { model.switchToSimpleMode() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Simple Mode hides the mixer's tone and effects, mute and solo, and the metronome, so those are reset to their defaults. Volume and Clean Up stay. You can undo this.")
            }
            .alert("Delete Drum Tracks First", isPresented: $showingDrumsBlockSimple) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Simple Mode only has audio tracks. Press and hold each drum track to delete it, then switch to Simple Mode.")
            }
            .alert("Rename Project", isPresented: $renamingProject) {
                TextField("Name", text: $draftName)
                Button("Cancel", role: .cancel) {}
                Button("Save") { model.renameProject(to: draftName) }
            }
            .alert(
                "Rename Track",
                isPresented: Binding(get: { renamingTrack != nil }, set: { if !$0 { renamingTrack = nil } }),
                presenting: renamingTrack
            ) { i in
                TextField("Name", text: $draftName)
                Button("Cancel", role: .cancel) {}
                Button("Save") { model.rename(track: i, to: draftName) }
            }
            .selectsName(whenRenaming: renamingProject || renamingTrack != nil)
    }

    private var recordOverTitle: String {
        guard let question = model.recordOverQuestion else { return "Record over this track?" }
        return "Record over \(question.trackName)?"
    }

    private func recordingAlerts(_ content: some View) -> some View {
        content
            .alert(
                recordOverTitle,
                isPresented: Binding(
                    get: { model.recordOverQuestion != nil },
                    set: { if !$0 { model.recordOverQuestion = nil } }
                ),
                presenting: model.recordOverQuestion
            ) { question in
                if question.canAddTrack {
                    Button("New Track") { model.recordOnNewTrack() }
                        .keyboardShortcut(.defaultAction)
                }
                Button("Record Over", role: .destructive) { model.recordOver() }
                Button("Cancel", role: .cancel) {}
            } message: { question in
                Text(question.canAddTrack
                     ? "Recording here replaces this part. A new track keeps it, and plays it while you record."
                     : "Recording here replaces this part. All four tracks are in use.")
            }
            .alert("Microphone Access Is Off", isPresented: Bindable(model).showPermissionDenied) {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                Button("Not Now", role: .cancel) {}
            } message: {
                Text("Four-Track needs the microphone to record. You can turn it on in Settings.")
            }
    }

    private func messageAlerts(_ content: some View) -> some View {
        content
            .alert("Newer Version in iCloud", isPresented: Bindable(model).newerVersionWaiting) {
                Button("Use Newer Version") { model.useNewerVersion() }
                Button("Keep This One", role: .cancel) { model.keepThisVersion() }
            } message: {
                Text("This project was also changed on another device. If you use the newer version, a copy of this one stays in Deleted Projects for 30 days.")
            }
            .alert(model.errorTitle, isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }
            )) {
                if model.canTryRecordingAgain {
                    Button("Try Again") { model.tryRecordingAgain() }
                }
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
    }

    // MARK: Lanes

    /// A lane being dragged after a press and hold. Only changes when the
    /// drag starts, crosses into another slot, or reaches the bin.
    struct LaneDrag: Equatable {
        let index: Int
        let startPosition: Int
        var target: Int
        var overBin = false
    }

    private static let laneSpacing: CGFloat = 12
    private var laneStep: CGFloat { TrackRowView<EmptyModifier, EmptyModifier>.cardHeight(simple: model.isSimple) + Self.laneSpacing }

    /// Lanes as separate cards. Press and hold a card (briefly), then drag it
    /// up or down to reorder, or onto the bin that rises at the bottom to
    /// delete it (not while recording). Drag sideways on a waveform to scrub.
    private var lanes: some View {
        ScrollViewReader { proxy in
            laneList
                // The track Record goes to is never out of sight: not when the
                // project opens, the phone turns, a track is added or arms, or
                // a take starts.
                .onAppear { showArmedLane(proxy, animated: false) }
                .onChange(of: model.armedTrack) { showArmedLane(proxy) }
                .onChange(of: model.visibleLanes) { showArmedLane(proxy, again: true) }
                .onChange(of: model.isRecording) { _, recording in showArmedLane(proxy, again: recording) }
        }
        // iOS 17: the finger was taken away (a call, the list scrolling).
        .onChange(of: isHoldingLane) { _, holding in
            if !holding { laneHoldEnded() }
        }
        .onChange(of: isScrubbing) { _, scrubbing in
            if !scrubbing { scrubEnded() }
        }
    }

    /// Scrolls just far enough to show the whole armed card, once the list has
    /// been laid out. `again`: a list that was scrolled to its end can't go
    /// further until a card that's just been added has finished growing in.
    private func showArmedLane(_ proxy: ScrollViewProxy, animated: Bool = true, again: Bool = false) {
        DispatchQueue.main.async { scrollToArmedLane(proxy, animated: animated) }
        guard again else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 450_000_000)
            scrollToArmedLane(proxy, animated: animated)
        }
    }

    private func scrollToArmedLane(_ proxy: ScrollViewProxy, animated: Bool) {
        guard laneDrag == nil, scrubStart == nil else { return }
        // Add Track is below the last card. On a small phone it would
        // otherwise be out of sight.
        let showsAddTrack = model.armedTrack == model.visibleLanes.last && model.visibleTrackCount < Project.trackCount && !model.isRecording
        withAnimation(animated && !reduceMotion ? .easeOut(duration: 0.25) : nil) {
            if showsAddTrack {
                proxy.scrollTo(Self.addTrackID)
            } else {
                proxy.scrollTo(model.armedTrack)
            }
        }
    }

    private static let addTrackID = "addTrack"

    private var laneList: some View {
        let order = model.visibleLanes
        return ScrollView {
            VStack(spacing: Self.laneSpacing) {
                ForEach(Array(order.enumerated()), id: \.element) { position, i in
                    let dragging = laneDrag?.index == i
                    let overBin = dragging && laneDrag?.overBin == true
                    trackRow(i, position: position, count: order.count)
                        // Only the card lifts: shadow and scale follow its rounded shape.
                        .compositingGroup()
                        .shadow(color: .black.opacity(dragging ? 0.22 : 0), radius: dragging ? 18 : 0, y: dragging ? 10 : 0)
                        .scaleEffect(dragging ? (overBin ? 0.55 : 1.04) : 1, anchor: .center)
                        .opacity(overBin ? 0.7 : 1)
                        .animation(.spring(response: 0.22, dampingFraction: 0.75), value: dragging)
                        .animation(.spring(response: 0.22, dampingFraction: 0.75), value: overBin)
                        // The other cards glide out of the held card's way.
                        .offset(y: laneOffset(position: position, index: i))
                        .animation(.spring(response: 0.26, dampingFraction: 0.85), value: laneOffset(position: position, index: i))
                        // The held card follows the finger 1:1.
                        .modifier(FollowsFinger(motion: laneMotion, index: i))
                        .zIndex(dragging || laneMotion.index == i ? 1 : 0)
                        .accessibilityActions {
                            if model.canEditTracks { laneActions(i, position: position, count: order.count) }
                        }
                }

                if model.visibleTrackCount < Project.trackCount {
                    AddTrackButton(nextNumber: model.visibleTrackCount + 1, audioOnly: model.isSimple) { kind in
                        Hints.shared.dismiss(.addSecondPart)
                        model.addTrack(kind: kind)
                    }
                        .disabled(!model.canEditTracks)
                        .opacity(laneDrag == nil ? 1 : 0.3)
                        .id(Self.addTrackID)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            // Room to scroll the last card clear of a tip.
            .padding(.bottom, tipRoom)
        }
        // Held card or a sideways scrub in progress: the list stays put.
        .scrollDisabled(laneDrag != nil || scrubStart != nil)
        .modifier(WaveformPinch(model: model))
        // Let the held card travel past the list (down to the bin) without being clipped.
        .scrollClipDisabled(laneDrag != nil)
        // Always scrollable. (.basedOnSize compared the cards with the list's
        // full height, including the strip under the navigation bar, and
        // switched scrolling off while the last card was still cut off.)
        .background(Color(uiColor: .systemGroupedBackground))
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: model.visibleLanes)
    }

    /// What holding and dragging a card does, as VoiceOver actions.
    @ViewBuilder
    private func laneActions(_ i: Int, position: Int, count: Int) -> some View {
        Button("Delete Track") { pendingTrackDelete = i }
        if position > 0 {
            Button("Move Up") { moveLane(position, by: -1) }
        }
        if position < count - 1 {
            Button("Move Down") { moveLane(position, by: 1) }
        }
    }

    private func moveLane(_ position: Int, by step: Int) {
        guard model.canEditTracks, model.visibleLanes.indices.contains(position + step) else { return }
        model.moveLanes(fromOffsets: IndexSet(integer: position), toOffset: step > 0 ? position + 2 : position - 1)
    }

    /// Cards between the held card's old and new slot shift by one slot.
    private func laneOffset(position: Int, index: Int) -> CGFloat {
        guard let d = laneDrag, d.index != index, !d.overBin else { return 0 }
        if position > d.startPosition && position <= d.target { return -laneStep }
        if position < d.startPosition && position >= d.target { return laneStep }
        return 0
    }

    private func laneGesture(index: Int, position: Int, count: Int) -> some Gesture {
        // A short hold (0.2 s) picks the card up; it then tracks the finger
        // from the very first movement.
        LongPressGesture(minimumDuration: 0.2, maximumDistance: 12)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
            .updating($isHoldingLane) { value, holding, _ in
                if case .second(true, _) = value { holding = true }
            }
            .onChanged { value in
                guard case .second(true, let drag) = value else { return }
                laneHoldMoved(index: index, position: position, count: count,
                              dy: drag?.translation.height ?? 0, location: drag?.location)
            }
            .onEnded { _ in laneHoldEnded() }
    }

    /// iOS 18+: the same hold-and-drag as a UIKit long press, which gives way
    /// to the list's scrolling when the finger moves before the hold lands.
    /// (SwiftUI's long press inside a ScrollView stops it scrolling there.)
    @available(iOS 18.0, *)
    private func laneHold(index: Int, position: Int, count: Int) -> HoldAndDrag {
        HoldAndDrag(
            onChange: { dy, location in
                laneHoldMoved(index: index, position: position, count: count, dy: dy, location: location)
            },
            onEnd: { laneHoldEnded() }
        )
    }

    private func laneHoldMoved(index: Int, position: Int, count: Int, dy: CGFloat, location: CGPoint?) {
        guard model.canEditTracks, scrubStart == nil else { return }
        if laneDrag == nil {
            laneMotion.index = index
            laneMotion.y = 0
            // Until the bin is up and measured, nothing is over it.
            laneMotion.binFrame = .null
            laneDrag = LaneDrag(index: index, startPosition: position, target: position)
            heldTipRoom = tipRoom
            Hints.shared.dismiss(.dragTrackToBin)
            Haptics.lift.impactOccurred()
            Haptics.slot.prepare()
            Haptics.delete.prepare()
        }
        guard let location, var d = laneDrag else { return }
        laneMotion.y = dy
        // Rare changes only: a new slot, or reaching the bin.
        let over = laneMotion.binFrame.insetBy(dx: -30, dy: -30).contains(location)
        let moved = Int((dy / laneStep).rounded())
        let target = min(max(position + moved, 0), count - 1)
        if over != d.overBin {
            d.overBin = over
            (over ? Haptics.delete : Haptics.lift).impactOccurred()
        }
        if target != d.target && !over {
            d.target = target
            Haptics.slot.selectionChanged()
        }
        if d != laneDrag { laneDrag = d }
    }

    private func laneHoldEnded() {
        guard let d = laneDrag else { return }
        if d.overBin {
            pendingTrackDelete = d.index
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                laneDrag = nil
                laneMotion.y = 0
                heldTipRoom = 0
            } completion: {
                laneMotion.index = nil
            }
            return
        }
        // Drop: reorder with no animation, keeping the card exactly under
        // the finger, then let it settle into its slot with one spring.
        let residual = laneMotion.y - CGFloat(d.target - d.startPosition) * laneStep
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) {
            if d.target != d.startPosition {
                model.moveLanes(fromOffsets: IndexSet(integer: d.startPosition), toOffset: d.target > d.startPosition ? d.target + 1 : d.target)
            }
            laneDrag = nil
            laneMotion.y = residual
        }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
            laneMotion.y = 0
            heldTipRoom = 0
        } completion: {
            laneMotion.index = nil
        }
    }

    /// Drag a waveform sideways to scrub, like Voice Memos.
    private var scrubGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .updating($isScrubbing) { _, scrubbing, _ in scrubbing = true }
            .onChanged { g in
                guard abs(g.translation.width) > abs(g.translation.height) || scrubStart != nil else { return }
                scrubMoved(by: g.translation.width)
            }
            .onEnded { _ in scrubEnded() }
    }

    /// iOS 18+: a UIKit pan that only starts sideways, so vertical drags scroll the list.
    @available(iOS 18.0, *)
    private var horizontalScrub: HorizontalPan {
        HorizontalPan(onChange: { scrubMoved(by: $0) }, onEnd: { scrubEnded() })
    }

    private func scrubMoved(by dx: CGFloat) {
        guard !model.isRecording, !model.isZooming, laneDrag == nil else { return }
        if scrubStart == nil {
            scrubStart = model.playhead
            model.beginScrub()
        }
        let seconds = (scrubStart ?? 0) - Double(dx / (WaveformView.defaultPointsPerSecond * model.effectiveZoom))
        let before = model.playhead
        model.scrub(to: seconds)
        Haptics.scrubTick(from: before, to: model.playhead, grid: model.beatGrid, end: model.duration)
    }

    private func scrubEnded() {
        if scrubStart != nil {
            scrubStart = nil
            model.endScrub()
        }
    }

    @ViewBuilder
    private func trackRow(_ i: Int, position: Int, count: Int) -> some View {
        if #available(iOS 18.0, *) {
            TrackRowView(model: model, index: i,
                         onScrub: RecognizerModifier(recognizer: horizontalScrub),
                         onHold: EmptyModifier(),
                         onRename: { renameTrack(i) })
                .gesture(laneHold(index: i, position: position, count: count))
        } else {
            TrackRowView(model: model, index: i,
                         onScrub: SimultaneousGestureModifier(gesture: scrubGesture),
                         onHold: SimultaneousGestureModifier(gesture: laneGesture(index: i, position: position, count: count)),
                         onRename: { renameTrack(i) })
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarLeading) {
            Button {
                model.undo()
            } label: {
                Image(systemName: "arrow.uturn.backward")
            }
            .disabled(!model.canUndo || model.isUndoBlocked)
            .accessibilityLabel(model.undoLabel.map { "Undo \($0)" } ?? "Undo")
            Button {
                model.redo()
            } label: {
                Image(systemName: "arrow.uturn.forward")
            }
            .disabled(!model.canRedo || model.isUndoBlocked)
            .accessibilityLabel(model.redoLabel.map { "Redo \($0)" } ?? "Redo")
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Menu {
                projectMenu
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .disabled(model.isRecording)
            .accessibilityLabel("More")
        }
    }

    @ViewBuilder
    private var projectMenu: some View {
        Section {
            // Share lives in the menu so the top bar stays uncluttered.
            Button {
                showingExport = true
            } label: {
                Label("Share / Export", systemImage: "square.and.arrow.up")
            }
            .disabled(!model.hasAnyAudio || model.isRecording)
            Button {
                renameProject()
            } label: {
                Label("Rename Project", systemImage: "pencil")
            }
        }
        trackMenuItems(shownTrack)
        Section {
            Button {
                showingTrackBin = true
            } label: {
                Label("Deleted Tracks", systemImage: "trash")
            }
            simpleModeToggle
            Button {
                showingSettings = true
            } label: {
                Label("Settings", systemImage: "gear")
            }
        }
        Section {
            Button(role: .destructive) {
                // Goes to Deleted Projects; permanent deletion only happens there.
                let project = model.project
                model.close()
                dismiss()
                onDelete(project)
            } label: {
                Label("Delete Project", systemImage: "trash")
            }
        }
    }

    /// The track the ⋯ menu is about: the one on screen in Mixing, otherwise
    /// the armed one.
    private var shownTrack: Int { model.mixMode ? model.mixTrack : model.armedTrack }

    /// What holding and dragging a card does, for anyone who can't or doesn't
    /// know to. Under the track's name, so it's clear which one it is about.
    private func trackMenuItems(_ i: Int) -> some View {
        let track = model.project.tracks[i]
        let order = model.visibleLanes
        let position = order.firstIndex(of: i) ?? 0
        return Section(track.name) {
            if model.canSwitchKind(i) {
                Button {
                    model.setKind(i, track.isDrums ? .audio : .drums)
                } label: {
                    Label(track.isDrums ? "Make \(track.name) an Audio Track" : "Make \(track.name) a Drum Track",
                          systemImage: track.isDrums ? "mic" : "square.grid.3x2")
                }
            }
            if order.count > 1 {
                Button {
                    moveLane(position, by: -1)
                } label: {
                    Label("Move Up", systemImage: "arrow.up")
                }
                .disabled(position == 0)
                Button {
                    moveLane(position, by: 1)
                } label: {
                    Label("Move Down", systemImage: "arrow.down")
                }
                .disabled(position == order.count - 1)
            }
            Button(role: .destructive) {
                pendingTrackDelete = i
            } label: {
                Label("Delete \(track.name)", systemImage: "trash")
            }
            // One empty track always stays.
            .disabled(order.count == 1 && track.isUnused)
        }
        .disabled(!model.canEditTracks)
    }

    /// One switch for both ways, with what the other mode has underneath.
    private var simpleModeToggle: some View {
        Toggle(isOn: Binding(get: { model.isSimple }, set: { setSimpleMode($0) })) {
            Text("Simple Mode")
            Text(model.isSimple ? "Turn off for drums, mixer and metronome" : "Hides drums, mixer and metronome")
            Image(systemName: "circle.grid.2x1")
        }
    }

    private func setSimpleMode(_ simple: Bool) {
        if !simple {
            model.switchToFullMode()
        } else if model.simpleModeBlockedByDrums {
            showingDrumsBlockSimple = true
        } else if model.simpleModeResetsSettings {
            confirmingSimpleMode = true
        } else {
            model.switchToSimpleMode()
        }
    }
}

/// Holds the screen's model and builds it, with its audio engine, the first
/// time it's needed. The screen behind re-creates `ProjectView` each time it
/// redraws and SwiftUI keeps only the first source, so the others never build
/// anything.
@MainActor
private final class ModelSource {
    private let make: () -> ProjectViewModel
    private(set) lazy var model: ProjectViewModel = self.make()

    init(_ make: @escaping () -> ProjectViewModel) {
        self.make = make
    }
}

enum Haptics {
    static let lift = UIImpactFeedbackGenerator(style: .medium)
    static let delete = UIImpactFeedbackGenerator(style: .heavy)
    static let slot = UISelectionFeedbackGenerator()

    /// The little buzz for every press-and-hold in the app.
    static func hold() { lift.impactOccurred() }

    /// While scrubbing: a tick on every bar line when the metronome's grid is
    /// showing, and at the start and end of the song, so you can feel your place.
    static func scrubTick(from old: Double, to new: Double, grid: BeatGrid?, end: Double) {
        guard old != new else { return }
        let hitEdge = (new <= 0 && old > 0) || (new >= end && old < end)
        var crossedBar = false
        if let grid {
            let n = Double(max(1, grid.beatsPerBar))
            crossedBar = (grid.beat(at: old) / n).rounded(.down) != (grid.beat(at: new) / n).rounded(.down)
        }
        if hitEdge || crossedBar { slot.selectionChanged() }
    }
}

/// Above the transport while a drum track's pads are put away: just the
/// grabber. Swipe up on it (or tap it) to bring the pads back. It never moves
/// with the finger.
struct PadsPullTab: View {
    @Bindable var model: ProjectViewModel

    var body: some View {
        GrabberBar()
            .frame(minHeight: 30)
            .onTapGesture { show() }
            .simultaneousGesture(
                DragGesture(minimumDistance: 10)
                    .onEnded { g in
                        if g.translation.height < -16 || g.predictedEndTranslation.height < -60 { show() }
                    }
            )
            .accessibilityElement()
            .accessibilityLabel("Show drum pads")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { show() }
    }

    private func show() {
        guard model.drumPadsHidden else { return }
        Hints.shared.dismiss(.showPads)
        Haptics.slot.selectionChanged()
        withAnimation(PadsDrawer.animation) { model.drumPadsHidden = false }
    }
}

/// The held card's position, updated every frame of a drag. Observed only
/// by `FollowsFinger`, so moving it redraws just that card.
@Observable
final class LaneMotion {
    var index: Int?
    var y: CGFloat = 0
    @ObservationIgnored var binFrame: CGRect = .null
}

/// Offsets the held card by the finger's movement.
struct FollowsFinger: ViewModifier {
    let motion: LaneMotion
    let index: Int

    func body(content: Content) -> some View {
        content.offset(y: motion.index == index ? motion.y : 0)
    }
}

/// Bin that rises from the bottom while a lane is held; drop a lane on it to delete.
struct TrackBinDropZone: View {
    let isTargeted: Bool

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: isTargeted ? "trash.fill" : "trash")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(isTargeted ? .white : .red)
                .frame(width: 72, height: 72)
                .background(Circle().fill(isTargeted ? Color.red : Color.red.opacity(0.12)))
                .scaleEffect(isTargeted ? 1.15 : 1)
            Text(isTargeted ? "Release to Delete" : "Drag Here to Delete")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(isTargeted ? .red : .secondary)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 14)
        .glassPanel(cornerRadius: 28)
        .animation(.spring(response: 0.2, dampingFraction: 0.7), value: isTargeted)
        .accessibilityHidden(true)
    }
}

/// "+ Add Track" under the last lane. Tapping it asks for the kind of track.
struct AddTrackButton: View {
    let nextNumber: Int
    var height: CGFloat = 52
    /// Simple projects: tapping adds an audio track straight away.
    var audioOnly = false
    let action: (TrackKind) -> Void

    init(nextNumber: Int, height: CGFloat = 52, audioOnly: Bool = false, action: @escaping (TrackKind) -> Void) {
        self.nextNumber = nextNumber
        self.height = height
        self.audioOnly = audioOnly
        self.action = action
    }

    var body: some View {
        if audioOnly {
            Button { action(.audio) } label: { plus }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .accessibilityLabel("Add Track \(nextNumber)")
        } else {
            menu
        }
    }

    private var plus: some View {
        Label("Add Track", systemImage: "plus")
            .font((height < 44 ? Font.subheadline : Font.body).weight(.semibold))
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(
                RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                    .strokeBorder(Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
            )
            .contentShape(Rectangle())
    }

    private var menu: some View {
        Menu {
            Button {
                action(.audio)
            } label: {
                Label("Audio Track", systemImage: "mic")
            }
            Button {
                action(.drums)
            } label: {
                Label("Drum Track", systemImage: "square.grid.3x2")
            }
        } label: {
            plus
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor)
        .accessibilityLabel("Add Track \(nextNumber)")
    }
}

/// UIActivityViewController for exported files.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [URL]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Full mode: pinch the tracks to zoom the waveforms in and out. Snaps to the
/// standard scale with a tick on the way through.
struct WaveformPinch: ViewModifier {
    let model: ProjectViewModel
    @State private var startZoom: Double?
    /// iOS 17: resets by itself when the touch is taken away mid-pinch.
    @GestureState private var isPinching = false

    func body(content: Content) -> some View {
        if model.isSimple {
            content
        } else if #available(iOS 18.0, *) {
            content
                .gesture(PinchRecognizer(onChange: changed, onEnd: ended))
                .accessibilityZoomAction { action in model.stepZoom(in: action.direction == .zoomIn) }
        } else {
            content
                .simultaneousGesture(
                    MagnifyGesture(minimumScaleDelta: 0.02)
                        .updating($isPinching) { _, pinching, _ in pinching = true }
                        .onChanged { changed($0.magnification) }
                        .onEnded { _ in ended() }
                )
                .onChange(of: isPinching) { _, pinching in
                    if !pinching { ended() }
                }
                .accessibilityZoomAction { action in model.stepZoom(in: action.direction == .zoomIn) }
        }
    }

    private func changed(_ magnification: CGFloat) {
        guard !model.isRecording else { return }
        if startZoom == nil {
            startZoom = model.waveformZoom
            model.isZooming = true
            Hints.shared.dismiss(.pinchZoom)
        }
        let range = ProjectViewModel.zoomRange
        let raw = min(max((startZoom ?? 1) * magnification, range.lowerBound), range.upperBound)
        // A small detent at the standard scale.
        let z = abs(raw - 1) < 0.07 ? 1 : raw
        let before = model.waveformZoom
        if (z == 1) != (before == 1) || ((z == range.lowerBound || z == range.upperBound) && z != before) {
            Haptics.slot.selectionChanged()
        }
        if z != before { model.waveformZoom = z }
    }

    private func ended() {
        startZoom = nil
        model.isZooming = false
    }
}

