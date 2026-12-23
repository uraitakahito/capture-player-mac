import Foundation

/// 外への通信を止める規則（`WKContentRuleList` の JSON）。
///
/// まず何もかも止め、その後で通す物を 1 本ずつ足す。通すのは次の 4 つだけ:
/// - 手元の配信の origin（ビューアと、開いた WACZ）
/// - その origin の `blob:`（ページが作った Blob の絵・worker・枠。これを通さないと、記録したページの再生が壊れる）
/// - `data:`・`about:`（ページの中に書かれた物と、空の枠。外へは出ない）
///
/// 決まり:
/// - 式に「または」（`(a|b)`）を書かない。WebKit の規則は受け付けず、規則の全体が作れなくなる
///   （macOS 27.3 で確かめた: "Disjunctions are not supported yet"）。通す物は 1 本ずつ書く。
/// - 配信の式は、ポートの後ろの `/` まで書く。無いと、ポートの数字が頭から同じ別のポート
///   （5177 と 51772）も通してしまう。
/// - WebRTC には、この規則は効かない。`PageScripts.removeWebRTC` が要る。
public enum ContentRules {
  public static func json(origin: ReplayOrigin) -> String {
    let host = #"127\\.0\\.0\\.1:"# + String(origin.port)
    let allowed = ["^http://\(host)/", "^blob:http://\(host)/", "^data:", "^about:"]
    let rules =
      [#"{"trigger":{"url-filter":".*"},"action":{"type":"block"}}"#]
      + allowed.map { #"{"trigger":{"url-filter":"\#($0)"},"action":{"type":"ignore-previous-rules"}}"# }
    return "[" + rules.joined(separator: ",\n ") + "]"
  }
}
