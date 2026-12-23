import Foundation
import Network
import Testing

@testable import ViewerServer

/// 試験の置き場: ビューアの file の代わり（中身は名前）と、中身の分かる「WACZ」1 つ（1,000 バイト）
struct Fixture {
  let directory: URL
  let wacz: URL

  init() throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("viewer-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    for name in Set(ViewerServer.viewerFiles.map(\.file)) {
      try Data("<\(name)>".utf8).write(to: directory.appendingPathComponent(name))
    }
    wacz = directory.appendingPathComponent("sample 見本.wacz")
    try Data((0..<1000).map { UInt8($0 % 251) }).write(to: wacz)
  }

  func started() async throws -> ViewerServer {
    let server = try ViewerServer(viewerDirectory: directory)
    try await server.start()
    return server
  }

  /// 試験の後で、仮の置き場を消す
  func remove() { try? FileManager.default.removeItem(at: directory) }
}

/// 生の繋がり 1 本。同じ繋がりに要求を続けて送り、答えの境がずれていないかを見る（URLSession は繋がりを選べない）。
actor RawClient {
  private let connection: NWConnection
  private var buffer = Data()

  init(port: UInt16) {
    connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
    connection.start(queue: .global())
  }

  func send(_ text: String) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
      connection.send(
        content: Data(text.utf8),
        completion: .contentProcessed { error in
          if let error { continuation.resume(throwing: error) } else { continuation.resume() }
        })
    }
  }

  private enum Received {
    case data
    case closed
    case timedOut
  }

  /// 次の塊を buffer に足す。相手が閉じたか、`limit` の内に何も来なかったかも分ける。
  /// 待ちに時限が無いと、相手が閉じるはずの所で閉じなかった時に、試験が赤くならずに止まる。
  private func receive(within limit: Duration = .seconds(3)) async -> Received {
    let connection = connection
    let outcome: (Received, Data?) = await withTaskGroup(of: (Received, Data?).self) { group in
      group.addTask {
        let data: Data? = await withCheckedContinuation { continuation in
          connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, _, _ in continuation.resume(returning: data) }
        }
        if let data, !data.isEmpty { return (.data, data) }
        return (.closed, nil)
      }
      group.addTask {
        do { try await Task.sleep(for: limit) } catch { return (.closed, nil) }
        return (.timedOut, nil)
      }
      let first = await group.next()!
      // 時限が先に来た時は、答えを決めた後で、待っている受け取りを終わらせる。
      // 時限の側で先に切ると、切られた受け取りが「相手が閉じた」と先に答えて、閉じない server を見逃しうる
      if first.0 == .timedOut { connection.cancel() }
      group.cancelAll()
      return first
    }
    if let data = outcome.1 { buffer.append(data) }
    return outcome.0
  }

  /// 答え 1 つを読む（見出しと、Content-Length の分の本文。`withoutBody` は HEAD への答え）。相手が閉じたか、来なければ nil
  func response(withoutBody: Bool = false) async -> (status: Int, headers: [String: String], body: Data)? {
    let separator = Data("\r\n\r\n".utf8)
    while buffer.range(of: separator) == nil { guard await receive() == .data else { return nil } }
    let end = buffer.range(of: separator)!
    let lines = String(decoding: buffer[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
    var headers: [String: String] = [:]
    for line in lines.dropFirst() {
      let parts = line.split(separator: ":", maxSplits: 1)
      if parts.count == 2 { headers[parts[0].lowercased()] = parts[1].trimmingCharacters(in: .whitespaces) }
    }
    buffer = Data(buffer[end.upperBound...])
    let length = withoutBody ? 0 : Int(headers["content-length"] ?? "0") ?? 0
    while buffer.count < length { guard await receive() == .data else { return nil } }
    let body = Data(buffer.prefix(length))
    buffer = Data(buffer.dropFirst(length))
    return (Int(lines[0].split(separator: " ").dropFirst().first ?? "") ?? 0, headers, body)
  }

  /// 相手が繋がりを閉じたか。余りの字が届いた時と、時限の内に閉じなかった時は false
  func closedByPeer() async -> Bool { await receive() == .closed }

  func close() { connection.cancel() }
}

func request(_ server: ViewerServer, _ path: String, method: String = "GET", headers: [String: String] = [:]) async throws
  -> (response: HTTPURLResponse, body: Data)
{
  var request = URLRequest(url: URL(string: server.origin + path)!)
  request.httpMethod = method
  for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
  let (body, response) = try await URLSession(configuration: .ephemeral).data(for: request)
  return (response as! HTTPURLResponse, body)
}

@Test("ビューアの file を型つきで返し、ほかの path は 404") func servesViewerFiles() async throws {
  let fixture = try Fixture()
  defer { fixture.remove() }
  let server = try await fixture.started()
  defer { server.stop() }
  let script = try await request(server, "/sw.js?injectScripts=x")
  #expect(script.response.statusCode == 200)
  #expect(script.response.value(forHTTPHeaderField: "Content-Type") == "text/javascript; charset=utf-8")
  #expect(String(decoding: script.body, as: UTF8.self) == "<sw.js>")
  #expect(String(decoding: try await request(server, "/").body, as: UTF8.self) == "<index.html>")
  // service worker が答える path（/w/…）と、置き場の外は返さない
  #expect(try await request(server, "/w/anything").response.statusCode == 404)
  #expect(try await request(server, "/../etc/passwd").response.statusCode == 404)
  #expect(try await request(server, "/sample%20%E8%A6%8B%E6%9C%AC.wacz").response.statusCode == 404)
}

@Test("ビューアの file が足りなければ起きない") func refusesToStartWithoutViewerFiles() throws {
  let fixture = try Fixture()
  defer { fixture.remove() }
  try FileManager.default.removeItem(at: fixture.directory.appendingPathComponent("sw.js"))
  #expect(throws: (any Error).self) { try ViewerServer(viewerDirectory: fixture.directory) }
}

@Test("開いた file は token の path の下でだけ読め、Range に 206 で答える") func servesOpenedFileUnderToken() async throws {
  let fixture = try Fixture()
  defer { fixture.remove() }
  let server = try await fixture.started()
  defer { server.stop() }
  let path = server.open(fixture.wacz)
  #expect(path.hasPrefix("/local/"))

  let whole = try await request(server, path)
  #expect(whole.response.statusCode == 200)
  #expect(whole.body.count == 1000)

  let part = try await request(server, path, headers: ["Range": "bytes=10-19"])
  #expect(part.response.statusCode == 206)
  #expect(part.response.value(forHTTPHeaderField: "Content-Range") == "bytes 10-19/1000")
  #expect(Array(part.body) == (10..<20).map { UInt8($0) })

  let tail = try await request(server, path, headers: ["Range": "bytes=-4"])
  #expect(tail.response.statusCode == 206)
  #expect(Array(tail.body) == [996, 997, 998, 999].map { UInt8($0 % 251) })

  let head = try await request(server, path, method: "HEAD", headers: ["Range": "bytes=0-"])
  #expect(head.response.statusCode == 206)
  #expect(head.response.value(forHTTPHeaderField: "Content-Range") == "bytes 0-999/1000")
  #expect(head.body.isEmpty)

  #expect(try await request(server, path, headers: ["Range": "bytes=1000-"]).response.statusCode == 416)

  // token を知らなければ読めない。別の token は別の file
  #expect(try await request(server, "/local/0000/sample.wacz").response.statusCode == 404)
  #expect(server.open(fixture.wacz) != path)

  // 下ろした後は読めない
  server.close(path: path)
  #expect(try await request(server, path).response.statusCode == 404)
}

@Test("大きな file を 1 MiB をまたいで欠けずに返す") func streamsLargeFile() async throws {
  let fixture = try Fixture()
  defer { fixture.remove() }
  let big = fixture.directory.appendingPathComponent("big.wacz")
  let bytes = Data((0..<(3 * 1024 * 1024 + 17)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
  try bytes.write(to: big)
  let server = try await fixture.started()
  defer { server.stop() }
  let path = server.open(big)
  #expect(try await request(server, path).body == bytes)
  let part = try await request(server, path, headers: ["Range": "bytes=1048570-2097160"])
  #expect(part.body == bytes.subdata(in: 1_048_570..<2_097_161))
}

@Test("Host が自分でない要求と、GET・HEAD のほかは断る") func refusesForeignHostAndOtherMethods() async throws {
  let fixture = try Fixture()
  defer { fixture.remove() }
  let server = try await fixture.started()
  defer { server.stop() }
  #expect(try await request(server, "/", headers: ["Host": "evil.example.invalid"]).response.statusCode == 403)
  #expect(try await request(server, "/", headers: ["Host": "localhost:\(server.port)"]).response.statusCode == 403)
  #expect(try await request(server, "/", method: "POST").response.statusCode == 405)
}

@Test(
  "Range の読み方",
  arguments: [
    ("bytes=0-0", 0, 0), ("bytes=5-", 5, 999), ("bytes=990-2000", 990, 999), ("bytes=-1", 999, 999), ("bytes=-5000", 0, 999),
  ])
func parsesByteRange(header: String, first: Int, last: Int) {
  let range = ViewerServer.byteRange(header, size: 1000)
  #expect(range?.first == first)
  #expect(range?.last == last)
}

@Test("読めない Range は nil", arguments: ["bytes=1000-", "bytes=5-4", "bytes=-0", "bytes=a-b", "bytes=0-1,5-6", "items=0-1", "bytes=-"])
func rejectsUnreadableRange(header: String) {
  #expect(ViewerServer.byteRange(header, size: 1000) == nil)
}

@Test("HEAD への誤りの答えに本文を付けず、同じ繋がりの次の答えがずれない") func headErrorsCarryNoBody() async throws {
  let fixture = try Fixture()
  defer { fixture.remove() }
  let server = try await fixture.started()
  defer { server.stop() }
  let client = RawClient(port: server.port)
  defer { Task { await client.close() } }
  let host = "Host: 127.0.0.1:\(server.port)\r\n\r\n"

  // 無い path への HEAD（404）の後に、同じ繋がりで GET
  try await client.send("HEAD /local/0000/gone.wacz HTTP/1.1\r\n" + host)
  let missing = try #require(await client.response(withoutBody: true))
  #expect(missing.status == 404)
  #expect(missing.headers["content-length"] == "9")
  try await client.send("GET /sw.js HTTP/1.1\r\n" + host)
  let script = try #require(await client.response())
  #expect(script.status == 200)
  #expect(String(decoding: script.body, as: UTF8.self) == "<sw.js>")

  // 成功の HEAD も、本文なしで Content-Length だけ
  try await client.send("HEAD /ui.js HTTP/1.1\r\n" + host)
  let head = try #require(await client.response(withoutBody: true))
  #expect(head.status == 200)
  #expect(head.headers["content-length"] == "7")
  try await client.send("GET / HTTP/1.1\r\n" + host)
  #expect(String(decoding: try #require(await client.response()).body, as: UTF8.self) == "<index.html>")
}

@Test("断る答え（405・403・400）の後は繋がりを閉じ、要求の本文を次の要求として読まない") func refusalsCloseTheConnection() async throws {
  let fixture = try Fixture()
  defer { fixture.remove() }
  let server = try await fixture.started()
  defer { server.stop() }
  let host = "Host: 127.0.0.1:\(server.port)\r\n"

  // POST の本文と、続けて送った GET を、1 つの要求として読まない
  let poster = RawClient(port: server.port)
  try await poster.send("POST / HTTP/1.1\r\n\(host)Content-Length: 5\r\n\r\nhelloGET /sw.js HTTP/1.1\r\n\(host)\r\n")
  let refused = try #require(await poster.response())
  #expect(refused.status == 405)
  #expect(refused.headers["connection"] == "close")
  #expect(refused.headers["allow"] == "GET, HEAD")
  #expect(await poster.closedByPeer())

  for (request, status) in [
    ("GET / HTTP/1.1\r\nHost: evil.example.invalid\r\n\r\n", 403),
    ("nonsense\r\n\r\n", 400),
    ("GET / HTTP/1.1\r\n\(host)Content-Length: 3\r\n\r\nabc", 400),
  ] {
    let client = RawClient(port: server.port)
    try await client.send(request)
    let answer = try #require(await client.response())
    #expect(answer.status == status)
    #expect(answer.headers["connection"] == "close")
    #expect(await client.closedByPeer())
  }
}

@Test("見出しが 64 KiB を越える要求は 431 で断って閉じる") func refusesOversizedHead() async throws {
  let fixture = try Fixture()
  defer { fixture.remove() }
  let server = try await fixture.started()
  defer { server.stop() }
  let client = RawClient(port: server.port)
  let padding = String(repeating: "a", count: ViewerServer.headLimit + 100)
  try await client.send("GET / HTTP/1.1\r\nHost: 127.0.0.1:\(server.port)\r\nX-Padding: \(padding)\r\n\r\n")
  let answer = try #require(await client.response())
  #expect(answer.status == 431)
  #expect(await client.closedByPeer())

  // 上限の内なら通る
  let fits = RawClient(port: server.port)
  defer { Task { await fits.close() } }
  let small = String(repeating: "a", count: ViewerServer.headLimit - 200)
  try await fits.send("GET / HTTP/1.1\r\nHost: 127.0.0.1:\(server.port)\r\nX-Padding: \(small)\r\n\r\n")
  #expect(try #require(await fits.response()).status == 200)
}

@Test("symlink で開いた file も、指す先の大きさで返す") func servesSymlinkedFile() async throws {
  let fixture = try Fixture()
  defer { fixture.remove() }
  let link = fixture.directory.appendingPathComponent("link.wacz")
  try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fixture.wacz)
  let server = try await fixture.started()
  defer { server.stop() }
  let path = server.open(link)
  let whole = try await request(server, path)
  #expect(whole.response.statusCode == 200)
  #expect(whole.body.count == 1000)
  let head = try await request(server, path, method: "HEAD")
  #expect(head.response.value(forHTTPHeaderField: "Content-Length") == "1000")
  #expect(try await request(server, path, headers: ["Range": "bytes=990-"]).body.count == 10)
}

@Test("止めると、開いている繋がりも閉じる。起こせるのは 1 度だけ") func stopClosesConnections() async throws {
  let fixture = try Fixture()
  defer { fixture.remove() }
  let server = try await fixture.started()
  let client = RawClient(port: server.port)
  try await client.send("GET / HTTP/1.1\r\nHost: 127.0.0.1:\(server.port)\r\n\r\n")
  #expect(try #require(await client.response()).status == 200)
  await #expect(throws: ViewerServerError.self) { try await server.start() }
  server.stop()
  #expect(await client.closedByPeer())
}
