# Windows 主机端预览

在当前用户的 Windows 10（2004 / Build 19041 及以上）或 Windows 11 x64 桌面安装后，Modex 随用户登录启动。平时可以直接打开官方桌面。完全退出再重开时，网关自动查找新的 App Server，手机沿用原配对。Codex 需要在该用户的桌面中运行。Windows 预览版尚未验证 WSL 项目和 Tailscale 子网路由。[安卓预览版](../android/README.md)可以直接在 Windows 上用 Gradle 构建安装，iPhone 客户端使用 Mac 上的 Xcode 签名和安装。

## 安装

1. 按 [OpenAI 的 Windows 部署文档](https://learn.chatgpt.com/docs/enterprise/windows-deployment) 为当前用户安装官方桌面。商店显示名可能是 ChatGPT，包名为 `OpenAI.Codex`。也可以在 PowerShell 中运行下方第一条命令。已经安装时可以跳过。
2. 在桌面端完成登录，确认可以进入 Codex。首次切换前，等正在执行的任务结束后再完全退出桌面。
3. 准备 Git for Windows 和 Go 1.26.9 或更高版本。在同一用户的交互式 Windows 桌面，从仓库根目录运行安装脚本。

```powershell
winget install --id 9PLM9XGG6VKS --source msstore --exact
.\host\install-windows.ps1
```

默认安装在 `$HOME\.codex-mobile\bin`。安装器会启动网关、打开管理页，并配置两项互相独立的用户设置。

- **登录启动**。在当前用户的 [Run 注册表项](https://learn.microsoft.com/en-us/windows/win32/setupapi/run-and-runonce-registry-keys) 登记网关登录项 `Modex Gateway`。`modex-agent.exe` 管理一个网关进程。网关异常结束时，等待 1 至 60 秒后重新启动。Windows 可能延迟执行登录项，用户注销后网关停止。
- **默认共享**。将当前用户的 `CODEX_CLI_PATH` 指向 `cm-desktop.exe`，然后[通知 Windows 桌面环境刷新](https://learn.microsoft.com/en-us/windows/win32/winmsg/wm-settingchange)。其他新进程也能继承该变量。安装器会保留冲突的自定义 CLI、WebSocket 和 daemon 配置，不会修改官方安装包、系统级变量、现有 CLI 或防火墙。

`-BuildOnly` 只编译。`-NoOpen` 跳过打开管理页。`-NoStart` 只安装文件，保留原设置。首次用 `-NoStart` 部署后，如需启用两项功能，请在交互式桌面执行下方的启用命令。

## 平时使用

从开始菜单、任务栏或常用快捷方式打开官方应用。桌面如果已经在运行，请先等任务完成，再用「文件 → 退出 ChatGPT」（Ctrl+Q）完全退出。只关窗口可能会让后台进程继续运行。安装前已打开的终端可能保留[旧环境](https://learn.microsoft.com/en-us/windows/win32/procthread/environment-variables)。重开终端，必要时注销 Windows 再登录。

在普通 PowerShell 中可随时打开管理页并检查状态。

```powershell
$bin = Join-Path $HOME '.codex-mobile\bin'
& "$bin\start-windows.ps1"
& "$bin\modex.exe" status
& "$bin\cmgateway.exe" diagnose
```

`loginRegistered=true` 表示登录项已登记。管理页还会显示当前进程是否由常驻程序管理。`sharedDesktop=true` 和 `accountReady=true` 表示网关已经接入官方桌面的共享服务并确认账户（支持 ChatGPT 账号、API Key 与自定义模型提供方）。点「生成配对码」，用同一可信局域网中的 iPhone 或安卓手机扫码，配对成功后即可在手机端完整使用。切勿复制其他主机的凭据、配对文件或管理链接。

桌面退出后，手机可能继续显示上次加载的对话和「正在恢复」。桌面重新就绪后，手机会重新核验账号、权限和对话。历史记录可以恢复。退出桌面可能中断正在运行的任务。网关不会重发未确认的操作，也不会替你启动或强制退出 Codex。

## 切换、更新与卸载

管理页可以关闭或开启「默认共享启动」。需要保留自定义启动环境时，使用「单次启动共享桌面」。已有桌面运行时网关最多等待 15 分钟，可以取消。在桌面完全退出后也可运行 `& "$bin\cmgateway.exe" launch`。

手动启用两项功能时，在前述 PowerShell 中运行以下命令。如果已经有独立运行的旧网关，请先等工作结束，执行 `& "$bin\start-windows.ps1" -Stop`，再按下列顺序启动。

```powershell
& "$bin\cmgateway.exe" login enable
& "$bin\cmgateway.exe" shared-launch enable
& "$bin\start-windows.ps1"
```

更新前先等任务结束、退出官方桌面，然后执行 `& "$bin\start-windows.ps1" -Stop`。回到仓库根目录重新运行安装脚本。更新保留已关闭的默认共享设置及已有的设备配对。`-Stop` 只停止当前会话中本安装目录的常驻程序和网关。下次登录仍按登记设置启动。

卸载前先退出官方桌面，依次执行以下命令。关闭登录项只影响后续启动。关闭共享时仅移除仍指向本安装目录的托管变量。

```powershell
& "$bin\cmgateway.exe" shared-launch disable
& "$bin\cmgateway.exe" login disable
& "$bin\start-windows.ps1" -Stop
```

确认设置已关闭后，注销 Windows 再登录，避免旧进程继续使用适配器路径。此后可以移除程序文件。保留 `state` 目录可在重装后继续使用原来的证书和配对。

## 排查

| 现象 | 检查方法 |
| --- | --- |
| `connected=true`，但 `sharedDesktop=false` | 当前连接尚未确认属于官方 GUI。检查是否仍有旧桌面进程、启动器是否覆盖用户变量，以及商店安装位置是否为标准 WindowsApps 目录。 |
| 登录后管理页打不开 | 检查 Windows 的「设置 → 应用 → 启动」是否允许网关登录项 `Modex Gateway`。手动运行启动脚本查看报错。 |
| `accountReady=false` | 在 Windows 桌面完成登录并等待项目加载，然后刷新管理页。 |
| 管理页可用，手机连接超时 | 查看 Windows 防火墙有无针对 `cmgateway.exe` 的显式阻止规则。仅在可信专用网络中按程序、网卡、来源子网和 TCP 47357 限定访问。管理页仅监听回环地址。请勿开放公网、转发端口或关闭防火墙。 |
| 无局域网地址 | 检查实体以太网或 Wi-Fi 适配器上的私网 IPv4 地址。虚拟网卡不会作为默认扫码地址。 |
| 共享启动失败 | 检查 `$HOME\.codex-mobile` 的权限。套接字完整路径长度上限为 102 个 UTF-8 字节。请勿通过放宽目录权限来解决问题。 |

## 实现与验证

已在 Windows 11 x64 实机测试开始菜单对应的应用入口、`codex://` 对话链接和直接启动官方可执行文件，并将安装与运行兼容门槛对齐官方 `OpenAI.Codex` 最低要求放宽至 Windows 10 2004（Build 19041+）x64（预览）。依赖当前官方桌面支持 `CODEX_CLI_PATH`。明确清空或覆盖环境变量的启动器、其他 Windows 账户和未继承新环境的旧进程不在保证范围内。

适配器核对安装位置、官方父进程、共享设置和启动参数。普通 CLI 调用会转给官方程序。适配器保留桌面的标准输入输出接口，让安装包内的 `codex.exe app-server` 监听私有 AF_UNIX 套接字。网关经同一个套接字另建连接，核对 Windows 返回的进程 ID、服务诊断、进程用户、程序路径和父进程链。退出适配器时由 Windows Job Object 清理它启动的子进程。每次启动都有独立的受保护目录和锁。适配器意外退出后，网关可回收已释放锁的套接字，不会清理不带标记的旧目录。

Windows 沙箱可能给用户目录下的文件夹增加读取权限。安装器分别为 `bin`、`run` 和 `state` 创建不继承父目录权限的访问控制列表。证书及私钥、管理链接和配对记录只保存在 `state`，网关启动时会检查权限。不要把该目录加入项目、同步盘或诊断包。

以下命令在 Windows 上运行集成测试。测试通过单独的临时 `CODEX_HOME` 启动官方 App Server，使用本机模拟模型返回流式文本。两个客户端核对同一进程、对话和轮次，测试恢复、追加及中断。真实桌面的连接另用 `diagnose` 验证。两项测试都不能代替手机实机验收。

```powershell
Set-Location host
go vet ./...
$env:MODEX_WINDOWS_INTEGRATION = '1'
try { go test -count=1 ./... } finally { Remove-Item Env:MODEX_WINDOWS_INTEGRATION }
```
