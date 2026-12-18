// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Tembr",
    platforms: [.macOS("14.4")],
    targets: [
        .executableTarget(name: "Tembr", path: "Sources/Tembr"),
        .executableTarget(name: "TembrIcon", path: "Sources/TembrIcon"),
        .testTarget(name: "TembrTests", dependencies: ["Tembr"], path: "Tests/TembrTests"),
    ],
    swiftLanguageModes: [.v5]
)
