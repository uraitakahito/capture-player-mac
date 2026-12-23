import Foundation
import WebKit

/// 守りを掛け終えた `WKWebViewConfiguration`。
///
/// 作る道は `make` だけで、外への通信を止める規則が作れなかった時は投げる。
/// 頁を開く側は、この型を受け取る形にしておけば、「守りなしで開く」道が code に残らない。
@MainActor
public struct GuardedConfiguration {
  public let configuration: WKWebViewConfiguration
  public let origin: ReplayOrigin

  /// - Parameter rules: 規則の JSON。試験が壊れた規則を渡せるように、引数にしてある。
  public static func make(origin: ReplayOrigin, rules: String? = nil) async throws -> GuardedConfiguration {
    // 規則はポート（起こすたびに変わる）に依るので、使い捨ての置き場に作る
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-player-mac-rules-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    guard let store = WKContentRuleListStore(url: directory) else { throw GuardError.rulesNotCompiled("no rule list store") }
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
    // 頁の data（IndexedDB・cache・cookie）は memory の中だけ。窓を閉じれば消える
    configuration.websiteDataStore = .nonPersistent()
    configuration.userContentController.add(list)
    configuration.userContentController.addUserScript(
      WKUserScript(source: PageScripts.removeWebRTC, injectionTime: .atDocumentStart, forMainFrameOnly: false))
    return GuardedConfiguration(configuration: configuration, origin: origin)
  }
}

public enum GuardError: Error, Equatable {
  /// 外への通信を止める規則が作れなかった。頁を開かない。
  case rulesNotCompiled(String)
}
