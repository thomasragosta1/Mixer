// swift-tools-version:5.10
import PackageDescription

// Platform-independent core for Four-Track: data model, project store,
// audio file I/O, splicing, macro curves, waveform peaks and the offline
// Cleanup DSP. Nothing here imports AVFoundation or SwiftUI, so the whole
// package builds and tests on Linux as well as on Apple platforms.
let package = Package(
    name: "FourTrackCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "FourTrackCore", targets: ["FourTrackCore"]),
    ],
    targets: [
        .target(
            name: "CRNNoise",
            path: "Sources/CRNNoise",
            exclude: ["LICENSE"],
            cSettings: [
                .define("RNNOISE_BUILD"),
            ]
        ),
        .target(
            name: "CPlayback",
            path: "Sources/CPlayback",
            // Nothing but arithmetic, while someone waits: without this a debug
            // build takes ten times as long.
            cSettings: [.unsafeFlags(["-O3"])]
        ),
        .target(
            name: "FourTrackCore",
            dependencies: ["CRNNoise", "CPlayback"],
            path: "Sources/FourTrackCore"
        ),
        .testTarget(
            name: "FourTrackCoreTests",
            dependencies: ["FourTrackCore", "CPlayback"],
            path: "Tests/FourTrackCoreTests"
        ),
    ]
)
