// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "VisionOCR",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(
            name: "VisionOCRCore",
            targets: ["VisionOCRCore"]
        ),
        .executable(
            name: "ocr",
            targets: ["ocr-cli"]
        )
    ],
    targets: [
        .target(
            name: "VisionOCRCore",
            dependencies: []
        ),
        .executableTarget(
            name: "ocr-cli",
            dependencies: ["VisionOCRCore"]
        ),
        .testTarget(
            name: "VisionOCRCoreTests",
            dependencies: ["VisionOCRCore"]
        )
    ]
)