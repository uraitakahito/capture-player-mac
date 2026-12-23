import Foundation
import Testing
import WebKit

@testable import ReplayGuard

let origin = ReplayOrigin(port: 5177)

@Test("規則は、みな止めた後に、通す 4 つを 1 本ずつ足す") func contentRulesShape() throws {
  let json = ContentRules.json(origin: origin)
  let rules = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: [String: String]]])
  #expect(rules.count == 5)
  #expect(rules[0] == ["trigger": ["url-filter": ".*"], "action": ["type": "block"]])
  let allowed = rules.dropFirst()
  #expect(allowed.allSatisfy { $0["action"] == ["type": "ignore-previous-rules"] })
  #expect(
    allowed.compactMap { $0["trigger"]?["url-filter"] } == [
      #"^http://127\.0\.0\.1:5177/"#, #"^blob:http://127\.0\.0\.1:5177/"#, "^data:", "^about:",
    ])
  // 「または」は WebKit の規則に書けず、規則の全体が作れなくなる
  #expect(!json.contains("|"))
}

@Test(
  "通す移動",
  arguments: [
    ("http://127.0.0.1:5177/", true),
    ("http://127.0.0.1:5177/?source=%2Flocal%2Fabc%2Fx.wacz#view=pages", true),
    ("http://127.0.0.1:5177/w/id/20261114120025mp_/https://example.com/", false),
    ("about:blank", false),
    ("about:srcdoc", false),
    ("data:text/html,<p>x</p>", false),
    ("blob:http://127.0.0.1:5177/0b0f6a8e-2f5c-4d0b-9c1e-000000000000", false),
  ])
func allowedNavigation(url: String, isMainFrame: Bool) throws {
  #expect(NavigationPolicy.decide(url: try #require(URL(string: url)), isMainFrame: isMainFrame, origin: origin) == .allow)
}

@Test(
  "断る移動",
  arguments: [
    // 窓は、手元の配信の origin だけ
    ("https://example.com/", true),
    ("about:blank", true),
    ("data:text/html,<p>x</p>", true),
    ("blob:http://127.0.0.1:5177/0b0f6a8e-2f5c-4d0b-9c1e-000000000000", true),
    ("file:///etc/passwd", true),
    // 中の枠も、外へは出さない
    ("https://example.com/", false),
    ("http://example.com/", false),
    ("file:///etc/passwd", false),
    ("mailto:someone@example.com", false),
    ("blob:https://example.com/0b0f6a8e-2f5c-4d0b-9c1e-000000000000", false),
    // 似た origin
    ("http://127.0.0.1:51772/", false),
    ("http://127.0.0.1:517/", false),
    ("http://127.0.0.1/", false),
    ("https://127.0.0.1:5177/", false),
    ("http://localhost:5177/", false),
    ("http://127.0.0.1:5177@example.com/", false),
    ("http://user@127.0.0.1:5177/", false),
    ("blob:http://127.0.0.1:51772/0b0f6a8e-2f5c-4d0b-9c1e-000000000000", false),
  ])
func deniedNavigation(url: String, isMainFrame: Bool) throws {
  #expect(NavigationPolicy.decide(url: try #require(URL(string: url)), isMainFrame: isMainFrame, origin: origin) == .deny)
}

/// 規則が configuration に足された事は、公開の API では読めないので、ここでは見ていない。
/// 「作ったのに足し忘れる」は、web view を動かす結合の試験（守りを掛けたページからは外へ 1 本も出ない・
/// 守りなしの対照では届く）が見る。
@MainActor @Test("規則が作れれば、規則と WebRTC を消す script を掛けた configuration を返す") func guardedConfiguration() async throws {
  let guarded = try await GuardedConfiguration.make(origin: origin)
  #expect(guarded.origin == origin)
  #expect(!guarded.configuration.websiteDataStore.isPersistent)
  let scripts = guarded.configuration.userContentController.userScripts
  #expect(scripts.count == 1)
  #expect(scripts.first?.source == PageScripts.removeWebRTC)
  #expect(scripts.first?.injectionTime == .atDocumentStart)
  #expect(scripts.first?.isForMainFrameOnly == false)
}

@MainActor
@Test(
  "規則が作れなければ、configuration を返さずに投げる（守りなしで開かない）",
  arguments: [
    // 「または」を書いた規則（試しで、実際に規則の全体が作れなくなった形）
    #"[{"trigger":{"url-filter":"^(blob|data|about):"},"action":{"type":"block"}}]"#,
    "[]",
    "not json",
  ])
func refusesWithoutRules(rules: String) async {
  await #expect(throws: GuardError.self) { try await GuardedConfiguration.make(origin: origin, rules: rules) }
}

@MainActor @Test("規則の置き場は、configuration を持っている間は残り、手放すと消える") func ruleStoreLivesWithTheConfiguration() async throws {
  var guarded: GuardedConfiguration? = try await GuardedConfiguration.make(origin: origin)
  let directory = try #require(guarded?.ruleStore.url)
  #expect(FileManager.default.fileExists(atPath: directory.path))
  guarded = nil
  #expect(!FileManager.default.fileExists(atPath: directory.path))
}
