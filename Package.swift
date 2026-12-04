// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "FastTab",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "FastTab", targets: ["FastTab"])
    ],
    targets: [
        .executableTarget(
            name: "FastTab",
            path: "Sources/FastTab",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon")
            ]
        )
    ]
)
