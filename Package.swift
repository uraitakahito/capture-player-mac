// swift-tools-version: 6.0
import PackageDescription

// 支えるのは macOS 27。下限を 26 と書くのは、GitHub の runner（macOS 26）で試験を走らせるため。
// 束の Info.plist の下限（LSMinimumSystemVersion）は 27。
let package = Package(
  name: "capture-player-mac",
  platforms: [.macOS("26.0")],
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
