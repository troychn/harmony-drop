import Foundation
import Testing
@testable import HarmonyDrop

@Suite("multipart 与上传")
struct UploadTests {
    @Test("boundary 提取：带引号、不带引号、缺失")
    func boundaryExtraction() {
        #expect(MultipartBoundary.extract(from: "multipart/form-data; boundary=abc123") == "abc123")
        #expect(MultipartBoundary.extract(from: "multipart/form-data; boundary=\"a b;c\"") == "a b;c")
        #expect(MultipartBoundary.extract(from: "multipart/form-data; charset=utf-8") == nil)
        #expect(MultipartBoundary.extract(from: "application/x-www-form-urlencoded") == nil)
        #expect(MultipartBoundary.extract(from: nil) == nil)
    }

    @Test("文件名优先 filename* 再退回 filename")
    func fileNameExtraction() {
        let disposition = "form-data; name=\"file\"; filename=\"fallback.mp3\"; filename*=UTF-8''%E6%AD%8C.mp3"
        #expect(MultipartBoundary.filename(from: disposition) == "歌.mp3")
        #expect(MultipartBoundary.filename(from: "form-data; name=\"file\"; filename=\"a b.png\"") == "a b.png")
    }

    @Test("重名避让：歌.mp3 → 歌 2.mp3 → 歌 3.mp3")
    func uniqueNames() {
        var existing: Set<String> = []
        let first = UploadNaming.uniqueName(for: "歌.mp3") { existing.contains($0) }
        #expect(first == "歌.mp3")
        existing.insert(first)
        let second = UploadNaming.uniqueName(for: "歌.mp3") { existing.contains($0) }
        #expect(second == "歌 2.mp3")
        existing.insert(second)
        let third = UploadNaming.uniqueName(for: "歌.mp3") { existing.contains($0) }
        #expect(third == "歌 3.mp3")
    }

    @Test("文件名清洗去掉路径与隐藏前缀")
    func sanitize() {
        #expect(UploadNaming.sanitize("../../etc/passwd") == "passwd")
        #expect(UploadNaming.sanitize(".hidden") == "hidden")
        #expect(UploadNaming.sanitize("   ") == "未命名文件")
    }

    @Test("multipart 跨块解析并落盘")
    func uploadEndToEnd() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let boundary = "----HarmonyDropTest"
        let body = multipartBody(boundary: boundary, filename: "测试.txt", content: Data(repeating: 0x41, count: 2048))
        let session = UploadSession(boundary: boundary, directory: dir)
        let mid = body.count / 2
        try session.consume(Data(body.prefix(mid)))
        try session.consume(Data(body.suffix(from: mid)))
        let saved = try session.finish()
        #expect(saved.count == 1)
        #expect(saved[0].fileName == "测试.txt")
        #expect(saved[0].size == 2048)
        let written = try Data(contentsOf: dir.appendingPathComponent("测试.txt"))
        #expect(written.count == 2048)
    }
}
