// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "GroveTab",
  platforms: [.macOS("26.0")],
  dependencies: [
    .package(url: "https://github.com/gonzalezreal/swift-markdown-ui", from: "2.4.0")
  ],
  targets: [
    .executableTarget(
      name: "GroveTab",
      dependencies: [.product(name: "MarkdownUI", package: "swift-markdown-ui")],
      path: "Sources/GroveTab",
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .testTarget(
      name: "GroveTabTests",
      dependencies: ["GroveTab"],
      path: "Tests/GroveTabTests",
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
  ]
)
