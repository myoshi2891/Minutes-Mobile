// swift-tools-version: 6.4
import PackageDescription

let strict: [SwiftSetting] = [.treatAllWarnings(as: .error)]

let package = Package(
    name: "MinutesKit",
    platforms: [
        .iOS("27.2"),
        .macOS("27.2"),
    ],
    products: [
        .library(
            name: "MinutesKit",
            targets: [
                "MinutesDomain", "MinutesApplication", "MinutesStorage",
                "MinutesAudio", "MinutesTranscription", "MinutesSystem",
            ],
        ),
        .library(name: "MinutesTestSupport", targets: ["MinutesTestSupport"]),
    ],
    targets: [
        .target(name: "MinutesDomain", swiftSettings: strict),
        .target(name: "MinutesApplication", dependencies: ["MinutesDomain"], swiftSettings: strict),
        .target(name: "MinutesStorage", dependencies: ["MinutesDomain"], swiftSettings: strict),
        .target(name: "MinutesAudio", dependencies: ["MinutesDomain"], swiftSettings: strict),
        .target(name: "MinutesTranscription", dependencies: ["MinutesDomain"], swiftSettings: strict),
        .target(name: "MinutesSystem", dependencies: ["MinutesDomain"], swiftSettings: strict),
        .target(name: "MinutesTestSupport", dependencies: ["MinutesDomain"], swiftSettings: strict),
        .testTarget(
            name: "MinutesDomainTests",
            dependencies: ["MinutesDomain", "MinutesTestSupport"],
            swiftSettings: strict,
        ),
        .testTarget(
            name: "MinutesApplicationTests",
            dependencies: ["MinutesApplication", "MinutesTestSupport"],
            swiftSettings: strict,
        ),
        .testTarget(
            name: "MinutesStorageTests",
            dependencies: ["MinutesStorage", "MinutesTestSupport"],
            swiftSettings: strict,
        ),
        .testTarget(
            name: "MinutesAudioTests",
            dependencies: ["MinutesAudio", "MinutesTestSupport"],
            swiftSettings: strict,
        ),
        .testTarget(
            name: "MinutesTranscriptionTests",
            dependencies: ["MinutesTranscription", "MinutesTestSupport"],
            swiftSettings: strict,
        ),
    ],
    swiftLanguageModes: [.v6],
)
