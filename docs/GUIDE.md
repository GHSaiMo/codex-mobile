# Modex user guide

[简体中文](GUIDE_ZH.md) · [Setup and pairing](../README.md#quick-start) · [Capabilities and boundaries](#capabilities-and-boundaries) · [Troubleshooting](../README.md#troubleshooting)

This guide uses the Simplified Chinese labels shown on iPhone, Android and in Modex Gateway. If you have used [Multigravity](https://github.com/GHSaiMo/antigravity-mobile), the project picker and model gestures will be familiar. In Modex the conversation, tools and approvals belong to Codex on your computer.

## Scan a code or paste an invitation

1. Sign in to the Codex desktop app. From the mobile welcome screen, copy the install prompt or tap **发送到电脑** to share it with the AI assistant on your computer. If the gateway is already installed, choose the platform under **手动命令** and use the launch command below the install command.
2. Connect both devices to the same LAN. Tap **扫描电脑端配对二维码** to scan, or choose a screenshot from Photos. Crop screenshots with several pairing codes to keep just the intended one.
3. If scanning is unavailable, tap **粘贴配对链接或手动输入**. Follow the instructions for your platform. You can paste terminal output containing a single complete invitation. Check the addresses and port before tapping **配对这台电脑**. Keep the five-minute invitation private.
4. Pairing immediately enables the standard mobile controls. Changing the conversation permission preset requires a separate opt-in. If confirmation is lost, check the **已配对设备** list on the computer and remove any unusable entry before issuing another code.

## Switch hosts and check allowances

- Use **设置 → 已配对主机** to pair another computer or rename a connection. On Home, tap the title, swipe left or right, or hold and slide to select a different host. Pairing credentials, model favorites, pins and project order are separate for each host. Save any unsent text before switching.
- Tap the quota strip on Home for **账户与配额** to view the current account's reported plan, remaining percentage, reset times and any limits the desktop reports. A plan can have a single window. Missing figures stay unavailable.
- To include other Codex accounts, open [Cockpit Tools](https://github.com/jlcodes99/cockpit-tools/releases) on the computer, add accounts and refresh their quotas there, then pull down on the quota page. The gateway caches complete results for one minute. The app shows cache age and warns about missing, expired or failed readings. Tap the eye to hide masked labels. Other workspaces with the current email address are also excluded.
- When the desktop switches to another Codex account, paired devices seamlessly follow the active account on refresh. The phone discards the old account's draft when a new account takes over.
- Open **Token 历史** to view usage history. Preview a poster at the upper left or a report at the upper right. Swipe to switch poster styles. The report uses the selected chart and date. On iPhone, saving asks to add a photo to your library. On Android, use **保存副本** to choose a folder in the system file picker. Check the dates and figures before sharing. Images omit the host name, email and conversation content.

## Conversations

### Projects, search and forks

Home lists up to 40 recent chats. With full access, load more to browse older chats. A plus sign indicates another page. Group and filter counts refer to loaded chats. Project discovery reads up to eight pages of 80 entries. When Codex omits a project ID, the gateway uses the longest unambiguous matching project root. Creating a conversation requires **对话控制 · 全部** (all chats).

- Tap **+** on the home screen to pick an independent chat or a project. A project filter opens that project’s draft directly. Hold **+** for an independent draft. The first send creates the chat. An independent chat uses an empty directory on the host and keeps the desktop tool policy.
- Search from the conversation list. With full access, the gateway also searches conversation text. Swipe right to pin a card locally. Swipe left to archive an idle conversation or hold to rename it. Archiving affects both devices. Restore chats from **已归档会话** at the bottom of the list or **已归档** in the filter menu.
- Returning to the list preserves earlier pages. With an incomplete project list, you can still open existing chats and start independent ones. Pull down to refresh before trying to start a project chat or access workspace files.
- In **设置 → 首页界面**, group chats by project or state. Tap a group to collapse it. Tap its plus to open a draft there. Hold a project header to filter, pin or move it within its pinned or unpinned group. Resetting custom order keeps pins.
- Enable **项目聚合** in **设置 → 首页界面**. Tap the folder icon at the bottom left of a card to show only chats in that project, or the speech bubble to show independent chats. Tap the same icon again to clear the filter. Tapping the project name opens the chat.
- Filter loaded conversations by running, pending, error or unread status. Opening a chat does not send a read-receipt update. Text-search results may lack unread metadata.
- With full access, long-press an assistant reply in a completed turn and choose **分叉会话**. Confirm **在当前文件夹中分叉** to open a separate conversation through the end of that turn. The fork shares the original working directory. Both chats see file edits made after the fork point. A branch icon marks forks created or recognized on this device. The new conversation can have its own model and settings. Check these before your next message.

Archiving an independent chat leaves its files in `~/Library/Application Support/Codex Mobile/Conversations` on macOS or `%USERPROFILE%\Modex Conversations` on Windows.

### Live turns and queued messages

Open a chat and tap the arrow to send. While Codex is working, the curved arrow adds an instruction and the red square stops the displayed turn. Both actions refer to that exact turn. On Android, **设置 → 对话界面 → 运行中发送消息** lets you choose the default delivery action. Hold the send button to choose between steering and queuing when both are available. If it ends first, check the latest messages. If a receipt is missing, verify the result on the computer before trying again.

- Questions asked while Codex keeps working appear above the composer. Pick an option or enter an answer for each question, then tap **提交** to send that group to the original turn. **下一组** switches groups. **稍后回答** collapses the panel without sending. Check history if someone already answered on the desktop or the turn ended. Earlier clients can tap **回答问题** to open the form.
- On iOS, enable **等待回答** to receive an alert for each new group of questions, even within one turn. While you are viewing the conversation, the app gives haptic feedback. Reconnect to answer questions from the current turn. **Unanswered · Turn ended** means the turn ended without a matching form submission.
- These asynchronous replies use the existing conversation grant. Blocking tool questions still require the review switch on the computer. Handle secret inputs on the desktop.
- **加入队列** submits a separate message for a later turn. The desktop can automatically run it when the current turn ends. Edit a plain-text entry with the pencil or remove it with the trash icon. Tap the text to preview and move an entry when the full queue is visible. When idle, the arrow on another entry can start it first. Remaining entries may run automatically in order. Rich entries keep their original attachments and references.
- Tap the turn counter below the title to search the outline and jump between turns. Older results use excerpts until you open the corresponding history. Swipe down from the top handle to dismiss a sheet.
- In **设置 → 对话界面 → 工具执行详情**, choose a one-line summary (default), expanded steps or hidden tool activity. Tap a summary to expand it. Running steps, failures, approval prompts and authorized change previews remain visible.

Opening or reconnecting loads the latest 12 turns. Scroll to the top to load earlier messages. The outline indexes up to 32 earlier pages of 64 turns each. A partial index covers only the loaded range.

### Suggested follow-ups on iPhone

On a compatible Mac with shared desktop launch enabled, Codex may suggest a follow-up after a reply. In the classic layout, look between **+** and the model picker. In the floating layout, look above the input card. Tap the suggestion to fill the empty composer and place the cursor at the end. You can edit the full text before tapping Send. Tap **×** to dismiss it for this turn. Starting a draft hides the suggestion.

Modex uses the desktop's own text after its filter allows it. It never requests a second prediction. Disconnecting clears the suggestion on your phone. When you reconnect or return to a chat, the suggestion can reappear only if your Mac still confirms it for the same turn. Confirmed suggestions have no two-minute countdown. Starting a new turn, a withdrawal from Codex or quitting the desktop app clears the offer. The Mac tracks only a small number of recent chats in memory. Timing and visibility can differ because the desktop does not report when gray text appears on screen.

### Models and plan mode

- Choose two favorite model and effort combinations under **设置 → 模型**. New chats use the first favorite. Existing chats use the desktop model. Tap the model chip to switch favorites. Hold it, slide up to a model and right to its reasoning effort, then release. You can also hold, release and tap the entries. Switching during a turn applies to the next new message.
- In **设置 → 可用模型**, expand a model to see advertised inputs, effort levels and speeds. Each host supplies its own catalog and policies.
- If a model offers speed options, use the speed button for the next direct send. Fast tiers may use more allowance or credits and require confirmation. Submitting clears the choice. Steering, queued messages and stopping never carry a speed override.
- On compatible builds the chip beside the model switches between the default and plan modes. The selection is local until your next message starts a turn. The selected mode then applies to the shared desktop conversation. When Codex reports a step list, tap its progress indicator to expand or collapse it.

### New chat drafts on iPhone

Go back to the list, then tap **+** in the same project to pick up where you left off. Each project has one draft. Independent chats have a separate draft. Clearing the text or successfully sending the message removes that draft. If delivery is uncertain, check the desktop before sending again.

When you switch workspaces from the new chat screen, your message moves with you if the destination has no draft. If it already has a draft, you’ll see that draft and your text will stay in the original workspace.

The iPhone keeps up to eight recent new chat drafts in memory. Only text is restored. Add photos and files again and reconfirm any permissions you selected. These drafts are cleared when you switch hosts or accounts, when access changes or when the app process ends.

### Android drafts

When leaving a conversation, the Android preview keeps up to eight recent drafts in memory, with a size limit for images. Drafts belong to their own conversation or to the selected project for a new chat. Switching computers, changing the account or grant, or ending the app process clears them. A draft never schedules a send. Recheck the active turn before sending.

### Files, images and quotes

- Type `@` and part of a file name, or hold **+**. Select a result to insert its relative path. Tap **+ → 长文本编辑** or the expand button in a multiline draft to edit full-screen.
- Choose **＋ → 从相册选择** to attach up to three photos to a new turn or a steering message. The app resizes each to a maximum of 1600 pixels on its longest edge and sends a JPEG. Tap **查看图片** on a supported historical image to load it. The text queue is hidden while attaching photos.
- When you attach a local image in Codex Desktop, Modex shows supported images above the message, including mid-turn follow-ups. The host checks the attachment against the saved message and loads the current file on demand. Tap the thumbnail to enlarge it. On iPhone, tap **Retry** to reload a failed thumbnail. If the desktop has deleted a temporary file, the text remains available.
- Long-press a message and choose **选择文本** to select word blocks or use native text selection. **引用回复** adds a removable card. Type your reply, then send, steer or enqueue. The desktop receives the selected text as a Markdown block quote followed by your reply. Use **复制 Markdown** to preserve the original assistant formatting.
- Type `/` to choose an available command or enabled skill. Commands act on the interface. Selected skills appear as removable chips and are checked again at send time.
- Tap **Changes** to review applied patches across turns. The counts cover the operations loaded so far. Repeated edits to one file count separately. In **搜索代码**, search by keyword or regular expression, then tap a match to jump to the source line. **搜索文件** opens documents and Markdown previews when authorized. With file name access alone, this tab only displays relative paths.

### From a prompt to a shared file

1. Open the Modex pairing panel on the host and scan the code from the welcome screen. Pull down to refresh and open any chat. For project files, choose a project chat with a Git working directory.
2. Try “Write a weekend cycling plan with a Markdown table of times, routes and distances, followed by an equipment checklist.” Use **＋ → 导入文本与代码** to insert a UTF-8 file into the draft if needed. Keep the combined draft under 64 KB and review it before sending.
3. Hold the finished reply and choose **查看与分享文档** to switch between rendered content and source, or share the Markdown. Choose **分享长图** for a light or dark image preview. The top-right overview also lists the latest finished reply and recent documents. Inspect source for local paths or sensitive content before sharing.
4. To save the original, ask Codex to create a uniquely named Markdown file in the project and link it in the reply. Tap the link or file card. On iPhone, choose Share and Save to Files. On Android, tap **保存副本** to pick a destination or **分享** to choose an app. A reply export contains only the selected message. Linked files are read separately from the current working directory and can change after the reply.

**Paired devices can preview and share project documents and images linked in Codex replies immediately.**

- Files must be in an eligible directory (or current Git working directory). UTF-8 Markdown, text, RST, CSV, TSV and HTML files have a 128 KiB limit. HTML opens as source. PDF, DOCX, PPTX, XLSX, PNG and JPEG files have a 10 MiB limit each. Up to three inline images per reply can appear in chat and in exported images. On Android, PDFs and images open in the app. Use a compatible app for Office files.
- Originals may contain sensitive content and metadata. Removing a device cannot recall shared copies.

### Tasks, memory and skills

- Open **右上角概览 → 任务与记忆** for the conversation goal, memory summary, and background task counts.
- Tap **技能** to open the tools board. Open a skill and tap **添加到输入栏** to add a removable chip. The host resolves it against the current workspace before sending. In **定时**, select **通过提示词创建** to prepare a chat draft, or **手动新建** to specify the time on the host and preview or save a paused proposal. Verify changes in the desktop app before relying on a schedule.

### Conversation permissions

On the computer, expand **切换会话权限** under **已配对设备** for your phone. Enable **允许切换会话权限** and click **保存权限**. To allow full access, also enable **另允许选择完全访问**. Both switches start off, including for existing devices. They apply to the selected device and current desktop account.

If the desktop reports only a provider type, the gateway cannot tell accounts apart. This can happen with API keys and custom providers. Standard controls remain available, but the gateway disables permission switching until it can identify the account.

Refresh Home, then tap the shield beside the model in a new or idle chat with an empty queue. Select read-only or workspace access. Full access requires confirmation and allows commands, network access and file writes without individual prompts. Undo the choice before sending or switch back by sending a new message with a more restrictive preset.

Sending changes the shared conversation for subsequent turns on all devices. Turning off the switches does not reset that conversation or answer pending approvals. If the directory or conversation changes during validation, keep the draft and reselect a preset or explicitly accept the current permissions. Check the desktop before resending if delivery is uncertain.

## Capabilities and boundaries

Pairing enables the standard controls under the desktop tool and sandbox policies. Only pair devices you trust. Click **移除设备** under **已配对设备** to disconnect a device. Available options depend on the desktop version.

### Commands and files

| Permission on the computer | What it allows |
| --- | --- |
| **Conversation permissions**<br>允许切换会话权限 | Allows selecting read-only and workspace presets on a new message. |
| **Full access preset**<br>另允许选择完全访问 | Requires the preceding grant. Allows removing sandbox restrictions and command approval prompts for this conversation. Both grants default to off. |
| **Command approval and questions**<br>允许一次性命令审批及回答问题 | It lets the phone answer supported questions and review a pending local command. Open **查看详情** to check the full command, working directory and reason. Confirming **仅允许这一次** may run the command outside the sandbox. The desktop can resolve the request while you are reviewing it. |
| **Patch preview**<br>允许只读预览文件改动 | It lets the phone read file names and patches from the conversation. They can include sensitive code. Tap a change to inspect it. Rejected patches are labeled and large previews are limited. |
| **One-time file approval**<br>允许一次性文件审批 | It also requires patch previews. It exposes full target paths, including move destinations. Review the entire request in **预览改动**, then confirm one approval, decline the changes or cancel the turn. Allowing a request can overwrite, move or delete files. Verify the resulting activity on the computer if the status is unclear. |
| **File name search**<br>允许搜索项目文件名 | It lets the phone search for relative file names under the conversation’s working directory in a registered project. File names may be sensitive. The picker sends the path as editable text. Codex can use its usual tools to read the file after you send. |
| **Code search and file preview**<br>允许搜索代码和预览项目文件内容 | It additionally allows reading eligible source and document files in the current Git working directory. This can expose sensitive content, including uncommitted edits and untracked files. The grant requires file name search and a working Git installation on the computer. |

### Tasks, usage and context

| Permission on the computer | What it allows |
| --- | --- |
| **Goals and budgets**<br>允许管理会话目标与预算 | It lets the phone draft a paused goal, change the objective or token budget, activate or pause it, and remove an inactive goal. Activation can start more work on the host. Token usage may exceed the threshold before the server reports a limit. |
| **Background commands**<br>允许查看后台命令 | It reveals commands and arguments that can include secrets. **允许停止单个后台任务** also requires this read grant. Open **任务与记忆** in the conversation menu, or **技能 → 任务** for the account board with full access. Check the command and short task ID before stopping a terminal. This can lose unsaved work. Interrupting a turn is a separate operation. |
| **Schedules**<br>允许查看会话定时任务及提示词 | It reveals the names, times and prompts of local scheduled tasks for visible conversations. **允许管理定时任务** additionally permits saving paused tasks, enabling, pausing, editing and changing notifications. Both require full conversation access. Enabled tasks can use tools, change files and consume usage without further phone interaction. |
| **Turn speed**<br>允许为单轮消息选择速度 | Full access only. Select a speed for one direct send. The desktop default stays unchanged. |
| **Backup quotas**<br>允许只读查看 Cockpit Tools 的 Codex 备用账号 | Full access only. Read masked plan and cached quota information for up to 32 other Codex accounts. |
| **Token history**<br>允许查看账号 Token 历史 | It requires full conversation access. Tap the quota strip on Home, then **Token 历史** to view the account summary, a 14-day trend and a 20-week heatmap. Tap a date for its recorded token count. Missing days are excluded from totals. Only opening or refreshing the tab requests this data. |
| **Context compaction**<br>允许压缩会话上下文 | It lets the phone request context compaction for an idle conversation with an empty queue. Tap the usage ring, choose **右上角概览 → 上下文用量** or select the compact command to review and confirm. Compaction can consume usage and omit details in later model context. The transcript stays visible. |

### Skills, MCP, plugins and memory

| Permission on the computer | What it allows |
| --- | --- |
| **Personal skills**<br>允许管理个人技能 | It requires full access. In **技能**, open a personal skill, toggle **在主机上启用** and confirm. This changes the host configuration across conversations. Project, plugin, system and managed skills stay read-only. |
| **MCP tool details**<br>允许查看 MCP 工具详情 | It requires full access. On the MCP tab, expand a service and tap a tool to view its summary and top-level parameter names, types and required flags. Only the conversation view requests the session-specific inventory. A global inventory can list tools without reporting a connection state. |
| **MCP server controls**<br>允许启停个人 MCP 服务 | It adds switches under **技能 → MCP** for eligible services in the computer’s user configuration. Full access is required. Enabling a service may start a program or connect to a network. The switch reflects the saved preference. Existing connections may stay open. Desktop integrations, required services and ambiguous registrations remain read-only. |
| **Plugin controls**<br>允许启停已安装插件<br>允许安装或卸载插件 | Each switch requires all-chat access. Open **技能 → 插件** to inspect installed plugins. When authorized you can toggle a user-configured plugin, remove it or browse marketplaces already registered on the computer. A change affects the host, including other conversations. Plugins may run code and connect to external services. Use only trusted sources and devices. Sign-in and extra approval steps stay on the computer. |
| **Global memory settings**<br>允许修改全局记忆设置 | It requires full access. Go to **技能 → Agent 记忆** or **设置 → 全局记忆**. Review the memory feature, use of saved memories and generation of new memories independently. Editing a setting affects the shared user configuration on this computer. Restoring the default removes just that override. Existing sessions may need to be reopened. |

## What stays on the computer

Handle requests for secrets, extra permissions, network access, persistent rules, directory-wide approvals and incomplete patches on the desktop. Use the desktop for standalone schedules and custom recurrence rules. Modex shows selected activity summaries and supported images. Raw tool output and internal reasoning are filtered out. The app cannot edit or delete stored memories.

Click **移除设备** in the gateway panel (or unpair in **设置 → 已配对主机**) to disconnect a device. Removal cannot undo accepted work or recall content the phone already received. If the computer’s local IP address or gateway certificate changes, you may need to [pair again](../README.md#quick-start). See the [gateway protocol](PROTOCOL.md) for data limits and compatibility checks. See the [method inventory](APP_SERVER.md) for version-specific API coverage.
