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

  /// 設定の名: 撮った時の倍率（1）で出すか。既定は出す。
  public static let captureScaleKey = "showAtCaptureScale"

  public let server: ViewerServer
  public private(set) var windows: [ReplayWindowController] = []

  /// 窓に落とされた WACZ（アプリが、新しい窓で開く）
  public var onDropFiles: (([URL]) -> Void)?
  private let defaults: UserDefaults

  /// 手元の配信を起こす。
  public init(viewerDirectory: URL, defaults: UserDefaults = .standard) async throws {
    self.defaults = defaults
    defaults.register(defaults: [Self.captureScaleKey: true])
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
    let controller = ReplayWindowController(guarded: guarded, file: file, atCaptureScale: showsAtCaptureScale) { [weak self] controller in
      self?.server.close(path: path)
      self?.windows.removeAll { $0 === controller }
    }
    controller.replay.onDropFiles = { [weak self] files in self?.onDropFiles?(files) }
    controller.replay.onRefused = { [weak controller] url, byUser in if byUser { controller?.showRefused(url) } }
    windows.append(controller)
    log.notice("opened a window for \(file.lastPathComponent); \(self.windows.count, privacy: .public) open")
    controller.replay.open(sourcePath: path)
    return controller
  }

  /// 撮った時の倍率（1）で出すか。false なら、画面の倍率（Retina）のまま出す。
  /// Retina のままでは字はくっきり出るが、倍率で絵を選ぶ頁は、記録に無い絵を求めて欠ける事がある。
  public var showsAtCaptureScale: Bool { defaults.bool(forKey: Self.captureScaleKey) }

  /// 倍率の出し方を替え、開いている窓を作り直す（倍率は窓ごとに決まるので、開いたままでは替えられない）。
  public func setShowsAtCaptureScale(_ on: Bool) async throws {
    guard on != showsAtCaptureScale else { return }
    defaults.set(on, forKey: Self.captureScaleKey)
    for old in windows {
      let frame = old.window.frame
      let wasVisible = old.window.isVisible
      old.window.close()
      let new = try await open(old.file)
      new.window.setFrame(frame, display: false)
      if wasVisible { new.show() }
    }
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
