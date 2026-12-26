import Foundation

extension ModexDemoGateway {
  /// Populates 100% Codex-authentic offline demo workspaces, 4 showcase conversations,
  /// unified diffs, linked Markdown docs, quotas, Cockpit backups, capability boards,
  /// external push channels, and voice settings.
  func seedLocked() {
    let now = Int(Date().timeIntervalSince1970)
    func minsAgo(_ m: Int) -> Int { now - m * 60 }

    let isZH = (DemoLocale.current == .zhHans || DemoLocale.current == .zhHant)

    // MARK: - 1. Projects & Custom Sections

    projects = [
      Snapshot.Project(id: "proj-codex-mobile", name: "codex-mobile", unavailable: false),
      Snapshot.Project(id: "proj-nanoscale", name: "nanoscale-renderer", unavailable: false),
      Snapshot.Project(id: "proj-algo", name: "algo-workbench", unavailable: false),
    ]

    sections = [
      Snapshot.ThreadSection(
        id: "sec-arch",
        name: Self.t("核心架构", "Core Architecture", "核心架構", "コア設計"),
        color: "indigo"
      ),
      Snapshot.ThreadSection(
        id: "sec-render",
        name: Self.t("渲染与研究", "Rendering & Research", "渲染與研究", "描画と検証"),
        color: "teal"
      ),
    ]

    // MARK: - 2. Linked Markdown Docs & Workspace Source Corpus

    let architectureDoc = isZH ? Self.architectureDocZH : Self.architectureDocEN
    let renderBenchmarksDoc = isZH ? Self.renderBenchmarksDocZH : Self.renderBenchmarksDocEN

    docsByPath = [
      "docs/ARCHITECTURE.md": DemoWorkspaceDoc(
        relativePath: "docs/ARCHITECTURE.md",
        uri: "file:///Users/demo/Projects/codex-mobile/docs/ARCHITECTURE.md",
        content: architectureDoc
      ),
      "ARCHITECTURE.md": DemoWorkspaceDoc(
        relativePath: "docs/ARCHITECTURE.md",
        uri: "file:///Users/demo/Projects/codex-mobile/docs/ARCHITECTURE.md",
        content: architectureDoc
      ),
      "docs/RENDER_BENCHMARKS.md": DemoWorkspaceDoc(
        relativePath: "docs/RENDER_BENCHMARKS.md",
        uri: "file:///Users/demo/Projects/nanoscale-renderer/docs/RENDER_BENCHMARKS.md",
        content: renderBenchmarksDoc
      ),
      "host/internal/relay/session.go": DemoWorkspaceDoc(
        relativePath: "host/internal/relay/session.go",
        uri: "file:///Users/demo/Projects/codex-mobile/host/internal/relay/session.go",
        content: Self.sampleSessionGo
      ),
      "ios/CodexMobile/E2EE.swift": DemoWorkspaceDoc(
        relativePath: "ios/CodexMobile/E2EE.swift",
        uri: "file:///Users/demo/Projects/codex-mobile/ios/CodexMobile/E2EE.swift",
        content: Self.sampleE2EESwift
      ),
      "engine/cache/tiered_slab.py": DemoWorkspaceDoc(
        relativePath: "engine/cache/tiered_slab.py",
        uri: "file:///Users/demo/Projects/algo-workbench/engine/cache/tiered_slab.py",
        content: Self.sampleTieredSlabPy
      ),
    ]

    // MARK: - 3. Conversation 1 (Pinned · Engineering · Diff + Linked Doc + Live Pending Approval)

    let e2eeThreadID = "demo-thread-e2ee"
    let e2eeTitle = Self.t(
      "重构 E2EE 断线重连与心跳状态机",
      "Refactor E2EE Reconnect & Heartbeat State Machine",
      "重構 E2EE 斷線重連與心跳狀態機",
      "E2EE 再接続とハートビート状態機械のリファクタリング"
    )

    let e2eeDiffSession = DemoDiffFile(
      key: "chg-e2ee-1",
      name: "host/internal/relay/session.go",
      kind: "update",
      moveTo: nil,
      diff: """
        @@ -42,14 +42,29 @@ type SessionState uint8
        -const (
        -    stateIdle SessionState = iota
        -    stateConnected
        -)
        +const (
        +    stateDisconnected SessionState = iota
        +    stateHandshaking
        +    stateConnected
        +    stateBackoff
        +)
         
         func (s *RelaySession) nextBackoff(attempt int) time.Duration {
        -    return time.Duration(attempt+1) * 2 * time.Second
        +    base := float64(500*time.Millisecond) * math.Pow(2, float64(min(attempt, 6)))
        +    capped := math.Min(base, float64(30*time.Second))
        +    jitter := 0.8 + rand.Float64()*0.4
        +    return time.Duration(capped * jitter)
         }
         
        -func (s *RelaySession) handlePong(seq uint64) {
        -    s.lastPong = time.Now()
        +func (s *RelaySession) handlePong(epoch uint64, seq uint64) bool {
        +    s.mu.Lock()
        +    defer s.mu.Unlock()
        +    if epoch != s.epoch || seq < s.lastAckSeq {
        +        return false
        +    }
        +    s.lastAckSeq = seq
        +    s.missedPings = 0
        +    s.lastPong = time.Now()
        +    return true
         }
        """,
      added: 20,
      removed: 6
    )

    let e2eeDiffTest = DemoDiffFile(
      key: "chg-e2ee-2",
      name: "host/internal/relay/session_test.go",
      kind: "update",
      moveTo: nil,
      diff: """
        @@ -88,5 +88,21 @@ func TestSessionHeartbeatTimeout(t *testing.T) {
             s := NewRelaySession(cfg)
             require.NoError(t, s.Start(ctx))
        -    require.Equal(t, stateConnected, s.State())
        +    require.Equal(t, stateConnected, s.State())
        +
        +    // Stale epoch pong must be rejected cleanly without resetting missedPings.
        +    require.False(t, s.handlePong(s.epoch-1, 42))
        +    require.True(t, s.handlePong(s.epoch, 1))
        +
        +    // Verify jittered backoff stays within [0.8x, 1.2x] and never exceeds 36s cap.
        +    for attempt := 0; attempt < 8; attempt++ {
        +        d := s.nextBackoff(attempt)
        +        require.GreaterOrEqual(t, d, 400*time.Millisecond)
        +        require.LessOrEqual(t, d, 36*time.Second)
        +    }
         }
        """,
      added: 13,
      removed: 1
    )

    let e2eeTurns: [ChatTurn] = [
      ChatTurn(
        id: "turn-e2ee-1",
        status: "completed",
        startedAt: minsAgo(26),
        items: [
          ChatItem(
            id: "item-e2ee-u1",
            role: "user",
            text: isZH
              ? "排查 `host/internal/relay/session.go` 在切换 Wi-Fi / 5G 时的半开连接问题：重构成显式心跳状态机，加上带抖动的指数退避和 epoch 防串包，同时把状态流转写进 `docs/ARCHITECTURE.md`。"
              : "Audit half-open socket stalls in `host/internal/relay/session.go` when switching between Wi-Fi and 5G. Refactor into an explicit heartbeat state machine with jittered exponential backoff and epoch guards, and document the transitions in `docs/ARCHITECTURE.md`."
          ),
          ChatItem(
            id: "item-e2ee-r1",
            role: "reasoning",
            text: isZH
              ? "先检索 `host/internal/relay/` 下的心跳与重连逻辑，确认旧代码在 `handlePong` 中缺少 `epoch` 校验且没有并发锁保护。重构要点：1）引入四态状态机（Disconnected → Handshaking → Connected → Backoff）；2）退避公式加 `0.8x–1.2x` 抖动，避免多设备惊群；3）为 `handlePong` 增加 epoch 单调检查与 `sync.Mutex` 保护，并补齐单元测试。"
              : "Inspecting heartbeat and reconnect paths in `host/internal/relay/`. The existing `handlePong` mutates `lastPong` without a mutex or connection epoch check, allowing stale frames to suppress timeout recovery. Plan: introduce a 4-state FSM (Disconnected -> Handshaking -> Connected -> Backoff), add 0.8x-1.2x jitter to exponential backoff with a 30s base cap, guard pong ACKs with epoch + mutex, and document the protocol."
          ),
          ChatItem(
            id: "item-e2ee-a1",
            role: "activity",
            text: "搜索代码",
            status: "completed",
            toolKind: "command",
            toolDetail: "rg -n \"heartbeat|nextBackoff|handlePong\" host/internal/relay/",
            toolOutput: """
              host/internal/relay/session.go:42:const stateIdle SessionState = iota
              host/internal/relay/session.go:54:func (s *RelaySession) nextBackoff(attempt int) time.Duration
              host/internal/relay/session.go:61:func (s *RelaySession) handlePong(seq uint64)
              host/internal/relay/session_test.go:88:func TestSessionHeartbeatTimeout(t *testing.T)
              """,
            toolExitCode: 0,
            toolDurationMs: 38
          ),
          ChatItem(
            id: "item-e2ee-a2",
            role: "activity",
            text: "读取文件",
            status: "completed",
            toolKind: "read",
            toolDetail: "host/internal/relay/session.go (L1-L214)",
            toolOutput: "Loaded 214 lines (6.4 KB) · package relay",
            toolExitCode: 0,
            toolDurationMs: 14
          ),
          ChatItem(
            id: "item-e2ee-chg1",
            role: "activity",
            text: isZH
              ? "已修改 2 个文件 (+33 / -7)"
              : "Modified 2 files (+33 / -7)",
            status: "completed",
            changes: true
          ),
          ChatItem(
            id: "item-e2ee-a3",
            role: "activity",
            text: "运行命令",
            status: "completed",
            toolKind: "command",
            toolDetail: "go test ./internal/relay/...",
            toolOutput: """
              === RUN   TestSessionHeartbeatTimeout
              --- PASS: TestSessionHeartbeatTimeout (0.04s)
              === RUN   TestSessionEpochIsolation
              --- PASS: TestSessionEpochIsolation (0.02s)
              PASS
              ok  \tgithub.com/GHSaiMo/codex-mobile/host/internal/relay\t0.392s
              """,
            toolExitCode: 0,
            toolDurationMs: 392
          ),
          ChatItem(
            id: "item-e2ee-as1",
            role: "assistant",
            text: isZH
              ? """
              已完成 E2EE 断线重连与心跳状态机重构，核心改动如下：

              1. **四态显式状态机**：拆分 `stateDisconnected` → `stateHandshaking` → `stateConnected` → `stateBackoff`，任何写入失败或连续 3 次心跳超时立即递增 `epoch` 并触发隔离重建。
              2. **抖动指数退避**：基础间隔 `500ms * 2^attempt`（上限 `30s`），叠加 `±20%` 随机抖动，避免弱网恢复时多端同时重连打爆中继节点。
              3. **Epoch 单调防串包**：`handlePong(epoch, seq)` 在互斥锁内校验 `epoch == s.epoch` 且 `seq >= s.lastAckSeq`，彻底杜绝旧连接残留回包误重置超时计数。

              完整架构说明与状态转换图已更新至 [ARCHITECTURE.md](docs/ARCHITECTURE.md)（可直接点击预览全文）。
              """
              : """
              Refactored the E2EE reconnect and heartbeat state machine with three targeted improvements:

              1. **Explicit 4-State FSM**: Separated `stateDisconnected` → `stateHandshaking` → `stateConnected` → `stateBackoff`. Any write failure or 3 missed heartbeats bumps `epoch` and tears down the stale transport cleanly.
              2. **Jittered Exponential Backoff**: Scales `500ms * 2^attempt` up to a `30s` ceiling with `±20%` jitter to prevent thundering-herd reconnect storms after cellular handoffs.
              3. **Epoch-Guarded Pong ACKs**: `handlePong(epoch, seq)` verifies `epoch == s.epoch` and monotonic `seq` under `s.mu`, preventing stale socket frames from masking dead links.

              Full state diagrams and wire invariants are documented in [ARCHITECTURE.md](docs/ARCHITECTURE.md) (tap to open the formatted document preview).
              """
          ),
        ]
      ),
      ChatTurn(
        id: "turn-e2ee-2",
        status: "inProgress",
        startedAt: minsAgo(4),
        items: [
          ChatItem(
            id: "item-e2ee-u2",
            role: "user",
            text: isZH
              ? "跑一下全量 `go test -race ./...`，确认并发重连和 E2EE 帧解密没有数据竞争。"
              : "Run the full `go test -race ./...` suite to confirm zero data races under concurrent reconnects and E2EE frame decryption."
          ),
          ChatItem(
            id: "item-e2ee-r2",
            role: "reasoning",
            text: isZH
              ? "启用 `-race` 需要 CGO 竞态检测器及本机回环端口监听，需先向用户申请单次命令执行审批。"
              : "Running with `-race` requires the CGO race runtime and loopback socket binding; requesting one-time command execution approval."
          ),
          ChatItem(
            id: "item-e2ee-a4",
            role: "activity",
            text: "运行命令",
            status: "inProgress",
            toolKind: "command",
            toolDetail: "go test -race -count=1 ./..."
          ),
        ]
      ),
    ]

    let e2eeReview = DemoReviewState(
      id: "demo-review-race-test",
      version: "rev-v1",
      turnID: "turn-e2ee-2",
      kind: "command",
      command: "go test -race -count=1 ./...",
      directory: "/Users/demo/Projects/codex-mobile/host",
      reason: Self.t(
        "运行 Go 竞态测试 go test -race ./...，验证并发断线重连与心跳状态机无数据竞争。",
        "Run Go race detector `go test -race ./...` to verify concurrent reconnect & heartbeat transitions are race-free.",
        "執行 Go 競態測試 go test -race ./...，驗證併發斷線重連與心跳狀態機無資料競爭。",
        "並行再接続とハートビート状態機械にデータ競合がないことを検証するため `go test -race ./...` を実行します。"
      ),
      choices: ["accept", "decline", "cancel"]
    )

    threads[e2eeThreadID] = DemoThread(
      chat: Snapshot.Chat(
        id: e2eeThreadID,
        title: e2eeTitle,
        project: "proj-codex-mobile",
        active: false,  // Keeps QuotaSheet account switching enabled immediately while `state: "approval"` displays "待审批"!
        updated: minsAgo(4),
        created: minsAgo(26),
        model: "gpt-6.3-astra",
        state: "approval",
        branch: "feat/e2ee-reconnect",
        unread: false,
        fork: false,
        queuedCount: 0,
        runningCommand: false,
        isArchived: false,
        pinned: true,
        sectionId: Self.pinnedSectionID,
        sectionPosition: 0
      ),
      turns: e2eeTurns,
      settings: ChatSettings(mode: "default", model: "gpt-6.3-astra", effort: "high", speed: "default"),
      planSteps: [:],
      pendingReview: e2eeReview,
      queue: [],
      changes: [
        DemoChangeRecord(
          turnID: "turn-e2ee-1",
          itemID: "item-e2ee-chg1",
          status: "completed",
          files: [e2eeDiffSession, e2eeDiffTest]
        )
      ],
      goal: DemoGoalState(
        status: "active",
        objective: Self.t(
          "完成 E2EE 心跳状态机重构并通过全部 -race 并发测试",
          "Finish E2EE heartbeat FSM refactor and pass all -race concurrency tests",
          "完成 E2EE 心跳狀態機重構並通過全部 -race 併發測試",
          "E2EE ハートビート状態機械をリファクタリングし全 -race テストを通過する"
        ),
        tokensUsed: 34_280,
        timeUsedSeconds: 412,
        tokenBudget: 120_000,
        version: "goal-v1"
      ),
      memorySummary: Self.t(
        "已关联项目记忆：局域网优先 TLS 1.3 证书锁定直连，离开局域网自动回退 P-256 + AES-256-GCM 零知识中继。",
        "Project memory linked: prefer LAN TLS 1.3 leaf-pinned direct channel, seamlessly failover to P-256 + AES-256-GCM E2EE relay off-LAN.",
        "已關聯專案記憶：區域網優先 TLS 1.3 憑證鎖定直連，離開區域網自動回退 P-256 + AES-256-GCM 零知識中繼。",
        "プロジェクト記憶を連携済み：LAN では TLS 1.3 ピンニング直結を優先し、LAN 外では P-256 + AES-256-GCM E2EE リレーへ自動切替。"
      ),
      usageTokens: 34_280,
      usageWindow: 200_000,
      usageInput: 29_400,
      usageCached: 22_900,
      usageOutput: 4_880,
      usageReasoning: 1_920,
      usageTotal: 58_640,
      forkParentID: nil
    )

    // MARK: - 4. Conversation 2 (Rich Rendering Showcase: KaTeX, Mermaid, Code, GFM Table, Tasks)

    let renderThreadID = "demo-thread-render"
    let renderTitle = Self.t(
      "离线渲染管线：公式、Mermaid 与性能对照",
      "Offline Rendering Pipeline: Math, Mermaid & Benchmarks",
      "離線渲染管線：公式、Mermaid 與效能對照",
      "オフライン描画パイプライン：数式・Mermaid・性能比較"
    )

    let renderMarkdown = isZH ? Self.renderShowcaseMarkdownZH : Self.renderShowcaseMarkdownEN

    let renderTurns: [ChatTurn] = [
      ChatTurn(
        id: "turn-render-1",
        status: "completed",
        startedAt: minsAgo(48),
        items: [
          ChatItem(
            id: "item-render-u1",
            role: "user",
            text: isZH
              ? "帮我整理一套零网络依赖的移动端离线渲染管线说明：包含闭式阻尼弹簧与帧预算 KaTeX 公式、增量流式 Mermaid 时序图、Swift / Go / Kotlin 关键片段、三端性能对照表和上线检查清单。"
              : "Write a reference architecture for our zero-network mobile offline rendering pipeline: closed-form damped spring & frame-budget KaTeX formulas, incremental streaming Mermaid sequence diagram, Swift / Go / Kotlin snippets, cross-platform benchmark table, and release checklist."
          ),
          ChatItem(
            id: "item-render-r1",
            role: "reasoning",
            text: isZH
              ? "把公式、时序图、三语言代码片段、性能对比表与任务清单按工程评审顺序组织：先用闭式欠阻尼方程量化动画成本，再用 Mermaid 展示 VSync 20Hz 合批与本地 KaTeX 缓存命中分支，最后给出三端实测指标与验收清单。"
              : "Structuring the response for mobile engineering review: start with the closed-form underdamped spring equation and 60fps frame budget expectation, follow with a Mermaid sequence diagram of the 20Hz VSync coalescer and local KaTeX/Mermaid bundle hit paths, then compare Swift/Go/Kotlin primitives and P95 benchmarks."
          ),
          ChatItem(
            id: "item-render-as1",
            role: "assistant",
            text: renderMarkdown
          ),
        ]
      )
    ]

    threads[renderThreadID] = DemoThread(
      chat: Snapshot.Chat(
        id: renderThreadID,
        title: renderTitle,
        project: "proj-nanoscale",
        active: false,
        updated: minsAgo(48),
        created: minsAgo(55),
        model: "gpt-6.3-astra",
        state: nil,
        branch: "main",
        unread: true,
        fork: false,
        queuedCount: 0,
        runningCommand: false,
        isArchived: false,
        pinned: false,
        sectionId: "sec-render",
        sectionPosition: 0
      ),
      turns: renderTurns,
      settings: ChatSettings(mode: "default", model: "gpt-6.3-astra", effort: "high", speed: "default"),
      planSteps: [:],
      pendingReview: nil,
      queue: [],
      changes: [],
      goal: nil,
      memorySummary: Self.t(
        "所有 KaTeX 字体与 mermaid.min.js 均随 App 内置打包，断网飞行模式下仍支持原生离线渲染与双指缩放。",
        "KaTeX webfonts and mermaid.min.js are bundled locally inside the app for 100% offline math and diagram rendering.",
        "所有 KaTeX 字體與 mermaid.min.js 皆隨 App 內建打包，斷網飛航模式下仍支援原生離線渲染與雙指縮放。",
        "KaTeX フォントと mermaid.min.js はアプリ内にバンドル済みのため、機内モードでも完全にオフライン描画できます。"
      ),
      usageTokens: 41_900,
      usageWindow: 200_000,
      usageInput: 33_100,
      usageCached: 27_800,
      usageOutput: 8_800,
      usageReasoning: 2_410,
      usageTotal: 41_900,
      forkParentID: nil
    )

    // MARK: - 5. Conversation 3 (Execution Plan + Quoted & Long-Prompt Multi-Turn + Interactive Sending)

    let algoThreadID = "demo-thread-algo"
    let algoTitle = Self.t(
      "优化量化因子回测引擎与缓存分层",
      "Optimize Quant Factor Backtest Engine & Tiered Cache",
      "最佳化量化因子回測引擎與快取分層",
      "クオンツファクター検証エンジンと階層キャッシュ最適化"
    )

    let algoLongPromptZH = """
      我们这套多因子截面回测引擎在跑近 5 年全市场（2,400+ 标的、128 个量价与基本面因子）时遇到明显瓶颈，请先出一份完整的分阶段执行计划：
      1. 当前面板数据按「日期 → 标的 → 因子字典」嵌套存储，Python 对象头开销巨大，单次回测峰值内存冲到 14.6 GB，触发频繁 GC 停顿；
      2. 滚动 20 日 / 60 日协方差矩阵和横截面 Z-Score 标准化在每个调仓日都在重复切片拷贝，L3 Cache Miss 高达 41%；
      3. 多组参数网格搜索时，基础行情与复权因子反复从 Parquet 反序列化，磁盘 I/O 占掉 38% 的总耗时；
      4. 约束条件：不能破坏现有回测撮合的确定性（小数点后 8 位收益曲线与换手率必须与基线完全一致），并且单机 32 GB 内存下需要支持 4 组策略并行回测。
      """

    let algoLongPromptEN = """
      Our cross-sectional factor backtest engine hits severe latency and memory bottlenecks on a 5-year universe (2,400+ tickers, 128 price/volume and fundamental factors). Please draft a phased execution plan before editing code:
      1. Panel data is currently nested as `date -> ticker -> dict[factor, float]`, causing heavy object-header overhead, 14.6 GB peak RSS, and recurring GC pauses;
      2. Rolling 20-day / 60-day covariance matrices and cross-sectional Z-Score normalization copy slices on every rebalance date, driving L3 cache misses to 41%;
      3. Parameter grid sweeps repeatedly deserialize adjusted OHLCV and corporate actions from Parquet, spending 38% of wall-clock time on redundant disk I/O;
      4. Hard constraint: deterministic replay must hold to 1e-8 on both cumulative return and turnover curves, while supporting 4 concurrent strategy sweeps inside 32 GB host RAM.
      """

    let algoPlanTextZH = """
      ### 分层缓存与列式回测改造计划

      - **Phase 1 · 列式内存布局（SoA Slab）**：将嵌套字典替换为连续 `float64` 三维张量 `[T, N, F]`，按只读 `mmap` 映射共享给多进程 Worker，消除对象头与重复反序列化。
      - **Phase 2 · L1/L2 双层环状缓存**：L1 进程内 LRU 缓存热因子切片（上限 512 MB），L2 共享只读 `mmap` 分块（按交易季度分片，SHA-256 校验键），实现参数网格搜索零拷贝复用。
      - **Phase 3 · 增量滚动核（Welford + SIMD）**：将 20d/60d 均值与方差改为滑窗增量更新，避免每期全窗口重扫，横截面标准化直接原地向量化执行。
      - **Phase 4 · 确定性回归验收**：对比改造前后 5 年回测净值、换手率与 IC 序列，断言 `max(|delta|) < 1e-8` 且峰值 RSS 下降 > 65%。
      """

    let algoPlanTextEN = """
      ### Tiered Cache & Columnar Backtest Refactor Plan

      - **Phase 1 · Structure-of-Arrays (SoA) Columnar Slabs**: Replace nested dicts with contiguous `float64` `[T, N, F]` slabs backed by read-only `mmap`, eliminating per-cell object headers across workers.
      - **Phase 2 · L1/L2 Ring Cache Hierarchy**: Keep hot factor slices in an in-process 512 MB L1 LRU while sharing immutable quarterly `mmap` segments (keyed by SHA-256 recipe hash) across parallel grid sweeps.
      - **Phase 3 · Incremental Rolling Kernels**: Switch 20d/60d rolling mean/variance to incremental Welford updates and in-place vectorized cross-sectional Z-score passes.
      - **Phase 4 · Deterministic Replay Gate**: Assert `max(|delta|) < 1e-8` on 5-year NAV, turnover, and rank-IC against baseline with >65% peak RSS reduction.
      """

    let algoDiff = DemoDiffFile(
      key: "chg-algo-1",
      name: "engine/cache/tiered_slab.py",
      kind: "update",
      moveTo: nil,
      diff: """
        @@ -31,11 +31,26 @@ class TieredFactorCache:
        -    def get_window(self, key: str, start: int, end: int) -> np.ndarray:
        -        raw = pd.read_parquet(self.store / f"{key}.parquet")
        -        return raw.iloc[start:end].to_numpy(copy=True)
        +    def get_window(self, key: str, start: int, end: int) -> np.ndarray:
        +        hit = self._l1.get((key, start, end))
        +        if hit is not None:
        +            self.metrics.l1_hits += 1
        +            return hit
        +        slab = self._open_mmap_slab(key)
        +        view = slab[start:end]
        +        view.setflags(write=False)
        +        if view.nbytes <= self.l1_entry_cap:
        +            self._l1.put((key, start, end), view)
        +        self.metrics.l2_hits += 1
        +        return view
        """,
      added: 12,
      removed: 3
    )

    let algoPlanSteps: [PlanStep] = [
      PlanStep(step: Self.t("Phase 1：列式 SoA Slab 内存映射重构", "Phase 1: Columnar SoA mmap slab layout", "Phase 1：列式 SoA Slab 記憶體映射重構", "Phase 1: 列指向 SoA mmap スラブ設計"), status: "completed"),
      PlanStep(step: Self.t("Phase 2：L1 LRU + L2 只读共享分片缓存", "Phase 2: L1 LRU + L2 shared read-only mmap cache", "Phase 2：L1 LRU + L2 唯讀共享分片快取", "Phase 2: L1 LRU + L2 共有読み取り専用キャッシュ"), status: "completed"),
      PlanStep(step: Self.t("Phase 3：增量滚动 Welford 统计核", "Phase 3: Incremental Welford rolling kernel", "Phase 3：增量滾動 Welford 統計核", "Phase 3: インクリメンタル Welford 統計カーネル"), status: "completed"),
      PlanStep(step: Self.t("Phase 4：确定性 1e-8 回归基准验收", "Phase 4: Deterministic 1e-8 regression benchmark", "Phase 4：確定性 1e-8 回歸基準驗收", "Phase 4: 決定論的 1e-8 回帰ベンチマーク検証"), status: "completed"),
    ]

    let algoTurns: [ChatTurn] = [
      ChatTurn(
        id: "turn-algo-1",
        status: "completed",
        startedAt: minsAgo(118),
        items: [
          ChatItem(
            id: "item-algo-u1",
            role: "user",
            text: isZH ? algoLongPromptZH : algoLongPromptEN
          ),
          ChatItem(
            id: "item-algo-r1",
            role: "reasoning",
            text: isZH
              ? "2,400 标的 × 1,250 交易日 × 128 因子若用 `float64` 连续矩阵仅需约 3.07 GB，而嵌套 dict 的对象头与哈希表膨胀到 14.6 GB（约 4.7 倍）。把底层数据改成只读 `mmap` 列式 Slab 后，4 个并行进程可共享同一份物理页，再配合增量 Welford 滑窗可把单次调仓计算降到毫秒级。"
              : "2,400 tickers x 1,250 days x 128 factors as contiguous float64 is only ~3.07 GB versus 14.6 GB in nested Python dicts (~4.7x bloat). Moving to read-only mmap SoA slabs lets 4 parallel workers share identical physical pages while incremental Welford eliminates redundant O(W) window rescans."
          ),
          ChatItem(
            id: "item-algo-p1",
            role: "plan",
            text: isZH ? algoPlanTextZH : algoPlanTextEN
          ),
        ]
      ),
      ChatTurn(
        id: "turn-algo-2",
        status: "completed",
        startedAt: minsAgo(96),
        items: [
          ChatItem(
            id: "item-algo-u2",
            role: "user",
            text: isZH
              ? "> L1 进程内 LRU 缓存热因子切片（上限 512 MB），L2 共享只读 mmap 分块（按交易季度分片，SHA-256 校验键）\n\n按这个方案把 `TieredFactorCache` 落下去，并跑一次基准对比看 P95 和内存峰值变化。"
              : "> Keep hot factor slices in an in-process 512 MB L1 LRU while sharing immutable quarterly mmap segments (keyed by SHA-256 recipe hash)\n\nGo ahead and implement `TieredFactorCache` using this design, then run the benchmark suite to compare P95 latency and peak RSS."
          ),
          ChatItem(
            id: "item-algo-chg1",
            role: "activity",
            text: isZH ? "已修改 1 个文件 (+12 / -3)" : "Modified 1 file (+12 / -3)",
            status: "completed",
            changes: true
          ),
          ChatItem(
            id: "item-algo-a1",
            role: "activity",
            text: "运行命令",
            status: "completed",
            toolKind: "command",
            toolDetail: "pytest tests/test_factor_cache.py -q --benchmark-only",
            toolOutput: """
              test_backtest_5y_window_p95   214.3 ms  (baseline: 1842.0 ms, -88.4%)
              test_peak_rss_4_workers       3.82 GB   (baseline: 14.60 GB, -73.8%)
              test_deterministic_replay     max_abs_diff = 2.2e-16  PASS
              3 passed in 0.63s
              """,
            toolExitCode: 0,
            toolDurationMs: 632
          ),
          ChatItem(
            id: "item-algo-as2",
            role: "assistant",
            text: isZH
              ? """
              `TieredFactorCache` 已实现并通过基准回归：

              - **回测窗口 P95 耗时**：`1,842 ms` → **`214 ms`**（**-88.4%**）
              - **4 Worker 并行峰值 RSS**：`14.60 GB` → **`3.82 GB`**（**-73.8%**）
              - **确定性误差**：收益曲线与换手率最大绝对差 `2.2e-16`，严格满足 `< 1e-8` 约束。
              """
              : """
              Implemented `TieredFactorCache` and verified with the benchmark suite:

              - **5-year window P95 latency**: `1,842 ms` → **`214 ms`** (**-88.4%**)
              - **Peak RSS (4 concurrent workers)**: `14.60 GB` → **`3.82 GB`** (**-73.8%**)
              - **Determinism**: max absolute delta `2.2e-16` on NAV and turnover (well under `1e-8`).
              """
          ),
        ]
      ),
      ChatTurn(
        id: "turn-algo-3",
        status: "completed",
        startedAt: minsAgo(74),
        items: [
          ChatItem(
            id: "item-algo-u3",
            role: "user",
            text: isZH
              ? "合并到 `main` 前还需要核对哪些边界情况？"
              : "What edge cases should we double-check before merging into `main`?"
          ),
          ChatItem(
            id: "item-algo-as3",
            role: "assistant",
            text: isZH
              ? """
              合并前建议重点确认以下 3 项：

              1. **复权事件重建**：除权除息发生时，季度分片哈希需纳入 `corp_action_rev`，防止旧 `mmap` 缓存继续命中。
              2. **只读视图防误写**：已对返回视图调用 `view.setflags(write=False)`，确认下游因子插件不会就地修改数组。
              3. **冷启动预热**：CI 中保留一组无缓存冷启动冒烟用例，验证首日分片生成时间 `< 1.2s`。

              > 提示：你现在可以直接在下方输入框发送任意问题（支持切换模型、推理强度、队列追加或中断），体验 Modex 的实时流式响应。
              """
              : """
              Three edge cases worth double-checking before merging:

              1. **Corporate-action invalidation**: Include `corp_action_rev` in the quarterly slab hash so splits/dividends never hit stale `mmap` pages.
              2. **Immutable slice guard**: Returning `write=False` NumPy views guarantees downstream alpha plugins cannot mutate shared L2 buffers in place.
              3. **Cold-cache smoke test**: Keep one cold-start CI test asserting initial quarterly slab build stays under `1.2s`.

              > Tip: Send any follow-up prompt in the composer below (try switching models/effort, queueing, steering, or interrupting) to test Modex's live offline streaming engine.
              """
          ),
        ]
      ),
    ]

    threads[algoThreadID] = DemoThread(
      chat: Snapshot.Chat(
        id: algoThreadID,
        title: algoTitle,
        project: "proj-algo",
        active: false,
        updated: minsAgo(74),
        created: minsAgo(118),
        model: "gpt-6.2-sol",
        state: nil,
        branch: "perf/l2-factor-cache",
        unread: false,
        fork: false,
        queuedCount: 0,
        runningCommand: false,
        isArchived: false,
        pinned: false,
        sectionId: "sec-arch",
        sectionPosition: 0
      ),
      turns: algoTurns,
      settings: ChatSettings(mode: "plan", model: "gpt-6.2-sol", effort: "medium", speed: "default"),
      planSteps: ["turn-algo-1": algoPlanSteps, "turn-algo-3": algoPlanSteps],
      pendingReview: nil,
      queue: [],
      changes: [
        DemoChangeRecord(
          turnID: "turn-algo-2",
          itemID: "item-algo-chg1",
          status: "completed",
          files: [algoDiff]
        )
      ],
      goal: nil,
      memorySummary: Self.t(
        "量化回测基准：全市场 2,400+ 标的、128 因子，要求 1e-8 数值确定性。",
        "Quant backtest baseline: 2,400+ tickers, 128 factors, deterministic replay within 1e-8.",
        "量化回測基準：全市場 2,400+ 標的、128 因子，要求 1e-8 數值確定性。",
        "クオンツ検証基準：2,400+ 銘柄・128 ファクター、1e-8 以内の決定論的再現性を維持。"
      ),
      usageTokens: 62_400,
      usageWindow: 200_000,
      usageInput: 51_200,
      usageCached: 41_900,
      usageOutput: 11_200,
      usageReasoning: 3_180,
      usageTotal: 94_320,
      forkParentID: nil
    )

    // MARK: - 6. Conversation 4 (Archived Read-Only Thread in ArchiveSheet)

    let archivedThreadID = "demo-thread-archived"
    let archivedTitle = Self.t(
      "v0.2 局域网 TLS 证书固定方案复盘",
      "v0.2 LAN TLS Certificate Pinning Postmortem",
      "v0.2 區域網 TLS 憑證固定方案復盤",
      "v0.2 LAN TLS 証明書ピンニング設計の振り返り"
    )

    let archivedTurns: [ChatTurn] = [
      ChatTurn(
        id: "turn-arch-1",
        status: "completed",
        startedAt: minsAgo(60 * 28),
        items: [
          ChatItem(
            id: "item-arch-u1",
            role: "user",
            text: isZH
              ? "复盘一下 v0.2 局域网自签证书固定（Leaf SHA-256 Pinning）上线后遇到的核心问题与最终决策。"
              : "Summarize the key findings and final decisions from shipping v0.2 LAN self-signed TLS leaf SHA-256 certificate pinning."
          ),
          ChatItem(
            id: "item-arch-as1",
            role: "assistant",
            text: isZH
              ? """
              ### v0.2 局域网 TLS 证书固定复盘结论

              - **为什么选择叶证书 SHA-256 锁定**：无需让用户在 iOS 系统级安装信任根证书，扫码配对时一次性写入 64 位指纹至本机 Keychain，即可在 `URLSession` 回调中完成零信任校验。
              - **关键踩坑修复**：
                1. 多网卡 Mac（Wi-Fi + 有线 + Tailscale）会广播多个局域网地址，写请求前必须先以无认证 `HEAD /v1/state`（期望 `401`）探活再派发，避免重复提交。
                2. 强制关闭 HTTP 重定向（`NoRedirectDelegate`），防止同网段恶意代理劫持跳转。
              - **结论**：v0.3 在保留局域网直连优先的前提下，叠加了 P-256 + AES-256-GCM 端到端加密中继用于离网远程访问。

              > 提示：你可以在归档列表左滑或点击「取消归档」，将本会话恢复到首页继续对话。
              """
              : """
              ### v0.2 LAN TLS Certificate Pinning Postmortem

              - **Why Leaf SHA-256 Pinning**: Eliminates manual iOS root CA profile installation. Scanning the pairing QR embeds the 64-hex leaf fingerprint directly into Keychain for strict `SecTrust` validation.
              - **Key Fixes Shipped**:
                1. Multi-NIC hosts (Wi-Fi + Ethernet + Tailscale) advertise multiple LAN IPs; write mutations now probe with an unauthenticated `HEAD /v1/state` (expecting `401`) before dispatch to avoid duplicate side effects.
                2. Disabled HTTP redirects (`NoRedirectDelegate`) to prevent rogue LAN proxies from redirecting authenticated requests.
              - **Outcome**: v0.3 keeps LAN TLS 1.3 direct priority while layering P-256 + AES-256-GCM E2EE relay fallback for off-LAN access.

              > Tip: Tap "Unarchive" in the Archive sheet to restore this conversation back to the Home list.
              """
          ),
        ]
      )
    ]

    threads[archivedThreadID] = DemoThread(
      chat: Snapshot.Chat(
        id: archivedThreadID,
        title: archivedTitle,
        project: "proj-codex-mobile",
        active: false,
        updated: minsAgo(60 * 28),
        created: minsAgo(60 * 29),
        model: "gpt-6.2-sol",
        state: nil,
        branch: "v0.2-tls-pin",
        unread: false,
        fork: false,
        queuedCount: 0,
        runningCommand: false,
        isArchived: true,
        pinned: false,
        sectionId: nil,
        sectionPosition: nil
      ),
      turns: archivedTurns,
      settings: ChatSettings(mode: "default", model: "gpt-6.2-sol", effort: "medium", speed: "default"),
      planSteps: [:],
      pendingReview: nil,
      queue: [],
      changes: [],
      goal: nil,
      memorySummary: "",
      usageTokens: 14_800,
      usageWindow: 200_000,
      usageInput: 11_900,
      usageCached: 8_400,
      usageOutput: 2_900,
      usageReasoning: 740,
      usageTotal: 14_800,
      forkParentID: nil
    )

    threadOrder = [e2eeThreadID, renderThreadID, algoThreadID, archivedThreadID]

    // MARK: - 7. Background Terminals

    terminals = [
      DemoTerminalTask(
        id: "term-bench-01",
        threadID: e2eeThreadID,
        command: "go test -bench=BenchmarkRelayEncrypt -benchtime=30s ./internal/relay",
        version: "term-v1",
        cpu: 18.4,
        rss: 151_552
      )
    ]

    // MARK: - 8. Quotas & Cockpit Accounts (5h 72% remaining, 7d 84% remaining, Reset Credit, 2 Accounts)

    quotaAccounts = [
      DemoQuotaAccount(
        number: 1,
        id: "demo-acc-primary",
        label: "alex@modex.dev",
        workspace: Self.t("个人主账号", "Personal", "個人主帳號", "個人アカウント"),
        kind: "personal",
        plan: "promax",
        primaryUsedPercent: 28,          // 72% remaining!
        primaryWindowMins: 300,          // 5h
        primaryResetOffsetSec: 3 * 3600 + 42 * 60,
        secondaryUsedPercent: 16,        // 84% remaining!
        secondaryWindowMins: 10080,      // 7d
        secondaryResetOffsetSec: 4 * 86400 + 18 * 3600,
        resetCreditsCount: 2,
        resetCreditExpireDays: 12,
        switchHandle: "demo-switch-primary"
      ),
      DemoQuotaAccount(
        number: 2,
        id: "demo-acc-team",
        label: "team-ops@modex.dev",
        workspace: Self.t("研发工作区", "Engineering WS", "研發工作區", "開発ワークスペース"),
        kind: "workspace",
        plan: "team",
        primaryUsedPercent: 6,           // 94% remaining!
        primaryWindowMins: 300,          // 5h
        primaryResetOffsetSec: 4 * 3600 + 15 * 60,
        secondaryUsedPercent: 9,         // 91% remaining!
        secondaryWindowMins: 10080,      // 7d
        secondaryResetOffsetSec: 5 * 86400 + 11 * 3600,
        resetCreditsCount: 1,
        resetCreditExpireDays: 19,
        switchHandle: "demo-switch-team"
      ),
    ]
    activeAccountIndex = 0

    // MARK: - 9. Capability Boards (MCP, Skills, Plugins, Schedules, Memory, Hooks)

    mcpServers = [
      DemoMCPServer(
        id: "github-mcp",
        name: "github-mcp",
        detail: Self.t("代码仓库 PR、Issue 与 CI 状态检索服务", "GitHub PR, Issue & CI workflow inspection server", "程式碼倉庫 PR、Issue 與 CI 狀態檢索服務", "GitHub PR・Issue・CI ワークフロー参照サーバー"),
        configured: true,
        state: "connected",
        release: "1.8.2",
        version: "mcp-gh-v1",
        tools: [
          ("list_pull_requests", Self.t("列出仓库中打开的 Pull Request", "List open pull requests in a repository", "列出倉庫中開啟的 Pull Request", "オープン中の Pull Request を一覧表示"), [("repo", "string", true), ("state", "string", false)]),
          ("get_ci_checks", Self.t("查询指定提交的 GitHub Actions 检查状态", "Inspect GitHub Actions check runs for a commit", "查詢指定提交的 GitHub Actions 檢查狀態", "指定コミットの GitHub Actions 状態を取得"), [("repo", "string", true), ("ref", "string", true)]),
          ("create_review_comment", Self.t("在指定代码行添加评审意见", "Post an inline pull request review comment", "在指定程式碼行新增評審意見", "コード行にレビューコメントを投稿"), [("pr_number", "integer", true), ("body", "string", true)]),
        ]
      ),
      DemoMCPServer(
        id: "postgres-readonly",
        name: "postgres-readonly",
        detail: Self.t("只读 PostgreSQL Schema 与执行计划分析", "Read-only PostgreSQL schema and EXPLAIN plan analyzer", "唯讀 PostgreSQL Schema 與執行計畫分析", "読み取り専用 PostgreSQL スキーマ・実行計画解析"),
        configured: true,
        state: "connected",
        release: "0.9.4",
        version: "mcp-pg-v1",
        tools: [
          ("describe_table", Self.t("查询表结构、索引与外键约束", "Inspect table columns, indexes, and constraints", "查詢資料表結構、索引與外鍵約束", "テーブル構造・インデックス・制約を確認"), [("table", "string", true)]),
          ("explain_query", Self.t("运行 EXPLAIN (FORMAT JSON) 分析查询耗时", "Run EXPLAIN (FORMAT JSON) without mutating rows", "執行 EXPLAIN (FORMAT JSON) 分析查詢耗時", "EXPLAIN (FORMAT JSON) でクエリ計画を解析"), [("sql", "string", true)]),
        ]
      ),
      DemoMCPServer(
        id: "playwright-browser",
        name: "playwright-browser",
        detail: Self.t("无头浏览器页面截图与端到端回归验证", "Headless browser capture and E2E verification", "無頭瀏覽器頁面截圖與端到端回歸驗證", "ヘッドレスブラウザのスクリーンショットと E2E 検証"),
        configured: false,
        state: "disabled",
        release: "1.2.0",
        version: "mcp-pw-v1",
        tools: [
          ("navigate", Self.t("打开目标 URL 并等待网络空闲", "Open URL and wait for network idle", "開啟目標 URL 並等待網路空閒", "URL を開きネットワークアイドルまで待機"), [("url", "string", true)]),
          ("screenshot", Self.t("捕获当前视口或整页 PNG 截图", "Capture viewport or full-page PNG screenshot", "擷取目前視窗或整頁 PNG 截圖", "ビューポートまたは全画面の PNG を撮影"), [("full_page", "boolean", false)]),
        ]
      ),
    ]

    skills = [
      DemoSkillItem(
        id: "skill-code-review",
        name: "code-review",
        detail: Self.t("按安全边界、并发风险与性能退化三维清单深度评审当前 Git diff。", "Audit git diffs across security boundaries, concurrency races, and performance regressions.", "依安全邊界、併發風險與效能退化三維清單深度評審目前 Git diff。", "セキュリティ・並行競合・性能劣化の観点で Git diff を精査します。"),
        enabled: true,
        scope: "user",
        version: "sk-cr-v1"
      ),
      DemoSkillItem(
        id: "skill-swift-concurrency",
        name: "swift-concurrency-audit",
        detail: Self.t("检查 Swift 6 @MainActor 隔离、Sendable 边界与 Task 取消传播。", "Audit Swift 6 @MainActor isolation, Sendable boundaries, and structured cancellation.", "檢查 Swift 6 @MainActor 隔離、Sendable 邊界與 Task 取消傳播。", "Swift 6 の @MainActor 分離・Sendable 境界・キャンセル伝播を検査します。"),
        enabled: true,
        scope: "repo",
        version: "sk-sc-v1"
      ),
      DemoSkillItem(
        id: "skill-go-race",
        name: "go-race-hunter",
        detail: Self.t("针对 Go 网关定位锁顺序反转、Channel 泄漏与竞态条件。", "Pinpoint lock ordering inversions, goroutine leaks, and data races in Go services.", "針對 Go 閘道定位鎖順序反轉、Channel 洩漏與競態條件。", "Go ゲートウェイのロック逆転・ゴルーチンリーク・データ競合を検出します。"),
        enabled: true,
        scope: "user",
        version: "sk-gr-v1"
      ),
      DemoSkillItem(
        id: "skill-changelog",
        name: "release-changelog",
        detail: Self.t("从提交历史自动归纳中英文 Release Notes 与破坏性变更提示。", "Synthesize bilingual release notes and breaking-change callouts from git history.", "從提交歷史自動歸納中英文 Release Notes 與破壞性變更提示。", "Git 履歴から多言語リリースノートと破壊的変更を自動生成します。"),
        enabled: false,
        scope: "system",
        version: nil
      ),
    ]

    plugins = [
      DemoPluginItem(
        id: "codex-git-guard",
        name: "Codex Git Guard",
        detail: Self.t("在执行破坏性 Git 命令前自动做分支保护、敏感密钥扫描与提交钩子核验。", "Guards destructive git operations with branch protection and secret scanning.", "在執行破壞性 Git 命令前自動做分支保護、敏感金鑰掃描與提交鉤子核驗。", "破壊的 Git 操作前にブランチ保護とシークレット検査を自動実行します。"),
        installed: true,
        enabled: true,
        market: "official",
        release: "1.4.0",
        developer: "Codex Labs",
        category: "Security",
        version: "plg-gg-v1"
      ),
      DemoPluginItem(
        id: "codex-otel-tracer",
        name: "OpenTelemetry Tracer",
        detail: Self.t("为本地 Codex 工具调用与子进程耗时输出结构化 Span 追踪。", "Exports local structured trace spans for Codex tool calls and shell latency.", "為本機 Codex 工具呼叫與子程序耗時輸出結構化 Span 追蹤。", "Codex ツール呼び出しとシェル遅延の構造化トレースを出力します。"),
        installed: true,
        enabled: false,
        market: "official",
        release: "0.8.5",
        developer: "Codex Community",
        category: "Observability",
        version: "plg-ot-v1"
      ),
      DemoPluginItem(
        id: "codex-sql-inspector",
        name: "SQL Plan Inspector",
        detail: Self.t("自动解析 SQL 迁移脚本并预警全表扫描与锁表风险。", "Analyzes SQL migration scripts for full-table scans and DDL lock hazards.", "自動解析 SQL 遷移腳本並預警全表掃描與鎖表風險。", "SQL マイグレーションの全表スキャンと DDL ロックリスクを自動警告します。"),
        installed: false,
        enabled: false,
        market: "official",
        release: "1.1.2",
        developer: "DataForge",
        category: "Database",
        version: "plg-sql-v1"
      ),
      DemoPluginItem(
        id: "codex-openapi-sync",
        name: "OpenAPI Schema Sync",
        detail: Self.t("监控后端路由变更并同步生成 Swift / Kotlin 强类型契约。", "Watches API route diffs and regenerates strongly-typed Swift & Kotlin models.", "監控後端路由變更並同步產生 Swift / Kotlin 強型別契約。", "API ルート差分を監視し Swift / Kotlin の型定義を同期生成します。"),
        installed: false,
        enabled: false,
        market: "official",
        release: "2.0.1",
        developer: "SchemaKit",
        category: "Codegen",
        version: "plg-oas-v1"
      ),
    ]

    schedules = [
      DemoScheduleItem(
        id: "sched-dep-audit",
        name: Self.t("每日依赖安全巡检", "Daily Dependency Security Audit", "每日相依安全巡檢", "日次依存パッケージ監査"),
        prompt: Self.t(
          "运行 `govulncheck ./...` 与 SwiftPM 依赖核对，若发现高危 CVE 则汇总修复建议。",
          "Run `govulncheck ./...` and check dependency advisories; summarize actionable upgrades for any high-severity CVE.",
          "執行 `govulncheck ./...` 與 SwiftPM 相依核對，若發現高危 CVE 則彙整修復建議。",
          "`govulncheck ./...` と依存パッケージ監査を実行し、重大な CVE があれば修正案を要約してください。"
        ),
        threadID: e2eeThreadID,
        active: true,
        muted: false,
        timing: ScheduleDraft(name: Self.t("每日依赖安全巡检", "Daily Dependency Security Audit", "每日相依安全巡檢", "日次依存パッケージ監査"), frequency: "weekdays", hour: 9, minute: 30, weekday: 1, interval: 1),
        version: "sch-1"
      ),
      DemoScheduleItem(
        id: "sched-release-draft",
        name: Self.t("周五变更日志草稿", "Friday Release Notes Draft", "週五變更日誌草稿", "金曜リリースノート下書き"),
        prompt: Self.t(
          "汇总本周合并到 main 的全部提交，按 iOS / Android / Host 分类起草双语发布日志。",
          "Collect all commits merged into main this week and draft release notes grouped by iOS, Android, and Host.",
          "彙整本週合併到 main 的全部提交，依 iOS / Android / Host 分類起草雙語發布日誌。",
          "今週 main にマージされたコミットを iOS / Android / Host 別に整理しリリースノートを下書きしてください。"
        ),
        threadID: renderThreadID,
        active: false,
        muted: true,
        timing: ScheduleDraft(name: Self.t("周五变更日志草稿", "Friday Release Notes Draft", "週五變更日誌草稿", "金曜リリースノート下書き"), frequency: "weekly", hour: 17, minute: 0, weekday: 5, interval: 1),
        version: "sch-2"
      ),
    ]

    memoryState = DemoMemoryState(feature: true, use: true, generate: true, count: 27, version: "mem-v1")

    hooks = [
      DemoHookItem(
        id: "hook-pre-commit-lint",
        name: "pre-commit-lint",
        detail: Self.t("在 git commit 前自动检查 SwiftFormat、gofmt 与敏感密钥正则规则。", "Runs formatting checks and secret regex guards before git commit.", "在 git commit 前自動檢查 SwiftFormat、gofmt 與敏感金鑰正則規則。", "git commit 前にフォーマット検証とシークレット検査を自動実行します。"),
        enabled: true,
        events: ["PreToolUse", "Bash(git commit*)"]
      ),
      DemoHookItem(
        id: "hook-post-edit-gofmt",
        name: "post-edit-gofmt",
        detail: Self.t("写入 .go 文件后自动执行 `gofmt -w` 并校验包内静态编译。", "Automatically runs `gofmt -w` after writing any `.go` file.", "寫入 .go 檔案後自動執行 `gofmt -w` 並校驗套件內靜態編譯。", "`.go` ファイル保存後に自動で `gofmt -w` を適用します。"),
        enabled: true,
        events: ["PostToolUse", "Write(*.go)"]
      ),
      DemoHookItem(
        id: "hook-session-audit",
        name: "session-audit-log",
        detail: Self.t("会话结束时将命令执行摘要与耗时落盘至 `~/.codex/audit.jsonl`。", "Appends command execution metrics to `~/.codex/audit.jsonl` on session end.", "會話結束時將命令執行摘要與耗時寫入 `~/.codex/audit.jsonl`。", "セッション終了時にコマンド実行サマリーを `~/.codex/audit.jsonl` へ記録します。"),
        enabled: false,
        events: ["SessionEnd"]
      ),
    ]

    // MARK: - 10. Push Settings & External Push Channels

    pushSettings = ModexPushSettings(
      enabled: true,
      notifyCompleted: true,
      notifyApproval: true,
      notifyQuestion: true,
      notifyError: true,
      desktopActiveMute: true,
      desktopIdleSeconds: 60,
      desktopActiveMuteApprovals: false,
      desktopApprovalDelaySeconds: 30,
      desktopPresenceSupported: true,
      desktopForegroundSupported: true,
      muteAppPushWhenExternalActive: false,
      quietHoursEnabled: true,
      quietHoursStart: "23:00",
      quietHoursEnd: "08:00",
      quietHoursAllow: "high_risk_only",
      quietHoursTZ: TimeZone.current.identifier
    )

    pushChannels = [
      DemoPushChannelRecord(
        id: "demo-ch-bark",
        type: "bark",
        name: Self.t("Bark · iPhone 随身推送", "Bark · iPhone Direct", "Bark · iPhone 隨身推播", "Bark · iPhone 通知"),
        enabled: true,
        source: "store",
        lang: "",
        events: ["approval", "question", "completed", "error"],
        urlMasked: "https://api.day.app/demo••••9f2a",
        hasURL: true,
        hasSecret: false,
        hasBotToken: false,
        chatID: "",
        hasEncryptionKey: true,
        group: "Modex",
        iconURL: "",
        autoRecall: true,
        clickMode: "app",
        webBaseURL: ""
      ),
      DemoPushChannelRecord(
        id: "demo-ch-tg",
        type: "telegram",
        name: Self.t("Telegram · 研发告警机器人", "Telegram · Dev Alerts Bot", "Telegram · 研發告警機器人", "Telegram · 開発アラート Bot"),
        enabled: false,
        source: "store",
        lang: "en",
        events: ["approval", "error"],
        urlMasked: "",
        hasURL: false,
        hasSecret: false,
        hasBotToken: true,
        chatID: "-100208419283",
        hasEncryptionKey: false,
        group: "",
        iconURL: "",
        autoRecall: false,
        clickMode: "auto",
        webBaseURL: ""
      ),
    ]

    voiceState = DemoVoiceState(
      configured: true,
      ready: true,
      baseUrl: "http://127.0.0.1:8000/v1",
      model: "FunAudioLLM/SenseVoiceSmall",
      language: "",
      prompt: "Modex, Codex, SwiftUI, E2EE, KaTeX, Mermaid",
      trailingPunctuation: false,
      hasApiKey: false,
      maskedApiKey: "",
      displayName: "Local SenseVoice",
      currentRealtimeVoice: "marin"
    )
  }

  // MARK: - Rich Showcase Markdown & Linked Document Bodies

  private static let renderShowcaseMarkdownZH = """
    下面整理了移动端零网络离线渲染管线的核心数学模型、流水线时序图、三端关键实现及基准对照。

    ### 1. 阻尼弹簧与帧预算公式

    消息展开与卡片弹性反馈使用闭式欠阻尼谐振子（$\\zeta \\in (0, 1)$，自然角频率 $\\omega_n = \\sqrt{k/m}$），复杂度严格 $O(1)$：

    $$
    x(t) = e^{-\\zeta \\omega_n t} \\left( x_0 \\cos(\\omega_d t) + \\frac{v_0 + \\zeta \\omega_n x_0}{\\omega_d} \\sin(\\omega_d t) \\right), \\quad \\omega_d = \\omega_n \\sqrt{1 - \\zeta^2}
    $$

    为保证 60fps 滚动不掉帧（单帧上限 $\\Delta t \\le 16.67\\text{ ms}$），期望单帧渲染耗时满足：

    $$
    T_{\\text{frame}} = T_{\\text{parse}} + (1 - p_{\\text{hit}}) \\cdot T_{\\text{katex}} + T_{\\text{composite}} \\le 16.67\\text{ ms}
    $$

    ### 2. 增量流式渲染时序图（可切换图表 / 代码并缩放）

    ```mermaid
    sequenceDiagram
        participant C as Mobile Client
        participant P as Markdown Parser
        participant K as Local KaTeX / Mermaid
        participant R as Virtualized List
        C->>P: Stream Delta (VSync 20Hz)
        P->>P: Incremental AST & Cache Lookup
        alt Cache Hit (p = 0.94)
            P-->>R: Reuse Cached Glyph / SVG
        else Cache Miss
            P->>K: Offline Bundle Render (0 Network)
            K-->>R: Snapshot + Height Metric
        end
    ```

    ### 3. 三端核心代码片段

    **Swift · VSync 20Hz 流式合批**
    ```swift
    func enqueueDelta(turnId: String, item: ChatItem) {
      pendingDeltas.append((turnId, item))
      let now = CACurrentMediaTime()
      if !isFrameLocked && (now - lastApplyAt) >= 0.05 {
        flushLocked(now: now)
      }
    }
    ```

    **Go · 网关 SSE 增量分发**
    ```go
    func (b *Broadcaster) EmitDelta(threadID string, frame EventFrame) {
        b.mu.RLock()
        defer b.mu.RUnlock()
        for ch := range b.subs[threadID] {
            select { case ch <- frame: default: }
        }
    }
    ```

    **Kotlin · Compose 稳定键虚拟化**
    ```kotlin
    LazyColumn(state = listState) {
        items(items = rows, key = { it.id }, contentType = { it.kind }) { row ->
            TranscriptRowCard(row = row)
        }
    }
    ```

    ### 4. 三端渲染性能基准对照

    | 端侧 / 组件 | 冷启动渲染 P95 | 缓存命中率 | 离线资源体积 | 内存增量 |
    | :--- | :---: | :---: | :---: | :---: |
    | iOS SwiftUI + KaTeX | `11.4 ms` | `94.8%` | `2.1 MB` | `+18 MB` |
    | Android Compose + WebView | `13.2 ms` | `93.1%` | `2.1 MB` | `+24 MB` |
    | Host Go SSE Gateway | `0.8 ms` | `99.2%` | `0 MB` | `+9 MB` |

    ### 5. 离线能力上线检查清单

    - [x] KaTeX 离线字体与 `mhchem` 化学扩展零外网打包
    - [x] Mermaid 图表 / 源码一键切换与全屏双指缩放
    - [x] 等宽代码块横向滚动与多语言词法高亮
    - [ ] 后续补充 SVG 矢量图直接导出到系统相册

    完整压测样本与设备矩阵见 [RENDER_BENCHMARKS.md](docs/RENDER_BENCHMARKS.md)。
    """

  private static let renderShowcaseMarkdownEN = """
    Here is the zero-network mobile offline rendering pipeline specification covering closed-form spring math, streaming sequence flow, cross-platform snippets, benchmarks, and release gates.

    ### 1. Damped Spring & Frame-Budget Equations

    Expandable cards and scroll reveals evaluate an underdamped harmonic oscillator ($\\zeta \\in (0, 1)$, $\\omega_n = \\sqrt{k/m}$) in strict $O(1)$ closed form:

    $$
    x(t) = e^{-\\zeta \\omega_n t} \\left( x_0 \\cos(\\omega_d t) + \\frac{v_0 + \\zeta \\omega_n x_0}{\\omega_d} \\sin(\\omega_d t) \\right), \\quad \\omega_d = \\omega_n \\sqrt{1 - \\zeta^2}
    $$

    To stay smoothly within a 60fps frame budget ($\\Delta t \\le 16.67\\text{ ms}$), expected per-frame rendering time satisfies:

    $$
    T_{\\text{frame}} = T_{\\text{parse}} + (1 - p_{\\text{hit}}) \\cdot T_{\\text{katex}} + T_{\\text{composite}} \\le 16.67\\text{ ms}
    $$

    ### 2. Incremental Streaming Pipeline (Toggle Diagram / Code & Pinch-Zoom)

    ```mermaid
    sequenceDiagram
        participant C as Mobile Client
        participant P as Markdown Parser
        participant K as Local KaTeX / Mermaid
        participant R as Virtualized List
        C->>P: Stream Delta (VSync 20Hz)
        P->>P: Incremental AST & Cache Lookup
        alt Cache Hit (p = 0.94)
            P-->>R: Reuse Cached Glyph / SVG
        else Cache Miss
            P->>K: Offline Bundle Render (0 Network)
            K-->>R: Snapshot + Height Metric
        end
    ```

    ### 3. Cross-Platform Key Primitives

    **Swift · 20Hz VSync Delta Coalescer**
    ```swift
    func enqueueDelta(turnId: String, item: ChatItem) {
      pendingDeltas.append((turnId, item))
      let now = CACurrentMediaTime()
      if !isFrameLocked && (now - lastApplyAt) >= 0.05 {
        flushLocked(now: now)
      }
    }
    ```

    **Go · Gateway Non-Blocking SSE Fan-Out**
    ```go
    func (b *Broadcaster) EmitDelta(threadID string, frame EventFrame) {
        b.mu.RLock()
        defer b.mu.RUnlock()
        for ch := range b.subs[threadID] {
            select { case ch <- frame: default: }
        }
    }
    ```

    **Kotlin · Compose Stable-Key Virtualization**
    ```kotlin
    LazyColumn(state = listState) {
        items(items = rows, key = { it.id }, contentType = { it.kind }) { row ->
            TranscriptRowCard(row = row)
        }
    }
    ```

    ### 4. Cross-Platform Rendering Benchmarks

    | Runtime / Component | Cold Render P95 | Cache Hit Rate | Offline Bundle | Memory Delta |
    | :--- | :---: | :---: | :---: | :---: |
    | iOS SwiftUI + KaTeX | `11.4 ms` | `94.8%` | `2.1 MB` | `+18 MB` |
    | Android Compose + WebView | `13.2 ms` | `93.1%` | `2.1 MB` | `+24 MB` |
    | Host Go SSE Gateway | `0.8 ms` | `99.2%` | `0 MB` | `+9 MB` |

    ### 5. Offline Release Checklist

    - [x] Bundle KaTeX webfonts & `mhchem` locally with zero CDN requests
    - [x] Interactive Mermaid diagram/source toggle with fullscreen pinch-zoom
    - [x] Multi-language syntax highlighting with horizontal scroll isolation
    - [ ] Add direct SVG-to-Photos export in upcoming release

    Full device telemetry and trace logs are archived in [RENDER_BENCHMARKS.md](docs/RENDER_BENCHMARKS.md).
    """

  private static let architectureDocZH = """
    # Modex E2EE 断线重连与心跳状态机设计 (`ARCHITECTURE.md`)

    ## 1. 设计目标
    - 同局域网优先走 **TLS 1.3 + 叶证书 SHA-256 锁定** 直连。
    - 离开局域网或 Wi-Fi/5G 切换时，自动无缝回退至 **P-256 ECDH + HKDF-SHA256 + AES-256-GCM** 零知识中继。
    - 任何半开连接在 `<= 15s` 内完成检测并恢复，不丢事件、不串包。

    ## 2. 状态流转

    ```mermaid
    stateDiagram-v2
        [*] --> Disconnected
        Disconnected --> Handshaking: Start / Network Reachable
        Handshaking --> Connected: Epoch Verified + Pong OK
        Handshaking --> Backoff: TLS or Relay Error
        Connected --> Backoff: 3 Missed Pings / Write EOF
        Backoff --> Handshaking: Jittered Timer Fired
    ```

    ## 3. 核心不变量
    1. 每次重连单调递增 `epoch`，旧连接回包与流帧全部丢弃。
    2. 退避间隔 $d_k = \\min(0.5 \\cdot 2^k, 30\\text{s}) \\times U(0.8, 1.2)$。
    3. 所有状态切换均在 `RelaySession.mu` 保护下完成，通过 `go test -race ./...` 零竞态验证。
    """

  private static let architectureDocEN = """
    # Modex E2EE Reconnect & Heartbeat Architecture (`ARCHITECTURE.md`)

    ## 1. Goals
    - Prefer **LAN TLS 1.3 with SHA-256 leaf pinning** whenever the desktop gateway is reachable on LAN.
    - Seamlessly fall back to **P-256 ECDH + HKDF-SHA256 + AES-256-GCM** zero-knowledge relay across Wi-Fi / 5G handoffs.
    - Detect half-open sockets within `<= 15s` and recover with zero stale-epoch contamination.

    ## 2. State Machine

    ```mermaid
    stateDiagram-v2
        [*] --> Disconnected
        Disconnected --> Handshaking: Start / Network Reachable
        Handshaking --> Connected: Epoch Verified + Pong OK
        Handshaking --> Backoff: TLS or Relay Error
        Connected --> Backoff: 3 Missed Pings / Write EOF
        Backoff --> Handshaking: Jittered Timer Fired
    ```

    ## 3. Core Invariants
    1. Every reconnect monotonically increments `epoch`; stale socket pongs and stream frames are dropped immediately.
    2. Backoff interval $d_k = \\min(0.5 \\cdot 2^k, 30\\text{s}) \\times U(0.8, 1.2)$.
    3. All transitions execute under `RelaySession.mu` and pass `go test -race ./...` cleanly.
    """

  private static let renderBenchmarksDocZH = """
    # 离线渲染管线压测报告 (`RENDER_BENCHMARKS.md`)

    ## 测试矩阵
    - **iPhone 18 Pro (iOS 27.2)**：连续流式输出 12,000 字符（含 8 组 KaTeX 公式、2 张 Mermaid 图、6 段代码块），平均帧率 **59.8 fps**，P95 单帧耗时 **11.4 ms**。
    - **Pixel 8 (Android 14 / API 34)**：相同语料下平均帧率 **59.1 fps**，P95 单帧耗时 **13.2 ms**。

    ## 优化结论
    1. 20Hz VSync 帧围栏合批把 SwiftUI/Compose 重绘次数减少 **78%**。
    2. 预热离线 KaTeX WebView 与高度度量缓存后，回滑历史长会话零跳动。
    """

  private static let renderBenchmarksDocEN = """
    # Offline Rendering Pipeline Benchmarks (`RENDER_BENCHMARKS.md`)

    ## Device Matrix
    - **iPhone 18 Pro (iOS 27.2)**: 12,000-char live stream (8 KaTeX blocks, 2 Mermaid diagrams, 6 syntax-highlighted blocks) sustained **59.8 fps**, P95 frame time **11.4 ms**.
    - **Pixel 8 (Android 14 / API 34)**: Identical payload sustained **59.1 fps**, P95 frame time **13.2 ms**.

    ## Key Takeaways
    1. 20Hz VSync frame-fenced delta coalescing reduces SwiftUI/Compose layout passes by **78%**.
    2. Pre-warmed local KaTeX & height metric caching eliminates scroll jitter when revisiting long transcripts.
    """

  private static let sampleSessionGo = """
    package relay

    import (
        "math"
        "math/rand/v2"
        "sync"
        "time"
    )

    type SessionState uint8

    const (
        stateDisconnected SessionState = iota
        stateHandshaking
        stateConnected
        stateBackoff
    )

    type RelaySession struct {
        mu          sync.Mutex
        state       SessionState
        epoch       uint64
        lastAckSeq  uint64
        missedPings int
        lastPong    time.Time
    }

    func (s *RelaySession) nextBackoff(attempt int) time.Duration {
        base := float64(500*time.Millisecond) * math.Pow(2, float64(min(attempt, 6)))
        capped := math.Min(base, float64(30*time.Second))
        jitter := 0.8 + rand.Float64()*0.4
        return time.Duration(capped * jitter)
    }

    func (s *RelaySession) handlePong(epoch uint64, seq uint64) bool {
        s.mu.Lock()
        defer s.mu.Unlock()
        if epoch != s.epoch || seq < s.lastAckSeq {
            return false
        }
        s.lastAckSeq = seq
        s.missedPings = 0
        s.lastPong = time.Now()
        return true
    }
    """

  private static let sampleE2EESwift = """
    import CryptoKit
    import Foundation

    /// Zero-knowledge P-256 ECDH + HKDF-SHA256 + AES-256-GCM transport helper.
    enum ModexE2EEDemoExcerpt {
      static func frameAAD(deviceID: String, direction: String) -> Data {
        Data("modex-e2ee-v1|\\(deviceID)|\\(direction)".utf8)
      }
    }
    """

  private static let sampleTieredSlabPy = """
    import numpy as np
    from pathlib import Path

    class TieredFactorCache:
        def __init__(self, store: Path, l1_entry_cap: int = 16 * 1024 * 1024):
            self.store = store
            self.l1_entry_cap = l1_entry_cap

        def get_window(self, key: str, start: int, end: int) -> np.ndarray:
            slab = self._open_mmap_slab(key)
            view = slab[start:end]
            view.setflags(write=False)
            return view
    """
}
