import Foundation

/// 移動の方針。窓（いちばん外の枠）と、中の枠が、どこへ移ってよいかを決める純な関数。
///
/// - 窓: 手元の配信の origin だけ。
/// - 中の枠: それに加えて `about:`（空の枠・`srcdoc`）・`data:`・この origin の `blob:`。
///   wabac.js が再生の枠に付ける CSP（`frame-src data: about: blob: …`）と揃えてある。
///   記録したページがこれらの枠を作っても、守りが再生を壊さない。
/// - ほか（本物のサイトの http・https、`file:`、ほかのアプリを起こす scheme）は断る。
public enum NavigationPolicy {
  public enum Decision: Sendable, Equatable {
    case allow
    case deny
  }

  public static func decide(url: URL, isMainFrame: Bool, origin: ReplayOrigin) -> Decision {
    if origin.contains(url) { return .allow }
    guard !isMainFrame else { return .deny }
    switch url.scheme?.lowercased() {
    case "about", "data": return .allow
    case "blob": return url.absoluteString.lowercased().hasPrefix("blob:\(origin.string)/") ? .allow : .deny
    default: return .deny
    }
  }
}
