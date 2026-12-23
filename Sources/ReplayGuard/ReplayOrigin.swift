import Foundation

/// 手元の配信の origin（`http://127.0.0.1:<port>`）。守りは、ここだけを「内」とみなす。
public struct ReplayOrigin: Sendable, Equatable {
  public let port: UInt16

  public init(port: UInt16) { self.port = port }

  public var string: String { "http://127.0.0.1:\(port)" }

  /// URL が、この origin の http の物か（userinfo つき・別の host・別のポートは違う）。
  public func contains(_ url: URL) -> Bool {
    guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
    return parts.scheme == "http" && parts.host == "127.0.0.1" && parts.port == Int(port) && parts.user == nil && parts.password == nil
  }
}
