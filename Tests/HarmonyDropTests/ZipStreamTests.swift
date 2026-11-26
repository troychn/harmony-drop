import Foundation
import Testing
@testable import HarmonyDrop

@Suite("ZIP 流式打包")
struct ZipStreamTests {
    @Test("CRC32 标准校验值")
    func crcKnownVector() {
        #expect(CRC32.checksum(Data("123456789".utf8)) == 0xCBF4_3926)
        #expect(CRC32.checksum(Data()) == 0)
    }

    @Test("CRC32 分块增量等于整体")
    func crcIncremental() {
        let data = Data((0..<1000).map { UInt8($0 % 251) })
        let whole = CRC32.checksum(data)
        let first = CRC32.update(0, Data(data.prefix(300)))
        #expect(CRC32.update(first, Data(data.dropFirst(300))) == whole)
    }

    @Test("本地头带 data descriptor 与 UTF-8 标志")
    func localHeaderFlags() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("a.txt")
        try Data("hello".utf8).write(to: url)
        let stream = try ZipStream(entries: [ZipEntry(name: "a.txt", size: 5, url: url, modified: Date())])
        let data = try collectZip(stream)
        #expect(data.count == Int(stream.totalSize))
        #expect(Array(data.prefix(4)) == [0x50, 0x4B, 0x03, 0x04])
        let flags = UInt16(data[data.startIndex + 6]) | (UInt16(data[data.startIndex + 7]) << 8)
        #expect(flags == 0x0808)   // bit3 data descriptor + bit11 UTF-8
        let nameStart = data.startIndex + 30
        #expect(Array(data[nameStart..<(nameStart + 5)]) == Array("a.txt".utf8))
        #expect(data.suffix(22).prefix(4) == Data([0x50, 0x4B, 0x05, 0x06]))
    }

    @Test("中文文件名 UTF-8 不乱码")
    func chineseName() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let name = "电台节目-测试.mp3"
        let url = dir.appendingPathComponent(name)
        try Data(repeating: 0x41, count: 64).write(to: url)
        let stream = try ZipStream(entries: [ZipEntry(name: name, size: 64, url: url, modified: Date())])
        let data = try collectZip(stream)
        #expect(data.range(of: Data(name.utf8)) != nil)
        #expect(data.range(of: Data([0x50, 0x4B, 0x07, 0x08])) != nil)   // data descriptor 签名
    }

    @Test("EOCD 记录真实中央目录偏移与大小")
    func eocdOffsets() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = dir.appendingPathComponent("one.txt")
        let second = dir.appendingPathComponent("二.txt")
        try Data("hello".utf8).write(to: first)
        try Data(repeating: 0x43, count: 100).write(to: second)
        let stream = try ZipStream(entries: [
            ZipEntry(name: "one.txt", size: 5, url: first, modified: Date()),
            ZipEntry(name: "二.txt", size: 100, url: second, modified: Date()),
        ])
        let data = try collectZip(stream)
        #expect(data.count == Int(stream.totalSize))

        let eocd = Data(data.suffix(22))
        let centralSize = le32(eocd, 12)
        let centralOffset = le32(eocd, 16)
        #expect(Int(centralOffset) + Int(centralSize) + 22 == data.count)
        let start = data.startIndex + Int(centralOffset)
        #expect(Array(data[start..<(start + 4)]) == [0x50, 0x4B, 0x01, 0x02])

        // 第二个本地头偏移必须跳过第一个条目，不能是 0。
        let firstLocalSize = 30 + 7 + 5 + 16
        let secondStart = data.startIndex + firstLocalSize
        #expect(Array(data[secondStart..<(secondStart + 4)]) == [0x50, 0x4B, 0x03, 0x04])
        let central2 = start + 46 + 7
        #expect(le32(data, Int(central2 - data.startIndex) + 42) == UInt32(firstLocalSize))
    }

}

private func le32(_ data: Data, _ index: Int) -> UInt32 {
    let start = data.startIndex + index
    return UInt32(data[start])
        | (UInt32(data[start + 1]) << 8)
        | (UInt32(data[start + 2]) << 16)
        | (UInt32(data[start + 3]) << 24)
}
