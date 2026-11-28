import Foundation
import Testing
@testable import HarmonyDrop

@Suite("HTTP 路由")
struct RouterTests {
    private func makeFixture() throws -> (router: Router, store: SessionStore, directory: URL) {
        let dir = try makeTempDirectory()
        try Data(repeating: 0x42, count: 1000).write(to: dir.appendingPathComponent("a.bin"))
        let store = SessionStore(shareDirectory: dir)
        try store.refreshFiles(force: true)
        return (Router(session: store, uploadDirectory: dir), store, dir)
    }

    private func request(_ raw: String) throws -> HTTPRequest {
        try HTTPRequest.parseHead(Data((raw + "\r\n\r\n").utf8))
    }

    @Test("请求行与请求头解析")
    func parseRequest() throws {
        let parsed = try request("GET /t/abcdefgh/list HTTP/1.1\r\nHost: mac\r\nRange: bytes=0-9\r\nConnection: close")
        #expect(parsed.method == "GET")
        #expect(parsed.path == "/t/abcdefgh/list")
        #expect(parsed.headers["host"] == "mac")
        #expect(parsed.headers["range"] == "bytes=0-9")
        #expect(parsed.keepAlive == false)
        #expect(try request("GET /healthz HTTP/1.1").keepAlive)
    }

    @Test("非法请求行抛错")
    func parseBadRequest() {
        #expect(throws: HTTPParseError.self) {
            try HTTPRequest.parseHead(Data("nonsense\r\n\r\n".utf8))
        }
        #expect(throws: HTTPParseError.self) {
            try HTTPRequest.parseHead(Data("GET /x HTTP/9.9\r\n\r\n".utf8))
        }
    }

    @Test("healthz 不需要 token")
    func healthz() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let response = fixture.router.respond(to: try request("GET /healthz HTTP/1.1"))
        #expect(response.status == 200)
    }

    @Test("token 错误返回 404")
    func wrongToken() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let response = fixture.router.respond(to: try request("GET /t/zzzzzzzz/list HTTP/1.1"))
        #expect(response.status == 404)
    }

    @Test("清单返回 JSON 字段")
    func listJSON() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let token = fixture.store.currentToken()
        let response = fixture.router.respond(to: try request("GET /t/\(token)/list HTTP/1.1"))
        #expect(response.status == 200)
        guard case .data(let body) = response.body else {
            Issue.record("清单应为内存响应")
            return
        }
        let items = try #require(try JSONSerialization.jsonObject(with: body) as? [[String: Any]])
        #expect(items.count == 1)
        #expect(items[0]["name"] as? String == "a.bin")
        #expect(items[0]["size"] as? Int64 == 1000)
        #expect(items[0]["kind"] as? String == "bin")
        #expect(items[0]["id"] != nil)
    }

    @Test("Range 下载返回 206 与 Content-Range")
    func rangeDownload() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let token = fixture.store.currentToken()
        let id = try #require(fixture.store.filesSnapshot().first?.id)
        let response = fixture.router.respond(to: try request("GET /t/\(token)/f/\(id) HTTP/1.1\r\nRange: bytes=10-19"))
        #expect(response.status == 206)
        #expect(response.headers.contains { $0.0 == "Content-Range" && $0.1 == "bytes 10-19/1000" })
        #expect(response.headers.contains { $0.0 == "Content-Length" && $0.1 == "10" })
        if case .file(let file) = response.body {
            #expect(file.offset == 10)
            #expect(file.length == 10)
        } else {
            Issue.record("应返回文件流")
        }
    }

    @Test("If-Range 命中走 206，不命中整份重发")
    func ifRange() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let token = fixture.store.currentToken()
        let id = try #require(fixture.store.filesSnapshot().first?.id)

        let probe = fixture.router.respond(to: try request("GET /t/\(token)/f/\(id) HTTP/1.1"))
        let etag = try #require(probe.headers.first { $0.0 == "ETag" }?.1)
        #expect(probe.headers.contains { $0.0 == "Accept-Ranges" && $0.1 == "bytes" })
        #expect(probe.headers.contains { $0.0 == "Last-Modified" })

        let hit = fixture.router.respond(
            to: try request("GET /t/\(token)/f/\(id) HTTP/1.1\r\nRange: bytes=10-19\r\nIf-Range: \(etag)")
        )
        #expect(hit.status == 206)

        let miss = fixture.router.respond(
            to: try request("GET /t/\(token)/f/\(id) HTTP/1.1\r\nRange: bytes=10-19\r\nIf-Range: \"stale-etag\"")
        )
        #expect(miss.status == 200)
        #expect(miss.headers.contains { $0.0 == "Content-Length" && $0.1 == "1000" })
        if case .file(let file) = miss.body {
            #expect(file.offset == 0)
            #expect(file.length == 1000)
        } else {
            Issue.record("应整份返回文件流")
        }
    }

    @Test("status 返回每个文件的传输状态")
    func statusJSON() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let token = fixture.store.currentToken()
        let id = try #require(fixture.store.filesSnapshot().first?.id)
        let begin = fixture.store.beginTransfer(
            direction: .download, fileName: "a.bin", byteCount: 1000, fileID: id
        )
        fixture.store.updateTransferProgress(id: begin, sent: 250)

        let response = fixture.router.respond(to: try request("GET /t/\(token)/status HTTP/1.1"))
        #expect(response.status == 200)
        #expect(response.headers.contains { $0.0 == "Content-Type" && $0.1.contains("application/json") })
        guard case .data(let body) = response.body else {
            Issue.record("status 应为内存响应")
            return
        }
        let payload = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let transfers = try #require(payload["transfers"] as? [[String: Any]])
        let item = try #require(transfers.first { $0["file"] as? String == id })
        #expect(item["status"] as? String == "running")
        #expect(item["sent"] as? Int64 == 250)
        #expect(item["total"] as? Int64 == 1000)
        #expect(item["name"] as? String == "a.bin")
        #expect(item["bundle"] as? Bool == false)
    }

    @Test("越界 Range 返回 416")
    func rangeUnsatisfiable() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let token = fixture.store.currentToken()
        let id = try #require(fixture.store.filesSnapshot().first?.id)
        let response = fixture.router.respond(to: try request("GET /t/\(token)/f/\(id) HTTP/1.1\r\nRange: bytes=5000-6000"))
        #expect(response.status == 416)
        #expect(response.headers.contains { $0.0 == "Content-Range" && $0.1 == "bytes */1000" })
    }

    @Test("打包下载返回 ZIP 流")
    func zipDownload() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let token = fixture.store.currentToken()
        let response = fixture.router.respond(to: try request("GET /t/\(token)/all.zip HTTP/1.1"))
        #expect(response.status == 200)
        #expect(response.headers.contains { $0.0 == "Content-Type" && $0.1 == "application/zip" })
        if case .zip(let stream) = response.body {
            #expect(stream.totalSize > 0)
        } else {
            Issue.record("应返回 ZIP 流")
        }
    }

    @Test("首页 HTML 含上传表单与打包按钮")
    func pageHTML() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let token = fixture.store.currentToken()
        let response = fixture.router.respond(to: try request("GET /t/\(token)/ HTTP/1.1"))
        #expect(response.status == 200)
        guard case .data(let body) = response.body else {
            Issue.record("应为 HTML")
            return
        }
        let html = String(decoding: body, as: UTF8.self)
        #expect(html.contains("打包下载全部"))
        #expect(html.contains("上传到 Mac"))
        #expect(html.contains("viewport"))
        #expect(html.contains("a.bin"))
        #expect(html.contains("data-file="))
        #expect(html.contains("fetch('status'"))
    }

    @Test("超过 4GB 时不显示必然失败的打包按钮")
    func zipOverLimit() {
        let files = [
            SharedFile(
                id: "1", name: "a.mp3", relativePath: "185/a.mp3",
                size: 3 * 1024 * 1024 * 1024, kind: "mp3", modified: Date(),
                url: URL(fileURLWithPath: "/tmp/a.mp3")
            ),
            SharedFile(
                id: "2", name: "b.mp3", relativePath: "190/b.mp3",
                size: 2 * 1024 * 1024 * 1024, kind: "mp3", modified: Date(),
                url: URL(fileURLWithPath: "/tmp/b.mp3")
            ),
        ]
        let html = Router.pageHTML(files: files)
        #expect(!html.contains("href=\"all.zip\""))
        #expect(html.contains("超过 4GB"))
        #expect(html.contains("185/a.mp3"))
    }

    @Test("缺少尾斜杠时 302 补斜杠")
    func redirectSlash() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let token = fixture.store.currentToken()
        let response = fixture.router.respond(to: try request("GET /t/\(token) HTTP/1.1"))
        #expect(response.status == 302)
        #expect(response.headers.contains { $0.0 == "Location" && $0.1 == "/t/\(token)/" })
    }

    @Test("非 multipart 上传被拒绝")
    func rejectBadUpload() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let token = fixture.store.currentToken()
        let permission = fixture.router.prepareUpload(
            try request("POST /t/\(token)/up HTTP/1.1\r\nContent-Type: text/plain"),
            contentLength: 10
        )
        guard case .rejected(let response) = permission else {
            Issue.record("应被拒绝")
            return
        }
        #expect(response.status == 400)
    }
}
