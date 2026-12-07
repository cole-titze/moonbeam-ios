// swift-tools-version:5.9
// Unit tests for the VNC/RDP address parser. The source is a symlink to the
// app's file. Run: cd Tests/AddressParsing && swift test
import PackageDescription

let package = Package(
    name: "AddressParsing",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "AddressParsing"),
        .testTarget(name: "AddressParsingTests", dependencies: ["AddressParsing"]),
    ]
)
