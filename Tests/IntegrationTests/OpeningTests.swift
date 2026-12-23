import AppKit
import Foundation
import Testing
import WebKit

@testable import PlayerKit

@MainActor @Suite("開き方と、断った知らせ", .serialized) struct OpeningTests {
  @Test("落とされた物のうち、WACZ の file だけを受け取る") func acceptsOnlyWaczFiles() throws {
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("test-\(UUID().uuidString)"))
    defer { pasteboard.releaseGlobally() }
    let files = ["/tmp/a.wacz", "/tmp/b.txt", "/tmp/c.WACZ", "/tmp/wacz"].map { URL(fileURLWithPath: $0) }
    pasteboard.clearContents()
    #expect(pasteboard.writeObjects(files.map { $0 as NSURL } + [URL(string: "https://example.invalid/x.wacz")! as NSURL]))
    #expect(DropWebView.waczFiles(in: pasteboard).map(\.lastPathComponent) == ["a.wacz", "c.WACZ"])

    pasteboard.clearContents()
    pasteboard.setString("just text", forType: .string)
    #expect(DropWebView.waczFiles(in: pasteboard).isEmpty)
  }

  @Test("窓に落とされた WACZ は、ページへ渡さず、アプリに渡す") func droppedFilesGoToThePlayer() async throws {
    let player = try await Player(viewerDirectory: viewerDirectory, defaults: try #require(UserDefaults(suiteName: "test-\(UUID().uuidString)")))
    defer { player.server.stop() }
    var dropped: [URL] = []
    player.onDropFiles = { dropped += $0 }
    let controller = try await player.open(fixture("signed-der"))
    defer { controller.window.close() }
    #expect(controller.replay.webView is DropWebView)
    controller.replay.onDropFiles?([fixture("random-pick")])
    #expect(dropped == [fixture("random-pick")])
  }

  /// WebKit は、人が押したリンクと、ページの script が呼んだ `click()` を分けない（どちらも linkActivated）。
  /// この試験の「辿る」も、script の `click()`。
  @Test("外へのリンクは、辿った時だけ知らせる。ページが読み込みの中で始めた移動は知らせない") func tellsFollowedLinksFromPageNavigations() async throws {
    let outside = try Outside()
    try await outside.start()
    defer { outside.stop() }
    let index = """
      <!doctype html><title>links</title><body>
      <a id="link" href="http://127.0.0.1:\(outside.port)/by-link">a link that leaves the archive</a>
      <iframe src="http://127.0.0.1:\(outside.port)/by-frame"></iframe>
      </body>
      """
    let page = try await GuardedPage(viewer: try temporaryViewer(index: index, serviceWorker: ""))
    defer { page.close() }
    page.replay.webView.load(URLRequest(url: URL(string: "\(page.replay.origin.string)/")!))
    _ = try await poll(page.replay.webView, "return document.title === 'links' && document.readyState === 'complete' ? { ready: true } : null;")
    for _ in 0..<30 where page.refused.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
    // ページが自分で始めた枠の移動: 断るが、人が押した物ではない
    #expect(page.refused.map(\.path) == ["/by-frame"])
    #expect(page.refusedByUser.isEmpty)

    _ = try? await page.replay.webView.callAsyncJavaScript(
      "document.getElementById('link').click(); return null;", arguments: [:], in: nil, contentWorld: .page)
    for _ in 0..<30 where page.refusedByUser.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
    #expect(page.refusedByUser.map(\.path) == ["/by-link"])
    #expect(outside.requests == [])
  }

  @Test("About は、ライセンスと、アプリとビューアのソースの在処を言う") func aboutNamesLicenseAndSources() {
    let credits = AppDelegate.credits(viewerTag: "v0.6.0").string
    #expect(credits.contains("GNU Affero General Public License, version 3 or later"))
    #expect(credits.contains("https://github.com/uraitakahito/capture-player-mac"))
    #expect(credits.contains("https://github.com/uraitakahito/capture-player/tree/v0.6.0"))
    #expect(credits.contains("NO WARRANTY"))
  }
}
