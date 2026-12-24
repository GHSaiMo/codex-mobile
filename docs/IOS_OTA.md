# 通过 Tailscale 私有安装 iOS 测试版

[English](#english)

在 Mac 上使用 [serve-ios.sh](../host/serve-ios.sh) 为一部 iPhone 临时提供一个签名包。它独立于 Modex Gateway，运行期间不改路由器、系统 DNS、配对或对话权限。

## 准备

- 使用可信的 iPhone 真机 `.app` 或 `.ipa`。确保描述文件有效且包含目标设备。覆盖安装要保留原签名团队和包标识。工具不会重签，iOS 会自行校验。若开发签名无法远程安装，请用 [Ad Hoc 描述文件](https://developer.apple.com/help/account/provisioning-profiles/create-an-ad-hoc-provisioning-profile) 导出，或改用 Xcode。不要卸载旧版。
- Mac 需要 Go、Xcode、`jq`、`tailscale` 和 `tailscaled`。可用 Homebrew 的 `tailscale` 包提供两个命令。无需启动系统服务或使用 sudo。
- 在同一个 Tailscale 网络启用 MagicDNS 和 [HTTPS 证书](https://tailscale.com/docs/how-to/set-up-https-certificates)，允许手机访问临时节点 TCP 443。签发证书会在公开的证书透明度日志中留下节点名和网络 DNS 后缀。[Tailscale Serve](https://tailscale.com/docs/features/tailscale-serve) 只在内网提供内容。

## 操作

在仓库根目录运行下面的命令。将两个参数替换为签名包路径和 iPhone 自己的 Tailscale IP。

```sh
./host/serve-ios.sh /path/to/Modex.ipa 100.64.0.2
```

1. 打开终端中的 Tailscale 登录链接，核对临时节点名 `modex-install` 并授权。若同名节点已存在，名称可能附带数字。
2. 在目标手机上保持 Tailscale 连接，用 Safari 打开终端最后输出的私有链接，点「安装到 iPhone」，在系统提示中确认。安装期间保持 Mac 唤醒。
3. 在主屏幕观察进度。打开新版检查功能和原有配对。终端的 `page`、`manifest`、`package` 只记录请求，无法证明 iOS 安装成功。
4. 按 Ctrl-C 结束。默认窗口 30 分钟，到期后脚本退出并清理本次临时状态。请勿分享链接或提交证书、包、日志。

若打不开页面，检查手机的 Tailscale DNS、访问策略和链接有效期。若有证书警告，请停止。若已下载但安装失败，检查设备注册、签名、描述文件、构建版本和 iOS 兼容性。

## English

Run [serve-ios.sh](../host/serve-ios.sh) on a Mac to offer a single trusted, signed iPhone `.app` or `.ipa` to one device. This optional tool uses a separate ephemeral node. It leaves Gateway, router settings, system DNS and existing grants alone.

Use the original team and bundle ID for upgrades. The profile must include the target device. iOS decides whether to accept the build. If development signing fails, use [Ad Hoc distribution](https://developer.apple.com/help/account/provisioning-profiles/create-an-ad-hoc-provisioning-profile) or Xcode. Keep the existing app installed.

Install Go, Xcode, `jq`, `tailscale` and `tailscaled`. Homebrew's `tailscale` package provides both executables. Enable MagicDNS and [HTTPS certificates](https://tailscale.com/docs/how-to/set-up-https-certificates) and allow TCP 443 from the iPhone. Certificate Transparency publicly records the node name and network DNS suffix. [Serve](https://tailscale.com/docs/features/tailscale-serve) keeps the content inside the tailnet.

Run the command above with the signed package path and the iPhone's own Tailscale IP. Follow the login link for the temporary `modex-install` node. Keep the Mac awake. With Tailscale connected, open the final private URL in Safari on that iPhone. Choose **安装到 iPhone** and confirm. Stop on any certificate warning.

Watch the Home Screen and reopen the app to verify the upgrade and pairing. A logged package request only confirms an attempted download. Press Ctrl-C to stop early. The script cleans up the temporary session after 30 minutes. Keep the URL, packages, certificates and logs private.
