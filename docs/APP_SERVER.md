# Codex App Server method inventory

Modex talks to the same authenticated App Server as the desktop through its local adapter. Only the [mobile operations](PROTOCOL.md#operation-map) are available over the network. Each one selects a fixed set of fields, checks its own permissions and performs its own validation. There is no method-name or raw JSON-RPC proxy.

## How to read the tables

The bundled macOS and Windows CLIs at version `0.180.0-alpha.5.1` exported identical schema bundles on each platform. The default export contains 111 client requests. Adding experimental schemas brings that to 197. Both exports contain 10 server requests, 88 server notifications and one client notification. Method availability alone says little about individual parameters, accounts, feature policy or loaded tools. Even a method in the default export can have experimental fields. Recheck the installed version after an upgrade.

- **Mapped** means the gateway uses a constrained operation or field projection. It does not imply every variant or every account was exercised.
- **Inspected** means the host returned a read-only result during compatibility checks. There is no corresponding mobile endpoint.
- **Desktop** leaves the operation with Codex. An entry here can also mean that the current implementation uses a different interface.
- The **default** and **experimental** columns identify schema membership. They make no stability promises.

### Evidence from this revision

Both signed-in desktops returned results for 19 discovery reads across models, configuration, permissions, projects, conversation metadata, loaded threads, skills, hooks, MCP, plugins, apps, memory, rate limits and usage. The read-only checks also verified the authenticated account. The Pro sample exposed nine visible models and a seven-day limit. The Free sample exposed two and a 30-day limit. Both reported independent speed support, but the Free catalog advertised no fast tiers. These observations are examples. The app uses the returned windows, model capabilities and host policy.

For each real host, one temporary phone pairing controlled one dedicated conversation. The simulator initiated a turn, observed server deltas, resumed a host-initiated turn after backgrounding, steered by expected turn ID and interrupted by ID. On Windows the steered turn completed before interruption, so the interruption used another turn in the same conversation. The desktop participant was a local client of the official GUI's running App Server. No GUI click automation was involved. The temporary pairings were revoked and conversations archived.

A disposable configuration, a loopback model provider and test fixtures covered queued input, per-turn speed, a personal skill, a local MCP switch and resetting one memory preference. A stale MCP confirmation was rejected after a separate configuration change. Scheduled execution, package installation, login, credit use and approvals were not exercised on real accounts. An inspected tool descriptor does not establish that a write would succeed.

## Client requests

The first table covers the 51 methods referenced by the gateway. For the exact sequence and concurrency limits, see [Consistency](PROTOCOL.md#consistency).

| Surface | Default | Experimental | Modex boundary |
| --- | --- | --- | --- |
| Session | `initialize` `account/read` | `server/diagnostics` | Mapped · Advertise experimental support, verify process ownership and compare the current account without refreshing credentials. |
| Overview | `thread/list` | `project/list` | Mapped · Recent titles and projects. Additional pages and detailed status require the appropriate scope. Project roots stay local. |
| Search | · | `thread/search` | Mapped · Full access, current account, paged. Matching snippets stay on the host. |
| History | `thread/read` `thread/turns/list` | `thread/items/read` `thread/images/read` | Mapped · Verify conversation visibility, fetch history and summaries, validate saved links, changes or images by item identity. |
| Open | `thread/resume` | · | Mapped · Subscribe before history. Restoring history alone does not establish control of a live turn. |
| New conversation | `thread/start` `thread/fork` | · | Mapped · Full access. Choose a host project, an independent draft or a fork through a completed turn. |
| Organization | `thread/archive` `thread/name/set` `thread/unarchive` | · | Mapped · Full access. Local pins, group order and collapsed state require no server mutation. |
| Live input | `turn/start` `turn/steer` `turn/interrupt` | · | Mapped · One client message ID per submission, a matching expected turn for steering and an explicit ID for stopping. |
| Queue | · | `thread/queue/add` `thread/queue/list` `thread/queue/update` `thread/queue/delete` `thread/queue/reorder` `thread/queue/start` | Mapped · Re-read the entry and compare revisions. An active turn may block an early start. The server can advance the queue automatically. |
| Context | `thread/compact/start` | · | Mapped · Separate permission, idle turn, eligible context and empty queue. An acknowledgement only confirms submission. |
| Goals | `thread/goal/get` `thread/goal/set` `thread/goal/clear` | · | Mapped · Separate permission for changes. Operations compare the last observed goal. |
| Memory | · | `thread/memory/read` `memory/status` | Mapped · Selected memory and global readiness use distinct projections. No global memory content dump. |
| Tasks | `thread/loaded/list` | `thread/backgroundTerminals/list` `thread/backgroundTerminals/terminate` | Mapped · Filter the loaded set by account. Showing command text and stopping a specific process require separate grants. |
| Conversation permissions | `permissionProfile/list` | · | Mapped · Filter built-in profiles by project and device grants. Only an explicit new message can set the experimental profile and approval policy on the shared conversation. |
| Model choices | `model/list` `configRequirements/read` | `collaborationMode/list` | Mapped · Filter hidden models, efforts and speed tiers. Require both collaboration presets for plan mode. |
| Skills | `skills/list` `skills/config/write` | · | Mapped · Skill references are resolved afresh. Management is restricted to eligible personal skills and a separate grant. |
| Plugins | `plugin/installed` `plugin/list` `plugin/install` `plugin/uninstall` | · | Mapped · Installed summary, optional marketplace and lifecycle management. Verify the selected catalog entry. |
| MCP | `mcpServerStatus/list` `mcpServer/tool/call` | · | Mapped · Read inventory, optionally expose parameter details. Only the fixed desktop conversation scheduling tool can be called by a scheduling operation. |
| Preferences | `config/read` `config/value/write` | · | Mapped · A short allowlist of user-layer MCP, memory and plugin switches. Match version and effective state, write one key and re-read it. |
| Files | `fuzzyFileSearch` | · | Mapped · Separate grant, validated project root and relative names. Content previews use host-side path checks. |
| Account | `account/rateLimits/read` `account/usage/read` | · | Mapped · Full access for current limits. Daily usage requires a separate grant. Cockpit Tools is an independent local integration. |

## Other client requests

| Surface | Default | Experimental | Modex boundary |
| --- | --- | --- | --- |
| Catalog checks | `modelProvider/list` `experimentalFeature/list` `app/installed` `hooks/list` `threadSection/list` | · | Inspected · Provider settings, experiment state, connected apps, hooks and section data remain local. |
| Conversation lifecycle | `thread/delete` `thread/revert` `thread/unsubscribe` | `thread/increment_elicitation` `thread/decrement_elicitation` `thread/prediction/request` `thread/sample` `thread/sample/cancel` `thread/timeline/list` | Desktop · The gateway closes its own stream on disconnect. It never deletes or rolls back a conversation. |
| Conversation storage | `thread/metadata/update` `thread/attachment/add` `thread/attachment/list` `thread/attachmentOwner/list` `thread/attachment/remove` `thread/items/list` `thread/inject_items` | `thread/metadata/list` | Desktop · Mobile photos are turn inputs. A linked file needs a saved message reference. |
| Project mutations | `threadSection/create` `threadSection/update` `threadSection/delete` `thread/section/move` | `project/read` `project/create` `project/import` `project/update` `project/move` `project/delete` | Desktop · An existing project can be selected by the mobile client. Its roots and shared sections are managed on the computer. |
| Search and read state | · | `thread/search/stream` `thread/search/cancel` `thread/search/stream/cancel` `thread/searchOccurrences` `thread/readState/update` | Desktop · Use paged search instead. The unread indicator observes supplied receipts without marking messages read. |
| Mode and safety | `thread/approveGuardianDeniedAction` `review/start` | `thread/environment/attach` `thread/settings/update` `turn/settings/update` `thread/guardianReview` `thread/prepareApprovedPlan` | Desktop · Change collaboration mode via a validated turn. No guardian override, standalone settings write or mid-turn permission change. |
| Persistence | · | `thread/memoryMode/set` `memory/reset` `rollout/compress` | Desktop · The app never clears the memory store or rewrites rollouts. |
| Model policy | `modelProvider/config/write` `modelProvider/default/set` `modelProvider/capabilities/read` `experimentalFeature/enablement/set` `config/batchWrite` | · | Desktop · No provider, profile or bulk configuration editor. |
| Plugin distribution | `marketplace/add` `marketplace/remove` `marketplace/upgrade` `plugin/reconcile` `plugin/read` `plugin/skill/read` `plugin/share/save` `plugin/share/updateTargets` `plugin/share/list` `plugin/share/checkout` `plugin/share/delete` `skills/extraRoots/set` | `plugin/search` | Desktop · No source management, external skill paths or package sharing. |
| Apps and resources | `app/read` `app/list` `mcpServer/oauth/login` `config/mcpServer/reload` `mcpServer/resource/read` | `mcpServer/event/stream/start` `mcpServer/event/stream/stop` | Desktop · No OAuth prompts, forced reload or external resource browser. |
| File system | `fs/readFile` `fs/writeFile` `fs/createDirectory` `fs/getMetadata` `fs/readDirectory` `fs/remove` `fs/copy` `fs/watch` `fs/unwatch` | `fs/createUniqueDirectory` `fuzzyFileSearch/sessionStart` `fuzzyFileSearch/sessionUpdate` `fuzzyFileSearch/sessionStop` | Desktop · No general filesystem RPC. Workspace previews and search stay root-bound. |
| Execution | `thread/shellCommand` `command/exec` `command/exec/write` `command/exec/terminate` `command/exec/resize` | `thread/backgroundTerminals/clean` `process/spawn` `process/writeStdin` `process/kill` `process/resizePty` | Desktop · No interactive shell or generic process operations. Sending instructions still lets Codex use the conversation’s existing tools. |
| Audio and realtime | · | `thread/realtime/start` `thread/realtime/appendAudio` `thread/realtime/appendText` `thread/realtime/appendSpeech` `thread/realtime/stop` `thread/realtime/list` `thread/realtime/listVoices` `account/voiceSettings/read` `account/voiceSettings/write` | Desktop · Mobile streaming here is text and item state. |
| Host environment | `windowsSandbox/setupStart` `windowsSandbox/readiness` `externalAgentConfig/detect` `externalAgentConfig/import` `externalAgentConfig/import/recordHistory` `externalAgentConfig/import/readHistories` | `environment/add` `environment/info` `environment/status` `mock/experimentalMethod` | Desktop · The gateway does not provision sandboxes or import agent history. |
| Remote access | · | `remoteControl/enable` `remoteControl/disable` `remoteControl/status/read` `remoteControl/pairing/start` `remoteControl/pairing/status` `remoteControl/client/list` `remoteControl/client/revoke` | Desktop · Modex uses its own local pairing and certificate pin. It does not configure Codex remote control. |
| Identity | `account/login/start` `account/login/cancel` `account/logout` `account/securitySetup/read` `account/gatewayOAuth/read` `account/gatewayOAuth/login` `account/gatewayOAuth/cancel` | `userVerification/status` `userVerification/enroll` `userVerification/delete` `userVerification/verify` `userVerification/cancel` `accountSession/add` `accountSession/list` `accountSession/switch` | Desktop · Authentication, verification and switching accounts stay on the host. |
| Cloud and billing | `account/rateLimitResetCredit/consume` `account/workspaceMessages/read` `account/organizationMessages/dismiss` `account/sendAddCreditsNudgeEmail` `feedback/upload` `feedback/save` | `account/bedrock/discover` `account/bedrock/setup` `account/gcp/setup` `account/bedrock/checkGovCloudRequirements` | Desktop · No credit redemption, cloud setup, messaging or feedback submission. |

## Server requests

The gateway handles only a subset of request shapes. A visible desktop prompt does not imply a mobile response is allowed.

| Surface | Default | Experimental | Modex boundary |
| --- | --- | --- | --- |
| Command | `item/commandExecution/requestApproval` | · | Mapped · Separate review grant. Local single-command choices only. Require an exact active and unresolved request. |
| Question | `item/tool/requestUserInput` | · | Mapped · Separate review grant. Validate non-secret questions, choices and the current request. Asynchronous questions in messages instead use a same-turn steer. |
| File change | `item/fileChange/requestApproval` | · | Mapped · Separate changes and patch decision grants. Recheck the patch and outstanding request before a one-time decision. |
| Desktop prompt | `mcpServer/elicitation/request` `item/permissions/requestApproval` | · | Desktop · A matching prompt can be flagged. No approval payload is generated. |
| Other handlers | `item/tool/call` `account/chatgptAuthTokens/refresh` `attestation/generate` `applyPatchApproval` `execCommandApproval` | · | Desktop · No generic tool execution, token refresh, attestation or legacy approvals. |

## Client notification

| Surface | Default | Experimental | Modex boundary |
| --- | --- | --- | --- |
| Session ready | `initialized` | · | Mapped · Complete initialization on each private connection. |

## Server notifications

Only selected events feed the mobile stream. A fresh snapshot reconciles state after a reconnect.

| Surface | Default | Experimental | Modex boundary |
| --- | --- | --- | --- |
| Lifetime | `account/updated` `thread/archived` | · | Mapped · End or invalidate a subscription when its identity or visibility changes. |
| Conversation | `thread/status/changed` `thread/name/updated` `thread/goal/updated` `thread/goal/cleared` `thread/queue/changed` `thread/settings/updated` `thread/tokenUsage/updated` | · | Mapped · Notify about changes or project selected settings and usage. |
| Turn and item | `turn/started` `turn/completed` `turn/plan/updated` `item/started` `item/completed` `item/agentMessage/delta` `item/plan/delta` | · | Mapped · Check turn and item identity. Reconcile replayed text with history. |
| Reviews | `item/fileChange/patchUpdated` `serverRequest/resolved` | · | Mapped · Invalidate stale patch decisions and clear resolved requests. |
| Other conversation changes | `thread/started` `thread/readState/changed` `thread/deleted` `thread/unarchived` `thread/closed` `thread/reverted` `thread/section/changed` `thread/attachment/updated` `thread/prediction/updated` `project/changed` `thread/project/updated` `thread/environment/connected` `thread/environment/disconnected` `thread/sample/textDelta` `thread/search/partial` `thread/compacted` `turn/diff/updated` | · | Desktop · Home and detail pages fetch their own filtered snapshots. |
| Tools and processes | `skills/changed` `hook/started` `hook/completed` `command/exec/outputDelta` `process/outputDelta` `process/exited` `item/commandExecution/outputDelta` `item/commandExecution/terminalInteraction` `item/fileChange/outputDelta` `item/mcpToolCall/progress` `mcpServer/oauthLogin/completed` `mcpServer/startupStatus/updated` `mcpServer/event/stream/notification` `fs/changed` `fuzzyFileSearch/sessionUpdated` `fuzzyFileSearch/sessionCompleted` | · | Desktop · No raw process streams. Tool summaries and file previews use validated projections. |
| Accounts and providers | `account/gatewayOAuth/changed` `account/rateLimits/updated` `app/list/updated` `remoteControl/status/changed` `externalAgentConfig/import/progress` `externalAgentConfig/import/completed` `account/login/completed` `model/rerouted` `model/verification` `modelProvider/authRecoveryStarted` `modelProvider/authRecoveryCompleted` | · | Desktop · Limits are read on demand. Identity changes are handled separately. |
| Safety and diagnostics | `error` `item/autoApprovalReview/started` `item/autoApprovalReview/completed` `autoApprovalReview/strictReviewRequired` `item/reasoning/summaryTextDelta` `item/reasoning/summaryPartAdded` `item/reasoning/textDelta` `turn/moderationMetadata` `model/safetyBuffering/updated` `warning` `guardianWarning` `deprecationNotice` `configWarning` `windows/worldWritableWarning` `windowsSandbox/setupCompleted` | · | Desktop · No raw diagnostic, reasoning or moderation stream. |
| Realtime | `thread/realtime/started` `thread/realtime/itemAdded` `thread/realtime/item/started` `thread/realtime/item/transcript/delta` `thread/realtime/item/completed` `thread/realtime/transcript/delta` `thread/realtime/transcript/done` `thread/realtime/outputAudio/delta` `thread/realtime/sdp` `thread/realtime/error` `thread/realtime/closed` | · | Desktop · The mobile UI does not relay an audio or realtime session. |

## Check an upgrade offline

From the `host` directory, point `CODEX` at the CLI bundled with the desktop under test. Use a new local folder for each pair of exports. Keep generated schemas outside Git.

```sh
schema_dir="$(mktemp -d)"
"$CODEX" app-server generate-json-schema --out "$schema_dir/default"
"$CODEX" app-server generate-json-schema --experimental --out "$schema_dir/experimental"
MODEX_SCHEMA_DIR="$schema_dir" go test -count=1 ./internal/protocolcheck
```

The test reads method names by direction and reports additions, removals, duplicates and default versus experimental moves. Without schema files, ordinary Go tests check table structure, duplicate entries and baseline counts. Changes to field semantics still need a schema diff and isolated behavior tests. A matching method name alone cannot prove that a speed override, task stop or approval is safe.
