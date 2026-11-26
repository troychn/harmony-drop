import Foundation
import Testing
@testable import HarmonyDrop

/// 测试用临时目录：放在包内的 .build/test-tmp 下，避免写系统临时目录。
func makeTempDirectory() throws -> URL {
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent(".build/test-tmp", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let dir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

/// 收集 ZipStream 的全部输出块。
func collectZip(_ stream: ZipStream) throws -> Data {
    var out = Data()
    while let chunk = try stream.nextChunk() {
        out.append(chunk)
    }
    return out
}

/// 拼一个最简 multipart/form-data 请求体。
func multipartBody(boundary: String, filename: String, content: Data) -> Data {
    var data = Data()
    data.append(Data("--\(boundary)\r\n".utf8))
    data.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n".utf8))
    data.append(Data("Content-Type: application/octet-stream\r\n\r\n".utf8))
    data.append(content)
    data.append(Data("\r\n--\(boundary)--\r\n".utf8))
    return data
}

/// 可直接改时间的测试时钟。
final class ClockBox: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 1_700_000_000)
}
