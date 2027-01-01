import AppKit
import ReplayGuard

/// 倍率を 1 と答える窓。中の WKWebView は、Retina の画面でも倍率 1 のページとして振る舞う。
///
/// BrowserHive は、既定では倍率 1 の窓で撮る。ページが倍率で絵を選ぶ時（`srcset`・`<picture>`・`image-set()`）、
/// 記録に在るのは倍率 1 の絵だけなので、Retina の窓のままでは、ページが倍率 2 の絵を求めて欠ける。
/// capture-player のビューアは CSS の `zoom` で倍率を見せかけるが、これは WebKit では効かない（macOS 27.3 で確かめた）。
///
/// WebKit が窓の `backingScaleFactor` を読む事に頼っている。Apple が文書で約束した振る舞いではないので、
/// macOS のバージョンが上がって効かなくなりうる。その時は、結合の試験（「撮った時の倍率の窓では…」）が赤くなる。
public final class CaptureScaleWindow: NSWindow {
  public override var backingScaleFactor: CGFloat { 1 }
}

/// WACZ 1 つの窓。
@MainActor
public final class ReplayWindowController: NSObject, NSWindowDelegate {
  public let replay: ReplayView
  public let window: NSWindow
  /// 開いている file
  public let file: URL
  private let onClose: (ReplayWindowController) -> Void

  /// - Parameter atCaptureScale: 撮った時の倍率（1）で出す窓にするか。false なら、画面の倍率のまま。
  init(guarded: GuardedConfiguration, file: URL, atCaptureScale: Bool, onClose: @escaping (ReplayWindowController) -> Void) {
    let frame = NSRect(x: 0, y: 0, width: 1280, height: 900)
    replay = ReplayView(guarded: guarded, frame: frame)
    let kind: NSWindow.Type = atCaptureScale ? CaptureScaleWindow.self : NSWindow.self
    window = kind.init(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
    self.file = file
    self.onClose = onClose
    super.init()
    window.title = file.lastPathComponent
    window.isReleasedWhenClosed = false
    window.contentView = replay.webView
    window.delegate = self
    window.center()
  }

  public func show() { window.makeKeyAndOrderFront(nil) }

  /// 辿ったリンクが、記録の外へ向いていた時の知らせ。開かずに、URL を写せるようにして見せる。
  func showRefused(_ url: URL) {
    guard window.isVisible, window.attachedSheet == nil else { return }
    let alert = NSAlert()
    alert.messageText = "This link leaves the archive, so it was not opened."
    alert.informativeText = "The replay is kept from connecting to the network. You can copy the address and open it in a browser."
    let field = NSTextField(wrappingLabelWithString: url.absoluteString)
    field.isSelectable = true
    field.frame = NSRect(x: 0, y: 0, width: 420, height: 60)
    alert.accessoryView = field
    alert.addButton(withTitle: "OK")
    alert.addButton(withTitle: "Copy Address")
    alert.beginSheetModal(for: window) { response in
      guard response == .alertSecondButtonReturn else { return }
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }
  }

  public func windowWillClose(_ notification: Notification) { onClose(self) }
}
