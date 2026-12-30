// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Arrowcut",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(
            name: "Arrowcut",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.linkedFramework("AVKit")]),
        .testTarget(
            name: "ArrowcutTests",
            dependencies: ["Arrowcut"],
            swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
