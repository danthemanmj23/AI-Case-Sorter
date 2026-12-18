// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SorterKit",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "SorterKit", targets: ["SorterKit"]),
    ],
    targets: [
        .target(name: "SorterKit"),
        // Offline locator evaluation on captured raw frames: `swift run -c release SorterEval <folder>`
        .executableTarget(name: "SorterEval", dependencies: ["SorterKit"]),
        .testTarget(
            name: "SorterKitTests",
            dependencies: ["SorterKit"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
