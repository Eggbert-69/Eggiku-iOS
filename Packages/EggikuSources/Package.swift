// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EggikuSources",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "EggikuSourceAPI", targets: ["EggikuSourceAPI"]),
        .library(name: "EggikuMangaDex", targets: ["EggikuMangaDex"]),
        .library(name: "EggikuFiles", targets: ["EggikuFiles"])
    ],
    targets: [
        .target(name: "EggikuSourceAPI"),
        .target(name: "EggikuMangaDex", dependencies: ["EggikuSourceAPI"]),
        .target(name: "EggikuFiles"),
        .testTarget(name: "EggikuFilesTests", dependencies: ["EggikuFiles"]),
        .testTarget(name: "EggikuSourceAPITests", dependencies: ["EggikuSourceAPI"]),
        .testTarget(name: "EggikuMangaDexTests", dependencies: ["EggikuMangaDex"])
    ],
    swiftLanguageModes: [.v6]
)
