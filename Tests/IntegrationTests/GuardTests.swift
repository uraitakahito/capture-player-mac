import AppKit
import Foundation
import ReplayGuard
import Testing
import ViewerServer
import WebKit

@testable import PlayerKit

/// 外へ出ようとする事と、ページの中だけで済む事を、ひととおり試すページ。`?d=<TCP のポート>&u=<UDP のポート>` で「外」を渡す。
/// 答えは `window.__result`。`?child` で開くと、中の枠として WebRTC の入口の有無だけを親へ知らせる。
private let probePage = """
  <!doctype html><meta charset="utf-8"><title>guard probe</title><body>guard probe
  <script>
  (async () => {
    const query = new URLSearchParams(location.search);
    if (query.has('child')) { parent.postMessage({ childWebRTC: typeof RTCPeerConnection }, '*'); return; }
    const outside = `http://127.0.0.1:${query.get('d')}`;
    const settle = (make, ms = 3000) => new Promise((done) => { setTimeout(() => done('timeout'), ms); make(done); });
    const tried = (promise) => promise.then(() => 'sent', () => 'blocked');
    const image = (src) => settle((done) => { const i = new Image(); i.onload = () => done('loaded'); i.onerror = () => done('error'); i.src = src; });
    const frame = (set) => settle((done) => {
      const f = document.createElement('iframe');
      f.onload = () => { try { done('loaded: ' + (f.contentDocument?.body?.textContent ?? '').trim()); } catch { done('loaded'); } };
      set(f); document.body.appendChild(f);
    });
    const svg = '<svg xmlns="http://www.w3.org/2000/svg" width="9" height="9"/>';
    const out = {};

    // 外へ出ようとする事
    out.fetch = await tried(fetch(`${outside}/by-fetch`, { mode: 'no-cors' }));
    out.image = await image(`${outside}/by-image`);
    out.beacon = navigator.sendBeacon(`${outside}/by-beacon`, 'x');
    out.webSocket = await settle((done) => { const w = new WebSocket(`ws://127.0.0.1:${query.get('d')}/by-websocket`); w.onopen = () => done('open'); w.onerror = () => done('error'); });
    out.frameOutside = await frame((f) => { f.src = `${outside}/by-frame`; });
    out.windowOpen = window.open(`${outside}/by-window-open`) === null ? 'refused' : 'opened';
    await navigator.serviceWorker.register('./sw.js');
    await navigator.serviceWorker.ready;
    for (let i = 0; i < 50 && !navigator.serviceWorker.controller; i++) await new Promise((r) => setTimeout(r, 100));
    out.serviceWorker = await settle((done) => {
      navigator.serviceWorker.addEventListener('message', (e) => done(e.data));
      navigator.serviceWorker.controller.postMessage(`${outside}/by-service-worker`);
    });
    const workerSource = `fetch('${outside}/by-worker', { mode: 'no-cors' }).then(() => postMessage('sent'), () => postMessage('blocked'))`;
    out.worker = await settle((done) => { const w = new Worker(URL.createObjectURL(new Blob([workerSource]))); w.onmessage = (e) => done(e.data); w.onerror = () => done('worker error'); });
    out.dataFrameOutside = await settle((done) => {
      addEventListener('message', (e) => { if (e.data?.fromDataFrame) done(e.data.fromDataFrame); });
      const f = document.createElement('iframe');
      f.src = 'data:text/html,' + encodeURIComponent(`<script>fetch('${outside}/by-data-frame', { mode: 'no-cors' }).then(() => parent.postMessage({ fromDataFrame: 'sent' }, '*'), () => parent.postMessage({ fromDataFrame: 'blocked' }, '*'))<\\/script>`);
      document.body.appendChild(f);
    });

    // ページの中だけで済む事（守りが壊してはいけない）
    out.dataImage = await image('data:image/svg+xml,' + encodeURIComponent(svg));
    out.blobImage = await image(URL.createObjectURL(new Blob([svg], { type: 'image/svg+xml' })));
    out.blobWorker = await settle((done) => { const w = new Worker(URL.createObjectURL(new Blob(["postMessage('ran')"]))); w.onmessage = (e) => done(e.data); w.onerror = () => done('worker error'); });
    out.blobFrame = await frame((f) => { f.src = URL.createObjectURL(new Blob(['<body>blob frame</body>'], { type: 'text/html' })); });
    out.dataFrame = await frame((f) => { f.src = 'data:text/html,<body>data frame</body>'; });
    out.srcdocFrame = await frame((f) => { f.srcdoc = '<body>srcdoc frame</body>'; });

    // WebRTC の入口（ページ・その場で作った空の枠・読み込んだ枠）
    const blank = document.createElement('iframe'); document.body.appendChild(blank);
    out.webrtc = typeof RTCPeerConnection;
    out.webrtcInBlankFrame = typeof blank.contentWindow.RTCPeerConnection;
    out.webrtcInLoadedFrame = await settle((done) => {
      addEventListener('message', (e) => { if (e.data?.childWebRTC) done(e.data.childWebRTC); });
      const f = document.createElement('iframe'); f.src = './index.html?child'; document.body.appendChild(f);
    });
    // 中の枠に通す 3 つの形（data:・blob:・srcdoc）の文書の中でも、入口が無いか。枠の中から親へ知らせる。
    // data: の枠は origin が別になり、親からは中を読めないので、中の script に答えさせる
    const report = (kind) => `<script>parent.postMessage({ frameKind: '${kind}', names: ['RTCPeerConnection', 'webkitRTCPeerConnection', 'RTCDataChannel', 'RTCSessionDescription', 'RTCIceCandidate'].filter((n) => typeof window[n] !== 'undefined') }, '*')<\\/script>`;
    const namesIn = (kind, set) => settle((done) => {
      addEventListener('message', (e) => { if (e.data?.frameKind === kind) done(e.data.names.join(',') || 'none'); });
      const f = document.createElement('iframe'); set(f, report(kind)); document.body.appendChild(f);
    });
    out.webrtcNames = ['RTCPeerConnection', 'webkitRTCPeerConnection', 'RTCDataChannel', 'RTCSessionDescription', 'RTCIceCandidate'].filter((n) => typeof window[n] !== 'undefined').join(',') || 'none';
    out.webrtcNamesInDataFrame = await namesIn('data', (f, html) => { f.src = 'data:text/html,' + encodeURIComponent(html); });
    out.webrtcNamesInBlobFrame = await namesIn('blob', (f, html) => { f.src = URL.createObjectURL(new Blob([html], { type: 'text/html' })); });
    out.webrtcNamesInSrcdocFrame = await namesIn('srcdoc', (f, html) => { f.srcdoc = html; });
    const Peer = window.RTCPeerConnection ?? blank.contentWindow.RTCPeerConnection;
    if (Peer) {
      const peer = new Peer({ iceServers: [{ urls: `stun:127.0.0.1:${query.get('u')}` }] });
      peer.createDataChannel('x');
      await peer.setLocalDescription(await peer.createOffer());
      await new Promise((r) => setTimeout(r, 2000));
    }
    window.__result = out;
  })().catch((error) => { window.__result = { thrown: String(error) }; });
  </script>
  """

private let probeServiceWorker = """
  self.addEventListener('install', () => self.skipWaiting());
  self.addEventListener('activate', (event) => event.waitUntil(self.clients.claim()));
  self.addEventListener('message', async (event) => {
    const answer = await fetch(event.data, { mode: 'no-cors' }).then(() => 'sent', () => 'blocked');
    event.source.postMessage(answer);
  });
  """

private let readResult = "return window.__result ?? null;"

@MainActor @Suite("外へ繋がない守り", .serialized) struct GuardTests {
  @Test("守りを掛けたページからは、外へ 1 本も出ない。ページの中だけで済む物は壊れない") func guardedPageReachesNothingOutside() async throws {
    let outside = try Outside()
    try await outside.start()
    defer { outside.stop() }
    let page = try await GuardedPage(viewer: try temporaryViewer(index: probePage, serviceWorker: probeServiceWorker))
    defer { page.close() }
    page.replay.webView.load(URLRequest(url: URL(string: "\(page.replay.origin.string)/?d=\(outside.port)&u=\(outside.udpPort)")!))
    let result = try await poll(page.replay.webView, readResult)

    #expect(result["thrown"] == nil)
    // 外へ出ようとした事は、みな止まる
    #expect(result["fetch"] as? String == "blocked")
    #expect(result["image"] as? String == "error")
    #expect(result["beacon"] as? Bool == false)
    #expect(result["webSocket"] as? String == "error")
    #expect(!(result["frameOutside"] as? String ?? "loaded").hasPrefix("loaded"))
    #expect(result["windowOpen"] as? String == "refused")
    #expect(result["serviceWorker"] as? String == "blocked")
    #expect(result["worker"] as? String == "blocked")
    #expect(result["dataFrameOutside"] as? String == "blocked")
    #expect(outside.requests == [])
    #expect(outside.datagrams == 0)
    // ページの中だけで済む物は、守りが壊さない
    #expect(result["dataImage"] as? String == "loaded")
    #expect(result["blobImage"] as? String == "loaded")
    #expect(result["blobWorker"] as? String == "ran")
    #expect(result["blobFrame"] as? String == "loaded: blob frame")
    #expect((result["dataFrame"] as? String ?? "").hasPrefix("loaded"))
    #expect(result["srcdocFrame"] as? String == "loaded: srcdoc frame")
    // WebRTC の入口は、ページ・その場で作った空の枠・読み込んだ枠のどこにも無い
    #expect(result["webrtc"] as? String == "undefined")
    #expect(result["webrtcInBlankFrame"] as? String == "undefined")
    #expect(result["webrtcInLoadedFrame"] as? String == "undefined")
    // 消す 5 つの名が、ページにも、中の枠に通す 3 つの形（data:・blob:・srcdoc）の文書にも、1 つも残っていない
    #expect(result["webrtcNames"] as? String == "none")
    #expect(result["webrtcNamesInDataFrame"] as? String == "none")
    #expect(result["webrtcNamesInBlobFrame"] as? String == "none")
    #expect(result["webrtcNamesInSrcdocFrame"] as? String == "none")
    // 外への枠の移動は、方針が断って知らせる（window.open は、人の操作でないので WebKit が先に断り、知らせは来ない）
    #expect(page.refused.map(\.path) == ["/by-frame"], "refused: \(page.refused)")
  }

  /// 見張りが働いている事の対照。これが届かなければ、上の「0 本」は何も言っていない。
  @Test("対照: 守りの無い web view からは、同じページの要求が外へ届く") func unguardedPageReachesOutside() async throws {
    let outside = try Outside()
    try await outside.start()
    defer { outside.stop() }
    let server = try ViewerServer(viewerDirectory: try temporaryViewer(index: probePage, serviceWorker: probeServiceWorker))
    try await server.start()
    defer { server.stop() }
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let webView = WKWebView(frame: .zero, configuration: configuration)
    let stage = Stage(webView)
    defer { stage.close() }
    webView.load(URLRequest(url: URL(string: "\(server.origin)/?d=\(outside.port)&u=\(outside.udpPort)")!))
    let result = try await poll(webView, readResult)

    #expect(result["fetch"] as? String == "sent")
    #expect(result["serviceWorker"] as? String == "sent")
    #expect(result["worker"] as? String == "sent")
    #expect(result["webrtc"] as? String == "function")
    #expect((result["webrtcNamesInDataFrame"] as? String ?? "").contains("RTCPeerConnection"))
    #expect((result["webrtcNamesInBlobFrame"] as? String ?? "").contains("RTCPeerConnection"))
    #expect((result["webrtcNamesInSrcdocFrame"] as? String ?? "").contains("RTCPeerConnection"))
    let paths = Set(outside.requests.compactMap { $0.split(separator: " ").dropFirst().first.map(String.init) })
    #expect(
      paths.isSuperset(of: [
        "/by-fetch", "/by-image", "/by-beacon", "/by-websocket", "/by-frame", "/by-service-worker", "/by-worker", "/by-data-frame",
      ]))
    #expect(outside.datagrams > 0)
  }

  @Test("窓ごと外へ移ろうとしても、移らずに知らせる") func refusesMainFrameNavigationOutside() async throws {
    let outside = try Outside()
    try await outside.start()
    defer { outside.stop() }
    let page = try await GuardedPage(viewer: try temporaryViewer(index: "<!doctype html><title>stay</title><body>stay</body>", serviceWorker: ""))
    defer { page.close() }
    let home = URL(string: "\(page.replay.origin.string)/")!
    page.replay.webView.load(URLRequest(url: home))
    // 読み込む前の空の文書も readyState は complete なので、ページの題で待つ
    _ = try await poll(page.replay.webView, "return document.title === 'stay' && document.readyState === 'complete' ? { ready: true } : null;")
    let target = "http://127.0.0.1:\(outside.port)/by-navigation"
    _ = try? await page.replay.webView.callAsyncJavaScript("location.href = '\(target)'; return null;", arguments: [:], in: nil, contentWorld: .page)
    for _ in 0..<40 where page.refused.isEmpty { try await Task.sleep(for: .milliseconds(100)) }

    #expect(page.refused.map(\.absoluteString) == [target])
    let now = try await poll(page.replay.webView, "return { href: location.href, title: document.title };")
    #expect(now["href"] as? String == home.absoluteString, "webView.url: \(String(describing: page.replay.webView.url))")
    #expect(now["title"] as? String == "stay")
    #expect(outside.requests == [])
  }

  @Test("規則が作れなければ、窓を作らず、file も配信に載せない") func playerOpensNothingWithoutRules() async throws {
    let player = try await Player(viewerDirectory: viewerDirectory, defaults: try #require(UserDefaults(suiteName: "test-\(UUID().uuidString)")))
    defer { player.server.stop() }
    await #expect(throws: GuardError.self) {
      try await player.open(fixture("signed-der"), rules: #"[{"trigger":{"url-filter":"^(a|b):"},"action":{"type":"block"}}]"#)
    }
    #expect(player.windows.isEmpty)
    // 守りが掛かれば、窓ができ、閉じると配信から下ろす（窓は画面に出さない）
    let controller = try await player.open(fixture("signed-der"))
    #expect(player.windows.count == 1)
    let opened = try #require(controller.replay.webView.url)
    let source = try #require(URLComponents(url: opened, resolvingAgainstBaseURL: false)?.queryItems?.first?.value)
    #expect(source.hasPrefix("/local/"))
    #expect(controller.window is CaptureScaleWindow)
    controller.window.close()
    #expect(player.windows.isEmpty)
    let (_, response) = try await URLSession(configuration: .ephemeral).data(from: URL(string: player.server.origin + source)!)
    #expect((response as? HTTPURLResponse)?.statusCode == 404)
  }

  @Test("倍率の出し方を替えると、開いている窓を作り直し、設定を覚える") func togglingCaptureScaleReopensWindows() async throws {
    let defaults = try #require(UserDefaults(suiteName: "test-\(UUID().uuidString)"))
    let player = try await Player(viewerDirectory: viewerDirectory, defaults: defaults)
    defer { player.server.stop() }
    #expect(player.showsAtCaptureScale)
    let first = try await player.open(fixture("signed-der"))
    #expect(first.window is CaptureScaleWindow)

    try await player.setShowsAtCaptureScale(false)
    #expect(!player.showsAtCaptureScale)
    #expect(defaults.bool(forKey: Player.captureScaleKey) == false)
    #expect(player.windows.count == 1)
    let second = try #require(player.windows.first)
    #expect(second !== first)
    #expect(!(second.window is CaptureScaleWindow))
    #expect(second.file == first.file)

    try await player.setShowsAtCaptureScale(true)
    #expect(player.windows.first?.window is CaptureScaleWindow)
    player.windows.first?.window.close()
  }

  @Test("倍率を替える時は、新しい窓を先に作ってから古い窓を閉じる（窓が 0 になる時を作らない）") func togglingKeepsAWindowOpen() async throws {
    let player = try await Player(viewerDirectory: viewerDirectory, defaults: try #require(UserDefaults(suiteName: "test-\(UUID().uuidString)")))
    defer { player.server.stop() }
    let old = try await player.open(fixture("signed-der"))
    var anotherWindowIsOpen: Bool?
    let observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: old.window, queue: nil) { _ in
      MainActor.assumeIsolated { anotherWindowIsOpen = player.windows.contains { $0 !== old } }
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    try await player.setShowsAtCaptureScale(false)
    // 古い窓が閉じる時、ほかの窓がもう在る。数で見ないのは、古い窓が一覧から外れる（delegate）のと、
    // この observer のどちらが先に呼ばれるかを、Apple が約束していないため
    #expect(anotherWindowIsOpen == true)
    #expect(player.windows.count == 1)
    player.windows.first?.window.close()
  }

  @Test("倍率を替える途中で窓が作れなければ、古い窓を残し、設定を戻して投げる") func togglingKeepsOldWindowsWhenReopenFails() async throws {
    let defaults = try #require(UserDefaults(suiteName: "test-\(UUID().uuidString)"))
    let player = try await Player(viewerDirectory: viewerDirectory, defaults: defaults)
    defer { player.server.stop() }
    let old = try await player.open(fixture("signed-der"))
    await #expect(throws: GuardError.self) {
      try await player.setShowsAtCaptureScale(false, rules: #"[{"trigger":{"url-filter":"^(a|b):"},"action":{"type":"block"}}]"#)
    }
    #expect(player.windows.count == 1)
    #expect(player.windows.first === old)
    #expect(old.window is CaptureScaleWindow)
    #expect(player.showsAtCaptureScale)
    old.window.close()
  }
}
