// swift-tools-version: 6.0
import PackageDescription

// PhoneCore knows no screen. PhoneUI holds the screens. AudioLink is the sound between iPhone and Mac, the same code on both sides.
// RingpaneLine is the program on the Mac.
let package = Package(
    name: "RingpaneKit",
    defaultLocalization: "en",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "RingpaneKit", targets: ["PhoneCore", "PhoneUI", "AudioLink"])],
    targets: [
        .target(name: "PhoneCore", resources: [.process("Resources")]),
        .target(name: "AudioLink"),
        .executableTarget(name: "RingpaneLine", dependencies: ["AudioLink"]),
        .target(name: "PhoneUI", dependencies: ["PhoneCore"], resources: [.process("Resources")]),
        .testTarget(name: "PhoneCoreTests", dependencies: ["PhoneCore"]),
        .testTarget(name: "AudioLinkTests", dependencies: ["AudioLink"]),
    ],
    swiftLanguageModes: [.v6]
)
