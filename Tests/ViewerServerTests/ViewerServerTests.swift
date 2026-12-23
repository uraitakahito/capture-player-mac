import Foundation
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
  let server = try await Fixture().started()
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
  try FileManager.default.removeItem(at: fixture.directory.appendingPathComponent("sw.js"))
  #expect(throws: (any Error).self) { try ViewerServer(viewerDirectory: fixture.directory) }
}

@Test("開いた file は token の path の下でだけ読め、Range に 206 で答える") func servesOpenedFileUnderToken() async throws {
  let fixture = try Fixture()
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
  let server = try await Fixture().started()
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
