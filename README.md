# 星海互联（HarmonyDrop）

macOS 小工具：Mac 和鸿蒙手机连同一个 Wi-Fi，就能用手机浏览器和 Mac 互传文件。
手机端不用装 App，扫码或打开一个链接即可；文件只在局域网内流动，不经过任何服务器。

## 功能

- 打开就是一个原生双栏主窗口（Dock 里有图标）：左边扫码/地址/分享文件，右边最近传输；关掉窗口即退出。
- 内置极简 HTTP/1.1 服务器（Network.framework `NWListener`），默认监听 `0.0.0.0:8848`。
- 每个会话一个 8 位随机 token，链接形如 `http://192.168.1.5:8848/t/abcd2345/`；30 分钟无访问自动失效并换新 token。
- 手机页面：文件列表 + 单个下载 + 「打包下载全部」（流式 ZIP，不落临时文件）+ 上传表单。
- 面板「更改…」可以随时换分享目录并记住（下次启动仍是它）；系统面板不灵时可用「输入路径…」直接粘贴绝对路径；递归列出子文件夹里的文件，路径形如 `185/40分钟版/x.mp3`，ZIP 里也保留同样的目录结构。
- 下载支持 `Range`（拖动进度条、断点续传）；上传流式落盘，单文件上限 4 GB，重名自动加「 2」「 3」。
- 最近 10 条传输记录（时间、方向、文件名、大小、状态、进度、续传次数）保存在内存里；同一个文件只占一行，续传会更新原记录。
- 手机页面一访问，面板顶部立刻变成「手机已连接 · 正在访问」，右侧三步引导会自动勾掉前两步；15 秒没有请求就回到「等待手机扫码」。
- 打开 App 即启动 8848 服务；关掉窗口或按 ⌘Q 都等于退出 App，服务随之停止并释放端口；没有 launchd 守护进程、没有开机自启、没有子进程残留。
- 快捷键：⌘R 重新生成链接，⇧⌘O 在访达中显示分享文件夹；菜单「文件」下也有对应项。
- 应用图标是内置的「星海」图（`Resources/AppIcon.icns`，由 `scripts/make_icon_xinghai.py` 生成，可改色重出）。

## 构建与安装

要求：macOS 14+、Xcode 完整版（含 Swift 6 工具链）。无第三方依赖，不联网。

```bash
cd HarmonyDrop
bash scripts/build.sh        # release 构建 + 组装 build/星海互联.app + 签名 + 校验
open "build/星海互联.app"   # 或 bash scripts/run.sh
```

构建脚本会先 `killall HarmonyDrop`（避免旧进程占用签名与端口），再优先用
「Apple Development」证书签名；找不到证书时退回 ad-hoc 签名（`--sign -`），本机自用足够。

安装到「应用程序」（应用名会显示成「星海互联」）：

```bash
bash scripts/install.sh      # 构建 + 拷到 /Applications/星海互联.app + 校验签名
```

也可以手动把 `build/星海互联.app` 拷进 `/Applications`。
从旧名「互传台」升级时，新 App 使用同一个 Bundle ID，偏好与本地网络授权会延续；旧 App 可移到废纸篓。
首次启动 macOS 会弹「允许查找本地网络设备」，必须点允许，否则手机连不上（面板二维码旁有同样提示）。

## 使用

1. 打开「星海互联」，窗口里确认状态是「运行中 · 端口 8848」（绿色圆点）。
2. 手机相机扫码，或在浏览器输入面板上的地址 `http://<Mac 局域网 IP>:8848/t/<token>/`。
3. 手机页面顶部「打包下载全部」下载 ZIP；每个文件右侧「下载」单独下载；底部「上传到 Mac」把手机文件传过来。
4. Mac 上收到的文件在 `~/Downloads/星海互联/来自手机/`，面板「接收文件夹」可直接打开。
5. 想换一个文件夹分享：点面板「更改…」（或工具栏「更多 › 更改分享文件夹…」），选好立即生效（链接不变，手机刷新页面即可看到）。
6. 分享目录里增减文件后，点面板「刷新」或手机上刷新页面即可；链接失效（30 分钟无访问）时页面刷新会自动换新。

## 目录约定

```
HarmonyDrop/
├── Package.swift                 SwiftPM 清单（Swift 6 语言模式，可执行目标 + 测试目标）
├── Sources/HarmonyDrop/
│   ├── HarmonyDropApp.swift      @main、Window 场景、AppDelegate、AppModel、--headless 入口
│   ├── PanelView.swift           主窗口内容（原生双栏：工具栏 + 分栏 + inset 列表）
│   ├── Session.swift             token、30 分钟滑动过期、文件快照、传输记录
│   ├── HTTPServer.swift          NWListener HTTP/1.1 服务器 + 路由 + Range + 流式响应
│   ├── UploadSink.swift          multipart 流式落盘、重名避让、4 GB 上限
│   ├── ZipStream.swift           ZIP_STORED 流式打包（data descriptor + UTF-8 文件名）
│   └── QRCode.swift              CoreImage 生成二维码
├── Resources/Info.plist          本地网络说明、Bundle 元信息
├── Tests/HarmonyDropTests/       Swift Testing 单元测试
├── scripts/build.sh              构建 + 组装 .app + 签名 + 校验
├── scripts/run.sh                构建后启动
├── scripts/smoke.sh              一条命令内起停的冒烟测试
└── scripts/make_icon_xinghai.py  生成「星轨 + 海浪」应用图标
```

默认路径与偏好（`defaults write com.troylc.HarmonyDrop <key> <value>`）：

| key | 默认值 | 说明 |
| --- | --- | --- |
| `sharePath` | `~/Music/网易云音乐/电台节目` | 分享给手机的文件目录（启动时自动创建） |
| `port` | `8848` | HTTP 监听端口，被占用时面板显示中文错误 |

分享目录里**递归**列出全部非隐藏普通文件（含子文件夹，单次上限 3000 个），不按扩展名过滤；常见类型有对应 MIME，其他类型按 `application/octet-stream` 下载。
上传落盘目录固定为 `~/Downloads/星海互联/来自手机/`（首次上传时自动创建）。

## 测试

```bash
swift test                    # 40 项单元测试（Range、If-Range、ZIP、token、multipart、重名、路由、递归扫描、切换目录、传输合并、/status、连接活跃态）
bash scripts/smoke.sh         # 起 headless 进程 → curl → 杀进程，全程一条命令
```

冒烟测试只写 `.smoke/`，不碰真实音乐目录和下载目录；`--upload-path` 仅测试用。

## 常见问题

**手机打不开页面？** 确认手机和 Mac 在同一 Wi-Fi、没开 AP 隔离（访客网络常见）；Mac 防火墙放行本 App；
链接里的 IP 是不是当前 Wi-Fi 的地址（换网络后面板会重新生成）。

**二维码扫描后提示「无法连接」？** 大多数是本地网络权限被拒：系统设置 → 隐私与安全性 → 本地网络，打开「星海互联」，
然后重启 App。

**端口 8848 被占用？** 面板会显示「端口 8848 已被占用」，可用
`defaults write com.troylc.HarmonyDrop port -int 9000` 换端口后重启。

**链接过一会儿就失效？** 这是设计行为：30 分钟无任何访问会自动换 token，防止旧链接长期有效；
手机端刷新页面即得到新链接，面板也会同步显示。

**重新构建后 App 打不开或闪退？** 签名变了而旧进程还在。构建脚本已处理，手工重建时先
`killall HarmonyDrop` 再启动。

**打包下载的 ZIP 有大小限制吗？** 单包上限 4 GB（ZIP32 限制）。分享目录总大小超过 4 GB 时，手机页面不再显示打包按钮，改为提示逐个下载。