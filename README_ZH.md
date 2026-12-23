# Codex Mobile

[English](README.md) · [参与开发](CONTRIBUTING.md) · [MIT 许可](LICENSE)

Codex Mobile 是一个非官方的实验性 iPhone 客户端。通过局域网与 Mac 配对后，可以查看 Codex 项目、最近对话和运行状态。

**0.1 版仅提供只读预览。** 对话列表展示标题或首行摘要。完整正文、发送、追加、中断及审批尚未开放。

## 快速开始

准备好安装了 ChatGPT 的 Mac、已登录的 Codex 账号、Go 1.26.9、Xcode 和 iOS 17 或更高版本的 iPhone。主机端依赖 `/Applications/ChatGPT.app` 中随附的 Codex CLI。

### 安装主机端

在仓库根目录以当前登录用户执行

```sh
./host/install-macos.sh
open "$HOME/Applications/Codex Mobile Gateway.app"
```

[安装脚本](host/install-macos.sh)构建 Go 网关、桌面适配器和面板入口。程序文件位于 `~/.codex-mobile/bin`，用户登录时由 `~/Library/LaunchAgents/local.codexmobile.gateway.plist` 启动。再次运行安装脚本会重启网关。

### 启动共享桌面

等正在执行的任务结束并保存工作，再在本机管理页点「启动新版共享桌面」。如果 ChatGPT 正在运行，用 ⌘Q 完全退出。网关最多等待 15 分钟，检测到应用退出后自动拉起。刷新面板，确认显示「共享桌面」。

桌面与网关各自通过本机私有 Unix 套接字连接同一个 App Server，适配器负责转换桌面的标准输入输出协议。使用私有标准输入输出通道的旧进程无法直接切换。关闭桌面可能中断任务。要恢复默认模式，等工作结束后退出，再从官方图标打开即可。

### 在 iPhone 上运行和配对

首次真机编译时复制签名配置模板，在 `ios/Local.xcconfig` 中填写自己的开发团队和唯一包名。模拟器可直接使用工程默认配置。

```sh
cp -n ios/Local.xcconfig.example ios/Local.xcconfig
open ios/CodexMobile.xcodeproj
```

在 Xcode 中选择 `CodexMobile` 运行。手机与 Mac 连接到同一可信私网 IPv4 子网，在 Mac 上点「生成配对码」，在手机上点「扫码配对」，允许访问本地网络。可使用相机，或从相册中选取二维码。

## 数据和连接边界

- 二维码含一次性邀请码及证书指纹，5 分钟后或配对成功后失效。手机通过 TLS 连接网关的 TCP 47357 端口，凭据保存在钥匙串。原始 App Server 接口只留在 Mac 上。
- 已配对设备可读取项目名、对话标题或第一行摘要和运行状态。请妥善保管二维码、管理页地址和 `~/.codex-mobile`。在 Mac 面板点「撤销访问」即可取消授权。
- 前台约每 12 秒刷新一次。缺少项目 ID 的对话可能只在「全部对话」出现。当前没有公网中继，更换主机地址或证书后可能需要重新配对。
- 共享启动依赖桌面版本。面板只检测到默认 daemon 时，无法据此确认它正在执行桌面的当前对话。

### 停止常驻服务

等任务完成后执行以下命令。配对记录会保留。

```sh
launchctl disable "gui/$(id -u)/local.codexmobile.gateway"
launchctl bootout "gui/$(id -u)/local.codexmobile.gateway"
```

要恢复服务，先执行 `launchctl enable "gui/$(id -u)/local.codexmobile.gateway"`，再运行安装脚本。

## 许可

项目采用 [MIT 许可](LICENSE)。扫码组件改编自 [Multigravity](ios/Multigravity-LICENSE.txt)，其他依赖详见[第三方许可](THIRD_PARTY_NOTICES.md)。
