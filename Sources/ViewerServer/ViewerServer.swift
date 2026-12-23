// 手元の配信。127.0.0.1 の空いたポートだけで待つ、GET と HEAD だけの HTTP/1.1 の server。
//
// 返す物は 2 種類だけ:
// - ビューアの file（capture-player の build の写し。path は決め打ち。起こす時に全部を読んで持つ）
// - 開いた file（WACZ）。起こすたびに作る、推し量れない token の path の下でだけ・Range つき
//
// WKWebView の service worker は、独自の scheme では登録できず、loopback の http なら登録できる
//（macOS 27.3 で確かめた）ので、capture-player のビューアを動かすには、この server が要る。
//
// 守り: 待つのは loopback だけ。Host が自分でない要求は断る（名前の付け替えで、ほかのページから読ませない）。
// 同じ Mac のほかの process からは届くので、開いた file は token を知らなければ読めない path に置く。
import Foundation
import Network
import os

public final class ViewerServer: Sendable {
  /// ビューアの file。ここに無い path は返さない。
  static let viewerFiles: [(path: String, file: String, type: String)] = [
    ("/", "index.html", "text/html; charset=utf-8"),
    ("/index.html", "index.html", "text/html; charset=utf-8"),
    ("/ui.js", "ui.js", "text/javascript; charset=utf-8"),
    ("/sw.js", "sw.js", "text/javascript; charset=utf-8"),
    ("/__version", "__version", "application/json"),
    ("/SOURCE.txt", "SOURCE.txt", "text/plain; charset=utf-8"),
    ("/LICENSE", "LICENSE", "text/plain; charset=utf-8"),
  ]

  private struct State {
    var port: UInt16 = 0
    var started = false
    var opened: [String: URL] = [:]
    var connections: [ObjectIdentifier: NWConnection] = [:]
  }

  /// 要求の見出しの上限。越えたら 431 を返して閉じる。
  static let headLimit = 64 * 1024

  private let listener: NWListener
  private let queue = DispatchQueue(label: "ViewerServer")
  private let statics: [String: (body: Data, type: String)]
  private let state = OSAllocatedUnfairLock(initialState: State())

  /// ビューアの file を全部読む。足りない物があれば起きない（ページが出ないまま黙って起きるより早く分かる）。
  public init(viewerDirectory: URL) throws {
    var statics: [String: (body: Data, type: String)] = [:]
    for entry in Self.viewerFiles {
      statics[entry.path] = (try Data(contentsOf: viewerDirectory.appendingPathComponent(entry.file)), entry.type)
    }
    self.statics = statics
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
    listener = try NWListener(using: parameters)
  }

  /// 待ち始めてからの、決まったポート。
  public var port: UInt16 { state.withLock { $0.port } }

  /// ページの origin（`http://127.0.0.1:<port>`）。
  public var origin: String { "http://127.0.0.1:\(port)" }

  /// 待ち始め、決まったポートを返す。呼べるのは 1 度だけ（止めた後の起こし直しもできない）。
  /// 待ち受けが始められない時（`.failed`・`.waiting`）は、止めて投げる。
  @discardableResult
  public func start() async throws -> UInt16 {
    guard
      state.withLock({ state in
        defer { state.started = true }
        return !state.started
      })
    else {
      throw ViewerServerError.alreadyStarted
    }
    let resumed = OSAllocatedUnfairLock(initialState: false)
    listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
    return try await withCheckedThrowingContinuation { continuation in
      listener.stateUpdateHandler = { [weak listener, state] update in
        let outcome: Result<UInt16, any Error>
        switch update {
        case .ready: outcome = .success(listener?.port?.rawValue ?? 0)
        case .failed(let error), .waiting(let error):
          listener?.cancel()
          outcome = .failure(error)
        case .cancelled: outcome = .failure(CancellationError())
        default: return
        }
        // 答えるのは 1 度だけ（止めれば、ready の後にも cancelled が来る）
        guard
          resumed.withLock({ done in
            defer { done = true }
            return !done
          })
        else { return }
        if case .success(let port) = outcome { state.withLock { $0.port = port } }
        continuation.resume(with: outcome)
      }
      listener.start(queue: queue)
    }
  }

  /// 待つのをやめ、開いている繋がりもみな閉じる。
  public func stop() {
    listener.cancel()
    let open = state.withLock { state in
      defer { state.connections = [:] }
      return Array(state.connections.values)
    }
    for connection in open { connection.cancel() }
  }

  /// 手元の file を、推し量れない token の path の下に載せる。返すのは配る path（`/local/<token>/<名前>`）。
  public func open(_ file: URL) -> String {
    var bytes = [UInt8](repeating: 0, count: 16)
    precondition(SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess)
    let token = bytes.map { String(format: "%02x", $0) }.joined()
    state.withLock { $0.opened[token] = file }
    let name = file.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "file"
    return "/local/\(token)/\(name)"
  }

  /// 載せた file を下ろす（窓を閉じた時）。この後の新しい要求には 404 を返す。
  /// 送っている途中の答えは送り切る（繋がりごと閉じるのは `stop()`）。
  public func close(path: String) {
    let segments = path.split(separator: "/")
    guard segments.count == 3, segments[0] == "local" else { return }
    _ = state.withLock { $0.opened.removeValue(forKey: String(segments[1])) }
  }

  // MARK: - 繋がり 1 本

  private func accept(_ connection: NWConnection) {
    let id = ObjectIdentifier(connection)
    state.withLock { $0.connections[id] = connection }
    connection.stateUpdateHandler = { [state] update in
      switch update {
      case .cancelled, .failed: state.withLock { $0.connections[id] = nil }
      default: break
      }
    }
    connection.start(queue: queue)
    read(connection, buffered: Data())
  }

  /// 要求の見出しの終わり（空の行）まで読み、答えて、同じ繋がりの次の要求を待つ。
  private func read(_ connection: NWConnection, buffered: Data) {
    if let end = buffered.range(of: Data("\r\n\r\n".utf8)), end.lowerBound <= Self.headLimit {
      let head = String(decoding: buffered[..<end.lowerBound], as: UTF8.self)
      let rest = Data(buffered[end.upperBound...])
      let (response, isHead) = respond(to: head)
      send(response, withoutBody: isHead, on: connection) { [weak self] in self?.read(connection, buffered: rest) }
      return
    }
    guard buffered.count <= Self.headLimit else {
      return send(.refusal("431 Request Header Fields Too Large", "request header too large"), withoutBody: false, on: connection) {}
    }
    connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, _, error in
      guard let self, error == nil, let data, !data.isEmpty else { return connection.cancel() }
      self.read(connection, buffered: buffered + data)
    }
  }

  // MARK: - 答えを決める

  struct Response {
    enum Body {
      case none
      case data(Data)
      /// file の `offset` から `length` バイト
      case file(FileHandle, offset: UInt64, length: Int)
    }
    var status: String
    var headers: [(String, String)]
    var body: Body = .none
    /// 送った後に、繋がりを閉じる
    var closes = false

    static func plain(_ status: String, _ text: String) -> Response {
      Response(status: status, headers: [("Content-Type", "text/plain"), ("Content-Length", String(text.utf8.count))], body: .data(Data(text.utf8)))
    }

    /// 断る答え。要求の残り（本文など）をどこまで読めばよいかが分からないので、送った後に繋がりを閉じる。
    /// 閉じないと、残りを次の要求の頭として読み、答えの境がずれる。
    static func refusal(_ status: String, _ text: String, headers: [(String, String)] = []) -> Response {
      var response = plain(status, text)
      response.headers += headers
      response.closes = true
      return response
    }
  }

  /// 要求の見出しから、答えと、HEAD への答えか（本文を送らない）を決める。
  func respond(to head: String) -> (response: Response, isHead: Bool) {
    let lines = head.components(separatedBy: "\r\n")
    let requestLine = lines[0].split(separator: " ")
    var headers: [String: String] = [:]
    for line in lines.dropFirst() {
      guard let colon = line.firstIndex(of: ":") else { continue }
      headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
    }
    guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1.") else { return (.refusal("400 Bad Request", "bad request"), false) }
    let method = String(requestLine[0])
    let isHead = method == "HEAD"
    guard headers["host"] == "127.0.0.1:\(port)" else { return (.refusal("403 Forbidden", "forbidden host"), isHead) }
    guard method == "GET" || isHead else {
      return (.refusal("405 Method Not Allowed", "method not allowed", headers: [("Allow", "GET, HEAD")]), false)
    }
    // GET・HEAD に本文は要らない。在れば、境が分からなくなる前に断る
    guard (headers["content-length"] ?? "0") == "0", headers["transfer-encoding"] == nil else {
      return (.refusal("400 Bad Request", "request body not accepted"), isHead)
    }
    let path = String(requestLine[1].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[0])

    if let found = statics[path] {
      // sw.js はページを開くたびに取り直される。手元なので、いつも中身を返す
      return (
        Response(
          status: "200 OK",
          headers: [("Content-Type", found.type), ("Content-Length", String(found.body.count)), ("Cache-Control", "no-cache")],
          body: .data(found.body)), isHead
      )
    }

    let segments = path.split(separator: "/")
    // 大きさは、開いた handle から取る（symlink を辿り、読む物と同じ file の大きさになる）
    guard segments.count == 3, segments[0] == "local",
      let file = state.withLock({ $0.opened[String(segments[1])] }),
      let handle = try? FileHandle(forReadingFrom: file)
    else { return (.plain("404 Not Found", "not found"), isHead) }
    guard let size = (try? handle.seekToEnd()).map({ Int($0) }) else {
      try? handle.close()
      return (.plain("404 Not Found", "not found"), isHead)
    }

    var first = 0
    var last = size - 1
    var status = "200 OK"
    var responseHeaders = [("Content-Type", "application/wacz+zip"), ("Accept-Ranges", "bytes"), ("Cache-Control", "no-store")]
    if let range = headers["range"] {
      guard let parsed = Self.byteRange(range, size: size) else {
        try? handle.close()
        return (Response(status: "416 Range Not Satisfiable", headers: [("Content-Range", "bytes */\(size)"), ("Content-Length", "0")]), isHead)
      }
      (first, last) = parsed
      status = "206 Partial Content"
      responseHeaders.append(("Content-Range", "bytes \(first)-\(last)/\(size)"))
    }
    let length = max(last - first + 1, 0)
    responseHeaders.append(("Content-Length", String(length)))
    guard !isHead, length > 0 else {
      try? handle.close()
      return (Response(status: status, headers: responseHeaders), isHead)
    }
    return (Response(status: status, headers: responseHeaders, body: .file(handle, offset: UInt64(first), length: length)), isHead)
  }

  /// `Range: bytes=a-b`・`bytes=a-`・`bytes=-n`（末尾から n バイト）を、file の中の最初と最後の位置にする。
  /// 範囲が 1 つでない・file の外なら nil。
  static func byteRange(_ header: String, size: Int) -> (first: Int, last: Int)? {
    guard header.hasPrefix("bytes="), !header.contains(","), size > 0 else { return nil }
    let parts = header.dropFirst(6).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
    guard parts.count == 2 else { return nil }
    if parts[0].isEmpty {
      guard let count = Int(parts[1]), count > 0 else { return nil }
      return (max(0, size - count), size - 1)
    }
    guard let first = Int(parts[0]), first < size else { return nil }
    if parts[1].isEmpty { return (first, size - 1) }
    guard let last = Int(parts[1]), last >= first else { return nil }
    return (first, min(last, size - 1))
  }

  // MARK: - 送る

  /// - Parameter withoutBody: HEAD への答え。見出し（Content-Length も）はそのまま、本文だけ送らない。
  private func send(_ response: Response, withoutBody: Bool, on connection: NWConnection, then next: @escaping @Sendable () -> Void) {
    var text = "HTTP/1.1 \(response.status)\r\n"
    for (name, value) in response.headers { text += "\(name): \(value)\r\n" }
    text += "Connection: \(response.closes ? "close" : "keep-alive")\r\n\r\n"
    var first = Data(text.utf8)
    let closes = response.closes
    let finish: @Sendable ((any Error)?) -> Void = { error in error == nil && !closes ? next() : connection.cancel() }
    switch response.body {
    case .none:
      connection.send(content: first, completion: .contentProcessed(finish))
    case .data(let body):
      if !withoutBody { first.append(body) }
      connection.send(content: first, completion: .contentProcessed(finish))
    case .file(let handle, let offset, let length):
      connection.send(
        content: first,
        completion: .contentProcessed { [weak self] error in
          guard let self, error == nil, (try? handle.seek(toOffset: offset)) != nil else {
            try? handle.close()
            return connection.cancel()
          }
          self.pump(handle, remaining: length, on: connection, then: next)
        })
    }
  }

  /// 大きな file を memory に載せない: 1 MiB ずつ読んで送る。
  private func pump(_ handle: FileHandle, remaining: Int, on connection: NWConnection, then next: @escaping @Sendable () -> Void) {
    guard remaining > 0 else {
      try? handle.close()
      return next()
    }
    guard let chunk = try? handle.read(upToCount: min(remaining, 1 << 20)), !chunk.isEmpty else {
      try? handle.close()
      return connection.cancel()
    }
    connection.send(
      content: chunk,
      completion: .contentProcessed { [weak self] error in
        guard let self, error == nil else {
          try? handle.close()
          return connection.cancel()
        }
        self.pump(handle, remaining: remaining - chunk.count, on: connection, then: next)
      })
  }
}

public enum ViewerServerError: Error {
  /// `start()` を 2 度呼んだ
  case alreadyStarted
}
