// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MeinFaxKit",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [.library(name: "MeinFaxKit", targets: ["MeinFaxKit"]),
               .library(name: "MeinFaxUI", targets: ["MeinFaxUI"])],
    targets: [
        .target(name: "MeinFaxKit"),
        .target(name: "MeinFaxUI", dependencies: ["MeinFaxKit"]),
        .testTarget(name: "MeinFaxUITests", dependencies: ["MeinFaxUI", "MeinFaxKit"]),
        .testTarget(name: "MeinFaxKitTests", dependencies: ["MeinFaxKit"],
                    resources: [.copy("Fixtures")]),
    ]
)
