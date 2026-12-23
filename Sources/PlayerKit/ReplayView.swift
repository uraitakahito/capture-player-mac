import AppKit
import ReplayGuard
import WebKit
import os

/// アプリの記録（Console.app か `log show --predicate 'subsystem == "io.github.uraitakahito.capture-player-mac"'` で読む）。
/// file の名と URL は、記録に字のまま残さない（既定の private のまま）。
let log = Logger(subsystem: "io.github.uraitakahito.capture-player-mac", category: "replay")

/// 再生の頁を出す `WKWebView` と、その移動の方針。
///
/// 作るには `GuardedConfiguration` が要る。守り（外への通信を止める規則・WebRTC の入口を消す script）を
/// 掛け終えた configuration からしか作れないので、守りなしで頁を開く道が無い。
@MainActor
public final class ReplayView: NSObject, WKNavigationDelegate, WKUIDelegate {
  public let webView: WKWebView
  public let origin: ReplayOrigin
  /// 規則の置き場を、web view と同じだけ生かす（`GuardedConfiguration` が持っている）
  private let guarded: GuardedConfiguration

  /// 方針で断った移動（外への移動・新しい窓・download）。
  public var onRefused: ((URL) -> Void)?

  public init(guarded: GuardedConfiguration, frame: NSRect = .zero) {
    origin = guarded.origin
    self.guarded = guarded
    webView = WKWebView(frame: frame, configuration: guarded.configuration)
    super.init()
    webView.navigationDelegate = self
    webView.uiDelegate = self
  }

  /// ビューアに、手元の配信が載せた file（`ViewerServer.open` が返した path）を開かせる。
  public func open(sourcePath: String, view: String = "pages") {
    var parts = URLComponents(string: origin.string + "/")!
    parts.queryItems = [URLQueryItem(name: "source", value: sourcePath)]
    parts.fragment = "view=\(view)"
    webView.load(URLRequest(url: parts.url!))
  }

  // MARK: - WKNavigationDelegate

  public func webView(
    _ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
  ) {
    guard let url = action.request.url else { return decisionHandler(.cancel) }
    // 行き先の枠が無い（新しい窓を開く移動）なら、窓の移動と同じに厳しく見る
    let isMainFrame = action.targetFrame?.isMainFrame ?? true
    let allowed =
      action.targetFrame != nil && !action.shouldPerformDownload
      && NavigationPolicy.decide(url: url, isMainFrame: isMainFrame, origin: origin) == .allow
    if !allowed {
      log.notice("refused a navigation to \(url.scheme ?? "?", privacy: .public)://… (\(url.absoluteString))")
      onRefused?(url)
    }
    decisionHandler(allowed ? .allow : .cancel)
  }

  public func webView(
    _ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
    decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void
  ) {
    // 出せない型の応答は download になる。落とす先を決める部品は無いので、断る
    if !response.canShowMIMEType, let url = response.response.url { onRefused?(url) }
    decisionHandler(response.canShowMIMEType ? .allow : .cancel)
  }

  public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    log.notice("the viewer finished loading")
  }

  public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
    log.error("the viewer failed to load: \(error.localizedDescription, privacy: .public)")
  }

  // MARK: - WKUIDelegate

  /// 新しい窓（`target="_blank"`・`window.open`）は作らない。
  public func webView(
    _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
    windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    if let url = action.request.url { onRefused?(url) }
    return nil
  }
}
