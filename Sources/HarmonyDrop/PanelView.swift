import AppKit
import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

/// 主窗口：左侧负责「把手机接进来」，右侧看「最近传了什么」。
/// 用系统原生结构（工具栏 + 分栏 + inset 列表 + 底部状态栏），不自绘卡片。
@MainActor
struct PanelView: View {
    private let model = AppModel.shared
    /// 系统文件夹选择器：以 sheet 呈现，不阻塞主线程。
    @State private var showingFolderPicker = false
    /// 「输入路径」兜底入口：不依赖系统面板，粘贴一个绝对路径即可切换。
    @State private var showingPathEntry = false
    @State private var pathDraft = ""

    var body: some View {
        HSplitView {
            sharePane
                .frame(minWidth: 300, idealWidth: 340, maxWidth: 420)
            transfersPane
                .frame(minWidth: 380, maxWidth: .infinity)
        }
        .frame(minWidth: 720, minHeight: 540)
        .safeAreaInset(edge: .bottom, spacing: 0) { statusBar }
        .toolbar { toolbarContent }
        .fileImporter(
            isPresented: $showingFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            model.handlePickedFolder(result)
        }
    }

    // MARK: - 左栏：连接与分享

    private var sharePane: some View {
        VStack(spacing: 0) {
            connectBlock
            Divider()
            folderHeader
            folderPath
            if showingPathEntry { pathEntry }
            fileList
        }
    }

    // MARK: - 左栏：连接
    //
    // 连接区是左栏的主视觉：状态 → 二维码 → 一句话说明 → 链接。
    // 不再用「分享给手机」这种设置页标题，让二维码本身成为入口。

    private var connectBlock: some View {
        VStack(spacing: 12) {
            connectionStatus

            connectVisual

            if model.isRunning {
                VStack(spacing: 3) {
                    Text("用手机相机扫一下")
                        .font(.title3.weight(.semibold))
                    Text("同一 Wi-Fi 下打开页面，就能下载或上传")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                linkPill
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .padding(.bottom, 14)
    }

    /// 顶部状态胶囊：等待扫码 / 手机已连接。手机页面每秒轮询一次 /status，
    /// 所以这里能实时反映「手机是不是还在看这个页面」。
    @ViewBuilder private var connectionStatus: some View {
        if model.isRunning {
            HStack(spacing: 6) {
                Circle()
                    .fill(model.phoneActive ? Color.green : Color.secondary.opacity(0.35))
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
                Text(model.phoneActive ? "手机已连接" : "等待手机扫码")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(model.phoneActive ? .primary : .secondary)
                if model.phoneActive {
                    Text("正在访问")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(.quaternary.opacity(0.45), in: .capsule)
            .accessibilityElement(children: .combine)
        } else if model.status == .starting {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("正在启动服务…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(.quaternary.opacity(0.45), in: .capsule)
        }
    }

    @ViewBuilder private var connectVisual: some View {
        switch model.status {
        case .running:
            if let qrImage = model.qrImage {
                qrCard(qrImage)
            } else {
                placeholderCard("正在生成二维码…")
            }
        case .starting:
            placeholderCard("正在启动服务…")
        case .stopped:
            stoppedCard(
                title: "服务已暂停",
                message: "启动后手机才能打开页面。",
                button: "启动服务"
            )
        case .failed(let message):
            stoppedCard(
                title: "启动失败",
                message: message,
                button: "重试",
                isError: true
            )
        }
    }

    private func qrCard(_ image: NSImage) -> some View {
        Image(nsImage: image)
            .interpolation(.none)
            .resizable()
            .frame(width: 148, height: 148)
            .padding(10)
            .background(.white, in: .rect(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.10), radius: 6, y: 3)
            .accessibilityLabel("手机扫码打开星海互联页面")
    }

    private func placeholderCard(_ title: String) -> some View {
        VStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(width: 168, height: 168)
        .background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 10))
    }

    private func stoppedCard(
        title: String,
        message: String,
        button: String,
        isError: Bool = false
    ) -> some View {
        VStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle" : "qrcode")
                .font(.system(size: 34))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(isError ? Color.red : Color.secondary)
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .frame(width: 150)
            Button(button) { model.start() }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .frame(width: 168, height: 168)
    }

    private var linkPill: some View {
        HStack(spacing: 6) {
            Image(systemName: "link")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            Text(model.link.isEmpty ? "启动服务后显示地址" : displayLink)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(model.link.isEmpty ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(model.link)
            Spacer(minLength: 4)
            Button {
                model.copyLink()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "doc.on.doc")
                        .font(.caption2)
                    Text("复制")
                        .font(.caption)
                }
                .foregroundStyle(.tint)
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .disabled(model.link.isEmpty)
            .help("复制链接")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.45), in: .rect(cornerRadius: 7))
        .frame(maxWidth: 304)
    }

    private var folderHeader: some View {
        HStack(spacing: 8) {
            Text("分享文件夹")
                .font(.subheadline)
                .fontWeight(.semibold)
            if !model.files.isEmpty {
                Text("\(model.files.count) 个 · \(Fmt.size(totalBytes))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer(minLength: 8)
            Button("更改…") {
                model.notePickerOpened()
                showingFolderPicker = true
            }
            .controlSize(.small)
            .help("换一个要分享给手机的文件夹；子文件夹也会一起分享")

            Button {
                model.rescan()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .help("重新扫描文件夹")
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 6)
    }

    private var folderPath: some View {
        HStack(spacing: 6) {
            Image(systemName: "folder")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(model.shareDirectory.path)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(model.shareDirectory.path)
            Spacer(minLength: 4)
            Button("输入路径…") {
                pathDraft = model.shareDirectory.path
                showingPathEntry.toggle()
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .foregroundStyle(.secondary)
            .help("直接粘贴文件夹路径，不弹系统面板")
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private var pathEntry: some View {
        HStack(spacing: 8) {
            TextField("粘贴文件夹路径", text: $pathDraft)
                .textFieldStyle(.roundedBorder)
                .font(.caption)
                .onSubmit { model.applyTypedPath(pathDraft) }
            Button("切换") { model.applyTypedPath(pathDraft) }
                .controlSize(.small)
            Button("取消") { showingPathEntry = false }
                .buttonStyle(.borderless)
                .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private var fileList: some View {
        Group {
            if model.files.isEmpty {
                ContentUnavailableView(
                    "文件夹是空的",
                    systemImage: "tray",
                    description: Text("把要分享的文件放进这个文件夹，手机上刷新就能看到。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(model.files, id: \.id) { file in
                    fileRow(file)
                }
                .listStyle(.inset)
                .id(model.shareDirectory.path)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func fileRow(_ file: SharedFile) -> some View {
        HStack(spacing: 8) {
            Image(systemName: fileSymbol(file.kind))
                .font(.system(size: 15))
                .foregroundStyle(.tint)
                .frame(width: 18)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(file.name)
                    .font(.body)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let folder = parentFolder(of: file) {
                    Text(folder)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(Fmt.size(file.size))
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .fixedSize()
                .layoutPriority(1)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            NSWorkspace.shared.activateFileViewerSelecting([file.url])
        }
        .contextMenu {
            Button("在访达中显示") {
                NSWorkspace.shared.activateFileViewerSelecting([file.url])
            }
            Button("拷贝路径") { copyToPasteboard(file.url.path) }
        }
        .draggable(file.url)
        .help(file.url.path)
        .accessibilityElement(children: .combine)
    }

    // MARK: - 右栏：最近传输

    private var transfersPane: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("最近传输")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                if !model.transfers.isEmpty {
                    Text("\(model.transfers.count) 条")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer(minLength: 8)
                Button("接收文件夹") { model.openUploadFolder() }
                    .controlSize(.small)
                    .help("打开手机上传文件保存的位置")
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 10)

            Divider()

            if model.transfers.isEmpty {
                transfersEmptyState
            } else {
                List(model.transfers, id: \.id) { item in
                    transferRow(item)
                }
                .listStyle(.inset)
                .frame(maxHeight: .infinity)
            }

            if let expiredAt = model.expiredAt {
                Divider()
                Text("上次链接失效：\(expiredAt.formatted(date: .omitted, time: .shortened))，已自动换新。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }
        }
    }

    private var transfersEmptyState: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)

            HStack(spacing: 14) {
                deviceTile("iphone", "手机")
                    .overlay(alignment: .topTrailing) {
                        if model.phoneActive {
                            Circle()
                                .fill(.green)
                                .frame(width: 7, height: 7)
                                .padding(8)
                                .accessibilityHidden(true)
                        }
                    }
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
                deviceTile("laptopcomputer", "Mac")
            }
            .padding(.bottom, 24)

            Text(model.phoneActive ? "手机已连上，可以开始传了" : "手机连上后，传输会出现在这里")
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
            Text(model.phoneActive ? "在手机上点「打包下载全部」，或选择文件上传。" : "不用数据线，也不装手机 App。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
                .padding(.bottom, 22)

            VStack(alignment: .leading, spacing: 14) {
                onboardingStep(1, "手机连同一个 Wi-Fi", "wifi", done: model.phoneActive)
                onboardingStep(2, "相机扫码，或打开链接", "qrcode.viewfinder", done: model.phoneActive)
                onboardingStep(3, "点「打包下载全部」", "arrow.down.circle", active: model.phoneActive)
            }
            .frame(maxWidth: 300, alignment: .leading)

            Text("手机页面也能把照片、文件传回 Mac。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .padding(.top, 20)

            Spacer(minLength: 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 24)
    }

    private func deviceTile(_ symbol: String, _ label: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 26, weight: .regular))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.secondary)
                .frame(width: 66, height: 66)
                .background(.quaternary.opacity(0.45), in: .rect(cornerRadius: 15))
            Text(label)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .accessibilityElement(children: .combine)
    }

    private func onboardingStep(_ number: Int, _ text: String, _ symbol: String, done: Bool = false, active: Bool = false) -> some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(done ? Color.green.opacity(0.15) : Color.accentColor.opacity(active ? 0.22 : 0.12))
                    .frame(width: 22, height: 22)
                if done {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.green)
                } else {
                    Text("\(number)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tint)
                }
            }
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 16)
            Text(text)
                .font(.callout.weight(active ? .medium : .regular))
                .foregroundStyle(done ? Color.secondary : Color.primary)
            Spacer(minLength: 0)
        }
    }

    private func transferRow(_ item: TransferRecord) -> some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(transferTint(item).opacity(0.12))
                    .frame(width: 26, height: 26)
                Image(systemName: transferIcon(item))
                    .font(.system(size: 13, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(transferTint(item))
            }
            .accessibilityLabel(item.statusText)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(transferTitle(item))
                        .font(.body)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(item.fileName)
                    Spacer(minLength: 4)
                    Text(Fmt.size(item.byteCount))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                if item.status == .running {
                    ProgressView(value: item.fraction)
                        .progressViewStyle(.linear)
                        .controlSize(.small)
                        .accessibilityLabel("\(item.fileName) 传输进度")
                }

                HStack(spacing: 6) {
                    Text(item.statusText)
                        .font(.caption)
                        .foregroundStyle(transferTint(item))
                    if item.resumeCount > 0 {
                        Text("续传 \(item.resumeCount) 次")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 4)
                    Text(item.date.formatted(date: .omitted, time: .shortened))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }
            }
        }
        .padding(.vertical, 3)
    }

    // MARK: - 状态栏

    private var statusBar: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(statusColor)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text(statusText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 12)

            if let notice = model.notice {
                Label(notice, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(notice)
            } else {
                Text("关掉窗口即退出，服务随之停止")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(Material.bar)
        .overlay(alignment: .top) { Divider() }
    }

    // MARK: - 工具栏

    @ToolbarContentBuilder private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                model.regenerateToken()
            } label: {
                Label("重新生成链接", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(!model.isRunning)
            .help("生成新链接，旧链接立即失效（⌘R）")

            Button {
                if model.isRunning {
                    model.stopServer()
                } else {
                    model.start()
                }
            } label: {
                Label(model.isRunning ? "暂停服务" : "启动服务",
                      systemImage: model.isRunning ? "pause.circle" : "play.circle")
            }
            .disabled(model.status == .starting)
            .help(model.isRunning ? "暂停本地服务，手机立即连不上" : "重新启动本地服务")

            Menu {
                Button("更改分享文件夹…") {
                    model.notePickerOpened()
                    showingFolderPicker = true
                }
                Button("在访达中显示分享文件夹") { model.openShareFolder() }
                Button("打开接收文件夹") { model.openUploadFolder() }
            } label: {
                Label("更多", systemImage: "ellipsis.circle")
            }
            .help("更多操作")
        }
    }

    // MARK: - 小工具

    private func copyToPasteboard(_ string: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
    }

    private var totalBytes: Int64 {
        model.files.reduce(0) { $0 + $1.size }
    }

    /// 面板里省掉 http://，给地址和「复制」留出宽度；复制按钮仍然复制完整链接。
    private var displayLink: String {
        if model.link.hasPrefix("http://") { return String(model.link.dropFirst(7)) }
        if model.link.hasPrefix("https://") { return String(model.link.dropFirst(8)) }
        return model.link
    }

    /// 子文件夹里的文件显示所在文件夹（如「30分钟版」），根目录文件不重复显示文件名。
    private func parentFolder(of file: SharedFile) -> String? {
        guard file.relativePath != file.name else { return nil }
        let parent = (file.relativePath as NSString).deletingLastPathComponent
        return parent.isEmpty ? nil : parent
    }

    /// 用 SF Symbols 表示文件类型：1x 屏上比系统文档图标清楚，明暗外观下都稳。
    private func fileSymbol(_ kind: String) -> String {
        switch kind.lowercased() {
        case "mp3", "m4a", "aac", "flac", "wav", "aiff", "ogg": "music.note"
        case "mp4", "mov", "m4v", "mkv", "avi": "film"
        case "jpg", "jpeg", "png", "heic", "webp", "gif", "tiff": "photo"
        case "zip", "rar", "7z", "tar", "gz": "doc.zipper"
        case "pdf": "doc.richtext"
        case "txt", "md", "log": "doc.text"
        default: "doc"
        }
    }

    private func transferTitle(_ item: TransferRecord) -> String {
        if item.isBundle, let count = item.itemCount {
            return "全部文件打包（\(count) 个文件）"
        }
        return item.fileName
    }

    private func transferIcon(_ item: TransferRecord) -> String {
        switch item.status {
        case .completed: "checkmark.circle.fill"
        case .interrupted: "exclamationmark.circle"
        case .running: item.direction == .download ? "arrow.down.circle.fill" : "arrow.up.circle.fill"
        }
    }

    private func transferTint(_ item: TransferRecord) -> Color {
        switch item.status {
        case .completed: .green
        case .interrupted: .orange
        case .running: item.direction == .download ? .blue : .green
        }
    }

    private var statusText: String {
        switch model.status {
        case .starting: "正在启动服务…"
        case .running(let port): "运行中 · 端口 \(port)"
        case .stopped: "服务已暂停"
        case .failed(let message): "启动失败：\(message)"
        }
    }

    private var statusColor: Color {
        switch model.status {
        case .running: .green
        case .starting: .orange
        case .stopped: .secondary
        case .failed: .red
        }
    }
}
