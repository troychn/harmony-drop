import Foundation
import Testing
@testable import HarmonyDrop

@Suite("会话与 token")
struct SessionTests {
    @Test("token 长度为 8 且字符集安全")
    func tokenShape() {
        let allowed = Set("abcdefghjkmnpqrstuvwxyz23456789")
        let forbidden = Set("ilo01")
        for _ in 0..<300 {
            let token = TokenGenerator.make()
            #expect(token.count == 8)
            #expect(token.allSatisfy { allowed.contains($0) })
            #expect(token.allSatisfy { !forbidden.contains($0) })
        }
    }

    @Test("token 随机性：200 次不重复")
    func tokenUnique() {
        var seen = Set<String>()
        for _ in 0..<200 {
            seen.insert(TokenGenerator.make())
        }
        #expect(seen.count == 200)
    }

    @Test("30 分钟无访问自动换新 token")
    func expiry() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = ClockBox()
        let store = SessionStore(shareDirectory: dir, clock: { clock.now })
        let old = store.currentToken()
        #expect(store.authorize(old))
        clock.now = clock.now.addingTimeInterval(SessionStore.ttl + 1)
        #expect(store.authorize(old) == false)
        let fresh = store.currentToken()
        #expect(fresh != old)
        #expect(store.authorize(fresh))
    }

    @Test("错误 token 被拒绝")
    func wrongToken() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SessionStore(shareDirectory: dir)
        #expect(store.authorize("zzzzzzzz") == false)
        #expect(store.snapshot().accessCount == 0)
    }

    @Test("传输记录最多 10 条且新的在前")
    func transfers() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SessionStore(shareDirectory: dir)
        for index in 0..<12 {
            store.recordTransfer(direction: .download, fileName: "f\(index)", byteCount: Int64(index))
        }
        let recent = store.recentTransfers()
        #expect(recent.count == 10)
        #expect(recent.first?.fileName == "f11")
        #expect(recent.last?.fileName == "f2")
    }

    @Test("扫描过滤隐藏文件、按名称排序、id 稳定")
    func scan() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data([0x1]).write(to: dir.appendingPathComponent("b.mp3"))
        try Data([0x1]).write(to: dir.appendingPathComponent("a.mp3"))
        try Data([0x1]).write(to: dir.appendingPathComponent(".hidden"))
        let files = try SessionStore.scan(directory: dir)
        #expect(files.map(\.name) == ["a.mp3", "b.mp3"])
        #expect(files[0].id == SessionStore.fileID(for: "a.mp3"))
        #expect(files.allSatisfy { $0.size == 1 })
    }
}
