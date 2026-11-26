import Foundation

// MARK: - 错误

/// 上传相关错误，message 一律是可直接展示给用户的中文。
enum UploadError: Error, Equatable, Sendable {
    case tooLarge(limit: Int64)
    case noFile
    case malformed(String)
    case io(String)

    var message: String {
        switch self {
        case .tooLarge(let limit):
            "单个文件超过上限 \(Fmt.size(limit))，请压缩或拆分后再传。"
        case .noFile:
            "没有收到文件，请重新选择后再试。"
        case .malformed(let detail):
            "上传数据不完整或格式不对：\(detail)"
        case .io(let detail):
            "写入磁盘失败：\(detail)"
        }
    }
}

// MARK: - multipart 边界

enum MultipartBoundary {
    /// 从 Content-Type 中提取 boundary，支持带引号与不带引号两种写法。
    static func extract(from contentType: String?) -> String? {
        guard let raw = contentType?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.lowercased().hasPrefix("multipart/form-data") else { return nil }
        // 防止 multipart/form-datax 这类误匹配
        if raw.count > "multipart/form-data".count {
            let next = raw[raw.index(raw.startIndex, offsetBy: "multipart/form-data".count)]
            guard next == ";" || next.isWhitespace else { return nil }
        }
        guard let key = raw.range(of: "boundary=", options: .caseInsensitive) else { return nil }
        let rest = raw[key.upperBound...].trimmingCharacters(in: .whitespaces)
        if rest.hasPrefix("\"") {
            let body = rest.dropFirst()
            guard let end = body.firstIndex(of: "\"") else { return nil }
            let value = String(body[..<end])
            return value.isEmpty ? nil : value
        }
        let token = rest.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)[0]
            .trimmingCharacters(in: .whitespaces)
        return token.isEmpty ? nil : token
    }

    /// 从 Content-Disposition 中取文件名，优先 RFC 5987 的 filename*=，其次普通 filename=。
    static func filename(from disposition: String) -> String? {
        if let key = disposition.range(of: "filename*=", options: .caseInsensitive) {
            var value = String(disposition[key.upperBound...]).trimmingCharacters(in: .whitespaces)
            if let semi = value.firstIndex(of: ";") { value = String(value[..<semi]) }
            value = value.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            if let marker = value.range(of: "''") {
                value = String(value[marker.upperBound...])
            }
            if let decoded = value.removingPercentEncoding, !decoded.isEmpty { return decoded }
        }
        guard let key = disposition.range(of: "filename=", options: .caseInsensitive) else { return nil }
        var value = String(disposition[key.upperBound...]).trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("\"") {
            value.removeFirst()
            var result = ""
            var escaped = false
            for ch in value {
                if escaped { result.append(ch); escaped = false; continue }
                if ch == "\\" { escaped = true; continue }
                if ch == "\"" { break }
                result.append(ch)
            }
            return result.isEmpty ? nil : result
        }
        if let semi = value.firstIndex(of: ";") { value = String(value[..<semi]) }
        value = value.trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }
}

// MARK: - 流式 multipart 解析

enum MultipartEvent: Equatable, Sendable {
    case partStarted(headers: [String: String])
    case partData(Data)
    case partEnded
    case finished
}

/// 增量 multipart 解析器：任意切分的数据块都能正确切出分段，边界跨块时不会漏字节。
/// 非线程安全，只在 HTTP 服务器的串行队列里使用。
final class MultipartParser {
    private let delimiter: Data               // "\r\n--<boundary>"
    private var buffer = Data()
    private var state: State = .preamble
    private var started = false
    private(set) var isFinished = false

    private enum State { case preamble, boundarySuffix, headers, body }

    init(boundary: String) {
        delimiter = Data("\r\n--\(boundary)".utf8)
    }

    func feed(_ data: Data) throws -> [MultipartEvent] {
        guard !isFinished else { return [] }
        if !started {
            started = true
            buffer.append(Data("\r\n".utf8))   // 首段边界前没有换行，补齐后统一按 "\r\n--boundary" 匹配
        }
        buffer.append(data)
        return try drain()
    }

    /// 收完请求体后调用：缺少结束边界说明传输被截断。
    func finish() throws -> [MultipartEvent] {
        let events = try drain()
        guard isFinished else { throw UploadError.malformed("缺少结束边界") }
        return events
    }

    private func drain() throws -> [MultipartEvent] {
        var events: [MultipartEvent] = []
        while true {
            switch state {
            case .preamble:
                guard let range = buffer.range(of: delimiter) else {
                    // 丢掉前导垃圾，只保留可能是边界前缀的尾巴
                    if buffer.count > delimiter.count {
                        buffer = Data(buffer.dropFirst(buffer.count - delimiter.count))
                    }
                    return events
                }
                buffer = Data(buffer[range.upperBound...])
                state = .boundarySuffix

            case .boundarySuffix:
                guard buffer.count >= 2 else { return events }
                let two = Data(buffer.prefix(2))
                if two == Data("--".utf8) {
                    isFinished = true
                    buffer.removeAll()
                    events.append(.finished)
                    return events
                }
                guard two == Data("\r\n".utf8) else {
                    throw UploadError.malformed("边界分隔符不正确")
                }
                buffer = Data(buffer.dropFirst(2))
                state = .headers

            case .headers:
                guard let range = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                    if buffer.count > 64 * 1024 { throw UploadError.malformed("分段头过大") }
                    return events
                }
                let headerData = buffer[buffer.startIndex..<range.lowerBound]
                buffer = Data(buffer[range.upperBound...])
                events.append(.partStarted(headers: try Self.parseHeaders(Data(headerData))))
                state = .body

            case .body:
                if let range = buffer.range(of: delimiter) {
                    let chunk = Data(buffer[buffer.startIndex..<range.lowerBound])
                    if !chunk.isEmpty { events.append(.partData(chunk)) }
                    buffer = Data(buffer[range.upperBound...])
                    events.append(.partEnded)
                    state = .boundarySuffix
                } else {
                    // 保留最长可能边界前缀，其余立即交出去，避免大文件占内存
                    let keep = delimiter.count + 3
                    if buffer.count > keep {
                        let cut = buffer.count - keep
                        events.append(.partData(Data(buffer.prefix(cut))))
                        buffer = Data(buffer.dropFirst(cut))
                    }
                    return events
                }
            }
        }
    }

    private static func parseHeaders(_ data: Data) throws -> [String: String] {
        let text = String(decoding: data, as: UTF8.self)
        var headers: [String: String] = [:]
        for line in text.components(separatedBy: "\r\n") where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else {
                throw UploadError.malformed("分段头缺少冒号")
            }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }
        return headers
    }
}

// MARK: - 文件名清洗与重名避让

enum UploadNaming {
    /// 去路径、去控制字符、去隐藏前缀；空名兜底为「未命名文件」。
    static func sanitize(_ raw: String) -> String {
        var name = raw
        if let cut = name.lastIndex(where: { $0 == "/" || $0 == "\\" }) {
            name = String(name[name.index(after: cut)...])
        }
        name = String(name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        name = name.replacingOccurrences(of: ":", with: "_")   // HFS+ 会把冒号显示成斜杠
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix(".") { name.removeFirst() }       // 不落隐藏文件，也避免 ".." 穿越
        name = name.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { name = "未命名文件" }

        if name.utf8.count > 200 {
            let ns = name as NSString
            let ext = ns.pathExtension
            var base = ns.deletingPathExtension
            while !base.isEmpty, (base + (ext.isEmpty ? "" : "." + ext)).utf8.count > 200 {
                base.removeLast()
            }
            name = ext.isEmpty ? base : base + "." + ext
            if name.isEmpty { name = "未命名文件" }
        }
        return name
    }

    /// 重名时插入 " 2"、" 3"（保留扩展名）：歌.mp3 → 歌 2.mp3。
    static func uniqueName(for fileName: String, exists: (String) -> Bool) -> String {
        guard exists(fileName) else { return fileName }
        let ns = fileName as NSString
        let ext = ns.pathExtension
        let base = ext.isEmpty ? fileName : ns.deletingPathExtension
        var index = 2
        while index < 10_000 {
            let candidate = ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)"
            if !exists(candidate) { return candidate }
            index += 1
        }
        return ext.isEmpty ? "\(base) \(UUID().uuidString)" : "\(base) \(UUID().uuidString).\(ext)"
    }
}

// MARK: - 单个文件落盘

struct SavedUpload: Sendable, Equatable {
    let fileName: String
    let size: Int64
}

/// 边收边写：先写隐藏的 .part 临时文件，完成后原子改名到最终文件名。
/// 非线程安全，只在 HTTP 服务器的串行队列里使用。
final class UploadSink {
    let requestedName: String
    private let directory: URL
    private let maxBytes: Int64
    private let tempURL: URL
    private var handle: FileHandle?
    private(set) var bytesWritten: Int64 = 0
    private var isClosed = false

    init(fileName: String, directory: URL, maxBytes: Int64) throws {
        self.requestedName = UploadNaming.sanitize(fileName)
        self.directory = directory
        self.maxBytes = maxBytes
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw UploadError.io(error.localizedDescription)
        }
        self.tempURL = directory.appending(path: ".part-\(UUID().uuidString)", directoryHint: .notDirectory)
        guard FileManager.default.createFile(atPath: tempURL.path, contents: nil) else {
            throw UploadError.io("无法创建临时文件")
        }
        do {
            handle = try FileHandle(forWritingTo: tempURL)
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw UploadError.io(error.localizedDescription)
        }
    }

    func append(_ data: Data) throws {
        guard let handle, !isClosed else { throw UploadError.io("临时文件已关闭") }
        if bytesWritten + Int64(data.count) > maxBytes {
            throw UploadError.tooLarge(limit: maxBytes)
        }
        do {
            try handle.write(contentsOf: data)
        } catch {
            throw UploadError.io(error.localizedDescription)
        }
        bytesWritten += Int64(data.count)
    }

    /// 关闭临时文件并落成正式文件，返回最终文件名与大小。
    func finish() throws -> SavedUpload {
        guard let handle, !isClosed else { throw UploadError.io("临时文件已关闭") }
        do {
            try handle.close()
        } catch {
            throw UploadError.io(error.localizedDescription)
        }
        isClosed = true
        self.handle = nil

        let finalName = UploadNaming.uniqueName(for: requestedName) { name in
            FileManager.default.fileExists(atPath: directory.appending(path: name).path)
        }
        do {
            try FileManager.default.moveItem(at: tempURL, to: directory.appending(path: finalName))
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw UploadError.io(error.localizedDescription)
        }
        return SavedUpload(fileName: finalName, size: bytesWritten)
    }

    func cancel() {
        if !isClosed { try? handle?.close() }
        isClosed = true
        handle = nil
        try? FileManager.default.removeItem(at: tempURL)
    }
}

// MARK: - 一次上传请求

/// 把 multipart 事件流转换成逐个文件落盘；同一个表单里的多个文件都会保存。
/// 非线程安全，只在 HTTP 服务器的串行队列里使用。
final class UploadSession {
    static let maxFileBytes: Int64 = 4 * 1024 * 1024 * 1024          // 单文件 4GB
    static let maxRequestBytes: Int64 = 8 * 1024 * 1024 * 1024       // 单请求 8GB 兜底

    private let parser: MultipartParser
    private let directory: URL
    private let maxFileBytes: Int64
    private var sink: UploadSink?
    private var saved: [SavedUpload] = []
    private(set) var receivedBytes: Int64 = 0

    init(boundary: String, directory: URL, maxFileBytes: Int64 = UploadSession.maxFileBytes) {
        parser = MultipartParser(boundary: boundary)
        self.directory = directory
        self.maxFileBytes = maxFileBytes
    }

    func consume(_ data: Data) throws {
        receivedBytes += Int64(data.count)
        do {
            try handle(try parser.feed(data))
        } catch {
            sink?.cancel()
            sink = nil
            throw error
        }
    }

    /// 返回本次请求落盘的全部文件（按表单顺序）。
    func finish() throws -> [SavedUpload] {
        do {
            try handle(try parser.finish())
        } catch {
            sink?.cancel()
            sink = nil
            throw error
        }
        if let sink {
            let upload = try sink.finish()
            saved.append(upload)
            self.sink = nil
        }
        guard !saved.isEmpty else { throw UploadError.noFile }
        return saved
    }

    /// 请求中断或出错时清理临时文件。
    func abort() {
        sink?.cancel()
        sink = nil
    }

    private func handle(_ events: [MultipartEvent]) throws {
        for event in events {
            switch event {
            case .partStarted(let headers):
                if let sink {   // 上一段没有正常结束，按异常处理
                    sink.cancel()
                    self.sink = nil
                }
                guard let disposition = headers["content-disposition"],
                      let fileName = MultipartBoundary.filename(from: disposition) else {
                    continue   // 普通表单字段，忽略
                }
                sink = try UploadSink(fileName: fileName, directory: directory, maxBytes: maxFileBytes)
            case .partData(let data):
                try sink?.append(data)
            case .partEnded:
                if let sink {
                    saved.append(try sink.finish())
                    self.sink = nil
                }
            case .finished:
                break
            }
        }
    }
}
