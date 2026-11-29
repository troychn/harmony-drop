import AppKit
import OSLog
import SwiftUI

// MARK: - 启动参数

/// 支持 --headless / --share-path / --port，方便命令行冒烟测试；不带参数就是正常窗口 App。
struct LaunchOptions {
    var headless = false
    var sharePath: String?
    var uploadPath: String?
    var port: UInt16?
    /// 自检用：启动 N 秒后自动关窗，验证「关窗即退出、端口释放」。
    var closeAfter: Double?
    /// 自检用：强制 light / dark 外观截图，不碰系统偏好。
    var appearance: String?

    /// 进程内只解析一次，AppDelegate 与入口共用。
    static let current = LaunchOptions(arguments: CommandLine.arguments)

    init(arguments: [String]) {
        var index = 1
        while index < arguments.count {
            switch arguments[index] {
            case "--headless":
                headless = true
            case "--share-path":
                if index + 1 < arguments.count {
                    sharePath = arguments[index + 1]
                    index += 1
                }
            case "--upload-path":
                if index + 1 < arguments.count {
                    uploadPath = arguments[index + 1]
                    index += 1
                }
            case "--port":
                if index + 1 < arguments.count {
                    if let value = UInt16(arguments[index + 1]) { port = value }
                    index += 1
                }
            case "--close-after":
                if index + 1 < arguments.count {
                    closeAfter = Double(arguments[index + 1])
                    index += 1
                }
            case "--appearance":
                if index + 1 < arguments.count {
                    appearance = arguments[index + 1]
                    index += 1
                }
            default:
                break
            }
            index += 1
        }
    }
}

// MARK: - 入口

@main
struct HarmonyDropMain {
    static func main() {
        let options = LaunchOptions.current
        if options.headless {
            HeadlessRunner.run(options)
        }
        // 正常启动：交给 SwiftUI 的 App 生命周期（必须在主线程）。
        MainActor.assumeIsolated {
            HarmonyDropApp.main()
        }
    }
}

/// 无界面模式：只跑 HTTP 服务，供脚本冒烟测试用。进程随 SIGINT/SIGTERM 退出。
enum HeadlessRunner {
    static func run(_ options: LaunchOptions) -> Never {
        let sharePath = options.sharePath ?? AppPaths.defaultSharePath
        let shareDirectory = URL(fileURLWithPath: sharePath, isDirectory: true)
        // 测试时可用 --upload-path 把接收目录临时改到包内，避免写用户真实下载目录。
        let uploadDirectory = URL(
            fileURLWithPath: options.uploadPath ?? AppPaths.uploadDirectory.path,
            isDirectory: true
        )
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: shareDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: uploadDirectory, withIntermediateDirectories: true)

        let session = SessionStore(shareDirectory: shareDirectory)
        try? session.refreshFiles(force: true)
        let router = Router(session: session, uploadDirectory: uploadDirectory)
        let server = HTTPServer(port: options.port ?? AppPaths.defaultPort, router: router)

        let ready = DispatchSemaphore(value: 0)
        server.start { result in
            switch result {
            case .success(let port):
                let token = session.currentToken()
                print("READY port=\(port) token=\(token)")
                print("SHARE \(shareDirectory.path)")
                print("UPLOAD \(uploadDirectory.path)")
                fflush(stdout)
            case .failure(let error):
                let message = "ERROR " + HTTPServer.describe(error) + "\n"
                FileHandle.standardError.write(Data(message.utf8))
                exit(1)
            }
            ready.signal()
        }
        ready.wait()

        var sources: [DispatchSourceSignal] = []
        for signalNumber in [SIGINT, SIGTERM] {
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
            source.setEventHandler {
                server.stop()
                exit(0)
            }
            source.resume()
            sources.append(source)
        }
        withExtendedLifetime(sources) {
            dispatchMain()
        }
    }
}

// MARK: - App

@MainActor
struct HarmonyDropApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // 普通窗口应用：打开即见界面，关掉窗口即退出（服务随之停止）。
        Window("星海互联", id: "main") {
            PanelView()
        }
        .defaultSize(width: 780, height: 580)
        .defaultPosition(.center)
        .windowToolbarStyle(.unified)
        .windowResizability(.contentMinSize)
        .commands {
            // 与菜单栏一致的入口：⌘R 换链接，⇧⌘O 在访达里看当前分享目录。
            CommandGroup(after: .newItem) {
                Divider()
                Button("重新生成链接") { AppModel.shared.regenerateToken() }
                    .keyboardShortcut("r", modifiers: .command)
                Button("在访达中显示分享文件夹") { AppModel.shared.openShareFolder() }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                Button("打开接收文件夹") { AppModel.shared.openUploadFolder() }
            }
        }
    }
}

/// 生命周期钩子：打开 App 即启动服务，关掉最后一个窗口即退出并停止服务。
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            // 自检用：强制浅色/深色外观截图，不碰系统偏好。平时不设，跟随系统。
            let appearance = LaunchOptions.current.appearance
                ?? ProcessInfo.processInfo.environment["HARMONYDROP_APPEARANCE"]
            let forced: NSAppearance? = switch appearance?.lowercased() {
            case "light": NSAppearance(named: .aqua)
            case "dark": NSAppearance(named: .darkAqua)
            default: nil
            }
            if let forced {
                NSApp.appearance = forced
                for window in NSApp.windows { window.appearance = forced }
                // SwiftUI 建窗比 didFinishLaunching 晚一拍，再补一次。
                DispatchQueue.main.async {
                    NSApp.appearance = forced
                    for window in NSApp.windows { window.appearance = forced }
                }
            }
            AppModel.shared.start()

            if let seconds = LaunchOptions.current.closeAfter {
                DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
                    NSApp.windows.first(where: { $0.canBecomeKey })?.close()
                }
            }
        }
    }

    /// 用户关掉窗口就等于结束这个 App —— 后台不再留任何东西。
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            AppModel.shared.stop()
        }
    }
}

// MARK: - 面板状态

/// UI 状态都在主线程；与 SessionStore 的跨线程交互由它内部的锁保证安全。
@MainActor
@Observable
final class AppModel {
    enum Status: Equatable {
        case starting
        case running(port: UInt16)
        case stopped
        case failed(String)
    }

    /// 服务是否在跑（面板据此显示开始/停止）。
    var isRunning: Bool {
        if case .running = status { return true }
        return false
    }

    static let shared = AppModel()

    private(set) var status: Status = .starting
    private(set) var token: String
    private(set) var link = ""
    private(set) var qrImage: NSImage?
    private(set) var files: [SharedFile] = []
    private(set) var transfers: [TransferRecord] = []
    /// 手机是否在最近 15 秒内访问过；只影响连接区的状态胶囊。
    private(set) var phoneActive = false
    private(set) var notice: String?
    private(set) var expiredAt: Date?

    private(set) var shareDirectory: URL
    let uploadDirectory: URL
    let port: UInt16

    private let pickerLog = Logger(subsystem: "com.troylc.HarmonyDrop", category: "picker")
    private let session: SessionStore
    private var server: HTTPServer?
    private var ticker: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?

    private init() {
        let defaults = UserDefaults.standard
        // 命令行 --share-path 只影响本次运行（便于验证），面板里选的目录才会被记住。
        let path = LaunchOptions.current.sharePath
            ?? defaults.string(forKey: "sharePath")
            ?? AppPaths.defaultSharePath
        let configured = defaults.object(forKey: "port") as? Int ?? Int(AppPaths.defaultPort)
        let resolvedPort = (1...65535).contains(configured) ? UInt16(configured) : AppPaths.defaultPort

        let initialShare = URL(fileURLWithPath: path, isDirectory: true)
        shareDirectory = initialShare
        uploadDirectory = AppPaths.uploadDirectory
        port = resolvedPort
        let store = SessionStore(shareDirectory: initialShare)
        session = store
        token = store.currentToken()
    }

    // MARK: 生命周期

    func start() {
        guard server == nil else { return }
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: shareDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: uploadDirectory, withIntermediateDirectories: true)
        try? session.refreshFiles(force: true)
        status = .starting
        syncFromSession()

        let server = HTTPServer(
            port: port,
            router: Router(session: session, uploadDirectory: uploadDirectory)
        )
        self.server = server
        server.start { result in
            Task { @MainActor in
                switch result {
                case .success(let actualPort):
                    self.status = .running(port: actualPort)
                    self.rebuildLink()
                case .failure(let error):
                    self.status = .failed(HTTPServer.describe(error))
                    self.server = nil
                }
            }
        }

        ticker?.cancel()
        ticker = Task { [weak self] in
            var beat = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self else { return }
                if Task.isCancelled { return }
                beat += 1
                if beat % 8 == 0 {
                    self.tick()
                } else {
                    self.polishTransfers()
                }
            }
        }
    }

    func stop() {
        ticker?.cancel()
        ticker = nil
        noticeTask?.cancel()
        noticeTask = nil
        server?.stop()
        server = nil
    }

    /// 面板上的「停止服务」：保留已生成的 token，再次启动复用。
    func stopServer() {
        stop()
        status = .stopped
        link = ""
        qrImage = nil
        phoneActive = false
    }

    func quit() {
        stop()
        NSApp.terminate(nil)
    }

    // MARK: 操作

    func copyLink() {
        guard !link.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(link, forType: .string)
        show("链接已复制，发给手机或直接扫码都行。")
    }

    func regenerateToken() {
        session.regenerateToken()
        syncFromSession()
        show("已生成新链接，旧链接立即失效。")
    }

    func openShareFolder() {
        try? FileManager.default.createDirectory(at: shareDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(shareDirectory)
    }

    /// 目录选择器打开时的记录（配合 log show 排查）。
    func notePickerOpened() {
        pickerLog.notice("folder picker opened, current=\(self.shareDirectory.path, privacy: .public)")
    }

    /// 处理系统文件夹选择器的结果（SwiftUI fileImporter 回调，主线程）。
    func handlePickedFolder(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else {
                pickerLog.notice("folder picker returned no url")
                return
            }
            pickerLog.notice("folder picker picked \(url.path, privacy: .public)")
            switchShareDirectory(to: url)
        case .failure(let error):
            pickerLog.error("folder picker failed: \(error.localizedDescription, privacy: .public)")
            show("没选成文件夹：\(error.localizedDescription)")
        }
    }

    /// 兜底入口：用户直接把文件夹路径粘进来（不经过任何系统面板）。
    func applyTypedPath(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            show("先粘贴一个文件夹路径。")
            return
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory) else {
            show("找不到这个路径：\(expanded)")
            return
        }
        guard isDirectory.boolValue else {
            show("这是一个文件，不是文件夹。")
            return
        }
        pickerLog.notice("typed path applied \(expanded, privacy: .public)")
        switchShareDirectory(to: URL(fileURLWithPath: expanded, isDirectory: true))
    }

    /// 切换并记住分享目录；token 不变，手机端刷新页面就能看到新文件。
    func switchShareDirectory(to url: URL) {
        let target = url.standardizedFileURL
        guard target != shareDirectory.standardizedFileURL else {
            rescan()
            show("还是这个文件夹，已重新扫描。")
            return
        }
        do {
            try session.setShareDirectory(target)
        } catch {
            show("这个文件夹读不了：\(error.localizedDescription)")
            return
        }
        shareDirectory = target
        UserDefaults.standard.set(target.path, forKey: "sharePath")
        syncFromSession()
        pickerLog.notice("share directory switched to \(target.path, privacy: .public), files=\(self.files.count)")
        if files.isEmpty {
            show("已切换到「\(target.lastPathComponent)」，但里面没有文件。")
        } else {
            show("已切换到「\(target.lastPathComponent)」，共 \(files.count) 个文件。")
        }
    }

    func openUploadFolder() {
        try? FileManager.default.createDirectory(at: uploadDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(uploadDirectory)
    }

    func rescan() {
        try? session.refreshFiles(force: true)
        syncFromSession()
    }

    // MARK: 内部

    /// 每 0.5 秒只刷新传输行，让进度条连续走；扫目录仍按 4 秒一次，别把磁盘扫穿。
    private func polishTransfers() {
        transfers = session.recentTransfers()
        refreshClientState()
    }

    /// 连接胶囊每 0.5 秒跟着手机请求走；只在变化时赋值，避免无意义地刷新界面。
    private func refreshClientState() {
        let active = session.clientIsActive()
        if active != phoneActive {
            phoneActive = active
        }
    }

    private func tick() {
        let rotated = session.ensureValid()
        try? session.refreshFiles()
        syncFromSession()
        if rotated {
            show("链接已超过 30 分钟没有访问，已自动换新。请让手机刷新页面或重新扫码。")
        }
    }

    private func syncFromSession() {
        let snapshot = session.snapshot()
        let tokenChanged = snapshot.token != token
        token = snapshot.token
        files = snapshot.files
        transfers = snapshot.transfers
        expiredAt = snapshot.expiredAt
        refreshClientState()
        if tokenChanged || link.isEmpty {
            rebuildLink()
        }
    }

    private func rebuildLink() {
        guard case .running(let actualPort) = status else { return }
        let host = LocalNetwork.primaryIPv4() ?? "127.0.0.1"
        link = "http://\(host):\(actualPort)/t/\(token)/"
        qrImage = QRCode.image(for: link, scale: 8)
    }

    private func show(_ text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }
}
