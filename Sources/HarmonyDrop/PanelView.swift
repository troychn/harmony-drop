import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 主窗口内容：严格按 macOS HIG 组织信息层级
/// 状态 → 链接与二维码 → 主要操作 → 分享目录 → 最近传输 → 页脚（提示与退出）。
@MainActor
struct PanelView: View {
    private let model = AppModel.shared
    /// 系统文件夹选择器是否在显示；由 fileImporter 以 sheet 方式呈现，不阻塞主线程。
    @State private var showingFolderPicker = false
    /// 「输入路径」兜底入口：不依赖系统面板，粘贴一个绝对路径即可切换。
    @State private var showingPathEntry = false
    @State private var pathDraft = ""

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    linkCard
                    actions
                    filesSection
                    transfersSection
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
        }
        .frame(minWidth: 420, idealWidth: 440, minHeight: 600, idealHeight: 660)
        .fileImporter(
            isPresented: $showingFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            model.handlePickedFolder(result)
        }
    }

    // MARK: - 状态区

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "arrow.up.arrow.down.circle.fill")
                .font(.title2)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("互传台")
                    .font(.headline)
                HStack(spacing: 4) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                    Text(statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .accessibilityElement(children: .combine)

            Spacer(minLength: 8)

            if case .starting = model.status {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("正在启动服务")
            } else {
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
                .controlSize(.small)
                .buttonStyle(.bordered)
            }
        }
    }

    // MARK: - 链接与二维码

    private var linkCard: some View {
        VStack(spacing: 12) {
            if model.isRunning, let qrImage = model.qrImage {
                Image(nsImage: qrImage)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 132, height: 132)
                    .padding(8)
                    .background(.white, in: .rect(cornerRadius: 12))
                    .accessibilityLabel("手机扫码打开互传台页面")
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "qrcode")
                        .font(.largeTitle)
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                    Text(model.status == .starting ? "正在启动服务…" : "服务已停止")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(width: 132, height: 132)
                .background(.quaternary, in: .rect(cornerRadius: 12))
            }

            Text(model.link.isEmpty ? "启动服务后会显示手机访问地址" : model.link)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(model.link.isEmpty ? .secondary : .primary)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity)
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .modifier(GlassCardBackground())
    }

    // MARK: - 主要操作

    private var actions: some View {
        HStack(spacing: 8) {
            Button {
                model.copyLink()
            } label: {
                Label("复制链接", systemImage: "doc.on.doc")
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.link.isEmpty)

            Button {
                model.openShareFolder()
            } label: {
                Label("在访达中显示", systemImage: "folder")
            }
            .buttonStyle(.bordered)
            .help("在访达里打开当前分享的文件夹")

            Button {
                model.regenerateToken()
            } label: {
                Label("重新生成", systemImage: "arrow.triangle.2.circlepath")
            }
            .buttonStyle(.bordered)
            .disabled(!model.isRunning)
            .help("生成新链接，旧链接立即失效")
        }
        .controlSize(.small)
        .labelStyle(.titleAndIcon)
    }

    // MARK: - 分享目录

    private var filesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("分享目录", systemImage: "folder") {
                HStack(spacing: 6) {
                    Button("选择文件夹…", systemImage: "folder.badge.plus") {
                        model.notePickerOpened()
                        showingFolderPicker = true
                    }
                    .help("换一个要分享给手机的文件夹，子文件夹也会一起分享")

                    Button("输入路径…", systemImage: "keyboard") {
                        pathDraft = model.shareDirectory.path
                        showingPathEntry.toggle()
                    }
                    .help("直接粘贴文件夹路径，不弹面板")

                    Button("刷新", systemImage: "arrow.clockwise") { model.rescan() }
                        .help("重新扫描当前文件夹")
                }
                .controlSize(.small)
            }

            Text(model.shareDirectory.path)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)

            if showingPathEntry {
                HStack(spacing: 6) {
                    TextField("粘贴文件夹路径，例如 /Users/troylc/Downloads/跑步音乐", text: $pathDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                        .onSubmit { model.applyTypedPath(pathDraft) }
                    Button("切换") { model.applyTypedPath(pathDraft) }
                        .controlSize(.small)
                }
            }

            if model.files.isEmpty {
                emptyState(
                    systemImage: "tray",
                    title: "文件夹是空的",
                    detail: "把要分享的文件放进这个文件夹，手机上刷新页面即可看到；子文件夹里的文件也会列出来。"
                )
            } else {
                VStack(spacing: 4) {
                    ForEach(model.files.prefix(5), id: \.id) { file in
                        HStack(spacing: 8) {
                            Image(systemName: "doc")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                            Text(file.relativePath)
                                .font(.callout)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(file.relativePath)
                            Spacer(minLength: 8)
                            Text(Fmt.size(file.size))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                }
                if model.files.count > 5 {
                    Text("另有 \(model.files.count - 5) 个文件，手机页面上可以看到全部。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - 最近传输

    private var transfersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("最近传输", systemImage: "arrow.left.arrow.right") {
                Button("接收文件夹", systemImage: "tray.and.arrow.down") { model.openUploadFolder() }
                    .controlSize(.small)
            }

            if model.transfers.isEmpty {
                emptyState(
                    systemImage: "clock",
                    title: "还没有传输记录",
                    detail: "手机下载或上传文件后，会在这里显示最近 10 条。"
                )
            } else {
                VStack(spacing: 6) {
                    ForEach(model.transfers, id: \.id) { item in
                        HStack(spacing: 8) {
                            Image(systemName: item.direction == .download
                                  ? "arrow.down.circle.fill"
                                  : "arrow.up.circle.fill")
                                .symbolRenderingMode(.hierarchical)
                                .foregroundStyle(item.direction == .download ? .blue : .green)
                                .accessibilityLabel(item.direction == .download ? "下载" : "上传")
                            Text(item.fileName)
                                .font(.callout)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 8)
                            Text("\(Fmt.size(item.byteCount)) · \(item.date.formatted(date: .omitted, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                }
            }

            if let expiredAt = model.expiredAt {
                Text("上次链接失效：\(expiredAt.formatted(date: .omitted, time: .shortened))，已自动换新。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 页脚

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let notice = model.notice {
                Label(notice, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("首次使用 macOS 会弹「允许查找本地网络设备」，请点允许，手机才能连上。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Text("关掉这个窗口就退出，服务随之停止。")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 8)
                Button("退出") { model.quit() }
                    .controlSize(.small)
                    .keyboardShortcut("q")
                    .help("退出互传台，服务随之停止")
            }
        }
        .padding(16)
    }

    // MARK: - 复用组件

    private func sectionHeader<Accessory: View>(
        _ title: String,
        systemImage: String,
        @ViewBuilder accessory: () -> Accessory
    ) -> some View {
        HStack(spacing: 8) {
            Label(title, systemImage: systemImage)
                .font(.subheadline)
                .fontWeight(.semibold)
            Spacer(minLength: 8)
            accessory()
        }
    }

    private func emptyState(systemImage: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: systemImage)
                .font(.callout)
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
    }

    // MARK: - 状态文案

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

/// macOS 26 起使用液态玻璃；更旧的系统退回系统材质，保证可读性优先。
private struct GlassCardBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .glassEffect(.regular, in: .rect(cornerRadius: 18))
        } else {
            content
                .background(.regularMaterial, in: .rect(cornerRadius: 18))
                .overlay {
                    RoundedRectangle(cornerRadius: 18)
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
                }
        }
    }
}
