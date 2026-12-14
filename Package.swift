// swift-tools-version: 6.0
import PackageDescription

// One implementation, shared with the existing nested package.
let package = Package(
    name: "MCATLensOpen",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "LensCore", targets: ["LensCore"]),
        .executable(name: "LensDemo", targets: ["LensDemo"]),
    ],
    targets: [
        .target(name: "LensCore", path: "prototype/Sources/LensCore"),
        .executableTarget(name: "LensDemo", dependencies: ["LensCore"],
                          path: "prototype/Sources/LensDemo"),
        .testTarget(name: "LensCoreTests", dependencies: ["LensCore"],
                    path: "prototype/Tests/LensCoreTests"),
    ]
)
