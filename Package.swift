// swift-tools-version:5.9
import PackageDescription

let package = Package(
  name: "appclone",
  platforms: [.macOS(.v13)],
  products: [.executable(name: "appclone", targets: ["appclone"])],
  dependencies: [
    .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0")
  ],
  targets: [
    .target(name: "AppCloneCore", resources: ["chatgpt", "claude", "cursor", "generic-electron", "vscode"].map { .embedInCode("Templates/\($0).json") }),
    .executableTarget(
      name: "appclone",
      dependencies: ["AppCloneCore", "AppCloneLauncher", .product(name: "ArgumentParser", package: "swift-argument-parser")]),
    // The window and menu-bar item. scripts/make_app.sh turns it into AppClone.app.
    .executableTarget(name: "AppCloneApp", dependencies: ["AppCloneCore", "AppCloneLauncher"]),
    // Copied into every clone as its main executable.
    .executableTarget(
      name: "AppCloneLauncher",
      linkerSettings: [.linkedFramework("CoreServices"), .linkedFramework("CoreFoundation")]),
    // Stands in for a vendor app in the integration tests.
    .executableTarget(
      name: "FixtureApp",
      linkerSettings: [.linkedFramework("CoreServices"), .linkedFramework("CoreFoundation")]),
    .testTarget(name: "AppCloneCoreTests", dependencies: ["AppCloneCore", "AppCloneApp", "AppCloneLauncher", "FixtureApp"]),
  ]
)
