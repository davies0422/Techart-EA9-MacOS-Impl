// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "EA9Updater",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(
            name: "EA9Core",
            targets: ["EA9Core"]
        ),
        .executable(
            name: "EA9Updater",
            targets: ["EA9Updater"]
        )
    ],
    targets: [
        .target(
            name: "EA9Core",
            linkerSettings: [
                .linkedFramework("IOKit")
            ]
        ),
        .executableTarget(
            name: "EA9Updater",
            dependencies: ["EA9Core"]
        ),
        .testTarget(
            name: "EA9CoreTests",
            dependencies: ["EA9Core"]
        )
    ]
)
