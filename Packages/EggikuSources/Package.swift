// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EggikuSources",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "EggikuSourceAPI", targets: ["EggikuSourceAPI"])],
    targets: [
        .target(name: "EggikuSourceAPI"),
        .testTarget(name: "EggikuSourceAPITests", dependencies: ["EggikuSourceAPI"])
    ],
    swiftLanguageModes: [.v6]
)
