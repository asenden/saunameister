// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SaunaKit",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "SaunaKit", targets: ["SaunaKit"]),
    ],
    targets: [
        .target(name: "SaunaKit"),
        .testTarget(
            name: "SaunaKitTests",
            dependencies: ["SaunaKit"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
