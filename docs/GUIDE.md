# Modex user guide

[简体中文](GUIDE_ZH.md) · [Setup and pairing](../README.md#quick-start) · [Optional permissions](#optional-permissions) · [Troubleshooting](../README.md#troubleshooting)

This guide uses the Simplified Chinese labels shown on the iPhone and in Modex Gateway. If you have used [Multigravity](https://github.com/GHSaiMo/antigravity-mobile), the project picker and model gestures will be familiar. In Modex the conversation, tools and approvals belong to Codex on your Mac.

## Conversations

### Projects, search and forks

The first view lists up to 40 recent chats and 80 projects. Load more to browse older chats. When Codex omits a project ID, the gateway uses the longest unambiguous matching project root. Creating a conversation requires **对话控制 · 全部** (all chats).

- Tap **+** on the home screen to pick an independent chat or a project. A project filter opens that project’s draft directly. Hold **+** for an independent draft. The first send creates the chat. An independent chat uses an empty Mac directory and keeps the desktop tool policy.
- Search from the conversation list. With full access, the gateway also searches conversation text. Long-press a card to pin it locally or manage it on the desktop. Choose **已归档** from the filter menu to restore a conversation.
- With full access, long-press an assistant reply in a completed turn and choose **分叉会话**. Confirm **在当前文件夹中分叉** to open a separate conversation through the end of that turn. The fork shares the original working directory. Both chats see file edits made after the fork point. A branch icon marks forks created or recognized on this device. The new conversation can have its own model and settings. Check these before your next message.

Archiving an independent conversation leaves its files on the Mac under `~/Library/Application Support/Codex Mobile/Conversations`.

### Live turns and queued messages

Open a chat and tap the arrow to send. While Codex is working, the curved arrow adds an instruction and the red square stops the displayed turn. Both actions refer to that exact turn. If it ends first, check the latest messages. If a receipt is missing, verify the result on the Mac before trying again.

- Questions asked while Codex keeps working appear above the composer. Pick an option or enter an answer for each question, then tap **提交** to send that group to the original turn. **下一组** switches groups. **稍后回答** collapses the panel without sending. Check history if someone already answered on the desktop or the turn ended. Earlier clients can tap **回答问题** to open the form.
- These asynchronous replies use the existing conversation grant. Blocking tool questions still require the review switch on the Mac. Handle secret inputs on the desktop.
- **加入队列** submits a separate message for a later turn. The desktop can automatically run it when the current turn ends. Edit a plain-text entry with the pencil or remove it with the trash icon. Tap the text to preview and move an entry when the full queue is visible. When idle, the arrow on another entry can start it first. Remaining entries may run automatically in order. Rich entries keep their original attachments and references.
- Tap the turn counter below the title to search the outline and jump between turns. Older results use excerpts until you open the corresponding history. Swipe down from the top handle to dismiss a sheet.
- In **设置 → 对话界面 → 工具执行详情**, choose a one-line summary (default), expanded steps or hidden tool activity. Tap a summary to expand it. Running steps, failures, approval prompts and authorized change previews remain visible.

Opening or reconnecting loads the latest 12 turns. Scroll to the top to load earlier messages. The outline indexes up to 32 earlier pages of 64 turns each. A partial index covers only the loaded range.

### Models and plan mode

- Choose two favorite model and effort combinations under **设置 → 常用模型**. New chats use the first favorite. Existing chats use the desktop model. Tap the model chip to switch favorites. Hold it, slide up to a model and right to its reasoning effort, then release. You can also hold, release and tap the entries. Switching during a turn applies to the next new message.
- On compatible builds the chip beside the model switches between the default and plan modes. The selection is local until your next message starts a turn. The selected mode then applies to the shared desktop conversation. When Codex reports a step list, tap its progress indicator to expand or collapse it.

### Files, images and quotes

- Type `@` and part of a file name, or hold **+**. Select a result to insert its relative path. Tap **+ → 长文本编辑** or the expand button in a multiline draft to edit full-screen.
- Choose **＋ → 从相册选择** to attach up to three photos to a new turn or a steering message. The app resizes each to a maximum of 1600 pixels on its longest edge and sends a JPEG. Tap **查看图片** on a supported historical image to load it. The text queue is hidden while attaching photos.
- Long-press a message and choose **选择文本** to select word blocks or use native text selection. **引用回复** adds a removable card. Type your reply, then send, steer or enqueue. The desktop receives the selected text as a Markdown block quote followed by your reply. Use **复制 Markdown** to preserve the original assistant formatting.
- Type `/` to choose an available command or enabled skill. Commands act on the interface. Selected skills appear as removable chips and are checked again at send time.
- Tap **Changes** to review applied patches across turns. The counts cover the operations loaded so far. Repeated edits to one file count separately. In **搜索代码**, search by keyword or regular expression, then tap a match to jump to the source line. **搜索文件** opens documents and Markdown previews when authorized. With file name access alone, this tab only displays relative paths.

### From a prompt to a shared file

1. Run `modex` on the Mac, scan the code from the welcome screen and grant access. Pull down to refresh and tap an unlocked chat. For project files, choose a project chat with a Git working directory.
2. Try “Write a weekend cycling plan with a Markdown table of times, routes and distances, followed by an equipment checklist.” Use **＋ → 导入文本与代码** to insert a UTF-8 file into the draft if needed. Keep the combined draft under 64 KB and review it before sending.
3. Hold the finished reply and choose **查看与分享文档** to switch between rendered content and source, or share the Markdown. Choose **分享长图** for a light or dark image preview. The top-right overview also lists the latest finished reply and recent documents. Inspect source for local paths or sensitive content before sharing.
4. To save the original, ask Codex to create a uniquely named Markdown file in the project and link it in the reply. Tap the link or file card, then tap Share and Save to Files. A reply export contains only the selected message. Linked files are read separately from the current working directory and can change after the reply.

**Chat access includes previewing and sharing project documents and images linked in Codex replies.** This works in both one-chat and all-chat mode with file name and workspace search disabled. Overview-only devices cannot read attachments.

- Files must be in the current Git working directory. UTF-8 Markdown, text, RST, CSV, TSV and HTML files have a 128 KiB limit. HTML opens as source. PDF, DOCX, PPTX, XLSX, PNG and JPEG files have a 10 MiB limit each. Up to three inline images per reply can appear in chat and in exported images.
- Originals may contain sensitive content and metadata. Revoking access cannot recall shared copies. Project search, source previews and file approvals still require separate grants.

### Tasks, memory and skills

- Open **右上角概览 → 任务与记忆** for the conversation goal and background task counts. With full access, this page can include a memory summary selected for the thread.
- With full access, tap **技能** to open the tools board. Open a skill and tap **添加到输入栏** to add a removable chip. The Mac resolves it against the current workspace before sending. In **定时**, select **通过提示词创建** to prepare a chat draft, or **手动新建** to specify the time on the host and preview a paused proposal. With both schedule grants, compatible builds also offer **保存为暂停**. Verify changes in the desktop app before relying on a schedule.

## Optional permissions

Open **Modex Gateway → 已配对设备** on your Mac. Select the phone, choose one conversation or all chats, check the switches you need and click **保存权限**. Pull down to refresh on the phone. The switches start off, including for a device with all-chat access. A missing option can also mean the desktop version lacks that feature.

> [!WARNING]
> A phone with chat control can ask Codex to use the conversation’s existing tools. Turning off mobile approval or workspace preview only restricts those specific actions in Modex. Check the desktop permission policy before granting access.

### Commands and files

| Permission on the Mac | What it allows |
| --- | --- |
| **Command approval and questions**<br>允许一次性命令审批及回答问题 | It lets the phone answer supported questions and review a pending local command. Open **查看详情** to check the full command, working directory and reason. Confirming **仅允许这一次** may run the command outside the sandbox. The desktop can resolve the request while you are reviewing it. |
| **Patch preview**<br>允许只读预览文件改动 | It lets the phone read file names and patches from the conversation. They can include sensitive code. Tap a change to inspect it. Rejected patches are labeled and large previews are limited. |
| **One-time file approval**<br>允许一次性文件审批 | It also requires patch previews. It exposes full target paths, including move destinations. Review the entire request in **预览改动**, then confirm one approval, decline the changes or cancel the turn. Allowing a request can overwrite, move or delete files. Verify the resulting activity on the computer if the status is unclear. |
| **File name search**<br>允许搜索项目文件名 | It lets the phone search for relative file names under the conversation’s working directory in a registered project. File names may be sensitive. The picker sends the path as editable text. Codex can use its usual tools to read the file after you send. |
| **Code search and file preview**<br>允许搜索代码和预览项目文件内容 | It additionally allows reading eligible source and document files in the current Git working directory. This can expose sensitive content, including uncommitted edits and untracked files. The grant requires file name search and a working Git installation on the Mac. |

### Tasks, usage and context

| Permission on the Mac | What it allows |
| --- | --- |
| **Goals and budgets**<br>允许管理会话目标与预算 | It lets the phone draft a paused goal, change the objective or token budget, activate or pause it, and remove an inactive goal. Activation can start more work on the host. Token usage may exceed the threshold before the server reports a limit. |
| **Background commands**<br>允许查看后台命令 | It reveals commands and arguments that can include secrets. **允许停止单个后台任务** also requires this read grant. Open **任务与记忆** in the conversation menu, or **技能 → 任务** for the account board with full access. Check the command and short task ID before stopping a terminal. This can lose unsaved work. Interrupting a turn is a separate operation. |
| **Schedules**<br>允许查看会话定时任务及提示词 | It reveals the names, times and prompts of local scheduled tasks for visible conversations. **允许管理定时任务** additionally permits saving paused tasks, enabling, pausing, editing and changing notifications. Both require full conversation access. Enabled tasks can use tools, change files and consume usage without further phone interaction. |
| **Token history**<br>允许查看账号 Token 历史 | It requires full conversation access. Tap the host strip, then **Token 历史** to view the account summary, a 14-day trend and a 20-week heatmap. Tap a date for its recorded token count. Missing days are excluded from totals. Only opening or refreshing the tab requests this data. |
| **Context compaction**<br>允许压缩会话上下文 | It lets the phone request context compaction for an idle conversation with an empty queue. Tap the usage ring, choose **右上角概览 → 上下文用量** or select the compact command to review and confirm. Compaction can consume usage and omit details in later model context. The transcript stays visible. |

### Skills, MCP, plugins and memory

| Permission on the Mac | What it allows |
| --- | --- |
| **Personal skills**<br>允许管理个人技能 | It requires full access. In **技能**, open a personal skill, toggle **在主机上启用** and confirm. This changes the host configuration across conversations. Project, plugin, system and managed skills stay read-only. |
| **MCP tool details**<br>允许查看 MCP 工具详情 | It requires full access. On the MCP tab, expand a service and tap a tool to view its summary and top-level parameter names, types and required flags. Only the conversation view requests the session-specific inventory. A global inventory can list tools without reporting a connection state. |
| **MCP server controls**<br>允许启停个人 MCP 服务 | It adds switches under **技能 → MCP** for eligible services in the computer’s user configuration. Full access is required. Enabling a service may start a program or connect to a network. The switch reflects the saved preference. Existing connections may stay open. Desktop integrations, required services and ambiguous registrations remain read-only. |
| **Plugin controls**<br>允许启停已安装插件<br>允许安装或卸载插件 | Each switch requires all-chat access. Open **技能 → 插件** to inspect installed plugins. When authorized you can toggle a user-configured plugin, remove it or browse marketplaces already registered on the Mac. A change affects the host, including other conversations. Plugins may run code and connect to external services. Use only trusted sources and devices. Sign-in and extra approval steps stay on the computer. |
| **Global memory settings**<br>允许修改全局记忆设置 | It requires full access. Go to **技能 → Agent 记忆** or **设置 → 全局记忆**. Review the memory feature, use of saved memories and generation of new memories independently. Editing a setting affects the shared user configuration on this computer. Restoring the default removes just that override. Existing sessions may need to be reopened. |

## What stays on the Mac

Handle requests for secrets, extra permissions, network access, persistent rules, directory-wide approvals and incomplete patches on the desktop. Use the desktop for standalone schedules and custom recurrence rules. Modex shows selected activity summaries and supported images. Raw tool output and internal reasoning are filtered out. The app cannot edit or delete stored memories.

Choose **仅概览** to withdraw chat control or **撤销访问** to unpair the device. Revocation cannot undo accepted work or recall content the phone already received. If the Mac’s local IP address or gateway certificate changes, you may need to [pair again](../README.md#quick-start). See the [gateway protocol](PROTOCOL.md) for data limits and compatibility checks.
