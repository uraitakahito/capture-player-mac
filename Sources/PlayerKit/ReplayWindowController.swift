import AppKit
import ReplayGuard

/// WACZ 1 つの窓。
@MainActor
public final class ReplayWindowController: NSObject, NSWindowDelegate {
  public let replay: ReplayView
  public let window: NSWindow
  private let onClose: (ReplayWindowController) -> Void

  init(guarded: GuardedConfiguration, title: String, onClose: @escaping (ReplayWindowController) -> Void) {
    let frame = NSRect(x: 0, y: 0, width: 1280, height: 900)
    replay = ReplayView(guarded: guarded, frame: frame)
    window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
    self.onClose = onClose
    super.init()
    window.title = title
    window.isReleasedWhenClosed = false
    window.contentView = replay.webView
    window.delegate = self
    window.center()
  }

  public func show() { window.makeKeyAndOrderFront(nil) }

  public func windowWillClose(_ notification: Notification) { onClose(self) }
}
