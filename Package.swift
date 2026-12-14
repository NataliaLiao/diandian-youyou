// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PetDuo",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "PetDuo", targets: ["PetDuo"])
    ],
    targets: [
        .executableTarget(
            name: "PetDuo",
            path: "Sources/PetDuo",
            resources: [
                .copy("Resources/Sprites")
            ]
        )
    ]
)
