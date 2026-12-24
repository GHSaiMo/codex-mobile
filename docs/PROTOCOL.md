# Gateway and desktop protocol

The desktop and the phone must observe the same App Server process to work on the same live turn. The gateway does not take over an arbitrary standard I/O stream, edit the desktop app, or write to the Codex session database.

```text
Official desktop ── standard I/O ── desktop adapter ─┐
                                                   ├─ private Unix socket ─ App Server
iPhone ── pinned HTTPS ── gateway ──────────────────┘
                             │
                       loopback panel
```

The adapter starts the bundled server and forwards the desktop protocol. The gateway uses a separate WebSocket connection via the same private Unix socket. It checks local ownership, permissions, the reported PID, executable and open socket. If it only detects a standalone daemon, it does not grant conversation access.

## macOS startup and rediscovery

The installer creates a per-user preference at `~/.codex-mobile/shared-launch` if missing. The LaunchAgent applies it at startup through `launchctl` in the owning Aqua session. Only `CODEX_CLI_PATH` is set. The explicit one-time launch uses its own child environment. A pre-existing custom CLI or WebSocket setting in the login domain prevents automatic activation. Disable the preference before removing the adapter. The local panel and the `shared-launch` command manage this preference.

For ordinary starts the adapter checks its install directory, opt-in, argument shape and the official desktop parent or Electron helper ancestry before creating a private `run-*/rpc.sock`. This is a routing decision. Peer, account, device and per-thread checks still apply to each connection. A background watcher checks for socket replacement every two seconds, invalidates stale results and retries read-only discovery while the new server initializes. Foreground requests continue to perform discovery on demand. The gateway never forces a desktop restart, resumes a thread during discovery or replays an interrupted operation.

## Windows startup and reconnection

The interactive installer registers `modex-agent.exe` in the current user's `Run` key. A per-user lock prevents duplicate supervisors. The agent starts the gateway, waits for its exit and backs off from one to sixty seconds on failure. It leaves the GUI under the user's control. The local panel reports registration and the current worker's parent separately. OS policies can suppress a registered startup app.

The desktop adapter is selected through the user's `CODEX_CLI_PATH`. New desktop processes inherit it. The adapter checks the installed path, official packaged parent, default App Server arguments and `state\shared-launch`. An explicit one-time launch uses a child-only flag. Other invocations go to the bundled CLI. Removing the preference through the panel disables automatic sharing even in processes that inherited the old path. [Windows installation and rollback](WINDOWS.md) covers the supported package and activation limits.

Windows can terminate the adapter before normal cleanup runs. Each adapter holds an exclusive file lock in its own protected run directory before binding its socket. The gateway only reclaims runs that contain the expected socket and marker and whose lock it can acquire. Older unmarked directories are left untouched.

## Mobile reconnection

For an authorized conversation, a missing desktop or unavailable account identity during startup returns an empty HTTP 503 on the state and conversation reads. A lost connection during a visibility check is also transient. The client can retain the last view and reconnect with the original credentials. Each new stream must pass the peer, account, device and visibility checks before it returns data. A known account mismatch, denied scope or invisible thread prevents access. Revocation remains effective while the desktop is offline. The gateway never replays a send, steer, interrupt or approval. A restored history after desktop exit does not imply a running turn survived.

## Connection and trust

The installer makes `~/.local/bin/modex` a symlink to the gateway executable. The `modex` command requests a five-minute single-use invitation from the loopback panel. It uses the same invitation as the panel, reusing an unexpired code. The local POST requires the private panel URL, a terminal header and no browser origin. `modex link` prints the invitation URI only to a terminal. `modex open` opens the panel without issuing an invitation.

The local panel displays the invitation. The phone verifies the certificate fingerprint and stores its own bearer credential in Keychain. The gateway stores a hash of this credential. The panel is loopback-only. The mobile API listens on TCP `47357` with TLS 1.3. It accepts loopback connections and on-link private IPv4 sources on the Mac’s LAN interfaces. The same interface addresses are advertised at pairing.

A [Tailscale subnet router](https://tailscale.com/docs/features/subnet-routers) using source NAT presents its own LAN address and follows the usual LAN path. For routers that preserve the source, the local panel can bind a single Tailscale IPv4 address to an existing pairing. This is opt-in and independent of conversation grants. The gateway checks the TCP peer against this binding before TLS, requires a local LAN destination, rejects pairing on this path, and checks the bearer credential against the same device on every request. Forwarding headers have no role in this decision. The shared `100.64.0.0/10` range alone cannot identify a Tailscale device. [Reserved address ranges](https://tailscale.com/docs/reference/reserved-ip-addresses) are excluded.

Changing or clearing a binding stops subsequent requests and stream updates from the old address. Revoking the device also removes its binding. The iPhone continues to use its pinned LAN endpoint. No discovery service, client update or change to the router’s NAT settings is required for an existing subnet route.

A new or migrated device has overview access. A local user can grant one thread or full access associated with the signed-in account. The gateway checks the desktop identity and current account visibility before opening a conversation. A scope change invalidates a stream on its next send, including the periodic heartbeat. Revocation cannot retract content already received or undo an accepted action. Selecting one thread restricts the API surface, while tools used inside that thread retain their existing capabilities.

## Operation map

| Phone operation | Gateway | Codex interface |
| --- | --- | --- |
| Pair or forget | POST /v1/pair, DELETE /v1/device | Local pairing store |
| Recent chats and projects | GET /v1/state | project/list, thread/list, account/read |
| Older results, archived chats and text search | GET /v1/threads | thread/list, thread/search |
| Older messages | GET /v1/history | thread/turns/list |
| Earlier turn summaries | GET /v1/outline?thread=…&cursor=… | thread/turns/list with summary items and deferred images |
| Selected photos and supported user images | POST /v1/action, GET /v1/image | Inline image input, thread/images/read by thread, turn, item and index |
| Live conversation | GET /v1/events | thread/resume, thread/turns/list, turn and item notifications |
| Send, steer, stop | POST /v1/action | turn/start, turn/steer, turn/interrupt |
| Questions while Codex continues working | GET /v1/events, POST /v1/action | agentMessage with async delivery and questions, thread/turns/list, turn/steer |
| Limited approvals and blocking questions | GET /v1/events, POST /v1/action | item/commandExecution/requestApproval, item/tool/requestUserInput, serverRequest/resolved |
| Project file names | GET /v1/files?thread=…&q=… | thread/read, project/list, fuzzyFileSearch |
| Code search and text previews | GET /v1/workspace?thread=…&kind=code, files, resolve or preview | thread/read, project/list, host Git index and working tree |
| Applied changes across turns | GET /v1/changes?thread=…&scope=conversation | thread/turns/list with deferred images |
| One-time file decisions | GET /v1/events, GET /v1/changes, POST /v1/action | item/fileChange/requestApproval, thread/resume, serverRequest/resolved |
| Linked document or image | GET /v1/workspace?thread=…&kind=document&turn=…&item=…&q=… | thread/items/read, thread/read, project/list, host Git index and working tree |
| Read-only patch preview | GET /v1/changes | thread/items/read, replay of pending fileChange items on thread/resume |
| Plan and default modes | GET /v1/events, POST /v1/action | collaborationMode/list, thread/settings/updated, turn/start, turn/plan/updated |
| New project conversation | POST /v1/action, kind=create | project/list, thread/start, turn/start |
| New independent conversation | POST /v1/action, kind=standalone | thread/start in a fresh directory, turn/start |
| Fork through a selected turn | POST /v1/action | thread/read, thread/fork, thread/turns/list, thread/list |
| Organize | POST /v1/action | thread/name/set, thread/archive, thread/unarchive |
| Pending input | GET /v1/queue, POST /v1/action | thread/queue/list, add, update, delete, reorder, start |
| Goal, selected memory and background task metrics | GET /v1/details | thread/goal/get, thread/memory/read, thread/backgroundTerminals/list |
| Background tasks and stop | GET /v1/library?kind=terminals, GET /v1/details, POST /v1/action | thread/loaded/list, thread/list, thread/backgroundTerminals/list, thread/backgroundTerminals/terminate |
| Manage an authorized goal | POST /v1/action | thread/goal/get, thread/goal/set, thread/goal/clear |
| Daily account usage | GET /v1/library?kind=usage | account/usage/read |
| Manage existing plugins | GET /v1/library?kind=plugins, POST /v1/action | plugin/installed, config/read, config/value/write |
| Marketplace and packages | GET /v1/library?kind=market, POST /v1/action | plugin/list, plugin/install, plugin/uninstall |
| Context usage and compaction | GET /v1/events, POST /v1/action | thread/tokenUsage/updated, thread/compact/start, turn/completed |
| Enable or disable a personal skill | POST /v1/action | skills/list, skills/config/write, skills/list |
| Tools and account | GET /v1/library | model/list, account/rateLimits/read, mcpServerStatus/list, skills/list, plugin/installed |
| Personal MCP switches | GET /v1/library?kind=mcp, POST /v1/action | mcpServerStatus/list, config/read, config/value/write |
| Global memory preferences and index | GET /v1/library?kind=memory, POST /v1/action | memory/status, config/read, config/value/write |
| Local conversation schedules | GET /v1/library?kind=scheduling, POST /v1/action | config/read, thread/list, mcpServerStatus/list, mcpServer/tool/call |
| Schedule proposal | POST /v1/action | Fixed codex_app automation_update call in suggested_create mode |

## Consistency

The foreground iPhone opens a newline-delimited JSON stream. The gateway subscribes before it fetches the latest page of twelve turns. It filters notifications by thread and forwards visible messages, selected activity summaries, text deltas and token usage. The client batches completion events and reconciles finished turns from recent history without blocking incoming events. Reconnecting reloads a snapshot. Earlier pages are merged by turn ID.

The outline uses the same thread grant as history. It continues from the oldest history cursor, reads up to 64 turns per page in descending order and returns only ID, status, start time and question and reply excerpts (up to 180 characters each plus an ellipsis). The client indexes up to 32 earlier pages. If the index is incomplete, it labels the loaded range and supports manual paging. Selecting an earlier entry loads history until the target ID exists. The display preference for hiding activities is local and does not affect approvals or the underlying transcript.

Both creation actions require all-conversations access. The app keeps an unsent draft in memory. The first message can include up to three JPEGs. The gateway resolves a registered project ID for `create`. For `standalone` it rejects a project, thread or turn ID and creates a separate working directory in `~/Library/Application Support/Codex Mobile/Conversations` on the Mac. The client cannot select a filesystem path. Creation does not change the desktop tool policy. Files in this directory persist after archiving.

While history loads, the server can replay unfinished assistant or plan text outside the history page. The gateway buffers up to 128 such items and 2 MiB of input text for this response. It restores missing items only on the current in-progress turn. An item already present in history takes precedence. If a provider restarts an item with the same ID after steering, an empty `textStart` event or an `item` with `textStart: true` starts a fresh reply after the new instruction. Subsequent deltas belong to that reply. Completion still reconciles the settled turn with history.

Mutations are serialized within a gateway process. The gateway checks the most recent turn before submitting a message and uses the expected turn ID for steering and the exact turn ID for interruption. Starting a new turn is a separate RPC after this check. Another client can still act in that interval. A queue submission may run immediately if the previous turn finishes in that interval. Queue edits compare the displayed entry with fresh data before submission. For a move, the gateway compares a digest of the entire ordered list of IDs and content versions. It swaps the chosen entry with one neighbor, submits the resulting IDs and reads the order back. A partial list cannot be reordered. A desktop write can still occur between the last read and the reorder call. Starting one queued item can let the server run the remaining entries automatically.

Request IDs are retained in memory for 15 minutes to catch repeats. A restart clears that cache. This does not guarantee exactly-once delivery. The iPhone avoids automatically retrying a write with an uncertain result. Check desktop history before submitting again. Creating a thread and sending its first message are separate operations, so a failure can leave an empty thread.

Mode switching requires both collaboration presets. A mode change is part of starting a new turn and uses the server’s built-in instructions. The gateway checks the expected previous mode, preserving the current model and reasoning effort unless the user selects a different setting. Live step lists are transient. The client clears them when restoring a snapshot.

Forking requires full access. The gateway uses the parent conversation’s working directory and the selected last turn ID. It requests deferred goal continuation and verifies the new thread’s origin, final turn and account visibility before returning the new ID. The first explicit message can resume an inherited goal. No worktree or file snapshot is created. Some builds omit parent information in list results. The phone keeps a bounded set of branch ID fingerprints learned when creating or opening a conversation. It clears that device’s hints on unpairing. A lost receipt or a failed verification can leave a separate conversation on the desktop. Check the desktop before trying again.

## Optional device permissions

Each grant is independent of conversation scope and defaults to off. The panel restricts these grants to devices with conversation access. Removing a grant invalidates the event stream on its next delivery.

The gateway projects structured questions from async assistant messages onto the existing `questions` form. The `sourceItem` field lets the phone hide the duplicate transcript row while the form is active. The gateway reconstructs pending groups on reconnect and matches desktop answers by message ID, question index and title. It does not infer prompts from Markdown. Answering an asynchronous message uses the same conversation grant as steering. Before submission the gateway reads the latest active turn again, compares the process, thread, turn, item and question version, and constructs the desktop answer from the stored question titles and submitted text. It calls `turn/steer` with `expectedTurnId`. The gateway never starts a replacement turn. A desktop answer racing the final write cannot be atomically excluded by this protocol. Check the conversation if a receipt is missing.

A blocking review card corresponds to a pending server request. Without the corresponding review grant the phone receives a desktop reminder. For supported local commands the gateway exposes only the available single-use decisions. It filters session decisions, rule changes, network and additional permission prompts, nonlocal environments and secret questions. The phone sees the full eligible command and its working directory. A reply requires a fresh subscription to replay the same request, with matching server PID, thread, active turn, callback, displayed content and available choices. The gateway derives the RPC ID locally and waits for the resolution notification. A concurrent desktop decision can win the race. Resolution indicates that the request closed, with the outcome visible in subsequent activity.

File name search needs the separate files grant and a visible conversation. The gateway resolves local aliases, checks a unique matching registered project and searches only from the conversation’s working directory. A home directory, its ancestors and filesystem roots are ineligible. The phone supplies a search term of at most 128 bytes. Results include at most 30 regular relative file names. The gateway drops hidden paths, symlinks and selected sensitive extensions. These filters cannot determine whether a name is confidential. Choosing a result inserts a visible path into the message. This operation sends no file bytes. A later tool call may read files under the conversation’s existing permissions.

Workspace search needs both file name and workspace content grants. The same working directory checks apply. The gateway uses a fixed local Git invocation to list tracked names and non-ignored untracked names. It reads current working tree content only. A tracked file remains eligible even if a later ignore rule matches it. Hidden paths, selected sensitive names, links, nonregular files, unsupported extensions and binary data are filtered. Eligible text can still contain secrets. Treat the grant as permission to read project source code and documents.

The files and code endpoints accept a literal `q` of up to 128 bytes. Code search requires a nonempty term and supports `case=1` and Go regular expressions with `regex=1`. A result contains the relative path and an opaque `uri`. Code results include a one-based line number and a bounded excerpt. The host limits scans to one at a time, checks a four-second deadline, and stops after 100 matches or a 32 MiB scan budget. `partial` flags a stopped scan. Eligible files must fit within 128 KiB, 3,000 line breaks and 8 KiB per line. For `kind=preview`, pass the returned `uri` as `entry`. The host repeats the lookup and checks the thread, root, path and content fingerprint. Changed or missing entries require a new search.

For `kind=resolve`, `q` is a relative or absolute path from a Markdown link, up to 1,024 bytes. The gateway compares it to exact eligible Git names in the current working directory. The result uses the same opaque `uri` as a file search. Resolve then preview to check the content fingerprint.

`kind=document` follows the authorized thread scope, including existing pairings. The `documents` field in state and `canReadDocuments` in the event snapshot report this capability. A legacy stored `Documents` flag has no effect. This endpoint works with search and workspace preview disabled. The other workspace operations, including `resolve` and `preview`, continue to require both grants.

For a linked file, the gateway retrieves the requested item with `thread/items/read`. It requires a matching turn, item ID, `agentMessage` type and inline Markdown link or image destination matching `q`. The file must match an eligible Git name and pass regular-file, size and format checks. The response contains the base `name` and base64 `data` of the current file. UTF-8 documents (`md`, `mdx`, `markdown`, `rmd`, `rst`, `txt`, `csv`, `tsv`, `htm` and `html`) follow the text size, line and control-character limits above. PDF, DOCX, PPTX, XLSX, JPEG and PNG have a 10 MiB limit each. Office archives have an 80 MiB declared expansion limit and at most 4,096 members. These checks do not establish that a file is safe to open. The server never downloads remote URLs. The client can render thumbnails for the first three inline PNG or JPEG references per reply, including in the single-message image export. Other linked documents are fetched on demand.

With patch read access, `scope=conversation` returns completed file changes in descending turn order. Each page contains summaries only, including line counts from bounded previews, a `partial` indicator and a continuation `cursor`. An empty page can have a cursor. These counts omit command-line edits and may count the same file repeatedly. To open a row, read its original turn and item and match the returned file key to the summary ID.

Patch preview requires a separate read grant. A request identifies a turn and item in the visible conversation. The gateway extracts only that file change from saved history or an outstanding change replayed by the server. It returns base names and bounded patch content, including rejected proposals. Each preview is limited to 80 files and 512 KiB of input text, with at most 128 KiB and 2,500 lines per file. The gateway never opens paths specified by the phone.

A separate file approval grant also requires patch previews. Command approval does not enable it. On a pending file request the phone fetches `changes` using the thread, turn, opaque review ID and prompt version. A new subscription must replay the matching request and file change. Only complete proposals with displayable absolute paths and supported operations can receive a `patchVersion`. The approval page shows full paths and move destinations. Regular history previews keep base names. Real file contents can still include sensitive paths.

The phone includes this second version when confirming `accept`, `decline` or `cancel`. The gateway replays the request again, matches the active turn and account, compares all displayed paths, operations, content and server timestamps, then checks device grants before replying. The server applies the patch. The gateway never opens or writes the target files. The version describes the proposal, not a snapshot of the target on disk. A concurrent desktop decision can still win. A resolved request alone does not establish whether the change succeeded. Directory grants, session-wide approvals, oversized patches and unrecognized shapes require desktop review.

The account task board intersects loaded threads with visible unarchived conversations. It prioritizes the open conversation and checks up to 24 threads per refresh. The response marks incomplete results, including paginated terminal lists. Thread details work with a grant for that conversation alone. The default projection contains opaque identifiers and available CPU and memory metrics. A separate command grant exposes commands up to 8 KiB, including arguments that may contain sensitive data. Copying a command explicitly uses the local iOS pasteboard with a two-minute expiry.

A stop requires both command and stop grants. The phone confirms a task by its full opaque ID and revision. The short label is for display. The gateway checks the current account, thread visibility and device grant, then resolves a fresh terminal list from the same server. The revision covers the server, thread, item, process, optional OS PID, working directory and command. It refuses ambiguous or incomplete listings. Only App Server receives the host-derived process ID. App Server does not provide an atomic conditional stop. A task may end between the check and termination. There is no direct OS process control, bulk stop or automatic retry. Stopping a terminal and interrupting a turn are independent.

Account usage history requires full scope and a separate per-device grant. The gateway requests the summary without a thread selector. It returns only reported summary counters and the newest 140 daily totals by date, omitting any project and session data. The client does not estimate costs or missing observations. The history tab fetches this data on demand, separately from quota polling and per-turn context events.

Plugin administration has two independent full-control grants. A configuration change requires a matching user-layer setting, a current catalog revision and a versioned write of the specific enabled flag. The server checks the effective state afterwards. A separate package grant allows browsing and installation from existing host marketplaces, and removal of eligible plugins. Installing a package can also enable it. The phone cannot supply a path, repository address or configuration key. The gateway declines ambiguous entries, required interstitials, unavailable and managed plugins. It confirms removal against the source catalog. A catalog revision compares metadata and cannot guarantee that the package contents have stayed the same. Source selection and installation are separate operations. Confirm the state on the host if a write times out. This interface does not change individual thread plugin preferences.

The context meter uses the latest reported token count and model context window. Cumulative usage appears separately. A reconnect clears the meter until a new report. Manual compaction needs a separate grant, a known idle turn, an empty queue and a phone confirmation. The gateway checks the latest turn again and rejects consecutive successful compactions. Codex returns an empty start receipt. The UI waits for the compaction item and turn status to display completion. A concurrent desktop action can still intervene after the last check.

The MCP board requests a paged tools-only inventory. A thread ID selects the visible conversation’s registrations. Separate environments may contribute distinct registrations with the same name. An absent runtime status stays unknown even when cached tool names exist. Tool descriptions, versions and summaries of up to 40 top-level parameters require a separate full-access grant. The gateway omits transport URLs, raw errors, defaults, authentication fields, inputs and outputs. Tool descriptions are untrusted text and can themselves include sensitive information. The board cannot invoke a tool.

MCP administration is a separate full-access permission, independent of tool details. To expose a switch, the gateway matches one registration in the local environment to a unique versioned user layer and the merged configuration. It excludes reserved names, required servers, overrides and duplicate registrations. `enableMCP` and `disableMCP` take an opaque entry and revision, bound to the inventory context and user configuration. The gateway rechecks the target and writes only the registered service’s `enabled` setting using the expected user layer version. It verifies the saved version and merged value. A switch reports configuration independently from live connection status. An enabled service may run software or access the network. The gateway does not force an MCP restart.

The full-access memory row keeps the legacy readiness indicator and returns separate index status, consolidated count, user preferences and merged configuration. An unset preference inherits its value. Only a device with the additional memory administration grant receives an edit revision when the server reports index support and a single versioned user layer. The actions `enableMemory`, `disableMemory` and `inheritMemory` accept only `feature`, `use` and `generate`. These map to `features.memories`, `memories.use_memories` and `memories.generate_memories`. Clearing one override sends a null value for that key. The gateway verifies the revision, submits one write guarded by the user layer version and reads the result back. Acknowledgment covers the saved configuration only. Session overrides or a restart can affect behavior. No store contents, reset operation or session reload are exposed.

Personal skill configuration requires both full control and a separate administration grant. Only eligible user skills receive an editable revision. The gateway resolves the opaque catalog ID, compares the expected state and description with a forced reload, checks account and device access again, and writes an explicit enabled value using the host-supplied path. It verifies the effective response and reloads the catalog before acknowledging success. A revision identifies metadata, not file contents. Desktop and mobile writes can race between the check and the configuration change. An unconfirmed write requires a fresh read and is never retried automatically.

Goal management is independent of read access. The gateway compares the displayed goal, budget and lifecycle state with a fresh read before changing them. The comparison and write are separate operations. New goals start paused and activation requires explicit confirmation. The service may keep a goal in the budget-limited state after an edit until the user starts it again. A paused goal does not necessarily interrupt a running turn. The details endpoint reads an already open conversation without resuming it because resume can broadcast a goal update to every subscriber.

## Local conversation schedules

Full conversation access permits requesting a paused desktop proposal. Listing existing tasks and managing them require additional device grants. The gateway confirms the default user configuration directory, reads bounded local automation metadata, and filters heartbeat targets through the signed-in account's visible, unarchived threads. The mobile projection omits raw rules, paths, task IDs and unrelated metadata. Custom schedules remain read-only. Folder and record limits can result in a partial listing.

Saving, pausing, enabling, editing and setting notification preferences require both grants and a compatible desktop tool. The phone sends a version and opaque key for existing tasks. The gateway checks the current file revision and binds the operation to the same visible thread. The desktop tool handles all writes. The gateway never edits the scheduler database or its files. A successful result requires matching local metadata after the call. This check does not verify future delivery. A desktop change may race the tool call because the desktop API has no conditional update. Check the computer after an unknown result before trying again. Only local heartbeat tasks have been exercised with an isolated test tool. Standalone project schedules, custom profiles and cloud automations are outside this interface.

## Version-specific behavior

These interfaces are based on a locally installed build, including experimental capabilities. They may change independently of the mobile app. The host implementation currently targets macOS and the client targets iOS. Host launch, process identification, Unix socket transport and service registration are separate portability concerns.

The gateway does not expose arbitrary shell commands, RPC forwarding, general tool arguments or full memory stores. Schedule proposals require the desktop to advertise support for the heartbeat and proposal schema. Submitting a proposal cannot confirm that a desktop user later saved it. Unsupported attachments are represented as placeholders. Remote media embedded in Markdown is not fetched automatically.
