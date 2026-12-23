import AppKit
import Foundation
import Network
import PlayerKit
import ReplayGuard
import ViewerServer
import WebKit
import os

/// repo の `Viewer/`（capture-player のビューアの写し）
let viewerDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  .appendingPathComponent("Viewer")

/// 見本の WACZ（`Fixtures/README.md` に出どころ）
func fixture(_ name: String) -> URL {
  Bundle.module.url(forResource: name, withExtension: "wacz", subdirectory: "Fixtures")!
}

/// 試験の窓は画面の外に置く。WebKit はページを「見えていない」と扱い、`requestAnimationFrame` を呼ばない。
/// ビューアは再生の枠を開く前にこれを 2 回待つので、試験の時だけ timer で代える（画面の上では要らない）。
let animationFrameShim = """
  window.requestAnimationFrame = (callback) => setTimeout(() => callback(performance.now()), 16);
  window.cancelAnimationFrame = (id) => clearTimeout(id);
  """

struct Timeout: Error, CustomStringConvertible {
  let description: String
}

/// 画面の外に置いた縁なしの窓。web view を載せて、ページを動かす。
@MainActor
final class Stage {
  let window: NSWindow

  /// - Parameter atCaptureScale: 倍率を 1 と答える窓（`CaptureScaleWindow`）に載せるか
  init(_ view: NSView, size: NSSize = NSSize(width: 1280, height: 900), atCaptureScale: Bool = false) {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let kind: NSWindow.Type = atCaptureScale ? CaptureScaleWindow.self : NSWindow.self
    window = kind.init(
      contentRect: NSRect(origin: NSPoint(x: -30000, y: -30000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.ignoresMouseEvents = true
    view.frame = NSRect(origin: .zero, size: size)
    window.contentView = view
    window.orderFrontRegardless()
  }

  func close() { window.close() }
}

/// ページの中で `body`（async の関数の中身）を繰り返し走らせ、null でない答えが返るまで待つ。
@MainActor
func poll(_ webView: WKWebView, _ body: String, timeout: Duration = .seconds(45)) async throws -> [String: Any] {
  let deadline = ContinuousClock.now + timeout
  var last = "まだ答えが無い"
  while ContinuousClock.now < deadline {
    do {
      if let value = try await webView.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: .page) as? [String: Any] {
        return value
      }
    } catch {
      last = "\(error)"
    }
    try await Task.sleep(for: .milliseconds(250))
  }
  throw Timeout(description: "待ちきれなかった（\(timeout)）: \(last)")
}

/// 守りを掛けた再生のページ 1 つ（手元の配信・守り・画面の外の窓）。
@MainActor
final class GuardedPage {
  let server: ViewerServer
  let replay: ReplayView
  let stage: Stage
  var refused: [URL] = []
  /// 人が押したリンクとして断った物
  var refusedByUser: [URL] = []

  init(viewer: URL = viewerDirectory, size: NSSize = NSSize(width: 1280, height: 900), atCaptureScale: Bool = false) async throws {
    server = try ViewerServer(viewerDirectory: viewer)
    try await server.start()
    let guarded = try await GuardedConfiguration.make(origin: ReplayOrigin(port: server.port))
    guarded.configuration.userContentController.addUserScript(
      WKUserScript(source: animationFrameShim, injectionTime: .atDocumentStart, forMainFrameOnly: false))
    replay = ReplayView(guarded: guarded)
    stage = Stage(replay.webView, size: size, atCaptureScale: atCaptureScale)
    replay.onRefused = { [weak self] url, byUser in
      self?.refused.append(url)
      if byUser { self?.refusedByUser.append(url) }
    }
  }

  func close() {
    stage.close()
    server.stop()
  }
}

/// 「外」の代わり。手元の loopback で待ち、届いた TCP の要求（1 行目）と UDP の包みを数える。
/// 守りの試験は、ここに 1 本も届かない事を見る（守りなしの対照では届く事も見る）。
final class Outside: Sendable {
  private let tcp: NWListener
  private let udp: NWListener
  private let queue = DispatchQueue(label: "Outside")
  private let seen = OSAllocatedUnfairLock(initialState: (requests: [String](), datagrams: 0))

  init() throws {
    let tcpParameters = NWParameters.tcp
    tcpParameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
    tcp = try NWListener(using: tcpParameters)
    let udpParameters = NWParameters.udp
    udpParameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
    udp = try NWListener(using: udpParameters)
  }

  var requests: [String] { seen.withLock { $0.requests } }
  var datagrams: Int { seen.withLock { $0.datagrams } }
  var port: UInt16 { tcp.port?.rawValue ?? 0 }
  var udpPort: UInt16 { udp.port?.rawValue ?? 0 }

  func start() async throws {
    tcp.newConnectionHandler = { [seen, queue] connection in
      connection.start(queue: queue)
      connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
        let line = String(decoding: data ?? Data(), as: UTF8.self).components(separatedBy: "\r\n")[0]
        seen.withLock { $0.requests.append(line) }
        let answer = "HTTP/1.1 404 Not Found\r\nAccess-Control-Allow-Origin: *\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(answer.utf8), completion: .contentProcessed { _ in connection.cancel() })
      }
    }
    udp.newConnectionHandler = { [seen, queue] connection in
      connection.start(queue: queue)
      connection.receiveMessage { _, _, _, _ in
        seen.withLock { $0.datagrams += 1 }
        connection.cancel()
      }
    }
    for listener in [tcp, udp] {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
        let resumed = OSAllocatedUnfairLock(initialState: false)
        listener.stateUpdateHandler = { state in
          let outcome: Result<Void, any Error>
          switch state {
          case .ready: outcome = .success(())
          case .failed(let error): outcome = .failure(error)
          default: return
          }
          guard
            resumed.withLock({ done in
              defer { done = true }
              return !done
            })
          else { return }
          continuation.resume(with: outcome)
        }
        listener.start(queue: queue)
      }
    }
  }

  func stop() {
    tcp.cancel()
    udp.cancel()
  }
}

/// ビューアの代わりに、試しのページ（index.html）と service worker（sw.js）を置いた置き場を作る。
func temporaryViewer(index: String, serviceWorker: String) throws -> URL {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent("guard-pages-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  for name in ["ui.js", "__version", "SOURCE.txt", "LICENSE"] { try Data().write(to: directory.appendingPathComponent(name)) }
  try Data(index.utf8).write(to: directory.appendingPathComponent("index.html"))
  try Data(serviceWorker.utf8).write(to: directory.appendingPathComponent("sw.js"))
  return directory
}
