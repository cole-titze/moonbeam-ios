// swift-tools-version:5.9
// Unit tests for the AV1 sequence header parser (VoidLink/Stream/AV1Config.c,
// symlinked here). ffmpeg-golden.txt holds what FFmpeg returned for the same
// inputs before Moonbeam dropped it. Run: cd Tests/AV1Parsing && swift test
import PackageDescription

let package = Package(
    name: "AV1Parsing",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "AV1Config"),
        .testTarget(name: "AV1ParsingTests", dependencies: ["AV1Config"],
                    resources: [.copy("ffmpeg-golden.txt")]),
    ]
)
