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

## Connection and trust

The local panel generates a five-minute single-use invitation. The phone verifies the certificate fingerprint and stores its own bearer credential in Keychain. The gateway stores a hash of this credential. The panel is loopback-only. The LAN API accepts TLS connections from a local private IPv4 subnet. It offers a fixed set of methods.

A new or migrated device has overview access. A local user can grant one thread or full access associated with the signed-in account. The gateway checks the desktop identity and current account visibility before opening a conversation. A scope change invalidates a stream on its next send, including the periodic heartbeat. Revocation cannot retract content already received or undo an accepted action. Selecting one thread restricts the API surface, while tools used inside that thread retain their existing capabilities.

## Operation map

| Phone operation | Gateway | Codex interface |
| --- | --- | --- |
| Pair or forget | POST /v1/pair, DELETE /v1/device | Local pairing store |
| Recent chats and projects | GET /v1/state | project/list, thread/list, account/read |
| Older results, archived chats and text search | GET /v1/threads | thread/list, thread/search |
| Older messages | GET /v1/history | thread/turns/list |
| Selected photos and supported user images | POST /v1/action, GET /v1/image | Inline image input, thread/images/read by thread, turn, item and index |
| Live conversation | GET /v1/events | thread/resume, thread/turns/list, turn and item notifications |
| Send, steer, stop | POST /v1/action | turn/start, turn/steer, turn/interrupt |
| Limited approvals and questions | GET /v1/events, POST /v1/action | item/commandExecution/requestApproval, item/tool/requestUserInput, serverRequest/resolved |
| Read-only patch preview | GET /v1/changes | thread/items/read, replay of pending fileChange items on thread/resume |
| New project conversation | POST /v1/action | project/list, thread/start, turn/start |
| Organize | POST /v1/action | thread/name/set, thread/archive, thread/unarchive |
| Pending input | GET /v1/queue, POST /v1/action | thread/queue/list, add, update, delete, start |
| Goal, selected memory and background task metrics | GET /v1/details | thread/goal/get, thread/memory/read, thread/backgroundTerminals/list |
| Tools and account | GET /v1/library | model/list, account/rateLimits/read, mcpServerStatus/list, skills/list, plugin/installed, memory/status |
| Schedule proposal | POST /v1/action | Fixed codex_app automation_update call in suggested_create mode |

## Consistency

The foreground iPhone opens a newline-delimited JSON stream. The gateway subscribes before it fetches the latest page of twelve turns. It filters notifications by thread and forwards visible messages, selected activity summaries, text deltas and token usage. On completion the client reconciles the finished turn with history. Reconnecting reloads a snapshot. Earlier pages are merged by turn ID.

Mutations are serialized within a gateway process. The gateway checks the most recent turn before submitting a message and uses the expected turn ID for steering and the exact turn ID for interruption. Starting a new turn is a separate RPC after this check. Another client can still act in that interval. A queue submission may run immediately if the previous turn finishes in that interval. Queue edits compare the displayed entry with fresh data before submission. The server owns the queue.

Request IDs are retained in memory for 15 minutes to catch repeats. A restart clears that cache. This does not guarantee exactly-once delivery. The iPhone avoids automatically retrying a write with an uncertain result. Check desktop history before submitting again. Creating a thread and sending its first message are separate operations, so a failure can leave an empty thread.

## Optional device permissions

Each grant is independent of conversation scope and defaults to off. The panel restricts both grants to devices with conversation access. Removing a grant invalidates the event stream on its next delivery.

A review card corresponds to a pending server request. Without the review grant the phone receives a desktop reminder. For supported local commands the gateway exposes only the available single-use decisions. It filters session decisions, rule changes, network and additional permission prompts, nonlocal environments and secret questions. The phone sees the full eligible command and its working directory. A reply requires a fresh subscription to replay the same request, with matching server PID, thread, active turn, callback, displayed content and available choices. The gateway derives the RPC ID locally and waits for the resolution notification. A concurrent desktop decision can win the race. Resolution indicates that the request closed, with the outcome visible in subsequent activity.

Patch preview requires a separate read grant. A request identifies a turn and item in the visible conversation. The gateway extracts only that file change from saved history or an outstanding change replayed by the server. It returns base names and bounded patch content, including rejected proposals. Each preview is limited to 80 files and 512 KiB of input text, with at most 128 KiB and 2,500 lines per file. The gateway never opens paths specified by the phone.

## Version-specific behavior

These interfaces are based on a locally installed build, including experimental capabilities. They may change independently of the mobile app. The host implementation currently targets macOS and the client targets iOS. Host launch, process identification, Unix socket transport and service registration are separate portability concerns.

The gateway does not expose arbitrary shell commands, RPC forwarding, general tool arguments or full memory stores. Schedule proposals require the desktop to advertise support for the heartbeat and proposal schema. The mobile app cannot enumerate schedules or confirm that a desktop user saved a proposal. Unsupported attachments are represented as placeholders. Remote media embedded in Markdown is not fetched automatically.
