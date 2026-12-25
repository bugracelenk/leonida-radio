// swift-tools-version: 6.0
import PackageDescription

// The logic of Leonida Helper, the Mac menu bar app that serves Leonida Radio. No third-party dependencies.
let package = Package(
    name: "HelperKit",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "HelperKit", targets: ["HelperKit"]),
    ],
    targets: [
        .target(name: "HelperKit"),
        // a one-off check that prints the live Mac values: `swift run LiveValues`
        .executableTarget(name: "LiveValues", dependencies: ["HelperKit"]),
        .testTarget(name: "HelperKitTests", dependencies: ["HelperKit"]),
    ]
)
