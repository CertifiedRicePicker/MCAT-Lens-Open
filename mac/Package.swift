// swift-tools-version: 6.1
import PackageDescription

let package = Package(
  name: "MCATLensMac",
  platforms: [.macOS(.v14)],
  products: [
    .executable(name: "MCATLens", targets: ["MCATLens"]),
  ],
  dependencies: [
    .package(path: "../prototype"),
    .package(path: "../Vendor/GRDB.swift"),
  ],
  targets: [
    .target(
      name: "StudyStore",
      dependencies: [
        .product(name: "LensCore", package: "prototype"),
        .product(name: "GRDB", package: "GRDB.swift"),
      ]),
    .executableTarget(
      name: "MCATLens", dependencies: ["StudyStore", .product(name: "LensCore", package: "prototype")]),
    .testTarget(
      name: "DiagnosticTests",
      dependencies: ["MCATLens", "StudyStore", .product(name: "LensCore", package: "prototype")]),
    .testTarget(
      name: "StudyStoreTests",
      dependencies: ["StudyStore", .product(name: "GRDB", package: "GRDB.swift")]),
  ]
)
