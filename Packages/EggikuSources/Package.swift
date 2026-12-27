// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EggikuSources",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "EggikuSourceAPI", targets: ["EggikuSourceAPI"]),
        .library(name: "EggikuMangaDex", targets: ["EggikuMangaDex"]),
        .library(name: "EggikuSuwayomi", targets: ["EggikuSuwayomi"]),
        .library(name: "EggikuBackup", targets: ["EggikuBackup"]),
        .library(name: "EggikuSync", targets: ["EggikuSync"]),
        .library(name: "EggikuFiles", targets: ["EggikuFiles"])
    ],
    targets: [
        .target(name: "EggikuSourceAPI"),
        .target(name: "EggikuMangaDex", dependencies: ["EggikuSourceAPI"]),
        .target(name: "EggikuSuwayomi", dependencies: ["EggikuSourceAPI"]),
        .target(name: "EggikuBackup"),
        .target(name: "EggikuSync", dependencies: ["EggikuBackup", "EggikuSourceAPI"]),
        .target(name: "EggikuFiles"),
        .testTarget(name: "EggikuFilesTests", dependencies: ["EggikuFiles"]),
        .testTarget(name: "EggikuSourceAPITests", dependencies: ["EggikuSourceAPI"]),
        .testTarget(name: "EggikuMangaDexTests", dependencies: ["EggikuMangaDex"]),
        .testTarget(name: "EggikuSuwayomiTests", dependencies: ["EggikuSuwayomi"]),
        .testTarget(name: "EggikuBackupTests", dependencies: ["EggikuBackup"]),
        .testTarget(name: "EggikuSyncTests", dependencies: ["EggikuSync", "EggikuBackup"])
    ],
    swiftLanguageModes: [.v6]
)
