// swift-tools-version: 5.9
import PackageDescription

// The Swift core of Leonida Radio: Spotify sign-in and requests, the link to the PhoneBox agent on the Mac, and the
// allow-list of the web view bridge. No UIKit, so `swift test` runs all of it on a Mac.
let package = Package(
    name: "RadioKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "RadioKit", targets: ["RadioKit"]),
    ],
    targets: [
        .target(name: "RadioKit"),
        .testTarget(name: "RadioKitTests", dependencies: ["RadioKit"]),
    ]
)
