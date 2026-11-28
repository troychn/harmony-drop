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

    @Test("手机请求后 15 秒内为活跃，之后恢复等待")
    func clientActivity() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = ClockBox()
        let store = SessionStore(shareDirectory: dir, clock: { clock.now })
        let token = store.currentToken()

        #expect(store.clientIsActive() == false)
        #expect(store.authorize("zzzzzzzz") == false)
        #expect(store.clientIsActive() == false)

        #expect(store.authorize(token))
        #expect(store.clientIsActive())

        clock.now = clock.now.addingTimeInterval(16)
        #expect(store.clientIsActive() == false)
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

    @Test("同一个文件重传只占一行，并累加续传次数")
    func transferMerge() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SessionStore(shareDirectory: dir)

        let first = store.beginTransfer(direction: .download, fileName: "a.mp3", byteCount: 1000, fileID: "abc")
        store.updateTransferProgress(id: first, sent: 400)
        store.finishTransfer(id: first, completed: false)
        #expect(store.recentTransfers().count == 1)
        #expect(store.recentTransfers()[0].status == .interrupted)
        #expect(store.recentTransfers()[0].statusText == "已中断 · 可续传")

        let second = store.beginTransfer(
            direction: .download, fileName: "a.mp3", byteCount: 1000, fileID: "abc", startingAt: 400
        )
        #expect(second == first)
        let resumed = store.recentTransfers()
        #expect(resumed.count == 1)
        #expect(resumed[0].status == .running)
        #expect(resumed[0].resumeCount == 1)
        #expect(resumed[0].sentBytes == 400)
        #expect(resumed[0].fraction == 0.4)

        store.updateTransferProgress(id: first, sent: 9999)
        #expect(store.recentTransfers()[0].sentBytes == 1000)
        store.updateTransferProgress(id: first, sent: 100)
        #expect(store.recentTransfers()[0].sentBytes == 1000)

        store.finishTransfer(id: first, completed: true)
        let done = store.recentTransfers()[0]
        #expect(done.status == .completed)
        #expect(done.fraction == 1)
        #expect(done.statusText == "下载完成")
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

    @Test("子文件夹里的文件也会被扫描，路径相对分享目录")
    func scanNested() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let deep = dir.appendingPathComponent("185/40分钟版", isDirectory: true)
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        try Data([0x1]).write(to: deep.appendingPathComponent("a.mp3"))
        try Data([0x2, 0x3]).write(to: dir.appendingPathComponent("b.mp3"))

        let files = try SessionStore.scan(directory: dir)
        #expect(files.map(\.relativePath) == ["185/40分钟版/a.mp3", "b.mp3"])
        #expect(files.first?.name == "a.mp3")
        #expect(files.first?.id == SessionStore.fileID(for: "185/40分钟版/a.mp3"))
        #expect(files.last?.size == 2)
    }

    @Test("切换分享目录：token 不变，文件列表立刻更新")
    func switchShareDirectory() throws {
        let first = try makeTempDirectory()
        let second = try makeTempDirectory()
        defer {
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
        }
        try Data([0x1]).write(to: first.appendingPathComponent("a.mp3"))
        try Data([0x2]).write(to: second.appendingPathComponent("b.mp3"))

        let store = SessionStore(shareDirectory: first)
        try store.refreshFiles(force: true)
        let token = store.currentToken()
        #expect(store.filesSnapshot().map(\.name) == ["a.mp3"])

        try store.setShareDirectory(second)
        #expect(store.filesSnapshot().map(\.name) == ["b.mp3"])
        #expect(store.currentToken() == token)
        #expect(store.shareDirectory.path == second.path)
        #expect(store.authorize(token))
    }
}
