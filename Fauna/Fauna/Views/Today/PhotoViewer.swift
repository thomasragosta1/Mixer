import SwiftUI

/// Full-screen photo with pinch and double-tap zoom, panning, and swipe down to close.
struct PhotoViewer: View {
    let animal: Animal
    let preview: UIImage?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @Environment(\.scenePhase) private var scenePhase
    @State private var image: UIImage?
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    /// The drag being followed (known by where it began) and how much of its travel has
    /// already gone into `offset`.
    @State private var panStart: CGPoint?
    @State private var panned: CGSize = .zero
    @State private var dismissDrag: CGFloat = 0
    /// The drag being followed is part of a pinch on a zoomed photo: pinching back to fit never
    /// swipes the photo away.
    @State private var pinched = false
    @State private var chromeVisible = true
    /// The whole screen, which the photo is fitted into.
    @State private var screen: CGSize = .zero
    /// The sharp photo couldn't be loaded and there's no header photo to show instead.
    @State private var failed = false
    /// Bumped to load the sharp photo again: when the connection returns, or on coming back to the app.
    @State private var retry = 0

    var body: some View {
        ZStack {
            Color.black
                .opacity(Double(1 - min(0.6, abs(dismissDrag) / 400)))
                .ignoresSafeArea()

            // The gestures belong to the whole screen, not just the photo: a landscape photo
            // leaves black bands above and below it, and swiping down has to work while the
            // photo is still loading.
            ZStack {
                if let shown = image ?? preview {
                    Image(uiImage: shown)
                        .resizable()
                        .scaledToFit()
                        // A photo keeps its true colours under Smart Invert.
                        .accessibilityIgnoresInvertColors()
                        .scaleEffect(scale)
                        .offset(x: offset.width, y: offset.height + dismissDrag)
                        .accessibilityLabel("Photo of the \(animal.name)")
                } else if failed {
                    // Offline and never saved: said so, as the range map does, rather than a
                    // spinner that never stops.
                    Label("Photo appears when you're online", systemImage: "wifi.slash")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.7))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                } else {
                    ProgressView().tint(.white)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onGeometryChange(for: CGSize.self) { $0.size } action: { screen = $0 }
            .gesture(zoom.simultaneously(with: pan))
            .onTapGesture(count: 2) { toggleZoom() }
            .onTapGesture {
                // With VoiceOver or Switch Control, activating the photo would take the Close
                // button away with the rest: the name, credit and Close stay.
                guard !voiceOver, !switchControl else { return }
                withAnimation(.easeInOut(duration: 0.2)) { chromeVisible.toggle() }
            }
            .ignoresSafeArea()

            // Also when one of them is turned on after a tap had hidden the controls.
            if chromeVisible || voiceOver || switchControl {
                VStack {
                    HStack {
                        Spacer()
                        Button {
                            dismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 36, height: 36)
                                .background(.ultraThinMaterial, in: Circle())
                                // The circle stays 36 pt; a finger gets the full 44.
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Close")
                        // Hand back the extra 4 pt a side, so the button sits where it always has.
                        .padding(-4)
                    }
                    Spacer()
                    VStack(alignment: .leading, spacing: 4) {
                        WholeWordsText(text: animal.name, style: .title3, font: .system(.title3, design: .serif).weight(.semibold),
                                       weight: .semibold, design: .serif, evenly: true)
                        WholeWordsText(text: animal.scientificName, style: .subheadline, font: .subheadline.italic(),
                                       italic: true, evenly: true)
                            .foregroundStyle(.white.opacity(0.7))
                        PhotoCreditLine(animal: animal, onDark: true, lineLimit: 3)
                            .padding(.top, 2)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(20)
                .environment(\.colorScheme, .dark)
                .transition(.opacity)
            }
        }
        // The escape gesture (VoiceOver's two-finger scrub, Switch Control's and Full Keyboard
        // Access's escape) closes the photo, as a swipe down does.
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { dismiss() }
        .statusBarHidden(!chromeVisible)
        // The clock and battery over the black backdrop: light, whatever the phone's appearance.
        .preferredColorScheme(.dark)
        .task(id: retry) {
            // Start with the header photo, then swap in a sharper one.
            if let sharp = await WikiImages.shared.image(for: animal.wikipediaTitle, size: .full) {
                image = sharp
                failed = false
            } else if preview == nil {
                failed = true
            }
        }
        // Offline when it opened: fetch the photo once the connection is back, as the page does.
        .onChange(of: Connectivity.shared.isOnline) { _, online in
            if online, image == nil { retry += 1 }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, image == nil { retry += 1 }
        }
    }

    private var zoom: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if lastScale > 1 || scale > 1 { pinched = true }
                scale = min(5, max(1, lastScale * value.magnification))
                // Zooming out brings the photo's edges in: don't let it be left off screen.
                offset = clamped(offset, scale: scale)
            }
            .onEnded { _ in
                lastScale = scale
                if scale <= 1.01 { withAnimation(.spring) { resetZoom() } }
            }
    }

    private var pan: some Gesture {
        DragGesture()
            .onChanged { value in
                if value.startLocation != panStart {
                    // A new drag. (The last may have been taken by the system without ending.)
                    panStart = value.startLocation
                    panned = .zero
                    pinched = false
                }
                if scale > 1 {
                    // A pinch usually starts out as a drag at 1x: undo the swipe-to-close
                    // travel it picked up, or the photo stays shifted and the backdrop dimmed.
                    dismissDrag = 0
                    // Move by what the finger has travelled since the last update, not since
                    // the drag began: a pinch changing the zoom mid-drag then can't make the
                    // photo jump.
                    offset = clamped(CGSize(width: offset.width + value.translation.width - panned.width,
                                            height: offset.height + value.translation.height - panned.height),
                                     scale: scale)
                } else if !pinched {
                    dismissDrag = value.translation.height
                }
                panned = value.translation
            }
            .onEnded { value in
                panStart = nil
                if scale > 1 {
                    if dismissDrag != 0 { withAnimation(.spring) { dismissDrag = 0 } }
                } else if !pinched, abs(value.translation.height) > 120 || abs(value.predictedEndTranslation.height) > 300 {
                    dismiss()
                } else {
                    withAnimation(.spring) { dismissDrag = 0 }
                }
            }
    }

    /// `offset` held to where the photo, zoomed by `scale`, still covers the screen: an edge
    /// never comes further in than the screen's, and a side that fits whole stays centred.
    private func clamped(_ offset: CGSize, scale: CGFloat) -> CGSize {
        guard let photo = (image ?? preview)?.size, photo.width > 0, photo.height > 0,
              screen.width > 0, screen.height > 0 else { return offset }
        let fit = min(screen.width / photo.width, screen.height / photo.height)
        let x = max(0, (photo.width * fit * scale - screen.width) / 2)
        let y = max(0, (photo.height * fit * scale - screen.height) / 2)
        return CGSize(width: min(x, max(-x, offset.width)), height: min(y, max(-y, offset.height)))
    }

    private func toggleZoom() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            if scale > 1 { resetZoom() } else { scale = 2.5; lastScale = 2.5 }
            dismissDrag = 0
        }
    }

    private func resetZoom() {
        scale = 1
        lastScale = 1
        offset = .zero
    }
}
