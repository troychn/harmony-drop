import Foundation

// MARK: - CRC32（zip 用的 IEEE 802.3 多项式）

enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 {
            value = (value & 1) == 1 ? (0xEDB8_8320 ^ (value >> 1)) : (value >> 1)
        }
        return value
    }

    static func checksum(_ data: Data) -> UInt32 {
        update(0, data)
    }

    /// 增量计算：seed 传上一次的返回值，即可边读边算。
    static func update(_ seed: UInt32, _ data: Data) -> UInt32 {
        var crc = seed ^ 0xFFFF_FFFF
        for byte in data {
            crc = Self.table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }
}

// MARK: - 错误

enum ZipError: Error, Sendable, Equatable {
    case tooLarge(Int64)
    case unreadable(String)
}

// MARK: - 输入

struct ZipEntry: Sendable, Equatable {
    let name: String
    let size: Int64
    let url: URL
    let modified: Date
}

// MARK: - ZIP_STORED 流式打包

/// 边读边发 ZIP（存储模式，不压缩），不落临时文件。
///
/// 每个文件头都置位 0x0008（后面的 data descriptor 才带 CRC/大小）和
/// 0x0800（文件名按 UTF-8 解码，中文名不乱码），因此只需要读一遍文件。
/// 非线程安全：由 HTTP 服务器的串行队列独占调用。
final class ZipStream: @unchecked Sendable {
    static let maxArchiveBytes: Int64 = 4 * 1024 * 1024 * 1024 - 1   // ZIP32 上限

    private struct Record {
        let name: Data
        let crc: UInt32
        let size: UInt32
        let offset: UInt32
        let time: UInt16
        let date: UInt16
    }

    private enum Phase { case localHeader, data, descriptor, central, eocd, done }

    private let entries: [ZipEntry]
    private let computedSize: Int64

    private var index = 0
    private var phase: Phase = .localHeader
    private var handle: FileHandle?
    private var remaining: Int64 = 0
    private var crc: UInt32 = 0
    private var localOffset: UInt32 = 0
    private var currentTime: UInt16 = 0
    private var currentDate: UInt16 = 0
    private var offset: Int64 = 0
    private var records: [Record] = []
    private var centralOffset: UInt32 = 0
    private var centralSize: UInt32 = 0

    init(entries: [ZipEntry]) throws {
        self.entries = entries
        var total: Int64 = 22   // EOCD
        for entry in entries {
            let nameLength = Int64(entry.name.utf8.count)
            total += 30 + nameLength + entry.size + 16   // 本地头 + 数据 + data descriptor
            total += 46 + nameLength                     // 中央目录项
        }
        guard total <= Self.maxArchiveBytes else { throw ZipError.tooLarge(total) }
        computedSize = total
    }

    /// 打包后的确切字节数（HTTP Content-Length 用）。
    var totalSize: Int64 { computedSize }

    /// 取下一块待发送的数据；返回 nil 表示打包结束。
    /// 统一在这里累加已发送字节数，中央目录项与 EOCD 才能记录真实偏移。
    func nextChunk() throws -> Data? {
        guard let chunk = try produce() else { return nil }
        offset += Int64(chunk.count)
        return chunk
    }

    private func produce() throws -> Data? {
        while true {
            switch phase {
            case .done:
                return nil

            case .localHeader:
                guard index < entries.count else {
                    phase = .central
                    continue
                }
                let entry = entries[index]
                let name = Data(entry.name.utf8)
                let stamp = Self.dosDateTime(entry.modified)
                currentTime = stamp.time
                currentDate = stamp.date
                localOffset = UInt32(offset)
                guard let fileHandle = try? FileHandle(forReadingFrom: entry.url) else {
                    throw ZipError.unreadable(entry.name)
                }
                handle = fileHandle
                remaining = entry.size
                crc = 0
                phase = .data
                return Self.localHeader(name: name, time: currentTime, date: currentDate)

            case .data:
                if remaining <= 0 {
                    try? handle?.close()
                    handle = nil
                    phase = .descriptor
                    continue
                }
                guard let fileHandle = handle else {
                    throw ZipError.unreadable(entries[index].name)
                }
                let want = Int(min(remaining, 256 * 1024))
                let chunk = try fileHandle.read(upToCount: want)
                guard let chunk, !chunk.isEmpty else {
                    throw ZipError.unreadable(entries[index].name)
                }
                crc = CRC32.update(crc, chunk)
                remaining -= Int64(chunk.count)
                return chunk

            case .descriptor:
                let entry = entries[index]
                let name = Data(entry.name.utf8)
                records.append(Record(
                    name: name,
                    crc: crc,
                    size: UInt32(entry.size),
                    offset: localOffset,
                    time: currentTime,
                    date: currentDate
                ))
                index += 1
                phase = .localHeader
                return Self.dataDescriptor(crc: crc, size: UInt32(entry.size))

            case .central:
                var directory = Data()
                for record in records {
                    directory.append(Self.centralHeader(record))
                }
                centralOffset = UInt32(offset)
                centralSize = UInt32(directory.count)
                phase = .eocd
                return directory

            case .eocd:
                phase = .done
                return Self.endOfCentralDirectory(
                    count: UInt16(records.count),
                    offset: centralOffset,
                    size: centralSize
                )
            }
        }
    }

    // MARK: 头部拼装

    static func localHeader(name: Data, time: UInt16, date: UInt16) -> Data {
        var data = Data()
        data.appendLE(UInt32(0x0403_4B50))
        data.appendLE(UInt16(20))          // 解压所需版本 2.0
        data.appendLE(UInt16(0x0808))      // bit3 数据描述符 + bit11 UTF-8 文件名
        data.appendLE(UInt16(0))           // 存储，不压缩
        data.appendLE(time)
        data.appendLE(date)
        data.appendLE(UInt32(0))           // CRC 由 data descriptor 给出
        data.appendLE(UInt32(0))
        data.appendLE(UInt32(0))
        data.appendLE(UInt16(name.count))
        data.appendLE(UInt16(0))           // extra 长度
        data.append(name)
        return data
    }

    static func dataDescriptor(crc: UInt32, size: UInt32) -> Data {
        var data = Data()
        data.appendLE(UInt32(0x0807_4B50))
        data.appendLE(crc)
        data.appendLE(size)
        data.appendLE(size)
        return data
    }

    private static func centralHeader(_ record: Record) -> Data {
        var data = Data()
        data.appendLE(UInt32(0x0201_4B50))
        data.appendLE(UInt16(0x0014))      // 生成方版本 2.0
        data.appendLE(UInt16(20))
        data.appendLE(UInt16(0x0808))
        data.appendLE(UInt16(0))
        data.appendLE(record.time)
        data.appendLE(record.date)
        data.appendLE(record.crc)
        data.appendLE(record.size)
        data.appendLE(record.size)
        data.appendLE(UInt16(record.name.count))
        data.appendLE(UInt16(0))           // extra
        data.appendLE(UInt16(0))           // 注释
        data.appendLE(UInt16(0))           // 起始磁盘号
        data.appendLE(UInt16(0))           // 内部属性
        data.appendLE(UInt32(0))           // 外部属性
        data.appendLE(record.offset)
        data.append(record.name)
        return data
    }

    static func endOfCentralDirectory(count: UInt16, offset: UInt32, size: UInt32) -> Data {
        var data = Data()
        data.appendLE(UInt32(0x0605_4B50))
        data.appendLE(UInt16(0))           // 当前磁盘号
        data.appendLE(UInt16(0))           // 中央目录起始磁盘号
        data.appendLE(count)
        data.appendLE(count)
        data.appendLE(size)
        data.appendLE(offset)
        data.appendLE(UInt16(0))           // 注释长度
        return data
    }

    // MARK: DOS 时间

    static func dosDateTime(_ date: Date) -> (time: UInt16, date: UInt16) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = min(max(parts.year ?? 1980, 1980), 2107)
        let month = min(max(parts.month ?? 1, 1), 12)
        let day = min(max(parts.day ?? 1, 1), 31)
        let hour = min(max(parts.hour ?? 0, 0), 23)
        let minute = min(max(parts.minute ?? 0, 0), 59)
        let second = min(max(parts.second ?? 0, 0), 59)
        let time = UInt16((hour << 11) | (minute << 5) | (second / 2))
        let dosDate = UInt16(((year - 1980) << 9) | (month << 5) | day)
        return (time, dosDate)
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }

    mutating func appendLE(_ value: UInt32) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 24) & 0xFF))
    }
}
