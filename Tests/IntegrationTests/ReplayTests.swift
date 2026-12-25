import AppKit
import Foundation
import Testing
import WebKit

@testable import PlayerKit

/// ビューアの画面の字・再生の枠の中の値・署名の照合の結果を読む。再生の枠が読み終えて 2 秒たってから返す。
private let replayState = """
  const text = [], frames = [];
  let bar = null, elements = [];
  const walk = (root) => {
    for (const el of root.querySelectorAll('*')) {
      if (el.tagName === 'IFRAME' || el.tagName === 'FRAME') elements.push(el);
      if (el.id === 'capture-bar') bar = el.textContent.replace(/\\s+/g, ' ').trim();
      if (el.shadowRoot) walk(el.shadowRoot);
    }
    text.push(root.textContent ?? '');
  };
  walk(document);
  const visit = (frame) => {
    try {
      const w = frame.contentWindow, d = w.document;
      frames.push({ href: w.location.href, ready: d.readyState, title: d.title, text: (d.body?.innerText ?? '').replace(/\\s+/g, ' '),
        webrtc: typeof w.RTCPeerConnection, ratio: w.devicePixelRatio,
        images: w.performance.getEntriesByType('resource').map((e) => /\\/viewport\\/img\\/([a-z0-9-]+)\\.svg/.exec(e.name)?.[1]).filter(Boolean) });
      for (const child of d.querySelectorAll('iframe,frame')) visit(child);
    } catch (error) { frames.push({ error: String(error) }); }
  };
  for (const frame of elements) visit(frame);
  const top = frames.find((f) => /mp_\\//.test(f.href ?? ''));
  if (top?.ready !== 'complete') return null;
  window.__settled ??= Date.now();
  if (Date.now() - window.__settled < 2000) return null;
  let signature = null;
  for (const info of await indexedDB.databases()) {
    if (!info.name?.startsWith('db:')) continue;
    const db = await new Promise((ok, ng) => { const q = indexedDB.open(info.name); q.onsuccess = () => ok(q.result); q.onerror = () => ng(q.error); });
    if (!db.objectStoreNames.contains('verification')) continue;
    const rows = await new Promise((ok) => { const q = db.transaction('verification').objectStore('verification').getAll(); q.onsuccess = () => ok(q.result); });
    signature = rows.find((row) => row.id === 'signature')?.matched ?? null;
  }
  return { bar, frames, signature, ui: text.join(' ').replace(/\\s+/g, ' ') };
  """

/// 見本を開いて、再生のページ（記録の URL と時刻）を出す。
@MainActor
private func replay(_ name: String, url: String, timestamp: String, atCaptureScale: Bool = false) async throws
  -> (page: GuardedPage, state: [String: Any])
{
  let page = try await GuardedPage(size: NSSize(width: 1400, height: 1000), atCaptureScale: atCaptureScale)
  var fragment = URLComponents()
  fragment.queryItems = [
    URLQueryItem(name: "view", value: "replay"), URLQueryItem(name: "url", value: url), URLQueryItem(name: "ts", value: timestamp),
  ]
  var address = URLComponents(string: page.replay.origin.string + "/")!
  address.queryItems = [URLQueryItem(name: "source", value: page.server.open(fixture(name)))]
  address.percentEncodedFragment = fragment.percentEncodedQuery
  page.replay.webView.load(URLRequest(url: address.url!))
  do {
    return (page, try await poll(page.replay.webView, replayState))
  } catch {
    page.close()
    throw error
  }
}

private func frames(_ state: [String: Any]) -> [[String: Any]] { state["frames"] as? [[String: Any]] ?? [] }

/// ビューアの画面の字に `needle` が出るまで待つ（再生の枠を開かない見本のため。`needle` に ' と \ は書かない）
private func textState(_ needle: String) -> String {
  """
  const text = [];
  const walk = (root) => {
    for (const el of root.querySelectorAll('*')) if (el.shadowRoot) walk(el.shadowRoot);
    text.push(root.textContent ?? '');
  };
  walk(document);
  const ui = text.join(' ').replace(/\\s+/g, ' ');
  return ui.includes('\(needle)') ? { ui } : null;
  """
}

/// 見本をページの一覧で開き、画面の字に `needle` が出るまで待つ。
@MainActor
private func openList(_ name: String, until needle: String) async throws -> (page: GuardedPage, state: [String: Any]) {
  let page = try await GuardedPage(size: NSSize(width: 1400, height: 1000))
  var address = URLComponents(string: page.replay.origin.string + "/")!
  address.queryItems = [URLQueryItem(name: "source", value: page.server.open(fixture(name)))]
  address.percentEncodedFragment = "view=pages"
  page.replay.webView.load(URLRequest(url: address.url!))
  do {
    return (page, try await poll(page.replay.webView, textState(needle)))
  } catch {
    page.close()
    throw error
  }
}

/// 期待は capture-player の e2e（Chrome）と同じ物。ビューアを取り込み直した時に、WebKit で壊れた所がここで分かる。
@MainActor @Suite("見本の WACZ の再生", .serialized) struct ReplayTests {
  @Test("記録したページが出て、署名の無い WACZ は not signed と出る") func replaysRecordedPage() async throws {
    let (page, state) = try await replay(
      "viewport-picture-width", url: "http://127.0.0.1:19461/viewport/picture-width", timestamp: "20261114120025")
    defer { page.close() }
    let top = try #require(frames(state).first)
    #expect(top["title"] as? String == "picture-width")
    #expect((top["href"] as? String ?? "").hasPrefix(page.replay.origin.string + "/w/"))
    #expect((state["bar"] as? String ?? "").contains("Capture window 1280×800 · DPR 1"))
    #expect((state["ui"] as? String ?? "").contains("not signed"))
    #expect(page.refused.isEmpty)
  }

  @Test("DER の署名を照合でき、1 ビット変えた署名は落ちる") func verifiesSignature() async throws {
    let url = "http://capture-fixtures.capture-ledger:8080/plain-html"
    let (signed, good) = try await replay("signed-der", url: url, timestamp: "20261110190700")
    defer { signed.close() }
    #expect(good["signature"] as? Bool == true)
    let (tampered, bad) = try await replay("signed-tampered", url: url, timestamp: "20261110190700")
    defer { tampered.close() }
    #expect(bad["signature"] as? Bool == false)
    // capture-player v0.9.0 から、Validation は照らした物だけを数え、数の下に WARC を照らしていない事を出す。
    // 索引は初めのページを読む時に照らすので、verified の数は Archive Info を読む時による。invalid の数だけを見る
    let goodUI = good["ui"] as? String ?? ""
    let badUI = bad["ui"] as? String ?? ""
    // v0.11.0 から、索引を照らす前は「, N not checked yet」が数の行に足される
    #expect(goodUI.contains("hashes verified") && goodUI.contains("WARC files not checked"))
    #expect(!goodUI.contains(", 1 invalid"))
    #expect(badUI.contains("hashes verified, 1 invalid"))
    // 署名が照合に落ちた時は、署名した者の名・証明書・署名した側の Package Hash を出さない（capture-player v0.12.0 から）
    #expect(goodUI.contains("signer.example.invalid View Certificate"))
    #expect(badUI.contains("Not verified: the signature did not verify"))
    #expect(!badUI.contains("signer.example.invalid"))
    #expect(!badUI.contains("View Certificate"))
  }

  @Test("署名は通るが、名乗る名が証明書の名と合わない WACZ は、名を確かめた名として出さない") func hidesUnverifiedSigner()
    async throws
  {
    let (page, state) = try await replay(
      "signed-other-domain", url: "http://capture-fixtures.capture-ledger:8080/plain-html", timestamp: "20261110190700")
    defer { page.close() }
    #expect(state["signature"] as? Bool == true)
    let ui = state["ui"] as? String ?? ""
    #expect(ui.contains("Not verified: no certificate for this name signed it"))
    #expect(!ui.contains("other.example.invalid"))
    #expect(!ui.contains("signer.example.invalid"))
  }

  @Test("WACZ を包んだ 1 つの file は、外は署名していないと言い、中の署名を数えて、中のページを再生する") func replaysWrapped()
    async throws
  {
    let (page, state) = try await replay(
      "wrapped-signed.multi", url: "http://capture-fixtures.capture-ledger:8080/plain-html", timestamp: "20261110190700")
    defer { page.close() }
    let ui = state["ui"] as? String ?? ""
    #expect(ui.contains("This file is not signed itself. It holds 2 WACZ files"))
    #expect(ui.contains("Signatures inside: 2 of 2 valid (signed by signer.example.invalid)."))
    #expect(frames(state).contains { ($0["text"] as? String ?? "").contains("ok") })
  }

  @Test("途中で切れた包んだ file は、空の file として開かず、切れていると言う") func refusesCutWrapped() async throws {
    let (page, state) = try await openList("wrapped-cut-middle.multi", until: "This file is incomplete")
    defer { page.close() }
    #expect((state["ui"] as? String ?? "").contains("It may have been cut short while it was downloaded or copied"))
  }

  @Test("記録した乱数で、撮った時に選んだ物を選ぶ") func replaysRecordedRandom() async throws {
    let (page, state) = try await replay(
      "random-pick", url: "http://capture-fixtures-1-a.browserhive:8080/random/pick", timestamp: "20261114084731")
    defer { page.close() }
    #expect(frames(state).first?["title"] as? String == "pick 960463")
    #expect((state["ui"] as? String ?? "").contains("Random: recorded values"))
  }

  @Test("写しの中の枠を、子の写しで開く") func opensFrameSnapshots() async throws {
    let (page, state) = try await replay(
      "frame-snapshots", url: "urn:browserhive:snapshot:after-behaviors:http://127.0.0.1:19471/portrait/", timestamp: "20261114204705")
    defer { page.close() }
    let texts = frames(state).compactMap { $0["text"] as? String }
    #expect(texts.contains { $0.contains("menu snapshot marker") })
    #expect(texts.contains { $0.contains("frame snapshot marker") })
    #expect(frames(state).filter { ($0["href"] as? String ?? "").contains("urn:browserhive:frame-snapshot:") }.count == 2)
  }

  @Test("本文を残さなかった文書は、空のページでなく知らせを出す") func showsTruncatedNotice() async throws {
    let (page, state) = try await replay(
      "truncated-document", url: "http://capture-fixtures-2-a.browserhive:8080/redirect-target", timestamp: "20261111141833")
    defer { page.close() }
    #expect((frames(state).first?["text"] as? String ?? "").contains("The archive did not keep the body of this document."))
  }

  /// 見本の `/` は、ページの JS の `navigator.language` が `ja`・`ko` なら記録に無い `/ja/`・`/ko/` へ移る。撮った時の言語
  /// （要求の記録の `en-US,en;q=0.9`）を返すので、Mac の言語が日本語でも、撮った時のページが出る（CAPTURE-585）。
  @Test("見る人の Mac の言語に依らず、撮った時の言語をページに返す") func returnsCaptureLanguages() async throws {
    let (page, state) = try await replay("language", url: "http://fixture.test/", timestamp: "20261223000000")
    defer { page.close() }
    let texts = frames(state).compactMap { $0["text"] as? String }
    #expect(texts.contains { $0.contains("the page as captured") })
    #expect(texts.contains { $0.contains("en-US en-US,en") })
    #expect((state["bar"] as? String ?? "").contains("Page language en-US, en (as captured)"))
  }

  /// 見本は、1280×800・倍率 1 の窓で撮ったページ。窓の幅と倍率で絵を選び、記録に在るのは `width-l-1x` だけ。
  @Test("撮った時の倍率の窓では、ページが記録に在る絵を選ぶ") func captureScaleWindowPicksRecordedImage() async throws {
    let (page, state) = try await replay(
      "viewport-picture-width", url: "http://127.0.0.1:19461/viewport/picture-width", timestamp: "20261114120025", atCaptureScale: true)
    defer { page.close() }
    #expect(page.stage.window.backingScaleFactor == 1)
    #expect(frames(state).first?["images"] as? [String] == ["width-l-1x"])
  }

  /// 対照。画面の倍率が 1 の機械（Retina でない画面だけの Mac など）では、ふつうの窓でも記録に在る絵を選ぶので、見ない。
  @Test(
    "対照: 画面の倍率のままの窓では、ページが記録に無い絵を求める",
    .enabled(if: (NSScreen.main?.backingScaleFactor ?? 1) > 1, "画面の倍率が 1 の機械では、差が出ない"))
  func screenScaleWindowAsksForUnrecordedImage() async throws {
    let (page, state) = try await replay(
      "viewport-picture-width", url: "http://127.0.0.1:19461/viewport/picture-width", timestamp: "20261114120025")
    defer { page.close() }
    let images = try #require(frames(state).first?["images"] as? [String])
    #expect(!images.isEmpty)
    #expect(!images.contains("width-l-1x"))
  }

  @Test("再生の枠と、その中の枠に、WebRTC の入口が無い") func replayFramesHaveNoWebRTC() async throws {
    let (page, state) = try await replay(
      "frame-snapshots", url: "urn:browserhive:snapshot:after-behaviors:http://127.0.0.1:19471/portrait/", timestamp: "20261114204705")
    defer { page.close() }
    #expect(frames(state).count == 3)
    #expect(frames(state).allSatisfy { $0["webrtc"] as? String == "undefined" })
  }
}
