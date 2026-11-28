// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "MacActivity",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "MacActivity",
            path: "Sources/MacActivity",
            linkerSettings: [.linkedLibrary("sqlite3")]
        )
    ],
    swiftLanguageModes: [.v5]
)
