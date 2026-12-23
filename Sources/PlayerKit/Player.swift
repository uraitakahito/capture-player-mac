import AppKit
import ReplayGuard
import ViewerServer

/// アプリの芯。手元の配信を 1 つ持ち、開いた WACZ ごとに窓を 1 つ作る。
@MainActor
public final class Player {
  public enum PlayerError: Error {
    /// ビューアの file の置き場が見つからない
    case viewerNotFound
  }

  public let server: ViewerServer
  public private(set) var windows: [ReplayWindowController] = []

  /// 手元の配信を起こす。
  public init(viewerDirectory: URL) async throws {
    server = try ViewerServer(viewerDirectory: viewerDirectory)
    try await server.start()
    log.notice("the viewer server is listening on 127.0.0.1:\(self.server.port, privacy: .public)")
  }

  public var origin: ReplayOrigin { ReplayOrigin(port: server.port) }

  /// WACZ を新しい窓で開く。守りが掛けられなければ、窓を作らず、file も配信に載せずに投げる。
  /// - Parameter rules: 規則の JSON。試験が壊れた規則を渡せるように、引数にしてある。
  @discardableResult
  public func open(_ file: URL, rules: String? = nil) async throws -> ReplayWindowController {
    let guarded = try await GuardedConfiguration.make(origin: origin, rules: rules)
    let path = server.open(file)
    let controller = ReplayWindowController(guarded: guarded, title: file.lastPathComponent) { [weak self] controller in
      self?.server.close(path: path)
      self?.windows.removeAll { $0 === controller }
    }
    windows.append(controller)
    log.notice("opened a window for \(file.lastPathComponent); \(self.windows.count, privacy: .public) open")
    controller.replay.open(sourcePath: path)
    return controller
  }

  /// アプリの束の中（`Contents/Resources/Viewer`）か、環境変数 `CAPTURE_PLAYER_MAC_VIEWER`（束にしない build で試す時）。
  public static func defaultViewerDirectory() throws -> URL {
    if let bundled = Bundle.main.resourceURL?.appendingPathComponent("Viewer"),
      FileManager.default.fileExists(atPath: bundled.appendingPathComponent("sw.js").path)
    {
      return bundled
    }
    if let path = ProcessInfo.processInfo.environment["CAPTURE_PLAYER_MAC_VIEWER"] { return URL(fileURLWithPath: path) }
    throw PlayerError.viewerNotFound
  }
}
