// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "KeepUp",
    platforms: [.macOS(.v13)],
    targets: [
        .systemLibrary(name: "CPrivate", path: "Sources/CPrivate"),
        .executableTarget(
            name: "KeepUp",
            dependencies: ["CPrivate"],
            path: "Sources/KeepUp"
        )
    ]
)
