# Codex Mobile

[简体中文](README_ZH.md) · [Contributing](CONTRIBUTING.md) · [MIT](LICENSE)

An experimental, unofficial iPhone companion for Codex on macOS. Pair with your Mac over a trusted local network to see projects, recent conversations and which conversations are running.

**Version 0.2** adds paged conversation history, live output, sending, steering an active turn and interrupting it. Pairing grants overview access by default. A separate permission on the Mac enables chat control. The Mac can separately enable limited mobile approvals, read-only patch previews, project file name search, personal skill configuration and goal management.

## How it works

The Go gateway runs as a per-user LaunchAgent. Its local control panel starts the installed ChatGPT desktop app in shared mode. A small adapter translates desktop standard I/O to a private Unix socket. The desktop and the gateway can then use the same bundled Codex App Server.

The iPhone connects to the gateway over TLS on TCP port `47357`. The QR code contains a single-use invitation and a certificate fingerprint. The app keeps its device credential in Keychain. The desktop's raw RPC interface stays on the Mac.

## Run it

You need macOS, the ChatGPT app with its bundled Codex CLI in `/Applications/ChatGPT.app`, a signed-in Codex account, Go 1.26.9 and Xcode. The iPhone target requires iOS 17 or later.

### 1. Install the gateway

From the repository root, as the logged-in desktop user, run

```sh
./host/install-macos.sh
open "$HOME/Applications/Codex Mobile Gateway.app"
```

The [installer](host/install-macos.sh) builds the gateway, desktop adapter and panel launcher. It places the binaries in `~/.codex-mobile/bin` and registers `~/Library/LaunchAgents/local.codexmobile.gateway.plist` for login and automatic restart. Running it again restarts the gateway.

### 2. Start a shared desktop

A fresh installation or upgrade enables shared launches by default. If Codex is already running, let current work finish, save and quit with ⌘Q once. Then open the official app from the Dock, Spotlight or Applications. Check **共享桌面** and the App Server PID in the gateway panel. The phone keeps its pairing and resynchronizes in the foreground.

- The LaunchAgent applies `CODEX_CLI_PATH` in the current macOS GUI login at startup. Other newly launched apps can see this variable. The adapter changes transport only for the official desktop’s default local server. Other commands go to the bundled CLI. The installer leaves the app bundle, Dock and shell profiles intact.
- The gateway preserves an existing custom CLI or WebSocket URL. For a one-time shared launch, choose **单次启动共享桌面** and quit after saving. The gateway waits up to 15 minutes and starts the app itself.
- **默认共享启动已就绪** describes the next launch. Check **共享桌面** for a live connection. An already running private desktop cannot switch in place. If macOS restores the desktop before the login agent or a launcher overrides the environment, check the panel, reapply if necessary and quit and reopen the desktop. Quitting can interrupt work. Reconnection never resubmits an instruction.
- Choose **关闭默认共享** to opt out. Reinstalling preserves your choice. Run `~/.codex-mobile/bin/cmgateway shared-launch status` or replace `status` with `enable` or `disable`. Disabling only removes a login variable that still points at this installation. Running apps keep their existing environment.

### 3. Build and pair the iPhone app

For a physical phone, copy the signing template once, then set your development team and unique bundle identifier in `ios/Local.xcconfig`. The simulator can use the project defaults.

```sh
cp -n ios/Local.xcconfig.example ios/Local.xcconfig
open ios/CodexMobile.xcodeproj
```

Run the `CodexMobile` scheme. Put both devices on the same private IPv4 subnet. In the Mac panel choose **生成配对码** and on the iPhone choose **扫码配对**. Allow local network access. Use the camera or select the image from Photos. The invitation expires after five minutes or the first successful pairing.

### 4. Grant conversation access

Open **已配对设备** in the local panel. Select the device’s permission and choose **保存权限**. Refresh the phone.

| Permission | Access |
| --- | --- |
| 仅概览 | Project and chat metadata, including titles or short previews. This is also the default for previous pairings. |
| 仅控制 · … | Overview plus history and control of the selected conversation in the signed-in account. |
| 对话控制 · 全部 | All accessible conversations in the account, new independent or project chats, full-text search, renaming, archiving, restore, model selection, quota, MCP tools, skills, installed plugins, selected memory summaries and scheduling proposals. |

The following options are off by default, including for existing devices with full chat access.

- **允许一次性命令审批及回答问题** lets the phone answer supported questions and review a pending local command. Open **查看详情** to check the full command, working directory and reason. Confirming **仅允许这一次** may run the command outside the sandbox. The desktop can resolve the request while you are reviewing it.
- **允许只读预览文件改动** lets the phone read file names and patches from the conversation. They can include sensitive code. Tap a change to inspect it. Rejected patches are labeled and large previews are limited.
- **允许一次性文件审批** also requires patch previews. It exposes full target paths, including move destinations. Review the entire request in **预览改动**, then confirm one approval, decline the changes or cancel the turn. Allowing a request can overwrite, move or delete files. Verify the resulting activity on the computer if the status is unclear.
- **允许搜索项目文件名** lets the phone search for relative file names under the conversation’s working directory in a registered project. File names may be sensitive. The picker sends the path as editable text. Codex can use its usual tools to read the file after you send.
- **允许搜索代码和预览项目文件内容** additionally allows reading eligible source and document files in the current Git working directory. This can expose sensitive content, including uncommitted edits and untracked files. The grant requires file name search and a working Git installation on the Mac.
- **允许查看会话定时任务及提示词** reveals local heartbeat names, times and prompts for visible conversations. **允许管理定时任务** additionally permits saving paused tasks, enabling, pausing, editing and changing notifications. Both require full conversation access. Enabled tasks can use tools, change files and consume usage without further phone interaction.
- **允许查看后台命令** reveals commands and arguments that can include secrets. **允许停止单个后台任务** also requires this read grant. Open **任务与记忆** in the conversation menu, or **技能 → 任务** for the account board with full access. Check the command and short task ID before stopping a terminal. This can lose unsaved work. Interrupting a turn is a separate operation.
- **允许查看账号 Token 历史** requires full conversation access. Tap the host strip, then **Token 历史** to view the account summary, a 14-day trend and a 20-week heatmap. Tap a date for its recorded token count. Missing days are excluded from totals. Only opening or refreshing the tab requests this data.
- **允许修改全局记忆设置** requires full access. Go to **技能 → Agent 记忆** or **设置 → 全局记忆**. Review the memory feature, use of saved memories and generation of new memories independently. Editing a setting affects the shared user configuration on this computer. Restoring the default removes just that override. Existing sessions may need to be reopened.
- **允许启停已安装插件** and **允许安装或卸载插件** are separate, full-access grants. Open **技能 → 插件** to inspect installed plugins. When authorized you can toggle a user-configured plugin, remove it or browse marketplaces already registered on the Mac. A change affects the host, including other conversations. Plugins may run code and connect to external services. Use only trusted sources and devices. Sign-in and extra approval steps stay on the computer.
- **允许压缩会话上下文** lets the phone request context compaction for an idle conversation with an empty queue. Tap the usage ring, choose **更多操作 → 上下文用量** or select the compact command to review and confirm. Compaction can consume usage and omit details in later model context. The transcript stays visible.
- **允许启停个人 MCP 服务** adds switches under **技能 → MCP** for eligible services in the computer’s user configuration. Full access is required. Enabling a service may start a program or connect to a network. The switch reflects the saved preference. Existing connections may stay open. Desktop integrations, required services and ambiguous registrations remain read-only.
- **允许查看 MCP 工具详情** requires full access. On the MCP tab, expand a service and tap a tool to view its summary and top-level parameter names, types and required flags. Only the conversation view requests the session-specific inventory. A global inventory can list tools without reporting a connection state.
- **允许管理个人技能** requires full access. In **技能**, open a personal skill, toggle **在主机上启用** and confirm. This changes the host configuration across conversations. Project, plugin, system and managed skills stay read-only.
- **允许管理会话目标与预算** lets the phone draft a paused goal, change the objective or token budget, activate or pause it, and remove an inactive goal. Activation can start more work on the host. Token usage may exceed the threshold before the server reports a limit.

**Only grant control to a trusted device.** A message can cause Codex to run commands, call tools or edit files under the conversation’s current permissions. Restricting control to one chat does not sandbox its tools. The phone can see sensitive content in messages. Choose **仅概览** to withdraw control, or **撤销访问** to unpair.

Open a conversation and use the arrow to send. While it is running, enter text to steer the active turn or tap the red square to interrupt. Both operations target the turn displayed on the device. If delivery is uncertain, check the latest messages before sending again. Tap the title for the outline and search or scroll to the top to load earlier turns.

### 5. Work with an active conversation

- Tap **+** on the home screen to pick an independent chat or a project. A project filter opens that project’s draft directly. Hold **+** for an independent draft. The first send creates the chat. An independent chat uses an empty Mac directory and keeps the desktop tool policy.
- Choose two favorite model and effort combinations under **设置 → 常用模型**. New chats use the first favorite. Existing chats use the desktop model. Tap the model chip to switch favorites. Hold it, slide up to a model and right to its reasoning effort, then release. You can also hold, release and tap the entries. Switching during a turn applies to the next new message.
- Tap the turn counter below the title to search the outline and jump between turns. Older results use excerpts until you open the corresponding history. Swipe down from the top handle to dismiss a sheet.
- In **设置 → 对话界面 → 工具执行详情**, choose a one-line summary (default), expanded steps or hidden tool activity. Tap a summary to expand it. Failures, approval prompts and authorized change previews remain visible.

- On compatible builds the chip beside the model switches between the default and plan modes. The selection is local until your next message starts a turn. The selected mode then applies to the shared desktop conversation. When Codex reports a step list, tap its progress indicator to expand or collapse it.
- The curved arrow steers the running turn. **加入队列** submits a separate message for a later turn. The desktop can automatically run it when the current turn ends. Edit a plain-text entry with the pencil or remove it with the trash icon. Tap the text to preview and move an entry when the full queue is visible. When idle, the arrow on another entry can start it first. Remaining entries may run automatically in order. Rich entries keep their original attachments and references.
- Choose **更多操作 → 从相册选择** to attach up to three photos to a new turn or a steering message. The app resizes each to a maximum of 1600 pixels on its longest edge and sends a JPEG. Tap **查看图片** on a supported historical image to load it. The text queue is hidden while attaching photos.
- Type `@` and part of a file name, or hold **+**. Select a result to insert its relative path. Tap **+ → 长文本编辑** or the expand button in a multiline draft to edit full-screen.
- Tap **Changes** to review applied patches across turns. The counts cover the operations loaded so far. Repeated edits to one file count separately. In **搜索代码**, search by keyword or regular expression, then tap a match to jump to the source line. **搜索文件** opens documents and Markdown previews when authorized. With file name access alone, this tab only displays relative paths.
- Long-press a message and choose **选择文本** to select word blocks or use native text selection. **引用回复** adds a removable card. Type your reply, then send, steer or enqueue. The desktop receives the selected text as a Markdown block quote followed by your reply. Use **复制 Markdown** to preserve the original assistant formatting.
- Type `/` to choose an available command or enabled skill. Commands act on the interface. Selected skills appear as removable chips and are checked again at send time.
- Open **更多操作 → 任务与记忆** for the conversation goal and background task counts. With full access, this page can include a memory summary selected for the thread.
- With full access, tap **技能** to open the tools board. Open a skill and tap **添加到输入栏** to add a removable chip. The Mac resolves it against the current workspace before sending. In **定时**, select **通过提示词创建** to prepare a chat draft, or **手动新建** to specify the time on the host and preview a paused proposal. With both schedule grants, compatible builds also offer **保存为暂停**. Verify changes in the desktop app before relying on a schedule.
- With full access, long-press an assistant reply in a completed turn and choose **分叉会话**. Confirm **在当前文件夹中分叉** to open a separate conversation through the end of that turn. Both conversations use the same working directory. Files are neither copied nor rolled back. A branch icon marks forks created or recognized on this device. The new conversation can have its own model and settings. Check these before your next message.
- Search from the conversation list. With full access, the gateway also searches conversation text. Long-press a card to pin it locally or manage it on the desktop. Choose **已归档** from the filter menu to restore a conversation.

See [Gateway and desktop protocol](docs/PROTOCOL.md) for the request map and compatibility boundaries.

## Privacy and limitations

- A paired device can read project names, conversation titles or the first line of a preview, and activity status. Keep the QR code, panel URL and `~/.codex-mobile` private. Revoke a device with **撤销访问** in the panel.
- The foreground list refreshes about every six seconds. The open chat uses a separate event stream and refreshes its recent history on reconnect. The initial list contains up to 40 recent chats and 80 projects. If the desktop omits a project ID, the gateway uses the longest unambiguous matching project root.
- History includes text, supported user image references, placeholders for other attachments and selected activity summaries. The gateway filters out raw tool outputs and internal reasoning. The desktop handles incomplete or unsupported file proposals, directory-wide approvals, extra permissions, network requests, secret input, persistent rules, standalone schedules and custom recurrence rules. Global memory settings and index status are separate. The app cannot edit or delete stored memories.
- The gateway targets local networks. There is no internet relay. Address or certificate changes may require re-pairing.
- Desktop launch behavior depends on the installed ChatGPT build. The panel distinguishes a shared desktop endpoint from a standalone daemon. The latter alone cannot establish which process owns an active conversation.

To disable automatic startup and stop the gateway, finish your work first, then run

```sh
~/.codex-mobile/bin/cmgateway shared-launch disable
launchctl disable "gui/$(id -u)/local.codexmobile.gateway"
launchctl bootout "gui/$(id -u)/local.codexmobile.gateway"
```

This preserves local pairing data. To enable it again, run `launchctl enable "gui/$(id -u)/local.codexmobile.gateway"` and rerun the installer. Choose **开启默认共享** to restore default shared launches.

## License

[MIT](LICENSE). The native interface and scanner adapt code from [Multigravity](ios/Multigravity-LICENSE.txt). See [third-party notices](THIRD_PARTY_NOTICES.md) for dependency licenses.
