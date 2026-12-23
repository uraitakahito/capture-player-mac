// swift-tools-version: 6.0
import PackageDescription

// 下限は、束の Info.plist の LSMinimumSystemVersion と同じにする。
let package = Package(
  name: "capture-player-mac",
  platforms: [.macOS("27.0")],
  targets: [
    .target(name: "ViewerServer"),
    .target(name: "ReplayGuard"),
    .target(name: "PlayerKit", dependencies: ["ViewerServer", "ReplayGuard"]),
    .executableTarget(name: "CapturePlayerMac", dependencies: ["PlayerKit"]),
    .testTarget(name: "ViewerServerTests", dependencies: ["ViewerServer"]),
    .testTarget(name: "ReplayGuardTests", dependencies: ["ReplayGuard"]),
    .testTarget(
      name: "IntegrationTests", dependencies: ["PlayerKit", "ReplayGuard", "ViewerServer"], resources: [.copy("Fixtures")]),
  ]
)
