// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MarginGraph",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MarginGraphCore", targets: ["MarginGraphCore"]),
        .executable(name: "margingraph-org-sync", targets: ["MarginGraphOrgSync"]),
        .executable(name: "MarginGraphApp", targets: ["MarginGraphApp"])
    ],
    dependencies: [
        .package(url: "https://github.com/automerge/automerge-swift.git", exact: "0.7.2")
    ],
    targets: [
        .target(name: "MarginGraphCore", dependencies: [
            .product(name: "Automerge", package: "automerge-swift")
        ], resources: [.copy("Resources/ZettelGraph")], linkerSettings: [.linkedLibrary("sqlite3"), .linkedFramework("AVKit"), .linkedFramework("WebKit")]),
        .executableTarget(name: "MarginGraphOrgSync", dependencies: ["MarginGraphCore"]),
        .executableTarget(name: "MarginGraphApp", dependencies: ["MarginGraphCore"], linkerSettings: [.linkedFramework("AVKit"), .linkedFramework("WebKit")]),
        .testTarget(name: "MarginGraphCoreTests", dependencies: ["MarginGraphCore"], linkerSettings: [.linkedLibrary("sqlite3"), .linkedFramework("AVKit"), .linkedFramework("WebKit")])
    ]
)
