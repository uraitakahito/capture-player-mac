import AppKit
import ReplayGuard
import UniformTypeIdentifiers

/// アプリの入口。menu を作り、手元の配信を起こし、開く file を窓にする。
@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate {
  public static let appName = "Capture Player for Mac"

  private var player: Player?
  /// 手元の配信が起きる前に届いた file（Finder からの起動は、起動の途中で file を渡してくる）
  private var pending: [URL] = []
  private var started = false
  private var welcome: NSWindow?

  public override init() { super.init() }

  public func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.mainMenu = makeMainMenu()
    Task {
      do {
        player = try await Player(viewerDirectory: Player.defaultViewerDirectory())
      } catch {
        fail("The viewer could not be started.", detail: "\(error)")
        return NSApp.terminate(nil)
      }
      player?.onDropFiles = { [weak self] files in self?.open(files) }
      started = true
      let files = pending
      pending = []
      for file in files { await open(file) }
      // 渡された file が 1 つも開けなかった時も、窓の無いアプリを残さない
      if player?.windows.isEmpty ?? true { showWelcome() }
      NSApp.activate()
    }
  }

  public func application(_ application: NSApplication, open urls: [URL]) {
    for url in urls where url.isFileURL {
      if started { Task { await open(url) } } else { pending.append(url) }
    }
  }

  public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

  public func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

  // MARK: - 開く

  @objc public func openDocument(_ sender: Any?) {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = false
    if let wacz = UTType(filenameExtension: "wacz") { panel.allowedContentTypes = [wacz] }
    guard panel.runModal() == .OK else { return }
    Task { for url in panel.urls { await open(url) } }
  }

  /// いくつかの WACZ を、順に開く。
  public func open(_ files: [URL]) {
    Task { for file in files { await open(file) } }
  }

  /// WACZ を新しい窓で開く。守りが掛けられなければ、開かずに知らせる。
  public func open(_ file: URL) async {
    guard let player else { return }
    do {
      let controller = try await player.open(file)
      if let last = player.windows.dropLast().last { controller.window.setFrameTopLeftPoint(last.window.cascadeTopLeft(from: .zero)) }
      controller.show()
      NSDocumentController.shared.noteNewRecentDocumentURL(file)
      welcome?.close()
    } catch let error as GuardError {
      fail(
        "\(file.lastPathComponent) was not opened.",
        detail: "The rules that keep the replay from reaching the network could not be set up, so the file was not opened. (\(error))")
    } catch {
      fail("\(file.lastPathComponent) could not be opened.", detail: "\(error)")
    }
  }

  private func fail(_ message: String, detail: String) {
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = message
    alert.informativeText = detail
    alert.runModal()
  }

  // MARK: - About

  /// ライセンスと、ソースの在処（アプリと、同梱するビューア）を About に出す。
  @objc public func showAbout(_ sender: Any?) {
    NSApp.orderFrontStandardAboutPanel(options: [.credits: Self.credits(viewerTag: Self.bundledViewerTag())])
    NSApp.activate()
  }

  /// 束の中のビューアのバージョン（`Viewer/viewer.lock.json` の tag）。読めなければ nil
  static func bundledViewerTag() -> String? {
    guard let directory = try? Player.defaultViewerDirectory(),
      let data = try? Data(contentsOf: directory.appendingPathComponent("viewer.lock.json")),
      let lock = try? JSONSerialization.jsonObject(with: data) as? [String: String]
    else { return nil }
    return lock["tag"]
  }

  static func credits(viewerTag: String?) -> NSAttributedString {
    let source = "https://github.com/uraitakahito/capture-player-mac"
    let viewer = "https://github.com/uraitakahito/capture-player" + (viewerTag.map { "/tree/\($0)" } ?? "")
    let text = NSMutableAttributedString(
      string: """
        Replays BrowserHive WACZ files. The replay is kept from connecting to the network.

        Free software under the GNU Affero General Public License, version 3 or later. There is NO WARRANTY.
        Source: \(source)

        Carries the viewer of capture-player\(viewerTag.map { " \($0)" } ?? "") (AGPL-3.0-or-later), a modified version of \
        ReplayWeb.page, wabac.js and wombat by Webrecorder.
        Source: \(viewer)

        The license and notices are in the app's Resources (LICENSE, NOTICE.md).
        """,
      attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.labelColor])
    for link in [source, viewer] {
      let range = (text.string as NSString).range(of: link)
      if range.location != NSNotFound { text.addAttribute(.link, value: link, range: range) }
    }
    return text
  }

  // MARK: - 最近開いた file

  /// 「Open Recent」を、開くたびに作り直す（NSDocument を使わないアプリには、自動では入らない）。
  public func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    for url in NSDocumentController.shared.recentDocumentURLs {
      let item = menu.addItem(withTitle: url.lastPathComponent, action: #selector(openRecent(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = url
      item.toolTip = url.path
    }
    if menu.items.isEmpty { menu.addItem(withTitle: "No Recent Files", action: nil, keyEquivalent: "") } else { menu.addItem(.separator()) }
    menu.addItem(withTitle: "Clear Menu", action: #selector(NSDocumentController.clearRecentDocuments(_:)), keyEquivalent: "")
  }

  @objc func openRecent(_ sender: NSMenuItem) {
    guard let url = sender.representedObject as? URL else { return }
    open([url])
  }

  // MARK: - 倍率

  /// 「撮った時の倍率で出す」を切り替える。
  @objc public func toggleCaptureScale(_ sender: Any?) {
    guard let player else { return }
    Task {
      do {
        try await player.setShowsAtCaptureScale(!player.showsAtCaptureScale)
      } catch {
        fail("The windows could not be reopened.", detail: "\(error)")
      }
    }
  }

  public func validateMenuItem(_ item: NSMenuItem) -> Bool {
    if item.action == #selector(toggleCaptureScale(_:)) {
      item.state = (player?.showsAtCaptureScale ?? true) ? .on : .off
      return player != nil
    }
    return true
  }

  // MARK: - 何も開いていない時の窓

  private func showWelcome() {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 460, height: 200), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.title = Self.appName
    window.isReleasedWhenClosed = false
    let label = NSTextField(wrappingLabelWithString: "Open a BrowserHive WACZ file to replay it. The replay is kept from reaching the network.")
    label.alignment = .center
    let button = NSButton(title: "Open WACZ…", target: self, action: #selector(openDocument(_:)))
    button.keyEquivalent = "\r"
    let stack = FileDropStack(views: [label, button])
    stack.orientation = .vertical
    stack.spacing = 18
    stack.edgeInsets = NSEdgeInsets(top: 32, left: 32, bottom: 32, right: 32)
    stack.onDropFiles = { [weak self] files in self?.open(files) }
    stack.registerForDraggedTypes([.fileURL])
    window.contentView = stack
    window.center()
    window.makeKeyAndOrderFront(nil)
    welcome = window
  }

  // MARK: - menu

  private func makeMainMenu() -> NSMenu {
    let main = NSMenu()
    func submenu(_ title: String, _ build: (NSMenu) -> Void) {
      let item = NSMenuItem()
      let menu = NSMenu(title: title)
      build(menu)
      item.submenu = menu
      main.addItem(item)
    }
    submenu(Self.appName) { menu in
      menu.addItem(withTitle: "About \(Self.appName)", action: #selector(showAbout(_:)), keyEquivalent: "").target = self
      menu.addItem(.separator())
      menu.addItem(withTitle: "Hide \(Self.appName)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
      menu.addItem(withTitle: "Quit \(Self.appName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }
    submenu("File") { menu in
      menu.addItem(withTitle: "Open…", action: #selector(openDocument(_:)), keyEquivalent: "o").target = self
      let recent = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
      recent.submenu = NSMenu(title: "Open Recent")
      recent.submenu?.delegate = self
      menu.addItem(recent)
      menu.addItem(.separator())
      menu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    }
    submenu("Edit") { menu in
      menu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
      menu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
      menu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    }
    submenu("View") { menu in
      // 入: 撮った時の倍率（1）。記録に在る絵を選ぶが、Retina の画面では粗く見える
      // 切: 画面の倍率（Retina）。くっきり見えるが、倍率で絵を選ぶページは絵が欠ける事がある
      menu.addItem(withTitle: "Show at Capture Scale (1x)", action: #selector(toggleCaptureScale(_:)), keyEquivalent: "").target = self
    }
    submenu("Window") { menu in
      menu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
      menu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
      NSApp.windowsMenu = menu
    }
    return main
  }
}

/// 何も開いていない時の窓の中身。WACZ を落とすと開く。
final class FileDropStack: NSStackView {
  var onDropFiles: (([URL]) -> Void)?

  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    DropWebView.waczFiles(in: sender.draggingPasteboard).isEmpty ? [] : .copy
  }

  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    let files = DropWebView.waczFiles(in: sender.draggingPasteboard)
    guard !files.isEmpty else { return false }
    onDropFiles?(files)
    return true
  }
}
