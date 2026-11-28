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
            HStack(spacing: 8) {
                Text("分享给手机")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                Spacer(minLength: 8)
                Text("扫码，或用浏览器打开链接")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 10)

            Divider()

            connectBlock
            Divider()
            folderHeader
            folderPath
            if showingPathEntry { pathEntry }
            fileList
        }
    }

    private var connectBlock: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 16) {
                qrView

                VStack(alignment: .leading, spacing: 8) {
                    Text(model.isRunning ? "用手机扫码打开" : "服务还没启动")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    Text("手机与 Mac 连同一个 Wi-Fi；首次使用请允许「本地网络」。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 0)
                }
            }

            HStack(spacing: 6) {
                Image(systemName: "link")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
                Text(model.link.isEmpty ? "启动服务后会显示手机访问地址" : model.link)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(model.link.isEmpty ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }

            HStack(spacing: 8) {
                Button("复制链接") { model.copyLink() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.link.isEmpty)
                    .help("把左侧地址复制到剪贴板")

                Button("在访达中显示") { model.openShareFolder() }
                    .buttonStyle(.bordered)
                    .help("在访达里打开当前分享的文件夹")

                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 14)
    }

    @ViewBuilder private var qrView: some View {
        if model.isRunning, let qrImage = model.qrImage {
            Image(nsImage: qrImage)
                .interpolation(.none)
                .resizable()
                .frame(width: 118, height: 118)
                .padding(8)
                .background(.white, in: .rect(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
                }
                .shadow(color: .black.opacity(0.10), radius: 5, y: 2)
                .accessibilityLabel("手机扫码打开互传台页面")
        } else if model.status == .starting {
            VStack(spacing: 10) {
                ProgressView()
                Text("正在启动服务…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(width: 134, height: 134)
            .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 8))
        } else {
            VStack(spacing: 10) {
                Image(systemName: "qrcode")
                    .font(.system(size: 40))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
                Button("启动服务") { model.start() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
            .frame(width: 134, height: 134)
            .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 8))
        }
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

            Spacer(minLength: 8)

            Text(Fmt.size(file.size))
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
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
                ContentUnavailableView(
                    "还没有传输记录",
                    systemImage: "arrow.left.arrow.right",
                    description: Text("手机下载或上传文件后，最近 10 次会显示在这里。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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

    private func transferRow(_ item: TransferRecord) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: transferIcon(item))
                .font(.body)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(transferTint(item))
                .frame(width: 18)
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
                Label(model.isRunning ? "停止服务" : "启动服务",
                      systemImage: model.isRunning ? "stop.circle" : "play.circle")
            }
            .help(model.isRunning ? "停止本地服务，手机立即连不上" : "重新启动本地服务")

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
        case .stopped: "服务已停止"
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
