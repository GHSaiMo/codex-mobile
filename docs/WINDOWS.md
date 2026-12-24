# Windows 主机端预览

Modex 已在 Windows 11 x64 上验证官方桌面、网关和本地 App Server 的共享连接。Windows 目前使用单次共享启动。默认快捷方式、开机自启、WSL 项目和 Tailscale 子网路由尚未完成验证。iPhone 客户端仍需用 Mac 上的 Xcode 签名和安装。

## 安装

1. 按 [OpenAI 的 Windows 部署文档](https://learn.chatgpt.com/docs/enterprise/windows-deployment) 为当前用户安装官方桌面。商店显示名可能是 ChatGPT，包名为 `OpenAI.Codex`。也可以在 PowerShell 中运行下方第一条命令。已经安装时可以跳过。
2. 在桌面端完成登录，确认可以进入 Codex。首次切换前，等正在执行的任务结束后再完全退出桌面。
3. 准备 Git for Windows 和 Go 1.26.9 或更高版本。在同一用户的交互式 Windows 桌面，从仓库根目录运行安装脚本。

```powershell
winget install --id 9PLM9XGG6VKS --source msstore --exact
.\host\install-windows.ps1
```

安装器把网关、适配器、命令行工具和启动脚本放到当前用户的 `$HOME\.codex-mobile\bin`，然后启动网关并打开本机管理页。使用 `-BuildOnly` 可仅检查编译，使用 `-NoStart` 可仅安装。更新时如文件正在使用，安装器会停止，请在任务结束后退出共享桌面并结束当前用户的网关进程再更新。安装器不会改防火墙、登录项、全局环境变量或现有 Codex CLI。

## 启动和配对

以后在当前用户的 PowerShell 中运行以下命令即可启动网关或打开已运行网关的管理页。

```powershell
& "$HOME\.codex-mobile\bin\start-windows.ps1"
```

在管理页点「单次启动共享桌面」。已有桌面时网关会等待最多 15 分钟，可取消等待。看到「共享桌面」和 App Server PID 后，点「生成配对码」，用同一可信局域网中的 iPhone 扫码。首次配对默认只有概览权限。对话控制需要在这台主机的管理页单独授权。切勿复制其他电脑的配对文件、账号凭据或管理链接。

如果直接从开始菜单打开了官方应用，系统可能使用私有服务。先保存工作，再通过管理页重新启动共享窗口。也可以在 PowerShell 中分别执行下面的诊断和单次启动命令。仅在官方桌面已完全退出时执行第二条。

```powershell
& "$HOME\.codex-mobile\bin\cmgateway.exe" diagnose
& "$HOME\.codex-mobile\bin\cmgateway.exe" launch
```

## 排查

| 现象 | 检查方法 |
| --- | --- |
| `connected=true`，但 `sharedDesktop=false` | 当前连接尚未确认属于官方 GUI。检查是否通过网关启动、商店安装目录是否为系统盘的标准 WindowsApps 目录。 |
| `accountReady=false` | 在 Windows 桌面完成登录并等待项目加载，然后刷新管理页。 |
| 管理页可用，手机连接超时 | 查看 Windows 防火墙有无针对 `cmgateway.exe` 的显式阻止规则。仅在可信专用网络中按程序、网卡、来源子网和 TCP 47357 限定访问。管理页仅监听回环地址。请勿开放公网、转发端口或关闭防火墙。 |
| 无局域网地址 | 检查实体以太网或 Wi-Fi 适配器上的私网 IPv4 地址。虚拟网卡不会作为默认扫码地址。 |
| 共享启动失败 | 检查 `$HOME\.codex-mobile` 的权限。套接字完整路径长度上限为 102 个 UTF-8 字节。请勿通过放宽目录权限来解决问题。 |

## 实现与验证

网关只给新启动的官方桌面设置 `CODEX_CLI_PATH` 和 `CODEX_APP_SERVER_USE_LOCAL_DAEMON`。适配器保留桌面的标准输入输出接口，让安装包内的 `codex.exe app-server` 监听私有 AF_UNIX 套接字。网关经同一个套接字另建连接，核对 Windows 返回的进程 ID、服务诊断、进程用户、程序路径和父进程链。退出适配器时由 Windows Job Object 清理它启动的子进程。

Windows 沙箱可能给用户目录下的文件夹增加读取权限。安装器分别为 `bin`、`run` 和 `state` 创建不继承父目录权限的访问控制列表。证书及私钥、管理链接和配对记录只保存在 `state`，网关启动时会检查权限。不要把该目录加入项目、同步盘或诊断包。

以下命令在 Windows 上运行集成测试。测试通过单独的临时 `CODEX_HOME` 启动官方 App Server，使用本机模拟模型返回流式文本。两个客户端核对同一进程、对话和轮次，测试恢复、追加及中断。真实桌面的连接另用 `diagnose` 验证。两项测试都不能代替 iPhone 实机验收。

```powershell
Set-Location host
go vet ./...
$env:MODEX_WINDOWS_INTEGRATION = '1'
try { go test -count=1 ./... } finally { Remove-Item Env:MODEX_WINDOWS_INTEGRATION }
```
