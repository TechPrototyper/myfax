// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MeinFaxKit",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [.library(name: "MeinFaxKit", targets: ["MeinFaxKit"])],
    targets: [
        .target(name: "MeinFaxKit"),
        .testTarget(name: "MeinFaxKitTests", dependencies: ["MeinFaxKit"],
                    resources: [.copy("Fixtures")]),
    ]
)
