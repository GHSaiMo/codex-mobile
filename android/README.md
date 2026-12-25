# Modex for Android

[简体中文](#安卓预览版) · [English](#building-the-android-preview) · [网关协议](../docs/PROTOCOL.md) · [MIT](../LICENSE)

## 安卓预览版

日常安装请用 [GitHub Release 中已签名的 APK](https://github.com/GHSaiMo/codex-mobile/releases/latest)。应用 ID 为 `page.modex.app`，签名证书的 [SHA-256 指纹](release-cert.sha256)可用 `apksigner verify --print-certs` 核对。正式包和下方的本地预览包可共存，配对资料各自独立。

用安卓手机或平板接着操作电脑上正在运行的 Codex 对话。界面采用原生 Kotlin 和 Jetpack Compose，交互参照兄弟产品 [Multigravity](https://github.com/GHSaiMo/antigravity-mobile)。手机和官方桌面通过同一台电脑上的共享 App Server 操作同一轮任务。界面为简体中文，支持 Android 10 及以上。

### 在本机构建和安装

1. 安装 JDK 17、Android SDK Platform 36、Build Tools 36.0.0 和 Platform Tools。使用 Android Studio 打开本目录，或把 `ANDROID_HOME` 指向 SDK。也可以将 SDK 路径写入本目录的 `local.properties` 中的 `sdk.dir`。首次构建需要下载 Gradle 和依赖。
2. 连接一台已授权的安卓设备或启动模拟器。如果同时连接多台设备，用 `adb devices` 核对目标，并设置 `ANDROID_SERIAL`。
3. 在仓库根目录运行以下命令。Windows PowerShell 请将 `./gradlew` 换成 `.\gradlew.bat`。

```sh
cd android
./gradlew testDebugUnitTest lintDebug assemblePreview
./gradlew installPreview
```

也可以复制 `app/build/outputs/apk/preview/app-preview.apk` 到手机安装，或执行 `adb install -r app/build/outputs/apk/preview/app-preview.apk`。请只安装自己构建或来源可信的包。**更新须沿用原应用 ID 和签名密钥**。如遇签名不一致，请先核对构建机和签名，卸载会清除本机配对。

| 构建任务 | 应用 ID | 用途 |
| --- | --- | --- |
| `assembleDebug` | `page.modex.app.debug` | 本地开发和调试 |
| `assemblePreview` | `page.modex.app.preview` | 开启代码和资源缩减，不可调试，使用本机调试签名 |
| `assembleRelease` | `page.modex.app` | 未签名的发布构建，分发前须单独签名 |

### 连接与第一次试用

1. 按[电脑端安装说明](../README_ZH.md#快速开始)准备 Mac 或 [Windows](../docs/WINDOWS.md)，确认网关已显示共享桌面。联调时优先使用与客户端同一版仓库的网关。
2. 两端接入同一可信局域网。扫码、从相册选一张只含目标二维码的图片，或粘贴网关生成的配对链接。相机权限只在扫码时使用。请勿转发二维码、终端中的链接或设备凭据。
3. 新设备默认仅可看概览。请在电脑的「已配对设备」中选择一条测试对话并保存授权。下拉刷新手机，点开该对话。指定对话权限已包含回复文档和图片的只读预览。新建、归档、模型列表和工具看板需要全部对话权限。审批、工作区文件、定时任务管理和账号用量等由电脑单独授权。
4. 用电脑发起一项无害的测试任务。手机切到后台再返回，核对输出、轮次和当前任务，追加一条指令或点红色方块中断。手机会在回到前台时重新订阅。若回执不明，请先回到电脑核对。客户端不会自动重发写操作。

### 常用操作和边界

- 首页轻点「＋」选项目，筛选到单个项目后轻点直接新建。长按始终新建独立会话。右滑卡片置顶，左滑归档空闲会话。主机标题支持点按、横滑和长按滑选。
- 点标题第二行的轮次查找历史，拖动右侧导轨定位。上弹页面从顶部短条下拉收起，也可使用系统返回。「设置 → 对话界面」可调整工具详情。
- 模型旁的盾牌可查看会话权限。需电脑授权全部对话及权限切换，完全访问另需授权并确认。发送前可撤销，发送后本会话后续轮次也会沿用。
- 短按底部胶囊切换两个常用模型。长按上滑选模型，再右滑选强度。运行中预选仅影响下一次手动发起的新轮次。追加、排队和中断均不会替换当前模型。
- 「＋」支持选图、导入 UTF-8 文本或代码、全屏编辑。长按回复可以选词引用或生成分享长图。使用系统文件选择器保存文件，无需授予整个存储空间的权限。Markdown、文本、PNG、JPEG 和 PDF 可在应用内预览。Office 文件可以保存或交给兼容应用查看。
- 邀请内的证书指纹固定电脑身份。应用使用 TLS 1.3，配对资料由 Android Keystore 密钥加密，保存在应用私有目录，排除系统备份。草稿只在内存中短暂保留。切换电脑、账号或授权变化、进程退出都会清空草稿。撤销授权不会删除已导出的文件。
- 支持配对时提供的私网 IPv4 地址。Android 模拟器已与两类主机完成局域网联调。经 Tailscale 子网路由访问 Mac 需能到达配对地址，安卓真机异地连接尚待验证。当前不接收裸公网地址、MagicDNS 名称或直接的 `100.x` 地址。
- 可用的模型、工具、额度和控制项由网关及授权决定。Cockpit Tools 仅提供获准读取的额度信息。Codex 的用量记录提供每日总数，历史图表显示每日趋势和热力图，无法按模型拆分。手机不能切换电脑登录账号。当前仅前台实时更新，不提供后台推送。

完整操作见[使用指南](../docs/GUIDE_ZH.md)。请勿将安装包、签名、主机名、二维码、真实对话和测试截图提交到仓库。

## Building the Android preview

For normal installation, use the [signed release APK](https://github.com/GHSaiMo/codex-mobile/releases/latest) with application ID `page.modex.app`. Verify its [certificate fingerprint](release-cert.sha256) with `apksigner verify --print-certs`. It can coexist with the local preview build and uses separate pairing data.

Modex uses Kotlin and Jetpack Compose on Android 10 or later. The interface is in Simplified Chinese. Open this directory in Android Studio or install JDK 17, Android SDK Platform 36, Build Tools 36.0.0 and Platform Tools. Set `ANDROID_HOME` or configure `sdk.dir` in a local `android/local.properties` file.

From the repository root with a single authorized device or emulator connected, run

```sh
cd android
./gradlew testDebugUnitTest lintDebug assemblePreview
./gradlew installPreview
```

Use `.\gradlew.bat` in PowerShell. Set `ANDROID_SERIAL` when more than one device is connected. The optimized, non-debuggable APK is at `app/build/outputs/apk/preview/app-preview.apk`. You can install it with `adb install -r`. The preview uses `page.modex.app.preview` and the local developer debug key. Keep both the application ID and signing key stable for upgrades. The debug package is separate. The release APK is unsigned.

### Pair and verify

- Set up a [Mac](../README.md#quick-start) or [Windows](../docs/WINDOWS.md) host with the corresponding gateway version and a shared desktop. Start on a trusted IPv4 LAN. Scan the QR, import a picture of one QR or paste a single pairing link. Do not share invitations.
- Grant access on the computer. Start with one disposable conversation. A fresh device can only see the overview. A conversation grant includes read-only access to linked documents. Other sensitive capabilities need separate grants. See the [user guide](../docs/GUIDE.md).
- With all-chat scope and permission switching enabled, tap the shield beside the model. Full access needs a separate grant and confirmation. Verify cancellation before sending and persistence in later turns of the same chat.
- Start a harmless task on the computer. Check streaming and background recovery on the phone. Verify thread and turn IDs on both sides before claiming a successful steer or interrupt. A timeout after submitting a change requires checking the desktop before trying again.
- The phone verifies the pinned certificate over TLS 1.3. Android Keystore protects the local pairing record. Backups exclude device credentials. Drafts are memory-only. Host, account or authorization changes discard pending drafts. Revocation cannot recall files already exported.
- Android emulator tests cover LAN connections to macOS and Windows. Remote access via a Tailscale subnet route to a Mac still needs verification on physical Android hardware. There is no public relay, direct tailnet address entry or background push service.

### Code map

| Area | Starting point |
| --- | --- |
| Invitation parsing, network and encrypted credentials | [Protocol](app/src/main/java/page/modex/app/Protocol.kt), [Gateway](app/src/main/java/page/modex/app/Gateway.kt), [Vault](app/src/main/java/page/modex/app/Vault.kt) |
| Lifecycle and authorization changes | [Mobile](app/src/main/java/page/modex/app/Mobile.kt), [Room](app/src/main/java/page/modex/app/Room.kt), [Timeline](app/src/main/java/page/modex/app/Timeline.kt) |
| Project navigation and chat controls | [Home](app/src/main/java/page/modex/app/Home.kt), [Chat](app/src/main/java/page/modex/app/Chat.kt), [ComposeBar](app/src/main/java/page/modex/app/ComposeBar.kt) |
| Local checks and test policy | [JVM tests](app/src/test/java/page/modex/app), [Contributing](../CONTRIBUTING.md) |

Multigravity adaptations and bundled licenses are listed in [third-party notices](../THIRD_PARTY_NOTICES.md).
