// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "StarStacker",
    platforms: [
        .macOS(.v13),
        .iOS(.v16)
    ],
    products: [
        .library(
            name: "Processing",
            targets: ["Processing"]
        ),
        .executable(
            name: "StarDetectCLI",
            targets: ["StarDetectCLI"]
        )
    ],
    targets: [
        .target(
            name: "Processing",
            dependencies: [],
            path: "StarStacker/processing-spm"
        ),
        .executableTarget(
            name: "StarDetectCLI",
            dependencies: ["Processing"],
            path: "StarStacker/example/star_detect"
        )
    ]
)
