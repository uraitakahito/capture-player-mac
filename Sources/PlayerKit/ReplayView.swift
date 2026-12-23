import AppKit
import ReplayGuard
import WebKit
import os

/// アプリの記録（Console.app か `log show --predicate 'subsystem == "io.github.uraitakahito.capture-player-mac"'` で読む）。
/// file の名と URL は、記録に字のまま残さない（既定の private のまま）。
let log = Logger(subsystem: "io.github.uraitakahito.capture-player-mac", category: "replay")

/// 再生のページを出す `WKWebView` と、その移動の方針。
///
/// 作るには `GuardedConfiguration` が要る。守り（外への通信を止める規則・WebRTC の入口を消す script）を
/// 掛け終えた configuration からしか作れないので、守りなしでページを開く道が無い。
@MainActor
public final class ReplayView: NSObject, WKNavigationDelegate, WKUIDelegate {
  public let webView: WKWebView
  public let origin: ReplayOrigin
  /// 規則の置き場を、web view と同じだけ生かす（`GuardedConfiguration` が持っている）
  private let guarded: GuardedConfiguration

  /// 方針で断った移動（外への移動・新しい窓・download）。
  /// `byUser` は、リンクを辿る移動か（人が押したリンクと、ページの script が呼んだ `click()`。WebKit は 2 つを分けない）。
  /// ページが読み込みの中で始めた移動（外への枠など）は false。知らせを出すのは、true の時だけ。
  public var onRefused: ((_ url: URL, _ byUser: Bool) -> Void)?

  /// 窓に落とされた WACZ。
  public var onDropFiles: (([URL]) -> Void)? {
    get { (webView as? DropWebView)?.onDropFiles }
    set { (webView as? DropWebView)?.onDropFiles = newValue }
  }

  public init(guarded: GuardedConfiguration, frame: NSRect = .zero) {
    origin = guarded.origin
    self.guarded = guarded
    webView = DropWebView(frame: frame, configuration: guarded.configuration)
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
      onRefused?(url, action.navigationType == .linkActivated)
    }
    decisionHandler(allowed ? .allow : .cancel)
  }

  public func webView(
    _ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
    decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void
  ) {
    // 出せない型の応答は download になる。落とす先を決める部品は無いので、断る
    if !response.canShowMIMEType, let url = response.response.url { onRefused?(url, false) }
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
    // 人の操作でない window.open は、WebKit が先に断るので、ここへは来ない
    if let url = action.request.url { onRefused?(url, true) }
    return nil
  }
}

/// file を落とされた時に、ページへ渡さず、WACZ だけをアプリに渡す web view。
///
/// `WKWebView` は、落とされた file をページに渡す（ページが読める）。再生しているページに手元の file を読ませないように、
/// 落とされた物は、ここで受け切る。WACZ（拡張子が `.wacz`）なら新しい窓で開き、ほかは受け取らない。
final class DropWebView: WKWebView {
  var onDropFiles: (([URL]) -> Void)?

  /// 引かれている物の中の、手元の file。
  static func files(in pasteboard: NSPasteboard) -> [URL] {
    pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
  }

  /// 落とされた物の中の、WACZ の file。
  static func waczFiles(in pasteboard: NSPasteboard) -> [URL] {
    files(in: pasteboard).filter { $0.pathExtension.lowercased() == "wacz" }
  }

  /// file を含まない drag（ページの中の字や要素の drag & drop）は、そのまま web view に任せる。
  private func isFileDrag(_ sender: any NSDraggingInfo) -> Bool { !Self.files(in: sender.draggingPasteboard).isEmpty }

  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    guard isFileDrag(sender) else { return super.draggingEntered(sender) }
    return Self.waczFiles(in: sender.draggingPasteboard).isEmpty ? [] : .copy
  }

  override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
    guard isFileDrag(sender) else { return super.draggingUpdated(sender) }
    return Self.waczFiles(in: sender.draggingPasteboard).isEmpty ? [] : .copy
  }

  override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    guard isFileDrag(sender) else { return super.prepareForDragOperation(sender) }
    return !Self.waczFiles(in: sender.draggingPasteboard).isEmpty
  }

  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    guard isFileDrag(sender) else { return super.performDragOperation(sender) }
    let files = Self.waczFiles(in: sender.draggingPasteboard)
    guard !files.isEmpty else { return false }
    onDropFiles?(files)
    return true
  }

  override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
    if let sender, !isFileDrag(sender) { super.concludeDragOperation(sender) }
  }

  override func draggingExited(_ sender: (any NSDraggingInfo)?) {
    if let sender, !isFileDrag(sender) { super.draggingExited(sender) }
  }
}
