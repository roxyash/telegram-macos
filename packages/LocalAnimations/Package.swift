// swift-tools-version:5.9

import PackageDescription

let remoteFiles: Target = .target(
    name: "RemoteAnimationFiles",
    dependencies: [
        .product(name: "ContentDigest", package: "BoundedInflate"),
        .product(name: "SharedCore", package: "SharedCore"),
    ],
    resources: [.copy("Resources/remote_animations.json")])
let remoteFilesTests: Target = .testTarget(name: "RemoteAnimationFilesTests", dependencies: ["RemoteAnimationFiles"])

let package = Package(
    name: "LocalAnimations",
    platforms: [.macOS(.v10_13)],
    products: [
        .library(name: "LocalAnimations", targets: ["LocalAnimations"]),
    ],
    dependencies: [
        .package(name: "BoundedInflate", path: "../BoundedInflate"),
        .package(name: "Loom", path: "../Loom"),
        .package(name: "SharedCore", path: "../SharedCore"),
        .package(name: "LottiePlayer", path: "../LottiePlayer"),
        .package(name: "TelegramUtils", path: "../TelegramUtils"),
        .package(name: "TelegramContext", path: "../TelegramContext"),
        .package(name: "TelegramTheme", path: "../TelegramTheme"),
    ],
    targets: [
        remoteFiles,
        remoteFilesTests,
        .target(
            name: "LocalAnimations",
            dependencies: [
                "RemoteAnimationFiles",
                .product(name: "LoomCore", package: "Loom"),
                .product(name: "LoomUI", package: "Loom"),
                .product(name: "SharedCore", package: "SharedCore"),
                .product(name: "LottiePlayer", package: "LottiePlayer", condition: nil),
                .product(name: "TelegramUtils", package: "TelegramUtils", condition: nil),
                .product(name: "TelegramContext", package: "TelegramContext", condition: nil),
                .product(name: "TelegramTheme", package: "TelegramTheme", condition: nil),
            ],
            path: "Sources/LocalAnimations"),
        .testTarget(
            name: "LocalAnimationsTests",
            dependencies: ["LocalAnimations"],
            path: "Tests/LocalAnimationsTests"),
    ]
)

#if os(macOS)
let portableOnly = Context.environment["LOOM_PORTABLE"] == "1"
#else
let portableOnly = true
#endif

if portableOnly {
package.platforms = nil
package.products = [.library(name: "RemoteAnimationFiles", targets: ["RemoteAnimationFiles"])]
package.dependencies = [.package(name: "BoundedInflate", path: "../BoundedInflate"), .package(name: "SharedCore", path: "../SharedCore")]
package.targets = [remoteFiles, remoteFilesTests]
}
