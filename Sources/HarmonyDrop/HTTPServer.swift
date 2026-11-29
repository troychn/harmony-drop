import Darwin
import Foundation
import Network

// MARK: - HTTP 请求

enum HTTPParseError: Error, Sendable {
    case malformed(String)

    var message: String {
        switch self {
        case .malformed(let detail): detail
        }
    }
}

struct HTTPRequest: Sendable {
    static let maxHeadBytes = 32 * 1024
    static let crlfcrlf = Data("\r\n\r\n".utf8)

    let method: String
    let path: String
    let version: String
    let headers: [String: String]

    var keepAlive: Bool {
        if let connection = headers["connection"]?.lowercased() {
            if connection.contains("close") { return false }
            if connection.contains("keep-alive") { return true }
        }
        return version == "HTTP/1.1"
    }

    var contentLength: Int64? {
        guard let raw = headers["content-length"] else { return nil }
        return Int64(raw.trimmingCharacters(in: .whitespaces))
    }

    var contentType: String? { headers["content-type"] }

    static func parseHead(_ data: Data) throws -> HTTPRequest {
        let text = String(decoding: data, as: UTF8.self)
        let lines = text.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else {
            throw HTTPParseError.malformed("缺少请求行")
        }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count == 3 else {
            throw HTTPParseError.malformed("请求行应为「方法 路径 版本」")
        }
        let method = String(parts[0])
        guard !method.isEmpty, method.count <= 16, method.allSatisfy({ $0.isLetter }) else {
            throw HTTPParseError.malformed("请求方法不合法")
        }
        let target = String(parts[1])
        let version = String(parts[2])
        guard version == "HTTP/1.1" || version == "HTTP/1.0" else {
            throw HTTPParseError.malformed("只支持 HTTP/1.0 与 HTTP/1.1")
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if line.isEmpty { break }
            guard let colon = line.firstIndex(of: ":") else {
                throw HTTPParseError.malformed("请求头缺少冒号")
            }
            let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
            guard !name.isEmpty, name.count <= 64 else {
                throw HTTPParseError.malformed("请求头名称不合法")
            }
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if headers[name] == nil { headers[name] = value }
            if headers.count > 100 { throw HTTPParseError.malformed("请求头过多") }
        }

        let rawPath: String
        if let question = target.firstIndex(of: "?") {
            rawPath = String(target[..<question])
        } else {
            rawPath = target
        }
        guard rawPath.hasPrefix("/") else {
            throw HTTPParseError.malformed("只接受以 / 开头的路径")
        }
        let path = rawPath.removingPercentEncoding ?? rawPath
        guard !path.contains("\u{0}") else {
            throw HTTPParseError.malformed("路径包含非法字符")
        }
        return HTTPRequest(method: method.uppercased(), path: path, version: version, headers: headers)
    }
}

// MARK: - Range

/// 只支持单区间 bytes=；多区间与语法错误按 RFC 忽略 Range 返回整份文件。
enum RangeSpec: Equatable, Sendable {
    case none
    case full
    case satisfiable(start: Int64, end: Int64)
    case unsatisfiable

    static func parse(_ header: String?, size: Int64) -> RangeSpec {
        guard let raw = header?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return .none }
        guard raw.lowercased().hasPrefix("bytes=") else { return .full }
        let spec = raw.dropFirst("bytes=".count).trimmingCharacters(in: .whitespaces)
        let pieces = spec.split(separator: ",", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard pieces.count == 1 else { return .full }
        let bounds = pieces[0].split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard bounds.count == 2 else { return .full }
        let left = String(bounds[0]).trimmingCharacters(in: .whitespaces)
        let right = String(bounds[1]).trimmingCharacters(in: .whitespaces)

        if left.isEmpty {
            guard let suffix = Int64(right), suffix >= 0 else { return .full }
            guard suffix > 0, size > 0 else { return .unsatisfiable }
            return .satisfiable(start: max(0, size - suffix), end: size - 1)
        }
        guard let start = Int64(left), start >= 0 else { return .full }
        if right.isEmpty {
            guard start < size else { return .unsatisfiable }
            return .satisfiable(start: start, end: size - 1)
        }
        guard let requestedEnd = Int64(right), requestedEnd >= 0 else { return .full }
        guard start <= requestedEnd else { return .full }
        guard start < size else { return .unsatisfiable }
        return .satisfiable(start: start, end: min(requestedEnd, size - 1))
    }
}

// MARK: - 响应

struct FileBody: Sendable {
    let url: URL
    let offset: Int64
    let length: Int64
}

enum HTTPBody: Sendable {
    case empty
    case data(Data)
    case file(FileBody)
    case zip(ZipStream)
}

/// 传输回调：Router 挂上，HTTPServer 在真正发送字节时调用，进度只认实际发出的量。
struct TransferHooks: Sendable {
    let onProgress: @Sendable (Int64) -> Void
    let onFinish: @Sendable (Bool) -> Void
}

struct HTTPResponse: Sendable {
    var status: Int
    var headers: [(String, String)]
    var body: HTTPBody
    var close: Bool
    /// 下载进度与收尾；HEAD 请求不带，避免误记一条「已完成」。
    var hooks: TransferHooks? = nil

    init(status: Int, headers: [(String, String)] = [], body: HTTPBody = .empty, close: Bool = false) {
        self.status = status
        self.headers = headers
        self.body = body
        self.close = close
    }

    static func text(_ status: Int, _ text: String) -> HTTPResponse {
        HTTPResponse(
            status: status,
            headers: [("Content-Type", "text/plain; charset=utf-8"), ("Cache-Control", "no-store")],
            body: .data(Data(text.utf8))
        )
    }

    static func html(_ status: Int, _ html: String) -> HTTPResponse {
        HTTPResponse(
            status: status,
            headers: [("Content-Type", "text/html; charset=utf-8"), ("Cache-Control", "no-store")],
            body: .data(Data(html.utf8))
        )
    }

    static func json(_ status: Int, _ data: Data) -> HTTPResponse {
        HTTPResponse(
            status: status,
            headers: [("Content-Type", "application/json; charset=utf-8"), ("Cache-Control", "no-store")],
            body: .data(data)
        )
    }
}

enum HTTPStatus {
    static func reason(_ status: Int) -> String {
        switch status {
        case 200: "OK"
        case 206: "Partial Content"
        case 301: "Moved Permanently"
        case 302: "Found"
        case 400: "Bad Request"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 411: "Length Required"
        case 413: "Content Too Large"
        case 416: "Range Not Satisfiable"
        case 431: "Request Header Fields Too Large"
        case 500: "Internal Server Error"
        case 501: "Not Implemented"
        default: "OK"
        }
    }
}

// MARK: - 路由

/// 路由与页面生成。除 SessionStore 外没有可变状态，因此可安全共享。
final class Router: @unchecked Sendable {
    enum UploadPermission: Sendable {
        case accepted(boundary: String, directory: URL)
        case rejected(HTTPResponse)
    }

    private let session: SessionStore
    private let uploadDirectory: URL

    init(session: SessionStore, uploadDirectory: URL) {
        self.session = session
        self.uploadDirectory = uploadDirectory
    }

    // MARK: 请求分派

    func respond(to request: HTTPRequest) -> HTTPResponse {
        if request.path == "/healthz" {
            guard request.method == "GET" || request.method == "HEAD" else {
                return errorPage(405, "不支持的方法", "健康检查只接受 GET。")
            }
            return .text(200, "ok")
        }
        if request.path == "/" {
            return errorPage(404, "没有可用的链接", "请在 Mac 上打开「星海互联」，用手机扫描窗口里的二维码。")
        }
        guard let route = Self.split(path: request.path) else {
            return notFoundPage()
        }
        guard session.authorize(route.token) else {
            return notFoundPage()
        }
        let isRead = request.method == "GET" || request.method == "HEAD"

        if route.rest.isEmpty {
            guard isRead else { return errorPage(405, "不支持的方法", "这个地址只接受 GET。") }
            if !request.path.hasSuffix("/") {
                return HTTPResponse(status: 302, headers: [("Location", request.path + "/")], body: .empty)
            }
            try? session.refreshFiles()
            return .html(200, Self.pageHTML(files: session.filesSnapshot()))
        }

        switch route.rest {
        case "list":
            guard isRead else { return errorPage(405, "不支持的方法", "清单只接受 GET。") }
            try? session.refreshFiles()
            do {
                let data = try JSONEncoder().encode(session.filesSnapshot())
                return .json(200, data)
            } catch {
                return errorPage(500, "生成清单失败", "请稍后刷新重试。")
            }

        case "all.zip":
            guard isRead else { return errorPage(405, "不支持的方法", "打包下载只接受 GET。") }
            return zipResponse()

        case "status":
            guard isRead else { return errorPage(405, "不支持的方法", "传输状态只接受 GET。") }
            return statusResponse()

        case "up":
            return errorPage(405, "上传请用 POST", "请回到列表页，用底部的「上传到 Mac」表单提交。")

        default:
            if route.rest.hasPrefix("f/") {
                guard isRead else { return errorPage(405, "不支持的方法", "下载只接受 GET。") }
                return fileResponse(
                    id: String(route.rest.dropFirst(2)),
                    rangeHeader: request.headers["range"],
                    ifRange: request.headers["if-range"],
                    method: request.method
                )
            }
            return notFoundPage()
        }
    }

    // MARK: 上传

    func prepareUpload(_ request: HTTPRequest, contentLength: Int64?) -> UploadPermission {
        guard let route = Self.split(path: request.path), route.rest == "up" else {
            return .rejected(notFoundPage())
        }
        guard session.authorize(route.token) else {
            return .rejected(notFoundPage())
        }
        guard request.method == "POST" else {
            return .rejected(errorPage(405, "不支持的方法", "上传请用 POST。"))
        }
        guard let contentType = request.contentType,
              let boundary = MultipartBoundary.extract(from: contentType) else {
            return .rejected(errorPage(400, "上传格式不对", "需要 multipart/form-data 表单。"))
        }
        guard let length = contentLength, length > 0 else {
            return .rejected(errorPage(411, "缺少内容长度", "上传请求需要 Content-Length。"))
        }
        guard length <= UploadSession.maxRequestBytes else {
            return .rejected(errorPage(413, "上传太大", "单次上传总大小不能超过 \(Fmt.size(UploadSession.maxRequestBytes))。"))
        }
        try? FileManager.default.createDirectory(at: uploadDirectory, withIntermediateDirectories: true)
        return .accepted(boundary: boundary, directory: uploadDirectory)
    }

    func finishUpload(_ saved: [SavedUpload], requestPath: String) -> HTTPResponse {
        for item in saved {
            session.recordTransfer(direction: .upload, fileName: item.fileName, byteCount: item.size)
        }
        var base = "/"
        if requestPath.hasSuffix("/up") {
            base = String(requestPath.dropLast(3))
        }
        let total = saved.reduce(Int64(0)) { $0 + $1.size }
        let rows = saved.map { item in
            """
            <li><span class="name">\(Self.escape(item.fileName))</span><span class="meta">\(Fmt.size(item.size))</span></li>
            """
        }.joined(separator: "\n")

        let html = """
        <!doctype html>
        <html lang="zh-CN"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
        <title>上传完成 · 星海互联</title>
        <style>\(Self.css)</style></head>
        <body><main>
          <h1>已收到 \(saved.count) 个文件</h1>
          <p class="sub">共 \(Fmt.size(total))，已保存到 Mac 的「下载 › 星海互联 › 来自手机」。</p>
          <ul class="files">\(rows)</ul>
          <a class="primary" href="\(base)">返回文件列表</a>
        </main></body></html>
        """
        return .html(200, html)
    }

    // MARK: 下载

    private func fileResponse(id: String, rangeHeader: String?, ifRange: String?, method: String) -> HTTPResponse {
        guard let file = session.file(id: id) else {
            return errorPage(404, "文件不见了", "它可能已被移动或删除，请返回列表刷新。")
        }
        let etag = Self.etag(for: file)
        var headers: [(String, String)] = [
            ("Content-Type", Self.mimeType(for: file.kind)),
            ("Accept-Ranges", "bytes"),
            ("Content-Disposition", Self.contentDisposition(file.name)),
            ("Cache-Control", "no-store"),
            ("ETag", etag),
            ("Last-Modified", Self.httpDate(file.modified)),
        ]
        // 浏览器续传会带 If-Range：文件没变才认 Range；变过就整份重发，免得拼出坏文件。
        var effectiveRange = rangeHeader
        if let ifRange, !ifRange.isEmpty, !Self.ifRangeMatches(ifRange, etag: etag, modified: file.modified) {
            effectiveRange = nil
        }
        let isHead = method == "HEAD"
        switch RangeSpec.parse(effectiveRange, size: file.size) {
        case .none, .full:
            headers.append(("Content-Length", "\(file.size)"))
            var response = HTTPResponse(
                status: 200,
                headers: headers,
                body: .file(FileBody(url: file.url, offset: 0, length: file.size))
            )
            if !isHead {
                response.hooks = downloadHooks(file: file, start: 0, length: file.size)
            }
            return response
        case .satisfiable(let start, let end):
            let length = end - start + 1
            headers.append(("Content-Range", "bytes \(start)-\(end)/\(file.size)"))
            headers.append(("Content-Length", "\(length)"))
            var response = HTTPResponse(
                status: 206,
                headers: headers,
                body: .file(FileBody(url: file.url, offset: start, length: length))
            )
            if !isHead {
                response.hooks = downloadHooks(file: file, start: start, length: length)
            }
            return response
        case .unsatisfiable:
            headers.append(("Content-Range", "bytes */\(file.size)"))
            return errorPage(416, "请求范围无效", "文件大小 \(Fmt.size(file.size))，请刷新页面后重试。", headers: headers)
        }
    }

    /// 把这次下载挂到「最近传输」上：续传的起点算进进度，发到文件末尾才算完成。
    private func downloadHooks(file: SharedFile, start: Int64, length: Int64) -> TransferHooks {
        let id = session.beginTransfer(
            direction: .download,
            fileName: file.relativePath,
            byteCount: file.size,
            fileID: file.id,
            startingAt: start
        )
        let reachesEnd = start + length >= file.size
        return TransferHooks(
            onProgress: { [session] sent in
                session.updateTransferProgress(id: id, sent: start + sent)
            },
            onFinish: { [session] ok in
                session.finishTransfer(id: id, completed: ok && reachesEnd)
            }
        )
    }

    private func zipResponse() -> HTTPResponse {
        try? session.refreshFiles()
        let files = session.filesSnapshot()
        guard !files.isEmpty else {
            return errorPage(404, "没有可打包的文件", "分享目录里暂时没有文件。")
        }
        let entries = files.map {
            ZipEntry(name: $0.relativePath, size: $0.size, url: $0.url, modified: $0.modified)
        }
        do {
            let stream = try ZipStream(entries: entries)
            let downloadName = "全部文件打包"
            let id = session.beginTransfer(
                direction: .download,
                fileName: downloadName,
                byteCount: stream.totalSize,
                fileID: "bundle",
                isBundle: true,
                itemCount: files.count
            )
            var response = HTTPResponse(
                status: 200,
                headers: [
                    ("Content-Type", "application/zip"),
                    ("Content-Disposition", Self.contentDisposition("星海互联-全部文件.zip")),
                    ("Content-Length", "\(stream.totalSize)"),
                    ("Cache-Control", "no-store"),
                ],
                body: .zip(stream)
            )
            response.hooks = TransferHooks(
                onProgress: { [session] sent in
                    session.updateTransferProgress(id: id, sent: sent)
                },
                onFinish: { [session] ok in
                    session.finishTransfer(id: id, completed: ok)
                }
            )
            return response
        } catch ZipError.tooLarge {
            return errorPage(413, "打包后超过 4GB", "ZIP32 装不下，请改用单个文件下载。")
        } catch {
            return errorPage(500, "打包失败", "读取分享目录时出错，请确认文件还在。")
        }
    }

    // MARK: 传输状态（手机页面轮询用）

    private struct StatusItem: Encodable {
        let file: String?
        let name: String
        let status: String
        let sent: Int64
        let total: Int64
        let bundle: Bool
        let items: Int?
    }

    private struct StatusPayload: Encodable {
        let transfers: [StatusItem]
    }

    private func statusResponse() -> HTTPResponse {
        let items = session.recentTransfers().map { record in
            StatusItem(
                file: record.fileID,
                name: record.fileName,
                status: record.status.rawValue,
                sent: record.sentBytes,
                total: record.byteCount,
                bundle: record.isBundle,
                items: record.itemCount
            )
        }
        do {
            let data = try JSONEncoder().encode(StatusPayload(transfers: items))
            return .json(200, data)
        } catch {
            return .json(200, Data("{\"transfers\":[]}".utf8))
        }
    }

    // MARK: 缓存校验

    /// 文件身份 + 大小 + 修改时间，变了就换 ETag。
    static func etag(for file: SharedFile) -> String {
        "\"\(file.id)-\(file.size)-\(Int(file.modified.timeIntervalSince1970))\""
    }

    static func httpDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter.string(from: date)
    }

    /// If-Range 可以是 ETag，也可以是 HTTP 日期；都不匹配就必须整份重发。
    static func ifRangeMatches(_ header: String, etag: String, modified: Date) -> Bool {
        let value = header.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("\"") {
            return value == etag
        }
        if value.lowercased().hasPrefix("w/") {
            return String(value.dropFirst(2)) == etag
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        guard let date = formatter.date(from: value) else { return false }
        return abs(date.timeIntervalSince(modified)) < 1
    }

    // MARK: 路径

    /// 解析 /t/{token}/{rest}；token 固定 8 位字母数字。
    static func split(path: String) -> (token: String, rest: String)? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 3, parts[0].isEmpty, parts[1] == "t" else { return nil }
        let token = String(parts[2])
        guard token.count == 8, token.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        return (token, parts.dropFirst(3).joined(separator: "/"))
    }

    // MARK: 页面

    static func pageHTML(files: [SharedFile]) -> String {
        let total = files.reduce(Int64(0)) { $0 + $1.size }
        let rows: String
        if files.isEmpty {
            rows = "<li class=\"empty\">分享目录里暂时没有文件</li>"
        } else {
            rows = files.map { file in
                """
                <li data-file="\(file.id)"><a class="row" href="f/\(file.id)"><span class="name">\(escape(file.relativePath))</span><span class="meta">\(Fmt.size(file.size)) · \(escape(file.kindText))</span><span class="go">下载</span></a><div class="prog" hidden><div class="bar"></div></div></li>
                """
            }.joined(separator: "\n")
        }
        let allButton: String
        if files.isEmpty {
            allButton = "<p class=\"empty\">暂无可下载的文件</p>"
        } else if total > ZipStream.maxArchiveBytes {
            // ZIP32 装不下 4GB 以上；别给一个点了必然失败的按钮。
            allButton = "<p class=\"hint\">共 \(files.count) 个 · \(Fmt.size(total))，超过 4GB，打包会失败，请逐个点开下载。</p>"
        } else {
            allButton = "<a class=\"primary\" href=\"all.zip\">打包下载全部（\(files.count) 个 · \(Fmt.size(total))）</a>"
        }
        return """
        <!doctype html>
        <html lang="zh-CN"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
        <meta name="theme-color" content="#f5f5f7">
        <title>星海互联</title>
        <style>\(css)</style></head>
        <body><main>
          <header><h1>星海互联</h1><p class="sub">Mac ↔ 手机 · 同一 Wi-Fi 下直传</p></header>
          \(allButton)
          <ul class="files">\(rows)</ul>
          <p class="hint">下载中和已下载完都会在下面每一行实时显示；中断后重新点同一个文件会从断点接着传。打包下载只是临时合成一个 zip，不会在 Mac 上留下文件。</p>
          <form class="upload" action="up" method="post" enctype="multipart/form-data">
            <h2>上传到 Mac</h2>
            <input type="file" name="file" multiple required>
            <button type="submit">开始上传</button>
            <p class="hint">单个文件最大 4GB，保存在 Mac 的「下载 › 星海互联 › 来自手机」。</p>
          </form>
          <footer>链接 30 分钟无访问会自动失效，届时请在 Mac 面板重新扫码。</footer>
        </main>
        <div id="toast" role="status" aria-live="polite"></div>
        <script>
        (function () {
          var last = {};
          var primed = false;
          var toastTimer = null;
          function toast(text) {
            var el = document.getElementById('toast');
            if (!el) return;
            el.textContent = text;
            el.classList.add('show');
            if (toastTimer) clearTimeout(toastTimer);
            toastTimer = setTimeout(function () { el.classList.remove('show'); }, 4000);
          }
          function poll() {
            fetch('status', { cache: 'no-store' }).then(function (r) {
              return r.ok ? r.json() : null;
            }).then(function (data) {
              if (!data || !data.transfers) return;
              var byFile = {};
              data.transfers.forEach(function (t) { if (t.file) byFile[t.file] = t; });
              document.querySelectorAll('li[data-file]').forEach(function (li) {
                var t = byFile[li.getAttribute('data-file')];
                if (!t) return;
                var go = li.querySelector('.go');
                var bar = li.querySelector('.bar');
                var wrap = li.querySelector('.prog');
                var pct = t.total > 0 ? Math.min(100, Math.round(t.sent * 100 / t.total)) : 0;
                if (t.status === 'running') {
                  wrap.hidden = false;
                  bar.style.width = pct + '%';
                  go.textContent = '下载中 ' + pct + '%';
                  li.classList.remove('done');
                } else if (t.status === 'completed') {
                  wrap.hidden = false;
                  bar.style.width = '100%';
                  go.textContent = '已下载 ✓';
                  li.classList.add('done');
                  if (primed && last[t.file] !== 'completed') toast('已下载完：' + t.name);
                } else {
                  go.textContent = '可续传';
                }
                last[t.file] = t.status;
              });
              primed = true;
            }).catch(function () {});
          }
          poll();
          setInterval(poll, 1000);
        })();
        </script>
        </body></html>
        """
    }

    static func errorHTML(title: String, message: String) -> String {
        """
        <!doctype html>
        <html lang="zh-CN"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
        <title>\(escape(title)) · 星海互联</title>
        <style>\(css)</style></head>
        <body><main class="card">
          <h1>\(escape(title))</h1>
          <p>\(escape(message))</p>
          <p class="hint">在 Mac 上的「星海互联」窗口里可以复制新链接或重新生成。</p>
        </main></body></html>
        """
    }

    static let css = """
    :root{color-scheme:light dark}
    *{box-sizing:border-box}
    body{margin:0;padding:18px 16px 28px;background:#f5f5f7;color:#1d1d1f;font:16px/1.55 -apple-system,system-ui,"PingFang SC","Helvetica Neue",sans-serif}
    main{max-width:640px;margin:0 auto}
    h1{font-size:24px;margin:0 0 4px}
    h2{font-size:17px;margin:0 0 10px}
    .sub{margin:0 0 18px;color:#6e6e73;font-size:14px}
    .primary{display:block;text-align:center;padding:13px 16px;margin:0 0 18px;border-radius:12px;background:#0071e3;color:#fff;text-decoration:none;font-weight:600}
    .files{list-style:none;margin:0 0 22px;padding:0;background:#fff;border-radius:14px;overflow:hidden}
    .files li+li{border-top:1px solid #ececee}
    .files .row{display:flex;align-items:center;gap:10px;padding:13px 14px;text-decoration:none;color:inherit}
    .files .row:active{background:#f0f0f2}
    .files li.done .go{color:#34c759}
    .prog{height:3px;margin:-3px 14px 11px;border-radius:2px;background:#ececee;overflow:hidden}
    .prog[hidden]{display:none}
    .bar{height:100%;width:0;background:#0071e3;transition:width .3s linear}
    #toast{position:fixed;left:50%;bottom:26px;transform:translate(-50%,16px);max-width:calc(100% - 40px);padding:12px 18px;border-radius:12px;background:rgba(28,28,30,.92);color:#fff;font-size:15px;opacity:0;pointer-events:none;transition:opacity .25s ease,transform .25s ease;z-index:9}
    #toast.show{opacity:1;transform:translate(-50%,0)}
    .name{flex:1;min-width:0;overflow-wrap:anywhere}
    .meta{color:#86868b;font-size:12px;white-space:nowrap}
    .go{color:#0071e3;font-size:14px;white-space:nowrap}
    .empty{padding:22px;text-align:center;color:#86868b}
    .upload{background:#fff;border-radius:14px;padding:16px}
    .upload input[type=file]{display:block;width:100%;margin:0 0 12px;font-size:15px}
    .upload button{width:100%;padding:13px;border:0;border-radius:12px;background:#34c759;color:#fff;font-size:17px;font-weight:600}
    .hint{color:#86868b;font-size:12px;margin:10px 0 0}
    footer{margin-top:22px;color:#86868b;font-size:12px;text-align:center}
    .card{padding-top:40px}
    .card p{color:#3a3a3c}
    @media (prefers-color-scheme:dark){
      body{background:#000;color:#f5f5f7}
      .files,.upload{background:#1c1c1e}
      .files li+li{border-color:#2c2c2e}
      .sub,.hint,footer,.meta,.empty{color:#98989d}
      .card p{color:#d1d1d6}
      .prog{background:#2c2c2e}
      #toast{background:rgba(58,58,60,.96)}
    }
    """

    // MARK: 头部生成

    static func contentDisposition(_ name: String) -> String {
        let fallback = String(name.unicodeScalars.map { scalar -> Character in
            if scalar.isASCII, scalar.value >= 32, scalar != "\"" { return Character(scalar) }
            return "_"
        })
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!#$&+-.^_|~")
        let encoded = name.addingPercentEncoding(withAllowedCharacters: allowed) ?? fallback
        return "attachment; filename=\"\(fallback)\"; filename*=UTF-8''\(encoded)"
    }

    static func mimeType(for kind: String) -> String {
        switch kind {
        case "mp3": "audio/mpeg"
        case "m4a": "audio/mp4"
        case "aac": "audio/aac"
        case "flac": "audio/flac"
        case "wav": "audio/wav"
        case "zip": "application/zip"
        case "pdf": "application/pdf"
        case "jpg", "jpeg": "image/jpeg"
        case "png": "image/png"
        case "heic": "image/heic"
        case "txt", "md": "text/plain; charset=utf-8"
        case "mp4": "video/mp4"
        case "mov": "video/quicktime"
        default: "application/octet-stream"
        }
    }

    static func escape(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for character in text {
            switch character {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.append(character)
            }
        }
        return out
    }

    // MARK: 错误页

    func notFoundPage() -> HTTPResponse {
        errorPage(
            404,
            "链接无效或已过期",
            "请在 Mac 上的「星海互联」面板复制最新链接，或重新扫码。链接超过 30 分钟没有访问会自动换新。"
        )
    }

    func errorPage(_ status: Int, _ title: String, _ message: String, headers: [(String, String)] = []) -> HTTPResponse {
        var all: [(String, String)] = headers
        all.append(("Content-Type", "text/html; charset=utf-8"))
        all.append(("Cache-Control", "no-store"))
        return HTTPResponse(
            status: status,
            headers: all,
            body: .data(Data(Self.errorHTML(title: title, message: message).utf8))
        )
    }
}

// MARK: - 发送泵

/// 在串行队列上逐块读文件并发送，天然形成背压，不阻塞主线程。
private final class FilePump: @unchecked Sendable {
    private let connection: NWConnection
    private let handle: FileHandle
    private let progress: (@Sendable (Int64) -> Void)?
    private let completion: @Sendable (Bool) -> Void
    private var remaining: Int64
    /// 本次响应已经发出去的字节数（累计值，进度条要的就是它）。
    private var sent: Int64 = 0
    private var stopped = false

    init?(
        file: FileBody,
        connection: NWConnection,
        progress: (@Sendable (Int64) -> Void)?,
        completion: @escaping @Sendable (Bool) -> Void
    ) {
        guard let handle = try? FileHandle(forReadingFrom: file.url) else { return nil }
        do {
            try handle.seek(toOffset: UInt64(max(0, file.offset)))
        } catch {
            try? handle.close()
            return nil
        }
        self.connection = connection
        self.handle = handle
        self.remaining = max(0, file.length)
        self.progress = progress
        self.completion = completion
    }

    func start() { pump() }

    private func pump() {
        guard !stopped else { return }
        guard remaining > 0 else {
            stopped = true
            try? handle.close()
            completion(true)
            return
        }
        let want = Int(min(remaining, 256 * 1024))
        let chunk: Data?
        do {
            chunk = try handle.read(upToCount: want)
        } catch {
            chunk = nil
        }
        guard let chunk, !chunk.isEmpty else {
            stopped = true
            try? handle.close()
            connection.cancel()
            completion(false)
            return
        }
        remaining -= Int64(chunk.count)
        connection.send(content: chunk, completion: .contentProcessed { [self] error in
            if error != nil {
                guard !stopped else { return }
                stopped = true
                try? handle.close()
                completion(false)
                return
            }
            sent += Int64(chunk.count)
            progress?(sent)
            pump()
        })
    }
}

/// ZIP 边生成边发送，不落临时文件。
private final class ZipPump: @unchecked Sendable {
    private let connection: NWConnection
    private let stream: ZipStream
    private let progress: (@Sendable (Int64) -> Void)?
    private let completion: @Sendable (Bool) -> Void
    /// 已经发出去的字节数（累计值）。
    private var sent: Int64 = 0
    private var stopped = false

    init(
        stream: ZipStream,
        connection: NWConnection,
        progress: (@Sendable (Int64) -> Void)?,
        completion: @escaping @Sendable (Bool) -> Void
    ) {
        self.connection = connection
        self.stream = stream
        self.progress = progress
        self.completion = completion
    }

    func start() { pump() }

    private func pump() {
        guard !stopped else { return }
        let chunk: Data?
        do {
            chunk = try stream.nextChunk()
        } catch {
            stopped = true
            connection.cancel()
            completion(false)
            return
        }
        guard let chunk else {
            stopped = true
            completion(true)
            return
        }
        connection.send(content: chunk, completion: .contentProcessed { [self] error in
            if error != nil {
                guard !stopped else { return }
                stopped = true
                completion(false)
                return
            }
            sent += Int64(chunk.count)
            progress?(sent)
            pump()
        })
    }
}

// MARK: - 服务器

private final class StartFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if used { return false }
        used = true
        return true
    }
}

enum ServerError: Error, LocalizedError, Sendable {
    case badPort(UInt16)

    var errorDescription: String? {
        switch self {
        case .badPort(let port): "端口 \(port) 不合法，请换一个 1024–65535 之间的端口。"
        }
    }
}

enum LocalNetwork {
    /// 取主用 IPv4（优先 en0），跳过回环与链路本地地址。
    static func primaryIPv4() -> String? {
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0, let first = interfaces else { return nil }
        defer { freeifaddrs(interfaces) }

        var candidates: [(name: String, ip: String)] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let pointer = cursor {
            let interface = pointer.pointee
            if let address = interface.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let result = getnameinfo(
                    address,
                    socklen_t(address.pointee.sa_len),
                    &host,
                    socklen_t(host.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                )
                if result == 0 {
                    let ip = Self.decode(host)
                    if !ip.hasPrefix("127.") && !ip.hasPrefix("169.254.") {
                        candidates.append((String(cString: interface.ifa_name), ip))
                    }
                }
            }
            cursor = interface.ifa_next
        }
        return candidates.first(where: { $0.name == "en0" })?.ip ?? candidates.first?.ip
    }

    /// 把 getnameinfo 写入的 C 字符串（含结尾 0）转成 Swift 字符串。
    private static func decode(_ buffer: [CChar]) -> String {
        var bytes: [UInt8] = []
        for character in buffer {
            if character == 0 { break }
            bytes.append(UInt8(bitPattern: character))
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// 极简 HTTP/1.1 服务器。
///
/// 并发保护：监听器、连接表、每个连接的缓冲区、上传状态与 ZIP 生成全部只在私有串行
/// queue 上读写；对外 API（start/stop）把工作异步派发到该队列，因此不存在跨线程
/// 数据竞争，@unchecked Sendable 成立。
final class HTTPServer: @unchecked Sendable {
    private final class Connection: @unchecked Sendable {
        let conn: NWConnection
        var buffer = Data()
        var busy = false
        var peerClosed = false
        var closed = false
        var served = 0
        var upload: UploadState?

        init(_ conn: NWConnection) {
            self.conn = conn
        }
    }

    private struct UploadState {
        let session: UploadSession
        let request: HTTPRequest
        var remaining: Int64
    }

    private static let maxRequestsPerConnection = 64

    let port: UInt16
    private let router: Router
    private let queue = DispatchQueue(label: "com.troylc.HarmonyDrop.http", qos: .userInitiated)
    private let started = StartFlag()
    private var listener: NWListener?
    private var connections: [Connection] = []

    init(port: UInt16, router: Router) {
        self.port = port
        self.router = router
    }

    // MARK: 生命周期

    func start(completion: @escaping @Sendable (Result<UInt16, Error>) -> Void) {
        queue.async { [self] in
            if listener != nil {
                if started.claim() { completion(.success(port)) }
                return
            }
            do {
                guard let nwPort = NWEndpoint.Port(rawValue: port) else {
                    throw ServerError.badPort(port)
                }
                let parameters = NWParameters.tcp
                parameters.allowLocalEndpointReuse = true
                let listener = try NWListener(using: parameters, on: nwPort)
                self.listener = listener
                listener.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        if self.started.claim() { completion(.success(self.port)) }
                    case .failed(let error):
                        if self.started.claim() { completion(.failure(error)) }
                        self.queue.async { self.shutdown() }
                    default:
                        break
                    }
                }
                listener.newConnectionHandler = { [weak self] connection in
                    self?.accept(connection)
                }
                listener.start(queue: queue)
            } catch {
                if started.claim() { completion(.failure(error)) }
            }
        }
    }

    func stop() {
        queue.async { [self] in shutdown() }
    }

    private func shutdown() {
        listener?.cancel()
        listener = nil
        for connection in connections {
            connection.conn.cancel()
        }
        connections.removeAll()
    }

    // MARK: 接收

    private func accept(_ nwConnection: NWConnection) {
        let connection = Connection(nwConnection)
        connections.append(connection)
        nwConnection.start(queue: queue)
        receive(connection)
    }

    private func receive(_ connection: Connection) {
        guard !connection.closed, !connection.busy else { return }
        connection.conn.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                if connection.upload != nil {
                    self.consumeUpload(connection, data)
                } else {
                    connection.buffer.append(data)
                    self.processBuffer(connection)
                }
            }
            if isComplete { connection.peerClosed = true }
            if error != nil {
                self.close(connection)
                return
            }
            if connection.closed || connection.busy { return }

            if connection.upload != nil {
                if connection.peerClosed {
                    self.failUpload(connection, message: "上传还没完成，连接就断开了，请重试。")
                } else {
                    self.receive(connection)
                }
                return
            }
            if connection.peerClosed {
                self.close(connection)
                return
            }
            self.receive(connection)
        }
    }

    private func processBuffer(_ connection: Connection) {
        guard !connection.closed, !connection.busy, connection.upload == nil else { return }
        guard let headerEnd = connection.buffer.range(of: HTTPRequest.crlfcrlf) else {
            if connection.buffer.count > HTTPRequest.maxHeadBytes {
                connection.busy = true
                let response = plainError(431, "请求头太大", "浏览器发来的请求头超过限制了。")
                send(response, method: "GET", on: connection, keepAlive: false) { _ in
                    self.close(connection)
                }
            }
            return
        }
        let headData = Data(connection.buffer[connection.buffer.startIndex..<headerEnd.lowerBound])
        connection.buffer = Data(connection.buffer[headerEnd.upperBound...])
        do {
            let request = try HTTPRequest.parseHead(headData)
            dispatch(request, connection)
        } catch {
            connection.busy = true
            let message = (error as? HTTPParseError)?.message ?? "请求格式不正确。"
            let response = plainError(400, "请求格式不对", message)
            send(response, method: "GET", on: connection, keepAlive: false) { _ in
                self.close(connection)
            }
        }
    }

    private func dispatch(_ request: HTTPRequest, _ connection: Connection) {
        if request.method == "POST" {
            startUpload(request, connection)
            return
        }
        connection.busy = true
        let response = router.respond(to: request)
        let keepAlive = request.keepAlive
            && !response.close
            && connection.served < Self.maxRequestsPerConnection
        send(response, method: request.method, on: connection, keepAlive: keepAlive) { ok in
            connection.busy = false
            connection.served += 1
            guard ok, keepAlive, !connection.closed else {
                self.close(connection)
                return
            }
            if connection.peerClosed {
                self.close(connection)
                return
            }
            if !connection.buffer.isEmpty {
                self.processBuffer(connection)
            }
            if !connection.busy && !connection.closed && connection.upload == nil {
                self.receive(connection)
            }
        }
    }

    // MARK: 上传

    private func startUpload(_ request: HTTPRequest, _ connection: Connection) {
        switch router.prepareUpload(request, contentLength: request.contentLength) {
        case .rejected(let response):
            connection.busy = true
            send(response, method: request.method, on: connection, keepAlive: false) { _ in
                self.close(connection)
            }
        case .accepted(let boundary, let directory):
            guard let length = request.contentLength, length > 0 else {
                connection.busy = true
                let response = plainError(411, "缺少内容长度", "上传请求需要 Content-Length。")
                send(response, method: request.method, on: connection, keepAlive: false) { _ in
                    self.close(connection)
                }
                return
            }
            connection.upload = UploadState(
                session: UploadSession(boundary: boundary, directory: directory),
                request: request,
                remaining: length
            )
            if request.headers["expect"]?.lowercased().contains("100-continue") == true {
                connection.conn.send(
                    content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8),
                    completion: .contentProcessed { _ in }
                )
            }
            if !connection.buffer.isEmpty {
                let buffered = connection.buffer
                connection.buffer.removeAll()
                consumeUpload(connection, buffered)
            }
        }
    }

    private func consumeUpload(_ connection: Connection, _ data: Data) {
        guard var upload = connection.upload else { return }
        let take = Int(min(Int64(data.count), upload.remaining))
        if take > 0 {
            do {
                try upload.session.consume(Data(data.prefix(take)))
            } catch {
                upload.session.abort()
                connection.upload = nil
                let message = (error as? UploadError)?.message ?? "上传失败，请重试。"
                var status = 400
                if let uploadError = error as? UploadError, case .tooLarge = uploadError {
                    status = 413
                }
                connection.busy = true
                send(plainError(status, "上传失败", message), method: upload.request.method, on: connection, keepAlive: false) { _ in
                    self.close(connection)
                }
                return
            }
            upload.remaining -= Int64(take)
            connection.upload = upload
        }
        if upload.remaining <= 0 {
            connection.upload = nil
            finishUpload(connection, upload)
        }
    }

    private func finishUpload(_ connection: Connection, _ upload: UploadState) {
        connection.busy = true
        let response: HTTPResponse
        do {
            let saved = try upload.session.finish()
            response = router.finishUpload(saved, requestPath: upload.request.path)
        } catch {
            let message = (error as? UploadError)?.message ?? "上传失败，请重试。"
            var status = 400
            if let uploadError = error as? UploadError, case .tooLarge = uploadError {
                status = 413
            }
            response = plainError(status, "上传失败", message)
        }
        send(response, method: upload.request.method, on: connection, keepAlive: false) { _ in
            self.close(connection)
        }
    }

    private func failUpload(_ connection: Connection, message: String) {
        connection.upload?.session.abort()
        connection.upload = nil
        connection.busy = true
        send(plainError(400, "上传失败", message), method: "POST", on: connection, keepAlive: false) { _ in
            self.close(connection)
        }
    }

    // MARK: 发送

    private func send(
        _ response: HTTPResponse,
        method: String,
        on connection: Connection,
        keepAlive: Bool,
        completion: @escaping @Sendable (Bool) -> Void
    ) {
        let headData = Data(makeHead(response, keepAlive: keepAlive).utf8)
        let headOnly = method == "HEAD"

        switch response.body {
        case .empty:
            connection.conn.send(content: headData, completion: .contentProcessed { error in
                completion(error == nil)
            })
        case .data(let body):
            var payload = headData
            if !headOnly { payload.append(body) }
            connection.conn.send(content: payload, completion: .contentProcessed { error in
                completion(error == nil)
            })
        case .file(let file):
            let sendBody = !headOnly && file.length > 0
            let hooks = response.hooks
            connection.conn.send(content: headData, completion: .contentProcessed { error in
                guard error == nil else {
                    hooks?.onFinish(false)
                    completion(false)
                    return
                }
                guard sendBody else {
                    completion(true)
                    return
                }
                guard let pump = FilePump(
                    file: file,
                    connection: connection.conn,
                    progress: hooks?.onProgress,
                    completion: { ok in
                        hooks?.onFinish(ok)
                        completion(ok)
                    }
                ) else {
                    hooks?.onFinish(false)
                    completion(false)
                    return
                }
                pump.start()
            })
        case .zip(let stream):
            let hooks = response.hooks
            connection.conn.send(content: headData, completion: .contentProcessed { error in
                guard error == nil else {
                    hooks?.onFinish(false)
                    completion(false)
                    return
                }
                guard !headOnly else {
                    completion(true)
                    return
                }
                ZipPump(
                    stream: stream,
                    connection: connection.conn,
                    progress: hooks?.onProgress,
                    completion: { ok in
                        hooks?.onFinish(ok)
                        completion(ok)
                    }
                ).start()
            })
        }
    }

    private func makeHead(_ response: HTTPResponse, keepAlive: Bool) -> String {
        var head = "HTTP/1.1 \(response.status) \(HTTPStatus.reason(response.status))\r\n"
        var hasLength = false
        for (name, value) in response.headers {
            head += "\(name): \(value)\r\n"
            if name.lowercased() == "content-length" { hasLength = true }
        }
        if !hasLength {
            let length: Int64
            switch response.body {
            case .empty: length = 0
            case .data(let data): length = Int64(data.count)
            case .file(let file): length = file.length
            case .zip(let stream): length = stream.totalSize
            }
            head += "Content-Length: \(length)\r\n"
        }
        head += "Connection: \(keepAlive ? "keep-alive" : "close")\r\n"
        head += "Server: HarmonyDrop/1.0\r\n\r\n"
        return head
    }

    // MARK: 收尾

    private func plainError(_ status: Int, _ title: String, _ message: String) -> HTTPResponse {
        var response = HTTPResponse.html(status, Router.errorHTML(title: title, message: message))
        response.close = true
        return response
    }

    private func close(_ connection: Connection) {
        guard !connection.closed else { return }
        connection.closed = true
        connection.upload?.session.abort()
        connection.upload = nil
        connection.conn.cancel()
        connections.removeAll { $0 === connection }
    }

    // MARK: 错误文案

    static func describe(_ error: Error) -> String {
        if let serverError = error as? ServerError {
            return serverError.errorDescription ?? "服务器启动失败。"
        }
        if let nwError = error as? NWError {
            switch nwError {
            case .posix(let code):
                switch code {
                case .EADDRINUSE: return "端口已被其他程序占用，请在面板里换一个端口再试。"
                case .EACCES: return "没有权限监听该端口，请改用 1024 以上的端口。"
                default: return "网络错误（\(code.rawValue)），请重试。"
                }
            default:
                return "网络错误，请重试。"
            }
        }
        return error.localizedDescription
    }
}
