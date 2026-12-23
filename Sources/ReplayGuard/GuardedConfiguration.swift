import Foundation
import WebKit

/// 外への通信を止める規則と、WebRTC の入口を消す script を掛け終えた `WKWebViewConfiguration`。
///
/// 作る道は `make` だけで、規則が作れなかった時は投げる。ページを開く側は、この型を受け取る形にしておけば、
/// 「規則と script を掛けずに開く」道が code に残らない。
///
/// ここで掛けるのは、規則と script まで。移動の方針（`NavigationPolicy`）と、新しい窓を作らない事は、
/// ページを開く側が web view の delegate で掛ける。
@MainActor
public struct GuardedConfiguration {
  public let configuration: WKWebViewConfiguration
  public let origin: ReplayOrigin
  /// 規則を作った置き場。configuration を持っている間は残す（web view が後で規則を読み直しても、在るように）。
  let ruleStore: RuleStoreDirectory

  /// - Parameter rules: 規則の JSON。試験が壊れた規則を渡せるように、引数にしてある。
  public static func make(origin: ReplayOrigin, rules: String? = nil) async throws -> GuardedConfiguration {
    // 規則はポート（起こすたびに変わる）に依るので、使い捨ての置き場に作る。
    // 置き場は、返す値が持つ。作れずに投げる時と、値が要らなくなった時に消える
    let ruleStore = RuleStoreDirectory()
    guard let store = WKContentRuleListStore(url: ruleStore.url) else { throw GuardError.rulesNotCompiled("no rule list store") }
    let list: WKContentRuleList
    do {
      guard
        let compiled = try await store.compileContentRuleList(
          forIdentifier: "guard", encodedContentRuleList: rules ?? ContentRules.json(origin: origin))
      else { throw GuardError.rulesNotCompiled("no rule list") }
      list = compiled
    } catch let error as GuardError {
      throw error
    } catch {
      throw GuardError.rulesNotCompiled(error.localizedDescription)
    }

    let configuration = WKWebViewConfiguration()
    // ページの data（IndexedDB・cache・cookie）は memory の中だけ。窓を閉じれば消える
    configuration.websiteDataStore = .nonPersistent()
    configuration.userContentController.add(list)
    configuration.userContentController.addUserScript(
      WKUserScript(source: PageScripts.removeWebRTC, injectionTime: .atDocumentStart, forMainFrameOnly: false))
    return GuardedConfiguration(configuration: configuration, origin: origin, ruleStore: ruleStore)
  }
}

/// 規則を作る使い捨ての folder。持ち主が居なくなった時に消す。
final class RuleStoreDirectory: Sendable {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent("capture-player-mac-rules-\(UUID().uuidString)")

  deinit { try? FileManager.default.removeItem(at: url) }
}

public enum GuardError: Error, Equatable {
  /// 外への通信を止める規則が作れなかった。ページを開かない。
  case rulesNotCompiled(String)
}
