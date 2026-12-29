// swift-tools-version: 6.0
import PackageDescription
let package = Package(
  name: "HaruInteractionTests", platforms: [.macOS(.v14), .iOS(.v17)],
  dependencies: [
    .package(url: "https://github.com/pointfreeco/swift-snapshot-testing", exact: "1.19.7"),
    .package(url: "https://github.com/pointfreeco/swift-clocks", exact: "1.1.1"),
    .package(url: "https://github.com/apple/swift-async-algorithms", exact: "1.1.7"),
  ],
  targets: [
    .target(name: "Interaction", path: "Sources"),
    .testTarget(name: "InteractionTests", dependencies: [
      "Interaction", .product(name: "SnapshotTesting", package: "swift-snapshot-testing"),
      .product(name: "Clocks", package: "swift-clocks"),
      .product(name: "AsyncAlgorithms", package: "swift-async-algorithms"),
    ], path: "Tests", exclude: ["__Snapshots__"]),
  ], swiftLanguageModes: [.v5])
