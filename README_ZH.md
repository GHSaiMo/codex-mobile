<p align="center">
  <img src="ios/CodexMobile/Assets.xcassets/AppLogo.imageset/AppLogo.png" width="112" height="112" alt="Modex 云中 M" />
</p>

<h1 align="center">Modex</h1>

<p align="center">
  <strong>在电脑上启动 Codex 任务，用 iPhone 或安卓手机继续同一轮对话。</strong>
</p>

<p align="center">
  <a href="README.md">English</a> · <b>简体中文</b>
  <br />
  <a href="#快速开始">快速开始</a> · <a href="docs/GUIDE_ZH.md">使用指南</a> · <a href="#常见问题">常见问题</a> · <a href="docs/PROTOCOL.md">网关协议</a> · <a href="LICENSE">MIT 许可</a>
</p>

**Modex 是 [Multigravity](https://github.com/GHSaiMo/antigravity-mobile) 的兄弟产品。** Multigravity 连接 Google Antigravity，Modex 连接 **OpenAI Codex**。两款产品沿用相同的项目列表、轮次导轨和模型选择手势。

假设你让 Codex 排查一项测试失败的原因。离开电脑后，你可以在手机上看实时输出，往**正在执行的这一轮**里补一句「先检查时区，暂时不要改代码」，再查看 Codex 建议的改动。回到电脑旁，就能在原对话里继续工作。

| 当前版本 | 使用条件 |
| --- | --- |
| [安卓客户端](android/README.md) | 原生 Kotlin 和 Jetpack Compose，支持 Android 10 及以上的手机和平板。安装已签名 APK，界面为简体中文。 |
| iPhone 客户端 | 原生 SwiftUI，支持 iOS 17 及以上。下载 IPA 自行签名，或用 Xcode 编译安装，界面为简体中文。 |
| Mac 主机端 | Go 网关，以及已登录 Codex 的兼容桌面应用 `/Applications/ChatGPT.app` |
| Windows 主机端（实验性） | Windows 10 (2004+) / Windows 11 x64 和官方 `OpenAI.Codex` 安装包，参见 [Windows 安装指南](docs/WINDOWS.md) |
| 连接环境 | 首次配对时，两台设备位于同一可信私网 IPv4 子网。使用期间请保持电脑唤醒、桌面应用运行。 |

Modex 是独立开发的实验性开源项目，与 OpenAI 无官方关联。仓库沿用 `codex-mobile` 这一名称。Mac 支持局域网和 Tailscale 子网路由。Windows 预览版支持登录后常驻、默认共享启动和桌面重开后自动重连。安卓预览版已通过两种主机的局域网联调。Modex 不提供公网中继。

## 能做什么

| 你想做的事 | 在 Modex 中操作 |
| --- | --- |
| 跟进长任务 | 看流式回复和计划进度，点标题下的轮次，在大纲里搜索并跳到之前的问答。 |
| 调整任务方向 | 追加到当前轮次、排队发送下一条消息，或中断当前轮次。追加和中断前，网关会核对轮次 ID。 |
| 在 iPhone 上采用追问建议 | 连接兼容的 Mac 共享桌面后，轻点官方建议即可填入空输入框。可以编辑后再发送，点 × 关闭本轮建议。 |
| 发起下一个任务 | 选择项目或独立会话，轻点切换两个常用模型，长按滑动选择模型和推理强度。 |
| 分享结果 | 长按回复分享 Markdown 或长图，点回复里的文档或图片即可预览和分享原件。 |
| 审查代码 | 跨轮次查看补丁，在 Git 工作目录中搜索代码，预览源码和 Markdown，按次审批支持的命令或文件改动。 |
| 管理持续运行的工作 | 查看上下文、用量、目标、预算、定时任务和后台命令，检查技能、MCP 服务、插件和记忆设置。 |

部分功能取决于电脑端 Codex 桌面版本，详请见[使用指南](docs/GUIDE_ZH.md)。

## 快速开始

### 下载安装包

[最新版下载](https://github.com/GHSaiMo/codex-mobile/releases/latest) · [SHA-256 校验值](https://github.com/GHSaiMo/codex-mobile/releases/latest/download/checksums.txt)

- **安卓** · 直接安装 `Modex-vX.Y.Z.apk`。正式包使用固定签名，能与本机构建的 `.preview` 版共存，首次使用需单独配对。
- **iPhone** · 下载 `Modex-vX.Y.Z-unsigned.ipa`，为自己的设备签名后安装。也可[使用 Xcode 构建](#iphone)。
- **电脑** · 同一版本提供 Apple 芯片 Mac、Intel Mac 和 Windows 10 (2004+) / Windows 11 x64 的预编译网关。安装前请用 `checksums.txt` 核对对应文件。

### 推荐用 AI 安装网关

支持 macOS 和 Windows 10 (2004+) / Windows 11 x64（预览版）。请先在官方桌面端登录 Codex。安装指令用于部署电脑端网关。

在运行官方 Codex 桌面端的电脑上，把这句话发给能在本机执行命令的 AI 助手，例如 Codex、Claude Code 或 Antigravity。

> 请阅读 https://modex.page/install.md 并在这台电脑上安装 Modex 网关，设为登录后自动运行，验证已连接 Codex 共享桌面，然后在本机打开配对二维码。

AI 会从 GitHub Releases 下载对应的网关，校验 SHA-256，设置登录后自动运行，并检查共享桌面。无需安装 Go，也不用手动运行 PowerShell。

如果已连接共享桌面，直接继续。若仍是私有模式，等任务结束并保存后，完全退出 ChatGPT 一次再重开（Mac 用 ⌘Q，Windows 用 Ctrl+Q）。打开手机上的 Modex，扫描电脑上显示的二维码。配对码五分钟内仅能使用一次。配对后可直接控制会话，沿用电脑上的权限。可随时在电脑的「已配对设备」中允许切换会话权限或移除设备。

[install.md](https://modex.page/install.md) · [随版本发布的安装指南](https://github.com/GHSaiMo/codex-mobile/releases/latest/download/install.md)

## 手动从源码安装（Mac）

### 1. 在 Mac 上安装 Modex 网关

先在桌面端登录 Codex。准备好 Git、Go 1.26.9 或更新版本以及 Xcode。[安装脚本](host/install-macos.sh)会检查 ChatGPT 随附的 Codex CLI。请用当前登录的 macOS 用户执行，无需 `sudo`。

```sh
git clone https://github.com/GHSaiMo/codex-mobile.git
cd codex-mobile
./host/install-macos.sh
export PATH="$HOME/.local/bin:$PATH"
modex
```

`modex` 在终端显示配对二维码，并打开本机管理页。安装脚本在 `~/.local/bin/modex` 创建命令入口，不改动 shell 配置。以上 `export` 只影响当前终端。新窗口中找不到命令时可直接运行 `~/.local/bin/modex`。

安装脚本将网关、桌面适配器和管理页启动程序放入 `~/.codex-mobile/bin`，通过 `~/Library/LaunchAgents/local.codexmobile.gateway.plist` 在用户登录时启动网关。配对后可以关闭网页。

### 2. 连接官方桌面

首次安装会默认开启共享启动，升级时会保留手动关闭的选择。**退出前请等正在运行的任务结束，并保存工作。** 如果安装时 Codex 已经打开，用 **⌘Q** 完全退出一次。之后可以直接从 Dock、Spotlight 或「应用程序」重开官方应用。

在网关面板的「Codex 服务」中，看到 **「共享桌面」和 App Server PID** 即表示已连接。「默认共享启动已就绪」只表示下次启动配置已经生效。已经使用私有标准输入输出通道的进程无法原地切换。桌面重启后，网关会自动寻找新的 App Server，手机回到前台后会重新同步。重连不会自动重发消息。

### 3. 安装手机客户端

#### 安卓预览版

用 Android Studio 打开 `android/`，也可使用仓库自带的 Gradle Wrapper。需要 JDK 17、Android SDK Platform 36 和 Build Tools 36.0.0。连接一台已授权的安卓手机或启动模拟器，多台设备同时在线时用 `ANDROID_SERIAL` 指定目标。

```sh
cd android
./gradlew installPreview
```

Windows PowerShell 使用 `.\gradlew.bat installPreview`。预览版采用独立包名和开发机的本地调试签名。更新时请沿用原签名，以便保留配对。APK 路径、验证方法和功能边界见[安卓指南](android/README.md)。

#### iPhone

从仓库根目录执行以下命令。签名模板只需复制一次。

```sh
cp -n ios/Local.xcconfig.example ios/Local.xcconfig
open ios/CodexMobile.xcodeproj
```

在 `ios/Local.xcconfig` 里填写开发团队 `DEVELOPMENT_TEAM` 和唯一的包标识 `PRODUCT_BUNDLE_IDENTIFIER`。在 Xcode 选择 **CodexMobile** 方案及你的 iPhone，按 **⌘R** 运行。手机上显示的应用名称是 **Modex**。只在模拟器上体验时可跳过签名配置。

已注册的 iPhone 在外地也可尝试[通过 Tailscale 私有安装](docs/IOS_OTA.md)。这个可选工具临时提供一个已签名版本，最长 30 分钟，更新需要在手机 Safari 中确认。

### 4. 扫码配对（配对即用）

1. 在 Mac 上运行 `modex`，或在管理页点「生成配对码」。常用终端命令：`modex open`（打开管理页）、`modex status`（检查共享启动设置）、`modex version`（查看版本）、`modex update` / `modex upgrade`（在线检查并更新网关，支持 `--check`）、`modex restart`（重启网关）、`modex logs`（查看最近诊断日志）。
2. 在手机的 Modex 欢迎页点「扫描电脑端配对二维码」，按系统提示允许访问局域网。可以用相机扫描，也可以从相册选择二维码。无法扫码时，点「粘贴配对链接或手动输入」，选择电脑系统。用 Mac 终端运行 `~/.local/bin/modex link`，或用 Windows PowerShell 运行 `& "$HOME\.codex-mobile\bin\modex.exe" link`。将一次性链接粘贴到手机，切勿转发链接或二维码。
3. **配对成功后即可使用常规手机端功能**（对话控制、命令与文件审批、工作区检索、模型与工具/技能/插件/记忆/定时任务管理及账号配额，参考 Multigravity 零门槛体验），支持 ChatGPT 订阅账号、OpenAI API Key 以及自定义模型提供方登录。切换会话权限还需要桌面端能识别当前账号，并在电脑上为该设备单独开启。如需断开某台设备，在电脑管理页点「移除设备」即可。

> [!IMPORTANT]
> 手机发送的消息和审批沿用电脑端 Codex 的工具与沙箱权限，请仅配对本人可信设备。

### 网关配置文件（`~/.codex-mobile/.env`）

网关启动时会自动读取 `~/.codex-mobile/.env`（也可用 `MODEX_ENV` 指定自定义路径；已有进程环境变量优先级更高），无需在 macOS 上手动修改 LaunchAgent plist（升级网关时也不会丢失配置）：

```env
# 自定义自建云端中继调度地址
# MODEX_RELAY_DISPATCHER=https://relay.example.com

# 自建中继单文件传输上限（MiB，范围 10~256，默认 64；仅在非官方 MODEX_RELAY_DISPATCHER 自建中继下生效，
# 官方 *.modex.page 中继始终强制 64 MiB；同时请在自建 VPS 上将 MGY_RELAY_MAX_REQ_BODY_MB 调至 目标值+16 以上，
# 超过 200 MiB 时同步调大 MODEX_MAX_UPLOAD_MB，超过 100 MiB 勿套 Cloudflare 橙云代理）
# MODEX_CUSTOM_RELAY_MAX_MB=200

# 局域网直连单文件上传上限（MiB，范围 10~4096，默认 200）
# MODEX_MAX_UPLOAD_MB=200

# 关闭云端中继，仅保留局域网直连
# MODEX_RELAY_DISABLE=1
```

修改后运行 `modex restart` 即可重载配置，运行 `modex logs` 可查看慢查询与断线诊断日志。

### 在外使用 Tailscale

先在家里完成配对。外出后，手机仍会连接配对时保存的 Mac 局域网地址。已有 [Tailscale 子网路由](https://tailscale.com/docs/features/subnet-routers)覆盖该地址，且访问策略允许手机连接 TCP `47357` 时，只需更新网关。无需给 Mac 安装 Tailscale、重新扫码或配置公网端口。

- **默认的源地址转换（SNAT）**　直接打开 Modex。网关看到的是同一局域网内的路由器地址。
- **子网路由器保留手机源地址**　在 Mac 运行 `modex open`，找到「已配对设备」中的这部手机，展开「Tailscale 子网路由」，填入 **手机自己的 Tailscale IPv4 地址** 并点「保存地址」。在 Modex 下拉刷新，再刷新管理页，确认「最近同步」旁显示「Tailscale 子网」。清空地址并保存可取消绑定，原有局域网配对继续有效。

此方式需要手机能路由到 Mac 的局域网地址。两个客户端都使用配对时保存的局域网 IPv4 地址，暂不支持直接填写 `100.x` 地址或 MagicDNS 名称。安卓端已实测局域网，Tailscale 子网路由尚待安卓真机验证。

## 常用操作

以下功能对应当前源码。使用已发布的安装包时，请核对客户端和网关版本。旧版网关未提供的选项会隐藏或提示更新。

- **切换主机**　在「设置 → 已配对主机」扫码添加电脑，回到首页轻点或滑动标题切换。工作区置顶、排序与常用模型按主机保存。
- **整理对话**　按项目或状态分组，右滑置顶，左滑归档空闲对话。归档和恢复会同步到电脑。
- **项目聚合**　开启后，轻点会话卡片上的文件夹图标筛选项目，再点一次取消筛选。轻点项目名打开会话。
- **用量分享**　进入「账户与配额 → Token 历史」，左上角选海报，右上角选报告。图片在手机上生成，分享前可预览。
- **账户与配额**　轻点首页配额条，查看套餐、剩余比例与重置时间。备用账号配额与切号通过 [Cockpit Tools](https://github.com/jlcodes99/cockpit-tools) 本地接口获取。详见[使用指南](docs/GUIDE_ZH.md#切换电脑与查看配额)。
- **新建会话**　首页轻点「＋」选择项目。已筛选到某个项目时，直接进入该项目的草稿。长按「＋」可新建独立会话。首次发送时才在电脑上创建对话。
- **切换模型和强度**　在「设置 → 模型」配置首选和次选。轻点底部胶囊切换，长按上滑选择模型，向右滑选择推理强度，松手确认。运行中切换会在下一轮生效。
- **会话权限**　新建或空闲会话中，轻点模型旁的盾牌。在电脑的「已配对设备」中开启「允许切换会话权限」后，可选只读或默认权限。完全访问还需单独授权并确认。发送后，手机和电脑上的本会话后续轮次都会沿用。[查看风险与切回方法](docs/GUIDE_ZH.md#会话权限)。
- **浏览长对话**　点标题第二行的轮次打开导轨。在「设置 → 对话界面 → 工具执行详情」选择单行摘要、展开或省略。失败和待审批事项仍然可见。
- **追加或排队**　弯箭头把指令追加到当前轮次。「加入队列」会提交一条后续消息，当前任务结束后可能自动执行。红色方块中断当前轮次，后台命令可能继续运行。
- **桌面端附图**　点正文上方的图片即可预览。iPhone 加载失败时可点「重试」。临时文件已被清理的图片可能无法再打开。

图片、引用、分叉、文件审查、审批和桌面能力边界的详细说明见[使用指南](docs/GUIDE_ZH.md)。

## 工作原理

```mermaid
flowchart LR
  phone["Modex · iPhone / Android"]
  subgraph mac["你的 Mac"]
    gateway["Modex 网关"]
    desktop["Codex 桌面端"] <--> adapter["桌面适配器"]
    adapter <--> server["Codex App Server"]
    gateway <--> server
  end
  phone <-->|局域网或 Tailscale 子网 TLS| gateway
```

官方桌面和网关通过本机私有 Unix 套接字连接同一个 App Server。适配器负责转换桌面的标准输入输出协议。账号登录和工具执行都留在 Mac 上，已配对手机通过网关直接同步和操作会话。进程、账号和轮次的核对方式见[网关协议](docs/PROTOCOL.md)。

### 隐私与配对

- 配对码包含一次性邀请码和网关证书指纹，五分钟后或成功使用一次后失效。请妥善保管配对码、本机管理页地址和 `~/.codex-mobile` 目录。
- 手机核对证书指纹，通过 TLS 连接网关的 TCP `47357` 端口。iOS 用钥匙串保存设备凭据，安卓使用 Android Keystore 密钥加密保存在应用私有目录，并排除系统备份。网关保存设备凭据的哈希值。原始 App Server 接口只留在 Mac 上。
- Modex 不提供公网中继。请勿把网关端口映射到公网。Codex 和所用工具仍可按各自配置访问外部服务。
- 点「移除设备」可随时解除设备配对。请仅配对本人可信设备。

## 常见问题

| 现象 | 检查方法 |
| --- | --- |
| 网关在线，却没有连接桌面 | 确认面板显示「共享桌面」。如果开机时桌面比网关更早恢复，可在面板点「重新应用」（若显示），等任务结束后完全退出并重开。已有自定义 CLI 或 WebSocket 配置时，可点「单次启动共享桌面」，在 15 分钟内退出，让网关自动拉起。 |
| 扫到了二维码却无法配对 | 生成新码，检查手机的网络权限、电脑防火墙和 Wi-Fi 客户端隔离。确认两端位于同一私网 IPv4 子网。 |
| 在家能用，连上 Tailscale 后却打不开 | 检查[子网路由和手机地址绑定](#在外使用-tailscale)。当前 Wi-Fi 与家中网段重叠时，可在蜂窝网络下保持 Tailscale 连接再试。 |
| 看得到标题却打不开正文，或 API Key 登录后无法操作 | 请更新至最新版 Modex 网关：新版配对后默认可访问全部对话，并兼容 OpenAI API Key 及自定义模型提供方登录。 |
| 回复停止更新 | 把 Modex 切回前台。列表约每六秒刷新一次，正文使用独立事件流，断线重连后重新加载最近的轮次。 |
| 发送或审批后没有收到回执 | 先回电脑核对最新活动，再决定是否重试，避免重复执行。 |

### 升级与回退

更新仓库后，重新运行安装脚本并编译客户端。安装脚本会重启网关，手机连接将短暂中断。安卓更新请沿用原应用 ID 和签名密钥。iOS 从 **Codex Mobile** 升级时请沿用原签名团队和包标识。工程名、配对协议和数据目录保持兼容。安装脚本会将识别到的旧版启动入口替换为 Modex 网关启动程序（`Modex Gateway.app`）。网关重启后，请重新打开管理页。

默认共享启动在当前用户的 macOS 图形登录环境中设置 `CODEX_CLI_PATH`，之后启动的其他应用也能看到这个变量。适配器只为官方桌面的默认本地服务切换传输方式。安装器会保留已有的自定义 CLI 或 WebSocket 配置，不改写官方应用、Dock 或 shell 配置。

运行 `~/.codex-mobile/bin/cmgateway shared-launch status` 可查看设置。若要恢复普通启动，在面板点「关闭默认共享」，或只执行下面第一行。已运行的应用保留当前环境。如果还要停止网关，请先等当前任务结束，再执行后两行。

```sh
~/.codex-mobile/bin/cmgateway shared-launch disable
launchctl disable "gui/$(id -u)/local.codexmobile.gateway"
launchctl bootout "gui/$(id -u)/local.codexmobile.gateway"
```

配对记录会保留。若要恢复，先执行 `launchctl enable "gui/$(id -u)/local.codexmobile.gateway"`，再运行安装脚本并在面板点「开启默认共享」。

## 参与开发与许可

欢迎阅读[贡献指南](CONTRIBUTING.md)和[网关协议](docs/PROTOCOL.md)。[反馈问题](https://github.com/GHSaiMo/codex-mobile/issues)时，请移除本机地址、配对码和私人对话内容。

Modex 采用 [MIT 许可](LICENSE)。原生界面和交互设计沿用兄弟产品 [Multigravity](https://github.com/GHSaiMo/antigravity-mobile) 的部分实现，详见 [Multigravity 原始许可](ios/Multigravity-LICENSE.txt)和[第三方许可说明](THIRD_PARTY_NOTICES.md)。
