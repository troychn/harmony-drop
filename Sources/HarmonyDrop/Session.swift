import Foundation

// MARK: - 展示与共享模型

/// 分享目录里的一个文件（快照，id 由相对路径稳定推导，刷新后不变）。
struct SharedFile: Sendable, Equatable {
    let id: String
    /// 文件名本身（下载时写进 Content-Disposition）。
    let name: String
    /// 相对分享目录的路径，子文件夹里的文件形如 "185/40分钟版/x.mp3"；打包与界面展示都用它。
    let relativePath: String
    let size: Int64
    let kind: String
    let modified: Date
    let url: URL

    /// 面板与 JSON 共用的类型名。
    var kindText: String { kind.isEmpty ? "文件" : kind.uppercased() }
}

// 只把手机需要的字段编码进 JSON，不暴露磁盘绝对路径。
extension SharedFile: Encodable {
    private enum CodingKeys: String, CodingKey { case id, name, path, size, kind }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(relativePath, forKey: .path)
        try c.encode(size, forKey: .size)
        try c.encode(kind, forKey: .kind)
    }
}

enum TransferDirection: String, Sendable {
    case download
    case upload

    var label: String {
        switch self {
        case .download: "下载"
        case .upload: "上传"
        }
    }
}

/// 一条「最近传输」记录，只存内存。
struct TransferRecord: Identifiable, Sendable, Equatable {
    let id: UUID
    let date: Date
    let direction: TransferDirection
    let fileName: String
    let byteCount: Int64
}

/// 面板一次性读取的会话快照。
struct SessionSnapshot: Sendable {
    let token: String
    let files: [SharedFile]
    let transfers: [TransferRecord]
    let accessCount: Int
    let expiredAt: Date?
}

// MARK: - 格式化

enum Fmt {
    /// 人类可读体积：1.2 MB / 780 B。
    static func size(_ bytes: Int64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(max(0, bytes))
        var index = 0
        while value >= 1024, index < units.count - 1 {
            value /= 1024
            index += 1
        }
        if index == 0 { return "\(bytes) B" }
        return String(format: "%.1f %@", value, units[index])
    }
}

// MARK: - App 路径约定

enum AppPaths {
    /// 默认分享目录：网易云音乐电台节目。
    static var defaultSharePath: String {
        NSHomeDirectory() + "/Music/网易云音乐/电台节目"
    }

    /// 手机上传落盘目录。
    static var uploadDirectory: URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appending(path: "Downloads/互传台/来自手机", directoryHint: .isDirectory)
    }

    static let defaultPort: UInt16 = 8848
}

// MARK: - Token

enum TokenGenerator {
    /// 小写 base32 风格字母表，去掉 i / l / o / 0 / 1 等易混字符（共 31 个符号）。
    /// 8 位约 39.6 bit 熵，足够防同网段随手猜。
    static let alphabet = Array("abcdefghjkmnpqrstuvwxyz23456789")

    static func make(length: Int = 8) -> String {
        var generator = SystemRandomNumberGenerator()
        var out = ""
        out.reserveCapacity(length)
        for _ in 0..<length {
            out.append(alphabet.randomElement(using: &generator)!)
        }
        return out
    }
}

// MARK: - 会话

/// 会话状态：token、30 分钟滑动过期、文件快照、最近传输。
///
/// 并发说明：所有可变状态都由 `lock` 保护，临界区内只做内存操作与短小的文件枚举，
/// 因此标记 `@unchecked Sendable` 是安全的（HTTP 串行队列与主线程都会读它）。
final class SessionStore: @unchecked Sendable {
    static let ttl: TimeInterval = 30 * 60

    /// 当前分享目录；可运行时切换，读写都在 lock 内。
    private var directory: URL
    private let lock = NSLock()
    private let clock: @Sendable () -> Date
    private let ttl: TimeInterval

    private var token: String
    private var lastAccess: Date
    private var accessCount = 0
    private var files: [SharedFile] = []
    private var transfers: [TransferRecord] = []
    private var expiredAt: Date?
    private var lastRefresh: Date

    init(
        shareDirectory: URL,
        ttl: TimeInterval = SessionStore.ttl,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.directory = shareDirectory
        self.ttl = ttl
        self.clock = clock
        self.token = TokenGenerator.make()
        self.lastAccess = clock()
        self.lastRefresh = .distantPast
    }

    /// 当前分享目录。
    var shareDirectory: URL {
        lock.lock()
        defer { lock.unlock() }
        return directory
    }

    /// 运行时切换分享目录：立刻重新扫描，token 保持不变（手机端不用重新扫码）。
    func setShareDirectory(_ url: URL) throws {
        lock.lock()
        directory = url
        lastRefresh = .distantPast
        lock.unlock()
        try refreshFiles(force: true)
    }

    // MARK: token

    /// 过期则自动换新 token；返回是否刚发生过轮换（面板据此提示）。
    @discardableResult
    func ensureValid() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let now = clock()
        guard now.timeIntervalSince(lastAccess) >= ttl else { return false }
        token = TokenGenerator.make()
        lastAccess = now
        accessCount = 0
        expiredAt = now
        return true
    }

    /// 校验 token 并记为一次访问；token 过期时当场轮换，本次请求按失败处理。
    func authorize(_ candidate: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let now = clock()
        if now.timeIntervalSince(lastAccess) >= ttl {
            token = TokenGenerator.make()
            lastAccess = now
            accessCount = 0
            expiredAt = now
            return false
        }
        guard candidate == token else { return false }
        lastAccess = now
        accessCount += 1
        return true
    }

    /// 当前 token（若已过期先轮换）。
    func currentToken() -> String {
        ensureValid()
        lock.lock()
        defer { lock.unlock() }
        return token
    }

    func regenerateToken() {
        lock.lock()
        defer { lock.unlock() }
        token = TokenGenerator.make()
        lastAccess = clock()
        accessCount = 0
    }

    // MARK: 文件快照

    /// 重新扫描分享目录；force = false 时 1 秒内重复调用直接复用上次结果。
    func refreshFiles(force: Bool = false) throws {
        lock.lock()
        let now = clock()
        if !force, now.timeIntervalSince(lastRefresh) < 1.0 {
            lock.unlock()
            return
        }
        lastRefresh = now
        lock.unlock()

        let scanned = try Self.scan(directory: shareDirectory)   // shareDirectory 自带加锁
        lock.lock()
        files = scanned
        lock.unlock()
    }

    func filesSnapshot() -> [SharedFile] {
        lock.lock()
        defer { lock.unlock() }
        return files
    }

    /// 按 id 查文件；找不到时强制刷新一次再查（目录可能刚变过）。
    func file(id: String) -> SharedFile? {
        if let hit = filesSnapshot().first(where: { $0.id == id }) { return hit }
        try? refreshFiles(force: true)
        return filesSnapshot().first(where: { $0.id == id })
    }

    // MARK: 传输记录

    func recordTransfer(direction: TransferDirection, fileName: String, byteCount: Int64) {
        let record = TransferRecord(
            id: UUID(),
            date: clock(),
            direction: direction,
            fileName: fileName,
            byteCount: byteCount
        )
        lock.lock()
        transfers.insert(record, at: 0)
        if transfers.count > 10 { transfers.removeLast(transfers.count - 10) }
        lock.unlock()
    }

    func recentTransfers() -> [TransferRecord] {
        lock.lock()
        defer { lock.unlock() }
        return transfers
    }

    // MARK: 快照

    func snapshot() -> SessionSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return SessionSnapshot(
            token: token,
            files: files,
            transfers: transfers,
            accessCount: accessCount,
            expiredAt: expiredAt
        )
    }

    // MARK: 扫描实现

    /// 单个目录最多收这么多文件，防止误选家目录把内存打满。
    static let maxScanFiles = 3000

    /// 递归扫描分享目录（含所有子文件夹）；跳过隐藏文件与 .app 之类的包内容。
    static func scan(directory: URL) throws -> [SharedFile] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        let manager = FileManager.default
        let basePath = directory.standardizedFileURL.path
        guard let enumerator = manager.enumerator(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, _ in true }      // 单个子目录读不了就跳过，不影响其它文件
        ) else { return [] }

        var scanned: [SharedFile] = []
        var usedIDs = Set<String>()
        for case let url as URL in enumerator {
            if scanned.count >= maxScanFiles { break }
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { continue }
            let relative = Self.relativePath(of: url, basePath: basePath)
            let size = Int64(values.fileSize ?? 0)
            let modified = values.contentModificationDate ?? Date()
            let kind = url.pathExtension.lowercased()
            var id = fileID(for: relative)
            var suffix = 1
            while usedIDs.contains(id) {   // 哈希碰撞（极罕见）时加后缀
                id = fileID(for: relative) + "-\(suffix)"
                suffix += 1
            }
            usedIDs.insert(id)
            scanned.append(SharedFile(
                id: id,
                name: url.lastPathComponent,
                relativePath: relative,
                size: size,
                kind: kind,
                modified: modified,
                url: url
            ))
        }
        return scanned.sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
    }

    /// 把绝对路径裁成相对分享目录的路径，例如 "185/40分钟版/a.mp3"。
    static func relativePath(of url: URL, basePath: String) -> String {
        let full = url.standardizedFileURL.path
        if full.hasPrefix(basePath + "/") {
            return String(full.dropFirst(basePath.count + 1))
        }
        return url.lastPathComponent
    }

    /// FNV-1a 64：把文件名映射成 16 位十六进制 id，刷新后保持稳定。
    static func fileID(for name: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in name.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(format: "%016llx", hash)
    }
}
