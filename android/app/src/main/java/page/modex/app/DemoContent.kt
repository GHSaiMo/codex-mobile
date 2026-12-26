package page.modex.app

import java.time.LocalDate
import kotlinx.serialization.json.JsonArray

internal const val DEMO_THREAD_E2EE = "demo-thread-e2ee"
internal const val DEMO_THREAD_RENDER = "demo-thread-render"
internal const val DEMO_THREAD_ALGO = "demo-thread-algo"
internal const val DEMO_THREAD_ARCHIVED = "demo-thread-archived"

internal const val DEMO_PROJECT_CODEX = "proj-codex-mobile"
internal const val DEMO_PROJECT_RENDERER = "proj-nanoscale"
internal const val DEMO_PROJECT_ALGO = "proj-algo"

internal const val DEMO_SECTION_CORE = "sec-core-dev"
internal const val DEMO_SECTION_RESEARCH = "sec-research"

internal fun demoText(
    zh: String,
    en: String,
    zhHant: String = zh,
    ja: String = en,
): String =
    when (L10n.currentLang) {
        L10n.AppLang.ZH -> zh
        L10n.AppLang.ZH_HANT -> zhHant
        L10n.AppLang.JA -> ja
        L10n.AppLang.EN,
        L10n.AppLang.SYSTEM -> en
    }

internal data class DemoProjectState(
    val id: String,
    var name: String,
    val path: String,
    val branch: String,
)

internal data class DemoSectionState(
    val id: String,
    var name: String,
    val color: String?,
    val icon: String?,
)

internal data class DemoTurnState(
    val id: String,
    var status: String,
    val startedAt: Long,
    val items: MutableList<Obj>,
    var errorKind: String = "",
) {
    fun toObj(): Obj =
        fields(
            "id" to id,
            "status" to status,
            "startedAt" to startedAt,
            "items" to items.toList(),
            "errorKind" to errorKind.takeIf { it.isNotBlank() },
        )
}

internal data class DemoQueuedItem(
    val id: String,
    var text: String,
    var version: String,
    val editable: Boolean = true,
) {
    fun toObj(): Obj =
        fields(
            "id" to id,
            "text" to text,
            "version" to version,
            "editable" to editable,
        )
}

internal data class DemoThreadState(
    val id: String,
    var title: String,
    val projectId: String,
    val branch: String,
    var model: String,
    var effort: String,
    var mode: String = "default",
    val createdSec: Long,
    var updatedSec: Long,
    var pinned: Boolean = false,
    var sectionId: String? = null,
    var sectionPosition: Int? = null,
    var archived: Boolean = false,
    var unread: Boolean = false,
    var active: Boolean = false,
    var state: String = "",
    var runningCommand: Boolean = false,
    val forkParentId: String = "",
    val turns: MutableList<DemoTurnState> = mutableListOf(),
    val steps: MutableMap<String, List<Obj>> = mutableMapOf(),
    val reviews: MutableList<Obj> = mutableListOf(),
    val queue: MutableList<DemoQueuedItem> = mutableListOf(),
    var queueOrder: Int = 1,
    var usage: Obj = Empty,
    val changesByItem: MutableMap<String, List<Obj>> = mutableMapOf(),
    var goal: Obj? = null,
    var goalVersion: String = "demo-goal-v1",
) {
    fun summaryObj(): Obj =
        fields(
            "id" to id,
            "title" to title,
            "project" to projectId,
            "branch" to branch,
            "model" to model,
            "created" to createdSec,
            "updated" to updatedSec,
            "pinned" to pinned,
            "sectionId" to sectionId,
            "sectionPosition" to sectionPosition,
            "isArchived" to archived,
            "unread" to unread,
            "active" to active,
            "state" to state,
            "runningCommand" to runningCommand,
            "queuedCount" to queue.size,
            "fork" to forkParentId.isNotBlank(),
        )

    fun settingsObj(): Obj =
        fields(
            "model" to model,
            "effort" to effort,
            "mode" to mode,
        )
}

internal data class DemoAccountState(
    val id: String,
    val email: String,
    val plan: String,
    var primaryUsedPercent: Int,
    var primaryResetsAtSec: Long,
    var secondaryUsedPercent: Int,
    var secondaryResetsAtSec: Long,
    var resetsCount: Int,
    val resetExpiresAtSec: Long,
    val switchHandle: String,
    val workspace: String?,
    val kind: String,
) {
    fun limitsObj(nowSec: Long): Obj {
        val credits =
            if (resetsCount > 0) {
                List(resetsCount) { idx ->
                    fields(
                        "index" to idx,
                        "expiresAt" to (resetExpiresAtSec + idx * 86_400L * 7L),
                        "resetType" to "codexRateLimits",
                    )
                }
            } else emptyList()
        return fields(
            "email" to email,
            "plan" to plan,
            "status" to "available",
            "updated" to nowSec,
            "ordinaryAllowed" to "true",
            "spendLimited" to false,
            "resets" to resetsCount,
            "resetCredits" to credits,
            "primary" to
                fields(
                    "usedPercent" to primaryUsedPercent,
                    "windowDurationMins" to 300L,
                    "resetsAt" to primaryResetsAtSec,
                ),
            "secondary" to
                fields(
                    "usedPercent" to secondaryUsedPercent,
                    "windowDurationMins" to 10080L,
                    "resetsAt" to secondaryResetsAtSec,
                ),
        )
    }
}

internal data class DemoSkillState(
    val id: String,
    val name: String,
    val detail: String,
    val scope: String,
    var enabled: Boolean,
    var version: String,
) {
    fun toObj(): Obj =
        fields(
            "id" to id,
            "name" to name,
            "detail" to detail,
            "skillScope" to scope,
            "enabled" to enabled,
            "version" to version,
        )
}

internal data class DemoMcpState(
    val id: String,
    val name: String,
    val detail: String,
    val release: String,
    var state: String,
    var configured: Boolean,
    val tools: List<Obj>,
    var version: String,
) {
    fun toObj(): Obj =
        fields(
            "id" to id,
            "name" to name,
            "detail" to detail,
            "enabled" to configured,
            "version" to version,
            "server" to
                fields(
                    "state" to state,
                    "release" to release,
                    "configured" to configured.toString(),
                    "tools" to tools,
                ),
        )
}

internal data class DemoPluginState(
    val id: String,
    val name: String,
    val detail: String,
    val market: String,
    val developer: String,
    val category: String,
    var installed: Boolean,
    var enabled: Boolean,
    var version: String,
) {
    fun toObj(): Obj =
        fields(
            "id" to id,
            "name" to name,
            "detail" to detail,
            "enabled" to enabled,
            "version" to version,
            "plugin" to
                fields(
                    "installed" to installed,
                    "toggle" to true,
                    "package" to true,
                    "market" to market,
                    "developer" to developer,
                    "category" to category,
                ),
        )
}

internal data class DemoScheduleState(
    val id: String, // 64-char hex for Schedules.kt validation
    var name: String,
    var prompt: String,
    val threadId: String,
    var active: Boolean,
    var muted: Boolean,
    var timing: Obj,
    var version: String, // 64-char hex for Schedules.kt validation
)

internal data class DemoTerminalState(
    val id: String,
    val threadId: String,
    val command: String,
    val cwd: String,
    val startedAt: Long,
    val output: String,
    val version: String,
) {
    fun toObj(): Obj =
        fields(
            "id" to id,
            "thread" to threadId,
            "command" to command,
            "cwd" to cwd,
            "startedAt" to startedAt,
            "output" to output,
            "version" to version,
        )
}

internal data class DemoSeedData(
    val projects: MutableList<DemoProjectState>,
    val sections: MutableList<DemoSectionState>,
    val threads: LinkedHashMap<String, DemoThreadState>,
    val documents: LinkedHashMap<String, String>,
    val accounts: MutableList<DemoAccountState>,
    val skills: MutableList<DemoSkillState>,
    val mcps: MutableList<DemoMcpState>,
    val plugins: MutableList<DemoPluginState>,
    val schedules: MutableList<DemoScheduleState>,
    val terminals: MutableList<DemoTerminalState>,
    val hooks: MutableList<Obj>,
    val channels: MutableList<Obj>,
)

internal object DemoContent {

    fun buildModels(): List<Obj> =
        listOf(
            fields(
                "id" to "gpt-6.3-astra",
                "name" to "GPT-6.3 Astra",
                "enabled" to true,
                "preferred" to "high",
                "images" to "true",
                "options" to listOf("low", "medium", "high", "xhigh", "persistent"),
                "speeds" to listOf("priority", "ultrafast"),
                "detail" to
                    demoText(
                        zh = "旗舰多模态编码与深度推理模型",
                        zhHant = "旗艦多模態編碼與深度推理模型",
                        en = "Flagship multimodal coding & deep reasoning model",
                        ja = "フラッグシップ マルチモーダル開発・推論モデル",
                    ),
            ),
            fields(
                "id" to "gpt-6.2-sol",
                "name" to "GPT-6.2 Sol",
                "enabled" to false,
                "preferred" to "medium",
                "images" to "true",
                "options" to listOf("low", "medium", "high"),
                "speeds" to listOf("priority"),
                "detail" to
                    demoText(
                        zh = "均衡高速工程开发模型",
                        zhHant = "均衡高速工程開發模型",
                        en = "Balanced high-throughput engineering model",
                        ja = "バランスの取れた高速エンジニアリングモデル",
                    ),
            ),
            fields(
                "id" to "gpt-6.2-mini",
                "name" to "GPT-6.2 Mini",
                "enabled" to false,
                "preferred" to "low",
                "images" to "true",
                "options" to listOf("minimal", "low", "medium"),
                "speeds" to listOf("priority", "ultrafast"),
                "detail" to
                    demoText(
                        zh = "轻量低延迟日常代码问答模型",
                        zhHant = "輕量低延遲日常程式碼問答模型",
                        en = "Lightweight low-latency daily coding model",
                        ja = "軽量・低遅延な日常コーディングモデル",
                    ),
            ),
        )

    fun buildUsageHistory(): Obj {
        val today = LocalDate.now()
        val pattern =
            longArrayOf(
                420_000,
                680_000,
                510_000,
                890_000,
                1_140_000,
                320_000,
                210_000,
                740_000,
                960_000,
                1_280_000,
                830_000,
                615_000,
                445_000,
                920_000,
                1_460_000,
                780_000,
                1_050_000,
                690_000,
                530_000,
                870_000,
                1_190_000,
                620_000,
                410_000,
                980_000,
                1_340_000,
                1_120_000,
                845_000,
                1_290_000,
                960_000,
                1_180_000,
            )
        val buckets =
            pattern.mapIndexed { idx, tokens ->
                val day = today.minusDays((pattern.size - 1 - idx).toLong())
                fields("startDate" to day.toString(), "tokens" to tokens)
            }
        val lifetime = 28_460_000L
        return fields(
            "summary" to
                fields(
                    "lifetimeTokens" to lifetime,
                    "peakDailyTokens" to 1_460_000L,
                    "currentStreakDays" to 12L,
                    "longestStreakDays" to 21L,
                    "longestRunningTurnSec" to 1_482L,
                ),
            "dailyUsageBuckets" to buckets,
        )
    }

    fun buildSeed(nowSec: Long = System.currentTimeMillis() / 1000L): DemoSeedData {
        val projects =
            mutableListOf(
                DemoProjectState(
                    id = DEMO_PROJECT_CODEX,
                    name = "codex-mobile",
                    path = "/Users/dev/Projects/codex-mobile",
                    branch = "feat/e2ee-heartbeat",
                ),
                DemoProjectState(
                    id = DEMO_PROJECT_RENDERER,
                    name = "nanoscale-renderer",
                    path = "/Users/dev/Projects/nanoscale-renderer",
                    branch = "perf/offline-katex",
                ),
                DemoProjectState(
                    id = DEMO_PROJECT_ALGO,
                    name = "algo-workbench",
                    path = "/Users/dev/Projects/algo-workbench",
                    branch = "feat/factor-cache",
                ),
            )

        val sections =
            mutableListOf(
                DemoSectionState(
                    id = PINNED_SECTION_ID,
                    name = demoText(zh = "置顶", zhHant = "置頂", en = "Pinned", ja = "ピン留め"),
                    color = "indigo",
                    icon = "pin",
                ),
                DemoSectionState(
                    id = DEMO_SECTION_CORE,
                    name = demoText(zh = "核心开发", zhHant = "核心開發", en = "Core Dev", ja = "コア開発"),
                    color = "blue",
                    icon = "code",
                ),
                DemoSectionState(
                    id = DEMO_SECTION_RESEARCH,
                    name =
                        demoText(zh = "渲染与算法", zhHant = "渲染與演算法", en = "Research", ja = "描画・検証"),
                    color = "teal",
                    icon = "science",
                ),
            )

        val documents = buildDocuments()
        val threads = LinkedHashMap<String, DemoThreadState>()
        threads[DEMO_THREAD_E2EE] = buildE2eeThread(nowSec)
        threads[DEMO_THREAD_RENDER] = buildRenderThread(nowSec)
        threads[DEMO_THREAD_ALGO] = buildAlgoThread(nowSec)
        threads[DEMO_THREAD_ARCHIVED] = buildArchivedThread(nowSec)

        val accounts =
            mutableListOf(
                DemoAccountState(
                    id = "demo-acc-primary",
                    email = "alex@modex.dev",
                    plan = "pro",
                    primaryUsedPercent = 28, // 72% remaining
                    primaryResetsAtSec = nowSec + 2L * 3600L + 18L * 60L,
                    secondaryUsedPercent = 16, // 84% remaining
                    secondaryResetsAtSec = nowSec + 4L * 86_400L + 12L * 3600L,
                    resetsCount = 1,
                    resetExpiresAtSec = nowSec + 5L * 86_400L,
                    switchHandle = "demo-switch-primary",
                    workspace = null,
                    kind = "personal",
                ),
                DemoAccountState(
                    id = "demo-acc-team",
                    email = "team-ops@modex.dev",
                    plan = "team",
                    primaryUsedPercent = 6, // 94% remaining
                    primaryResetsAtSec = nowSec + 4L * 3600L + 42L * 60L,
                    secondaryUsedPercent = 11, // 89% remaining
                    secondaryResetsAtSec = nowSec + 6L * 86_400L,
                    resetsCount = 2,
                    resetExpiresAtSec = nowSec + 14L * 86_400L,
                    switchHandle = "demo-switch-team",
                    workspace = "Modex Core",
                    kind = "workspace",
                ),
            )

        val skills =
            mutableListOf(
                DemoSkillState(
                    id = "skill-code-review",
                    name = "code-review",
                    detail =
                        demoText(
                            zh = "自动化审查 PR 差异、锁顺序、边界条件与回归测试覆盖。",
                            zhHant = "自動化審查 PR 差異、鎖順序、邊界條件與回歸測試覆蓋。",
                            en = "Audit diffs for lock ordering, edge cases, and regression coverage.",
                            ja = "PR 差分のロック順序・境界条件・回帰テストを自動監査します。",
                        ),
                    scope = "repo",
                    enabled = true,
                    version = "v1",
                ),
                DemoSkillState(
                    id = "skill-go-race",
                    name = "go-race-audit",
                    detail =
                        demoText(
                            zh = "运行 Go 竞态检测器并分析 goroutine 生命周期与 channel 泄漏。",
                            zhHant = "執行 Go 競爭偵測器並分析 goroutine 生命週期與 channel 洩漏。",
                            en = "Run Go race detector and audit goroutine & channel lifecycles.",
                            ja = "Go の競合検出と goroutine / channel リーク解析を実行します。",
                        ),
                    scope = "user",
                    enabled = true,
                    version = "v1",
                ),
                DemoSkillState(
                    id = "skill-perf-bench",
                    name = "render-bench",
                    detail =
                        demoText(
                            zh = "收集 Compose 帧耗时、KaTeX 缓存命中率与内存峰值基线。",
                            zhHant = "收集 Compose 幀耗時、KaTeX 快取命中率與記憶體峰值基線。",
                            en = "Capture frame timings, KaTeX cache hit ratio, and heap baselines.",
                            ja = "フレーム所要時間・KaTeX キャッシュ命中率・メモリ基準を計測します。",
                        ),
                    scope = "repo",
                    enabled = true,
                    version = "v1",
                ),
                DemoSkillState(
                    id = "skill-release-notes",
                    name = "release-checklist",
                    detail =
                        demoText(
                            zh = "按提交历史整理双端变更日志并校验本地化键完整性。",
                            zhHant = "依提交歷史整理雙端變更日誌並校驗本地化鍵完整性。",
                            en = "Compile changelogs from git history and validate localization keys.",
                            ja = "コミット履歴からリリースノートを作成し多言語キーを検証します。",
                        ),
                    scope = "system",
                    enabled = false,
                    version = "v1",
                ),
            )

        val mcps =
            mutableListOf(
                DemoMcpState(
                    id = "mcp-github",
                    name = "github-mcp",
                    detail =
                        demoText(
                            zh = "读取 PR 评审意见、CI 工作流状态与 Issue 关联上下文。",
                            zhHant = "讀取 PR 評審意見、CI 工作流狀態與 Issue 關聯上下文。",
                            en = "Inspect pull requests, CI checks, and linked repository issues.",
                            ja = "PR レビュー・CI 状態・関連 Issue を参照します。",
                        ),
                    release = "v1.12.0",
                    state = "connected",
                    configured = true,
                    tools =
                        listOf(
                            fields(
                                "name" to "get_pull_request",
                                "description" to "Fetch PR metadata and diff stats",
                                "parameters" to
                                    listOf(
                                        fields("name" to "number", "type" to "integer", "required" to true)
                                    ),
                            ),
                            fields(
                                "name" to "list_check_runs",
                                "description" to "List GitHub Actions check runs for a ref",
                                "parameters" to
                                    listOf(
                                        fields("name" to "ref", "type" to "string", "required" to true)
                                    ),
                            ),
                            fields(
                                "name" to "search_issues",
                                "description" to "Search repository issues and milestones",
                                "parameters" to
                                    listOf(
                                        fields("name" to "query", "type" to "string", "required" to true)
                                    ),
                            ),
                        ),
                    version = "v1",
                ),
                DemoMcpState(
                    id = "mcp-postgres",
                    name = "postgres-readonly",
                    detail =
                        demoText(
                            zh = "只读查询回测元数据与 EXPLAIN ANALYZE 执行计划。",
                            zhHant = "唯讀查詢回測中繼資料與 EXPLAIN ANALYZE 執行計畫。",
                            en = "Read-only SQL metadata inspection and EXPLAIN ANALYZE queries.",
                            ja = "バックテスト統計と EXPLAIN ANALYZE の読み取り専用照会。",
                        ),
                    release = "v0.9.4",
                    state = "connected",
                    configured = true,
                    tools =
                        listOf(
                            fields(
                                "name" to "explain_query",
                                "description" to "Run EXPLAIN (ANALYZE, BUFFERS) safely",
                                "parameters" to
                                    listOf(
                                        fields("name" to "sql", "type" to "string", "required" to true)
                                    ),
                            ),
                            fields(
                                "name" to "describe_table",
                                "description" to "Inspect table schema and indexes",
                                "parameters" to
                                    listOf(
                                        fields("name" to "table", "type" to "string", "required" to true)
                                    ),
                            ),
                        ),
                    version = "v1",
                ),
                DemoMcpState(
                    id = "mcp-linear",
                    name = "linear-issues",
                    detail =
                        demoText(
                            zh = "同步迭代任务卡片与缺陷追踪状态。",
                            zhHant = "同步迭代任務卡片與缺陷追蹤狀態。",
                            en = "Sync sprint tickets and issue tracking state.",
                            ja = "スプリント課題とバグ追跡を同期します。",
                        ),
                    release = "v1.4.1",
                    state = "notStarted",
                    configured = false,
                    tools = emptyList(),
                    version = "v1",
                ),
            )

        val plugins =
            mutableListOf(
                DemoPluginState(
                    id = "plugin-go-diagnostics",
                    name = "Go Diagnostics",
                    detail =
                        demoText(
                            zh = "为 Codex 提供 gopls 类型诊断、符号跳转与竞态摘要。",
                            zhHant = "為 Codex 提供 gopls 型別診斷、符號跳轉與競爭摘要。",
                            en = "Provides gopls type diagnostics, symbol lookup, and race summaries.",
                            ja = "gopls 型診断・シンボル検索・競合要約を提供します。",
                        ),
                    market = "Codex Official",
                    developer = "Modex Labs",
                    category = "Language",
                    installed = true,
                    enabled = true,
                    version = "v1",
                ),
                DemoPluginState(
                    id = "plugin-kotlin-lint",
                    name = "Compose Perf Inspector",
                    detail =
                        demoText(
                            zh = "分析 Jetpack Compose 重组热点与稳定性报告。",
                            zhHant = "分析 Jetpack Compose 重組熱點與穩定性報告。",
                            en = "Analyze Jetpack Compose recomposition hotspots and stability reports.",
                            ja = "Jetpack Compose の再合成ホットスポットを解析します。",
                        ),
                    market = "Codex Official",
                    developer = "Modex Labs",
                    category = "Mobile",
                    installed = true,
                    enabled = true,
                    version = "v1",
                ),
                DemoPluginState(
                    id = "plugin-parquet-viewer",
                    name = "Parquet Schema Explorer",
                    detail =
                        demoText(
                            zh = "快速检查量化因子 Parquet 分块压缩率与列分布。",
                            zhHant = "快速檢查量化因子 Parquet 分塊壓縮率與欄位分布。",
                            en = "Inspect Parquet row-group compression and factor column histograms.",
                            ja = "Parquet 行グループ圧縮率と列分布を解析します。",
                        ),
                    market = "Community",
                    developer = "QuantTools",
                    category = "Data",
                    installed = false,
                    enabled = false,
                    version = "v1",
                ),
            )

        val schedules =
            mutableListOf(
                DemoScheduleState(
                    id = "1".repeat(64),
                    name =
                        demoText(
                            zh = "工作日 CI 失败自动巡检",
                            zhHant = "工作日 CI 失敗自動巡檢",
                            en = "Weekday CI Failure Triage",
                            ja = "平日 CI 失敗の自動巡回",
                        ),
                    prompt =
                        demoText(
                            zh = "检查最近 24 小时失败的 GitHub Actions 任务，定位首个报错并总结修复建议。",
                            zhHant = "檢查最近 24 小時失敗的 GitHub Actions 任務，定位首個報錯並總結修復建議。",
                            en = "Inspect failed GitHub Actions jobs in the last 24h and summarize root causes.",
                            ja = "過去 24 時間の失敗した CI ジョブを確認し原因を要約してください。",
                        ),
                    threadId = DEMO_THREAD_E2EE,
                    active = true,
                    muted = false,
                    timing =
                        fields(
                            "frequency" to "weekdays",
                            "hour" to "9",
                            "minute" to "30",
                            "weekday" to "1",
                            "interval" to "1",
                        ),
                    version = "a".repeat(64),
                ),
                DemoScheduleState(
                    id = "2".repeat(64),
                    name =
                        demoText(
                            zh = "每周依赖安全审计",
                            zhHant = "每週依賴安全審計",
                            en = "Weekly Dependency Security Audit",
                            ja = "週次依存関係セキュリティ監査",
                        ),
                    prompt =
                        demoText(
                            zh = "扫描 Go 模块与 Android Gradle 依赖的安全公告，输出可升级清单。",
                            zhHant = "掃描 Go 模組與 Android Gradle 依賴的安全公告，輸出可升級清單。",
                            en = "Audit Go modules and Android Gradle dependencies for advisories.",
                            ja = "Go と Android Gradle 依存関係の脆弱性を点検してください。",
                        ),
                    threadId = DEMO_THREAD_ALGO,
                    active = false,
                    muted = true,
                    timing =
                        fields(
                            "frequency" to "weekly",
                            "hour" to "10",
                            "minute" to "0",
                            "weekday" to "1",
                            "interval" to "1",
                        ),
                    version = "b".repeat(64),
                ),
            )

        val terminals =
            mutableListOf(
                DemoTerminalState(
                    id = "term-demo-relay",
                    threadId = DEMO_THREAD_E2EE,
                    command = "go test -v ./host/relay/... -run TestHeartbeatWatchdog",
                    cwd = "/Users/dev/Projects/codex-mobile",
                    startedAt = nowSec - 95L,
                    output =
                        """
                        === RUN   TestHeartbeatWatchdog
                            session_test.go:118: ping #1 rtt=4.2ms state=connected
                            session_test.go:131: simulated relay drop -> state=backoff (attempt=1, jitter=412ms)
                            session_test.go:144: reconnected via E2EE relay -> state=connected
                        --- PASS: TestHeartbeatWatchdog (1.28s)
                        """.trimIndent(),
                    version = "term-v1",
                )
            )

        val hooks =
            mutableListOf(
                fields(
                    "id" to "hook-pre-commit",
                    "name" to "pre-commit-format",
                    "enabled" to true,
                    "detail" to
                        demoText(
                            zh = "提交前自动校验 Go/Kotlin 代码格式与导入排序",
                            zhHant = "提交前自動校驗 Go/Kotlin 程式碼格式與匯入排序",
                            en = "Verify Go and Kotlin formatting before git commit",
                            ja = "コミット前に Go/Kotlin の書式を自動検証",
                        ),
                    "options" to listOf("PreToolUse", "git.commit"),
                ),
                fields(
                    "id" to "hook-post-turn",
                    "name" to "post-turn-lint",
                    "enabled" to true,
                    "detail" to
                        demoText(
                            zh = "每轮文件修改结束后自动运行轻量静态检查",
                            zhHant = "每輪檔案修改結束後自動執行輕量靜態檢查",
                            en = "Run fast static lint after file edit turns complete",
                            ja = "ファイル編集ターン完了後に軽量静的検査を実行",
                        ),
                    "options" to listOf("PostTurn", "patch.applied"),
                ),
                fields(
                    "id" to "hook-audit-log",
                    "name" to "session-summary-archive",
                    "enabled" to false,
                    "detail" to
                        demoText(
                            zh = "会话结束时导出脱敏摘要至本地工作区日志",
                            zhHant = "會話結束時匯出脫敏摘要至本機工作區日誌",
                            en = "Export redacted turn summary to local workspace log",
                            ja = "セッション終了時にマスク済み要約を出力",
                        ),
                    "options" to listOf("SessionEnd"),
                ),
            )

        val channels =
            mutableListOf(
                fields(
                    "id" to "demo-ch-bark",
                    "type" to "bark",
                    "name" to
                        demoText(
                            zh = "Bark · 随身提醒",
                            zhHant = "Bark · 隨身提醒",
                            en = "Bark · Personal Device",
                            ja = "Bark · 個人端末",
                        ),
                    "enabled" to true,
                    "source" to "store",
                    "lang" to "",
                    "events" to listOf("approval", "question", "error"),
                    "url_masked" to "https://api.day.app/demo****key",
                    "has_url" to true,
                    "has_secret" to false,
                    "has_bot_token" to false,
                    "chat_id" to "",
                    "has_encryption_key" to true,
                    "group" to "Modex",
                    "icon_url" to "",
                    "auto_recall" to true,
                    "click_mode" to "app",
                    "web_base_url" to "",
                ),
                fields(
                    "id" to "demo-ch-feishu",
                    "type" to "feishu",
                    "name" to
                        demoText(
                            zh = "飞书 · 研发告警群",
                            zhHant = "飛書 · 研發告警群",
                            en = "Feishu · Engineering Alerts",
                            ja = "Feishu · 開発アラート",
                        ),
                    "enabled" to false,
                    "source" to "store",
                    "lang" to "",
                    "events" to listOf("completed", "error"),
                    "url_masked" to "https://open.feishu.cn/open-apis/bot/v2/hook/demo****",
                    "has_url" to true,
                    "has_secret" to true,
                    "has_bot_token" to false,
                    "chat_id" to "",
                    "has_encryption_key" to false,
                    "group" to "",
                    "icon_url" to "",
                    "auto_recall" to false,
                    "click_mode" to "auto",
                    "web_base_url" to "",
                ),
            )

        return DemoSeedData(
            projects = projects,
            sections = sections,
            threads = threads,
            documents = documents,
            accounts = accounts,
            skills = skills,
            mcps = mcps,
            plugins = plugins,
            schedules = schedules,
            terminals = terminals,
            hooks = hooks,
            channels = channels,
        )
    }

    private fun buildDocuments(): LinkedHashMap<String, String> =
        linkedMapOf(
            "ARCHITECTURE.md" to
                demoText(
                    zh =
                        """
                        # Modex E2EE 重连与心跳状态机架构

                        > 本文档描述 `host/relay/session.go` 在局域网 TLS 1.3 直连与端到端加密中继之间的故障恢复模型。

                        ## 1. 状态转换总览

                        | 状态 | 触发条件 | 动作 |
                        | :--- | :--- | :--- |
                        | `Connected` | 连续 2 次心跳超时（> 18s） | 取消旧流并转入 `Backoff` |
                        | `Backoff` | 满抖动指数退避 `min(30s, 500ms * 2^n)` | 优先探测局域网 TLS，不可达则切换 E2EE 中继 |
                        | `Revoked` | 网关返回 HTTP `401` | 立即终止退避，保留终端审计日志 |

                        ## 2. 并发与锁顺序约束

                        1. `session.mu` 仅保护状态字段与退避计数器，**禁止在持锁状态下执行网络 I/O**。
                        2. 每次心跳重置采用单调时钟 `time.Now()` 差值，避免系统校时导致误判超时。
                        3. 客户端和网关通过 32 字节设备密钥与单调帧序号防重放。
                        """.trimIndent(),
                    zhHant =
                        """
                        # Modex E2EE 重連與心跳狀態機架構

                        > 本文件描述 `host/relay/session.go` 在區域網路 TLS 1.3 直連與端對端加密中繼之間的故障恢復模型。

                        ## 1. 狀態轉換總覽

                        | 狀態 | 觸發條件 | 動作 |
                        | :--- | :--- | :--- |
                        | `Connected` | 連續 2 次心跳逾時（> 18s） | 取消舊串流並轉入 `Backoff` |
                        | `Backoff` | 全抖動指數退避 `min(30s, 500ms * 2^n)` | 優先探測區域網路 TLS，不可達則切換 E2EE 中繼 |
                        | `Revoked` | 閘道回傳 HTTP `401` | 立即終止退避並保留終端審計日誌 |
                        """.trimIndent(),
                    en =
                        """
                        # Modex E2EE Reconnect & Heartbeat State Machine

                        > Architecture specification for `host/relay/session.go` governing LAN TLS 1.3 and E2EE relay failover.

                        ## 1. State Transitions

                        | State | Trigger | Action |
                        | :--- | :--- | :--- |
                        | `Connected` | 2 consecutive missed heartbeats (> 18s) | Cancel stale stream and enter `Backoff` |
                        | `Backoff` | Full-jitter exponential backoff `min(30s, 500ms * 2^n)` | Probe LAN TLS first, fail over to E2EE relay |
                        | `Revoked` | Gateway returns HTTP `401` | Halt retry loop immediately |

                        ## 2. Concurrency Invariants

                        1. `session.mu` guards state fields only — **never perform network I/O while holding locks**.
                        2. Watchdog deadlines use monotonic clocks to avoid wall-clock NTP skew false positives.
                        3. Stream frames enforce strict monotonic nonces under ChaCha20-Poly1305.
                        """.trimIndent(),
                ),
            "host/relay/session.go" to
                """
                package relay

                import (
                    "context"
                    "math/rand/v2"
                    "sync"
                    "time"
                )

                type State uint8

                const (
                    StateConnected State = iota
                    StateBackoff
                    StateRevoked
                )

                type Session struct {
                    mu       sync.Mutex
                    state    State
                    attempts int
                }

                func (s *Session) NextBackoff() time.Duration {
                    s.mu.Lock()
                    attempt := s.attempts
                    s.attempts++
                    s.mu.Unlock()
                    base := min(30*time.Second, 500*time.Millisecond<<min(attempt, 6))
                    return time.Duration(rand.Int64N(int64(base)))
                }

                func (s *Session) MarkConnected(ctx context.Context) bool {
                    if ctx.Err() != nil {
                        return false
                    }
                    s.mu.Lock()
                    defer s.mu.Unlock()
                    if s.state == StateRevoked {
                        return false
                    }
                    s.state = StateConnected
                    s.attempts = 0
                    return true
                }
                """.trimIndent(),
            "engine/factor_cache.py" to
                """
                from collections import OrderedDict

                class TieredFactorCache:
                    def __init__(self, hot_capacity: int = 128):
                        self.hot_capacity = hot_capacity
                        self._hot = OrderedDict()

                    def get(self, key: str):
                        val = self._hot.get(key)
                        if val is not None:
                            self._hot.move_to_end(key)
                        return val

                    def put(self, key: str, value) -> None:
                        self._hot[key] = value
                        self._hot.move_to_end(key)
                        if len(self._hot) > self.hot_capacity:
                            self._hot.popitem(last=False)
                """.trimIndent(),
        )

    private fun buildE2eeThread(nowSec: Long): DemoThreadState {
        val diffText =
            """
            @@ -42,16 +42,32 @@ func (s *Session) Watchdog(ctx context.Context) error {
             	ticker := time.NewTicker(9 * time.Second)
             	defer ticker.Stop()
             	for {
             		select {
             		case <-ctx.Done():
             			return ctx.Err()
             		case <-ticker.C:
            -			if time.Since(s.lastPong) > 15*time.Second {
            -				s.reconnectNow()
            +			s.mu.Lock()
            +			missed := s.missedPongs + 1
            +			s.missedPongs = missed
            +			revoked := s.state == StateRevoked
            +			s.mu.Unlock()
            +			if revoked {
            +				return ErrDeviceRevoked
            +			}
            +			if missed >= 2 {
            +				wait := s.NextBackoff()
            +				if err := s.reconnectWithBackoff(ctx, wait); err != nil {
            +					return err
            +				}
             			}
             		}
             	}
             }
            """.trimIndent()

        val turn1 =
            DemoTurnState(
                id = "t1-1",
                status = "completed",
                startedAt = nowSec - 480L,
                items =
                    mutableListOf(
                        fields(
                            "id" to "u1-1",
                            "role" to "user",
                            "text" to
                                demoText(
                                    zh = "重构 `host/relay/session.go` 的 E2EE 断线重连与心跳状态机，引入满抖动指数退避并把状态转换表同步到 `ARCHITECTURE.md`。",
                                    zhHant = "重構 `host/relay/session.go` 的 E2EE 斷線重連與心跳狀態機，引入全抖動指數退避並將狀態轉換表同步到 `ARCHITECTURE.md`。",
                                    en = "Refactor the E2EE reconnect & heartbeat state machine in `host/relay/session.go` with full-jitter exponential backoff, and document transitions in `ARCHITECTURE.md`.",
                                    ja = "`host/relay/session.go` の E2EE 再接続とハートビート状態機械をフルジッター指数バックオフへ改善し、`ARCHITECTURE.md` へ反映して。",
                                ),
                        ),
                        fields(
                            "id" to "r1-1",
                            "role" to "reasoning",
                            "text" to
                                demoText(
                                    zh = "1. 检查 `Session.Watchdog` 是否在持有互斥锁期间触发网络重连，避免与 `Close()` 形成死锁。\n2. 将 `StateRevoked (HTTP 401)` 与临时网络抖动严格分离，撤销后立即停止重试。\n3. 使用满抖动 `rand.Int64N(base)` 避免多终端在网络恢复瞬间产生惊群重连。",
                                    zhHant = "1. 檢查 `Session.Watchdog` 是否在持有互斥鎖期間觸發網路重連，避免與 `Close()` 死鎖。\n2. 將 `StateRevoked (HTTP 401)` 與暫時網路抖動嚴格分離。\n3. 使用全抖動退避避免多終端同時重連。",
                                    en = "1. Audit `Session.Watchdog` so network reconnect never executes while holding `session.mu`.\n2. Separate permanent `StateRevoked (401)` from transient link loss.\n3. Apply full-jitter backoff (`rand.Int64N(base)`) to prevent thundering-herd reconnects.",
                                ),
                        ),
                        fields(
                            "id" to "a1-1",
                            "role" to "activity",
                            "text" to "读取文件",
                            "toolKind" to "fileRead",
                            "toolDetail" to "host/relay/session.go",
                            "status" to "completed",
                            "toolDurationMs" to 38L,
                        ),
                        fields(
                            "id" to "a1-2",
                            "role" to "activity",
                            "text" to "运行命令",
                            "toolKind" to "command",
                            "toolDetail" to "go test ./host/relay/... -v -count=1",
                            "toolExitCode" to 0L,
                            "toolDurationMs" to 1420L,
                            "status" to "completed",
                            "toolOutput" to
                                "=== RUN   TestHeartbeatBackoffJitter\n--- PASS: TestHeartbeatBackoffJitter (0.04s)\n=== RUN   TestGracefulRelayFailover\n--- PASS: TestGracefulRelayFailover (0.11s)\n=== RUN   TestRevokedHaltsRetry\n--- PASS: TestRevokedHaltsRetry (0.02s)\nPASS\nok  \tgithub.com/GHSaiMo/codex-mobile/host/relay\t1.38s",
                        ),
                        fields(
                            "id" to "a1-3",
                            "role" to "activity",
                            "text" to "修改文件",
                            "changes" to true,
                            "toolDetail" to "host/relay/session.go (+22 -4)",
                            "status" to "completed",
                            "toolDurationMs" to 186L,
                        ),
                        fields(
                            "id" to "m1-1",
                            "role" to "assistant",
                            "text" to
                                demoText(
                                    zh = "已完成 E2EE 重连与心跳状态机改造，主要变更如下：\n\n- **显式三态模型**：拆分 `Connected` / `Backoff` / `Revoked`，收到 `401` 后立刻终止退避循环。\n- **锁外退避 I/O**：`Watchdog` 仅在临界区内递增 `missedPongs`，释放锁后再执行满抖动退避与重连。\n- **架构文档同步**：完整状态转移表与并发不变量已写入 [ARCHITECTURE.md](ARCHITECTURE.md)（点击即可直接预览）。\n\n点击上方「修改文件」可查看统一 diff，或直接在下方审批运行全量 Go 竞态检测。",
                                    zhHant = "已完成 E2EE 重連與心跳狀態機改造：\n\n- **顯式三態模型**：拆分 `Connected` / `Backoff` / `Revoked`，收到 `401` 後立即終止退避。\n- **鎖外退避 I/O**：釋放鎖後再執行全抖動退避與重連。\n- **架構文件同步**：完整狀態轉移表已寫入 [ARCHITECTURE.md](ARCHITECTURE.md)（點擊可直接預覽）。",
                                    en = "Refactored the E2EE reconnect & heartbeat state machine:\n\n- **Explicit 3-state machine**: Split `Connected` / `Backoff` / `Revoked`, halting retries immediately on HTTP `401`.\n- **Lock-free reconnect I/O**: `Watchdog` increments `missedPongs` under `session.mu`, releases the lock, then runs full-jitter backoff.\n- **Docs updated**: Full transition table and lock invariants are documented in [ARCHITECTURE.md](ARCHITECTURE.md) (tap to preview).\n\nTap the file-change row above to inspect the unified diff, or approve the full Go race detector run below.",
                                    ja = "E2EE 再接続とハートビート状態機械をリファクタしました：\n\n- `Connected` / `Backoff` / `Revoked` の 3 状態へ分離し、`401` 応答で再試行を即時停止。\n- ロック外でフルジッター指数バックオフを実行。\n- 詳細仕様を [ARCHITECTURE.md](ARCHITECTURE.md) に反映済み（タップでプレビュー）。",
                                ),
                        ),
                    ),
            )

        val turn2 =
            DemoTurnState(
                id = "t1-2",
                status = "inProgress",
                startedAt = nowSec - 65L,
                items =
                    mutableListOf(
                        fields(
                            "id" to "u1-2",
                            "role" to "user",
                            "text" to
                                demoText(
                                    zh = "合并前帮我跑一遍全量 `go test -race ./...`，确认没有任何数据竞争。",
                                    zhHant = "合併前幫我跑一遍全量 `go test -race ./...`，確認沒有任何資料競爭。",
                                    en = "Run the full `go test -race ./...` suite before merge to verify zero data races.",
                                    ja = "マージ前に `go test -race ./...` を全パッケージで実行して競合がないか確認して。",
                                ),
                        ),
                        fields(
                            "id" to "r1-2",
                            "role" to "reasoning",
                            "text" to
                                demoText(
                                    zh = "准备在仓库根目录执行带 `-race` 标记的完整 Go 测试套件，该命令需要你的安全确认后运行。",
                                    zhHant = "準備在倉庫根目錄執行帶 `-race` 標記的完整 Go 測試套件，需你確認後執行。",
                                    en = "Preparing to run the full Go test suite with `-race` enabled at the repository root; awaiting your approval.",
                                ),
                        ),
                    ),
            )

        val pendingReview =
            fields(
                "id" to "rev-demo-race",
                "turn" to "t1-2",
                "version" to "v1",
                "kind" to "command",
                "choices" to listOf("accept", "decline", "cancel"),
                "command" to "go test -race ./...",
                "directory" to "/Users/dev/Projects/codex-mobile",
                "reason" to
                    demoText(
                        zh = "运行 Go 竞态测试 go test -race ./...，验证重连心跳与 E2EE 会话状态机零数据竞争。",
                        zhHant = "執行 Go 競爭測試 go test -race ./...，驗證重連心跳與 E2EE 會話零資料競爭。",
                        en = "Run Go race detector `go test -race ./...` to verify zero data races across reconnect & E2EE state machines.",
                        ja = "Go 競合テスト `go test -race ./...` を実行しデータ競合がないことを検証します。",
                    ),
            )

        return DemoThreadState(
            id = DEMO_THREAD_E2EE,
            title =
                demoText(
                    zh = "重构 E2EE 断线重连与心跳状态机",
                    zhHant = "重構 E2EE 斷線重連與心跳狀態機",
                    en = "Refactor E2EE Reconnect & Heartbeat State Machine",
                    ja = "E2EE 再接続とハートビート状態機械のリファクタ",
                ),
            projectId = DEMO_PROJECT_CODEX,
            branch = "feat/e2ee-heartbeat",
            model = "gpt-6.3-astra",
            effort = "high",
            createdSec = nowSec - 1800L,
            updatedSec = nowSec - 45L,
            pinned = true,
            sectionId = PINNED_SECTION_ID,
            sectionPosition = 0,
            active = true,
            state = "approval",
            runningCommand = false,
            turns = mutableListOf(turn1, turn2),
            reviews = mutableListOf(pendingReview),
            usage =
                fields(
                    "kind" to "usage",
                    "turnId" to "t1-2",
                    "tokens" to 46_800L,
                    "window" to 200_000L,
                    "total" to 124_600L,
                    "input" to 38_400L,
                    "cached" to 29_950L,
                    "output" to 8_400L,
                    "reasoning" to 2_650L,
                ),
            changesByItem =
                mutableMapOf(
                    "a1-3" to
                        listOf(
                            fields(
                                "key" to "chg-session-go",
                                "name" to "host/relay/session.go",
                                "kind" to "update",
                                "added" to 22L,
                                "removed" to 4L,
                                "truncated" to false,
                                "diff" to diffText,
                            )
                        )
                ),
        )
    }

    private fun buildRenderThread(nowSec: Long): DemoThreadState {
        val richMarkdown =
            demoText(
                zh =
                    """
                    ### 离线渲染管线与性能对照

                    为了确保移动端在 60/120Hz 滚动下保持 ${'$'}T_{\text{frame}} \le 16.67\text{ ms}${'$'} 且零外网依赖，Modex 将解析复杂度控制在 ${'$'}\mathcal{O}(n \log k)${'$'}，并对公式与图表启用双层位图缓存。均摊帧渲染耗时满足：

                    ${'$'}${'$'}
                    T_{\text{eff}} = (1 - h) \cdot T_{\text{cold}} + h \cdot T_{\text{L1}}, \qquad
                    \text{Speedup} = \frac{T_{\text{cold}}}{T_{\text{eff}}}
                    ${'$'}${'$'}

                    ```mermaid
                    flowchart LR
                      A[Markdown AST] --> B{Block Type}
                      B -->|Math| K[Offline KaTeX]
                      B -->|Diagram| M[Offline Mermaid]
                      B -->|Code| S[Syntax Tokenizer]
                      K --> C[(L1 + Disk Cache)]
                      M --> C
                      S --> UI[Native Compose UI]
                      C --> UI
                    ```

                    #### 渲染引擎基准对照

                    | 方案 | 首次渲染 | 缓存命中 | 峰值内存 | 100% 离线 |
                    | :--- | :---: | :---: | :---: | :---: |
                    | 在线 CDN WebView | 380 ms | 95 ms | 118 MB | 否 |
                    | **Modex 离线管线** | **42 ms** | **1.4 ms** | **34 MB** | **是** |

                    #### 多语言代码高亮示例

                    ```kotlin
                    // Android Compose — LRU bitmap cache key
                    fun renderCacheKey(source: String, dark: Boolean, fontPx: Int): String =
                        sha256("${'$'}dark|${'$'}fontPx|${'$'}source").take(24)
                    ```

                    ```swift
                    // Swift — Deterministic spring step
                    struct SpringMetric {
                        let cacheHitRatio: Double
                        var effectiveMs: Double { (1.0 - cacheHitRatio) * 42.0 + cacheHitRatio * 1.4 }
                    }
                    ```

                    ```go
                    // Go — Stream chunk batching for markdown deltas
                    func flushDelta(buf []byte, maxBytes int) [][]byte {
                        if len(buf) <= maxBytes { return [][]byte{buf} }
                        return [][]byte{buf[:maxBytes], buf[maxBytes:]}
                    }
                    ```

                    #### 离线验收清单

                    - [x] 内置 24 份 KaTeX 字体与脚本资源，严禁外网请求
                    - [x] Mermaid 图表支持「图表 / 代码」切换与全屏双指缩放
                    - [x] WebView 启用严格 CSP (`default-src 'none'`)
                    - [ ] 后续补充 LaTeX 矩阵超宽横向滚动指示条
                    """.trimIndent(),
                zhHant =
                    """
                    ### 離線渲染管線與效能對照

                    為了確保行動端在流暢捲動下維持 ${'$'}T_{\text{frame}} \le 16.67\text{ ms}${'$'} 且零外網依賴，均攤渲染耗時滿足：

                    ${'$'}${'$'}
                    T_{\text{eff}} = (1 - h) \cdot T_{\text{cold}} + h \cdot T_{\text{L1}}, \qquad
                    \text{Speedup} = \frac{T_{\text{cold}}}{T_{\text{eff}}}
                    ${'$'}${'$'}

                    ```mermaid
                    flowchart LR
                      A[Markdown AST] --> B{Block Type}
                      B -->|Math| K[Offline KaTeX]
                      B -->|Diagram| M[Offline Mermaid]
                      B -->|Code| S[Syntax Tokenizer]
                      K --> C[(L1 + Disk Cache)]
                      M --> C
                      S --> UI[Native Compose UI]
                      C --> UI
                    ```

                    | 方案 | 首次渲染 | 快取命中 | 峰值記憶體 | 完全離線 |
                    | :--- | :---: | :---: | :---: | :---: |
                    | 線上 CDN WebView | 380 ms | 95 ms | 118 MB | 否 |
                    | **Modex 離線管線** | **42 ms** | **1.4 ms** | **34 MB** | **是** |

                    ```kotlin
                    fun renderCacheKey(source: String, dark: Boolean, fontPx: Int): String =
                        sha256("${'$'}dark|${'$'}fontPx|${'$'}source").take(24)
                    ```

                    - [x] 內建 24 份 KaTeX 資源，零外網請求
                    - [x] Mermaid 支援圖表/程式碼切換與全螢幕縮放
                    - [ ] 補充超寬矩陣橫向捲動指示條
                    """.trimIndent(),
                en =
                    """
                    ### Offline Rendering Pipeline & Benchmarks

                    To keep mobile scrolling under ${'$'}T_{\text{frame}} \le 16.67\text{ ms}${'$'} with zero external network calls, Modex bounds parsing to ${'$'}\mathcal{O}(n \log k)${'$'} and caches rasterized formulas and diagrams across two tiers. Effective frame cost follows:

                    ${'$'}${'$'}
                    T_{\text{eff}} = (1 - h) \cdot T_{\text{cold}} + h \cdot T_{\text{L1}}, \qquad
                    \text{Speedup} = \frac{T_{\text{cold}}}{T_{\text{eff}}}
                    ${'$'}${'$'}

                    ```mermaid
                    flowchart LR
                      A[Markdown AST] --> B{Block Type}
                      B -->|Math| K[Offline KaTeX]
                      B -->|Diagram| M[Offline Mermaid]
                      B -->|Code| S[Syntax Tokenizer]
                      K --> C[(L1 + Disk Cache)]
                      M --> C
                      S --> UI[Native Compose UI]
                      C --> UI
                    ```

                    #### Engine Benchmark Comparison

                    | Strategy | Cold Render | Cache Hit | Peak Heap | 100% Offline |
                    | :--- | :---: | :---: | :---: | :---: |
                    | Remote CDN WebView | 380 ms | 95 ms | 118 MB | No |
                    | **Modex Offline Pipeline** | **42 ms** | **1.4 ms** | **34 MB** | **Yes** |

                    #### Multi-Language Highlighting

                    ```kotlin
                    // Kotlin — Deterministic L1/L2 bitmap cache key
                    fun renderCacheKey(source: String, dark: Boolean, fontPx: Int): String =
                        sha256("${'$'}dark|${'$'}fontPx|${'$'}source").take(24)
                    ```

                    ```swift
                    // Swift — Amortized render latency helper
                    struct SpringMetric {
                        let cacheHitRatio: Double
                        var effectiveMs: Double { (1.0 - cacheHitRatio) * 42.0 + cacheHitRatio * 1.4 }
                    }
                    ```

                    ```go
                    // Go — Stream chunk batching for markdown deltas
                    func flushDelta(buf []byte, maxBytes int) [][]byte {
                        if len(buf) <= maxBytes { return [][]byte{buf} }
                        return [][]byte{buf[:maxBytes], buf[maxBytes:]}
                    }
                    ```

                    #### Verification Checklist

                    - [x] Bundle all 24 offline KaTeX fonts & JS assets with zero network access
                    - [x] Support Diagram / Source toggle and fullscreen pinch-zoom for Mermaid
                    - [x] Enforce strict WebView CSP (`default-src 'none'`)
                    - [ ] Add subtle horizontal scroll indicator for wide LaTeX matrices
                    """.trimIndent(),
            )

        val turn1 =
            DemoTurnState(
                id = "t2-1",
                status = "completed",
                startedAt = nowSec - 1200L,
                items =
                    mutableListOf(
                        fields(
                            "id" to "u2-1",
                            "role" to "user",
                            "text" to
                                demoText(
                                    zh = "整理一份离线 Markdown 渲染管线对比：包含 KaTeX 公式、Mermaid 架构图、Kotlin/Swift/Go 代码片段、性能表格和验收清单。",
                                    zhHant = "整理一份離線 Markdown 渲染管線對照：包含 KaTeX 公式、Mermaid 架構圖、多語言程式碼、效能表格與驗收清單。",
                                    en = "Summarize our offline Markdown rendering pipeline with KaTeX math, a Mermaid flowchart, Kotlin/Swift/Go code snippets, a benchmark table, and a rollout checklist.",
                                    ja = "オフライン Markdown 描画パイプラインを KaTeX 数式・Mermaid 図・マルチ言語コード・性能表・チェックリスト付きでまとめて。",
                                ),
                        ),
                        fields("id" to "m2-1", "role" to "assistant", "text" to richMarkdown),
                    ),
            )

        return DemoThreadState(
            id = DEMO_THREAD_RENDER,
            title =
                demoText(
                    zh = "离线渲染管线：公式、Mermaid 与性能对照",
                    zhHant = "離線渲染管線：公式、Mermaid 與效能對照",
                    en = "Offline Render Pipeline: Math, Mermaid & Benchmarks",
                    ja = "オフライン描画パイプライン：数式・Mermaid・性能比較",
                ),
            projectId = DEMO_PROJECT_RENDERER,
            branch = "perf/offline-katex",
            model = "gpt-6.3-astra",
            effort = "high",
            createdSec = nowSec - 3600L,
            updatedSec = nowSec - 180L,
            pinned = false,
            sectionId = DEMO_SECTION_RESEARCH,
            unread = true,
            active = false,
            turns = mutableListOf(turn1),
            usage =
                fields(
                    "kind" to "usage",
                    "turnId" to "t2-1",
                    "tokens" to 32_100L,
                    "window" to 200_000L,
                    "total" to 64_200L,
                    "input" to 24_000L,
                    "cached" to 19_200L,
                    "output" to 8_100L,
                    "reasoning" to 1_100L,
                ),
        )
    }

    private fun buildAlgoThread(nowSec: Long): DemoThreadState {
        val longPrompt =
            demoText(
                zh =
                    """
                    请帮我分析 `algo-workbench` 量化因子回测引擎的瓶颈并给出分阶段改造计划：
                    1. 当前日频 5,000 标的 × 10 年窗口全量回测耗时 48.2s，其中磁盘反序列化占比过高；
                    2. 多因子截面中性化阶段频繁复制 Pandas DataFrame，导致峰值 RSS 突破 14 GB；
                    3. 同一参数网格在调参期间反复读取相同 Parquet 分区，缺少分层热缓存；
                    4. 希望保留严格的点时间（Point-in-Time）隔离语义，绝不引入未来函数；
                    5. 输出可执行的分步计划与缓存淘汰策略对比，方便我直接在这里继续追问验证。
                    """.trimIndent(),
                zhHant =
                    """
                    請幫我分析 `algo-workbench` 量化因子回測引擎瓶頸並給出分階段改造計畫：
                    1. 目前 5,000 標的 × 10 年全量回測耗時 48.2s，磁碟反序列化占比過高；
                    2. 多因子截面中性化階段頻繁複製 DataFrame，峰值 RSS 突破 14 GB；
                    3. 參數網格調優反覆讀取相同 Parquet 分區，缺少分層熱快取；
                    4. 需嚴格保持 Point-in-Time 語義，不引入未來函數；
                    5. 請輸出可執行計畫與快取淘汰策略比較。
                    """.trimIndent(),
                en =
                    """
                    Profile the `algo-workbench` quant factor backtest engine and propose a staged refactor plan:
                    1. Full 5,000-symbol × 10-year daily backtest currently takes 48.2s, dominated by disk deserialization;
                    2. Cross-sectional neutralization copies DataFrames repeatedly, pushing peak RSS past 14 GB;
                    3. Hyperparameter sweeps re-read identical Parquet partitions with zero tiered hot caching;
                    4. Must preserve strict point-in-time isolation with zero look-ahead leakage;
                    5. Produce a concrete execution plan and cache eviction recommendation so I can iterate interactively here.
                    """.trimIndent(),
            )

        val turn1 =
            DemoTurnState(
                id = "t3-1",
                status = "completed",
                startedAt = nowSec - 2400L,
                items =
                    mutableListOf(
                        fields("id" to "u3-1", "role" to "user", "text" to longPrompt),
                        fields(
                            "id" to "m3-1",
                            "role" to "assistant",
                            "text" to
                                demoText(
                                    zh = "火焰图采样显示：**61% 耗时落在 Parquet 重复解压**，**24% 落在截面排序拷贝**。建议拆成「只读内存映射列存储 + W-TinyLFU 热分区缓存 + 零拷贝 NumPy 视图」三阶段改造。",
                                    zhHant = "火焰圖採樣顯示：**61% 耗時在 Parquet 重複解壓**，**24% 在截面排序拷貝**。建議拆為三階段改造。",
                                    en = "Flamegraph sampling shows **61% of runtime in repeated Parquet decompression** and **24% in cross-sectional sort copies**. Recommend a 3-stage refactor: memory-mapped column slices, W-TinyLFU hot partition cache, and zero-copy NumPy views.",
                                ),
                        ),
                    ),
            )

        val turn2 =
            DemoTurnState(
                id = "t3-2",
                status = "completed",
                startedAt = nowSec - 1500L,
                items =
                    mutableListOf(
                        fields(
                            "id" to "u3-2",
                            "role" to "user",
                            "text" to
                                demoText(
                                    zh = "> 61% 耗时落在 Parquet 重复解压，24% 落在截面排序拷贝。\n\n请把三阶段方案写成结构化执行计划，明确每步收益和回归验收指标。",
                                    zhHant = "> 61% 耗時在 Parquet 重複解壓，24% 在截面排序拷貝。\n\n請將三階段方案寫成結構化執行計畫。",
                                    en = "> 61% of runtime in repeated Parquet decompression and 24% in cross-sectional sort copies.\n\nTurn this into a structured execution plan with latency targets and regression gates.",
                                ),
                        ),
                        fields(
                            "id" to "p3-2",
                            "role" to "plan",
                            "text" to
                                demoText(
                                    zh = "1. **列存切片 mmap**：将历史因子表按季度预编码为只读 Arrow IPC 文件，冷启动延迟降至 1.2s 内。\n2. **W-TinyLFU 分层缓存**：在 `engine/factor_cache.py` 落地 L1 内存热池 + L2 本地 NVMe 缓存，参数网格命中率提升至 91%+。\n3. **零拷贝截面算子**：用预分配连续 float64 缓冲区替换 DataFrame 中间拷贝，峰值 RSS 压降至 4.8 GB 以下。\n4. **点时间回归校验**：对比新旧引擎 2,400 个交易日因子 IC 值，最大绝对误差 `< 1e-12`。",
                                    zhHant = "1. **列存切片 mmap**：按季度預編碼為唯讀 Arrow IPC 檔案。\n2. **W-TinyLFU 分層快取**：於 `engine/factor_cache.py` 實作 L1/L2 快取。\n3. **零拷貝截面運算子**：以連續 float64 緩衝區替代 DataFrame 拷貝。\n4. **點時間回歸校驗**：驗證最大絕對誤差 `< 1e-12`。",
                                    en = "1. **Arrow IPC mmap slices**: Pre-encode quarterly factor tables for < 1.2s cold load.\n2. **W-TinyLFU tiered cache**: Implement L1 RAM + L2 NVMe cache in `engine/factor_cache.py` targeting > 91% hit rate.\n3. **Zero-copy cross-section ops**: Replace DataFrame copies with pre-allocated float64 slabs (< 4.8 GB peak RSS).\n4. **Point-in-time parity gate**: Assert max IC delta `< 1e-12` across 2,400 trading days.",
                                ),
                        ),
                    ),
            )

        val turn3 =
            DemoTurnState(
                id = "t3-3",
                status = "completed",
                startedAt = nowSec - 600L,
                items =
                    mutableListOf(
                        fields(
                            "id" to "u3-3",
                            "role" to "user",
                            "text" to
                                demoText(
                                    zh = "前四步进展如何？另外可以直接在这里继续给你发消息测试离线流式回复吗？",
                                    zhHant = "前四步進展如何？另外可以直接在這裡繼續發訊息測試離線串流回覆嗎？",
                                    en = "How is progress on the first four steps? Can I send a live follow-up here to test offline streaming?",
                                ),
                        ),
                        fields(
                            "id" to "m3-3",
                            "role" to "assistant",
                            "text" to
                                demoText(
                                    zh = "前 4 项均已完成，正在收尾最终压测对比（见下方执行计划进度条）。\n\n你可以**直接在底部输入框发送任意消息**，或点击首页右上角 `+` 新建离线会话，体验实时流式思考、工具调用、队列编辑、置顶与撤销等完整交互！",
                                    zhHant = "前 4 項均已完成，正在收尾壓測對照（見下方執行計畫進度條）。\n\n你可以**直接在底部輸入框發送任意訊息**，或點擊首頁右上角 `+` 新建離線會話，體驗即時串流回覆與完整互動！",
                                    en = "The first 4 milestones are complete and final benchmark verification is in progress (see the execution plan tracker below).\n\nFeel free to **send any message in the composer below** or tap `+` on Home to create a new offline chat — live streaming reasoning, tool activity, queueing, pinning, and revert all work 100% offline!",
                                    ja = "最初の 4 ステップは完了し、最終ベンチマーク検証を進めています。\n\n下部の入力欄から**そのままメッセージを送信**して、オフラインのリアルタイム・ストリーミング応答を体験できます！",
                                ),
                        ),
                    ),
            )

        val planSteps =
            listOf(
                fields(
                    "step" to
                        demoText(
                            zh = "预编码只读 Arrow IPC 季度因子切片",
                            zhHant = "預編碼唯讀 Arrow IPC 季度因子切片",
                            en = "Pre-encode read-only quarterly Arrow IPC slices",
                        ),
                    "status" to "completed",
                ),
                fields(
                    "step" to
                        demoText(
                            zh = "实现 W-TinyLFU L1/L2 分层热缓存",
                            zhHant = "實作 W-TinyLFU L1/L2 分層熱快取",
                            en = "Implement W-TinyLFU L1/L2 tiered hot cache",
                        ),
                    "status" to "completed",
                ),
                fields(
                    "step" to
                        demoText(
                            zh = "替换截面中性化为连续 float64 缓冲视图",
                            zhHant = "替換截面中性化為連續 float64 緩衝視圖",
                            en = "Replace DataFrame copies with contiguous float64 slabs",
                        ),
                    "status" to "completed",
                ),
                fields(
                    "step" to
                        demoText(
                            zh = "通过 2,400 个交易日点时间 IC 回归校验",
                            zhHant = "通過 2,400 個交易日點時間 IC 回歸校驗",
                            en = "Pass 2,400-day point-in-time IC parity tests",
                        ),
                    "status" to "completed",
                ),
                fields(
                    "step" to
                        demoText(
                            zh = "生成 10 年全量压测对比报告",
                            zhHant = "產生 10 年全量壓測對照報告",
                            en = "Generate 10-year full backtest benchmark report",
                        ),
                    "status" to "inProgress",
                ),
            )

        return DemoThreadState(
            id = DEMO_THREAD_ALGO,
            title =
                demoText(
                    zh = "优化量化因子回测引擎与缓存分层",
                    zhHant = "最佳化量化因子回測引擎與快取分層",
                    en = "Optimize Quant Factor Backtest Engine & Tiered Cache",
                    ja = "クオンツファクター検証エンジンと階層キャッシュ最適化",
                ),
            projectId = DEMO_PROJECT_ALGO,
            branch = "feat/factor-cache",
            model = "gpt-6.2-sol",
            effort = "medium",
            createdSec = nowSec - 5400L,
            updatedSec = nowSec - 540L,
            pinned = false,
            sectionId = DEMO_SECTION_CORE,
            active = false,
            turns = mutableListOf(turn1, turn2, turn3),
            steps = mutableMapOf("t3-3" to planSteps),
            usage =
                fields(
                    "kind" to "usage",
                    "turnId" to "t3-3",
                    "tokens" to 58_400L,
                    "window" to 200_000L,
                    "total" to 162_800L,
                    "input" to 47_200L,
                    "cached" to 38_700L,
                    "output" to 11_200L,
                    "reasoning" to 3_100L,
                ),
        )
    }

    private fun buildArchivedThread(nowSec: Long): DemoThreadState {
        val turn1 =
            DemoTurnState(
                id = "t4-1",
                status = "completed",
                startedAt = nowSec - 86_400L * 2L,
                items =
                    mutableListOf(
                        fields(
                            "id" to "u4-1",
                            "role" to "user",
                            "text" to
                                demoText(
                                    zh = "总结一下 v0.2 局域网 TLS 1.3 自签证书固定方案的上线复盘与后续改进点。",
                                    zhHant = "總結一下 v0.2 區域網路 TLS 1.3 自簽憑證釘選方案的上線復盤。",
                                    en = "Summarize the v0.2 LAN TLS 1.3 leaf-certificate pinning postmortem and follow-ups.",
                                    ja = "v0.2 の LAN TLS 1.3 証明書ピンニング振り返りをまとめて。",
                                ),
                        ),
                        fields(
                            "id" to "m4-1",
                            "role" to "assistant",
                            "text" to
                                demoText(
                                    zh = "### v0.2 局域网 TLS 证书固定复盘\n\n- **零 CA 依赖**：二维码内嵌 64 位 SHA-256 叶子证书指纹，客户端严格执行 `TLS 1.3` + `Proxy.NO_PROXY` 直连校验。\n- **防降级红线**：遭遇 `SSLException` 证书不匹配时严禁回退中继，防止局域网 MITM 降级。\n- **后续行动**：已在 v0.3 引入 E2EE 远程中继与热路由缓存，离开局域网自动无缝切换。\n\n你可以点击右上角或归档列表中的「取消归档」，将本会话恢复到主列表。",
                                    zhHant = "### v0.2 區域網路 TLS 憑證釘選復盤\n\n- **零 CA 依賴**：QR Code 內嵌 64 位元 SHA-256 葉子憑證指紋，嚴格執行 TLS 1.3 直連校驗。\n- **防降級紅線**：遇 `SSLException` 嚴禁回退中繼。\n- 可隨時「取消歸檔」恢復至主列表。",
                                    en = "### v0.2 LAN TLS Leaf-Pinning Postmortem\n\n- **Zero CA dependency**: Pairing QR codes embed a 64-hex SHA-256 leaf fingerprint enforced with strict `TLS 1.3` and `Proxy.NO_PROXY`.\n- **No downgrade**: Any `SSLException` certificate mismatch immediately halts without falling back to relay.\n- **Next step**: v0.3 added E2EE relay failover with short-TTL LAN route caching.\n\nTap **Unarchive** in the Archive sheet to move this conversation back to Home.",
                                ),
                        ),
                    ),
            )

        return DemoThreadState(
            id = DEMO_THREAD_ARCHIVED,
            title =
                demoText(
                    zh = "v0.2 局域网 TLS 证书固定方案复盘",
                    zhHant = "v0.2 區域網路 TLS 憑證釘選方案復盤",
                    en = "v0.2 LAN TLS Leaf-Pinning Postmortem",
                    ja = "v0.2 LAN TLS 証明書ピンニング振り返り",
                ),
            projectId = DEMO_PROJECT_CODEX,
            branch = "release/v0.2",
            model = "gpt-6.3-astra",
            effort = "medium",
            createdSec = nowSec - 86_400L * 3L,
            updatedSec = nowSec - 86_400L * 2L,
            archived = true,
            turns = mutableListOf(turn1),
        )
    }

    fun generateInteractiveReply(prompt: String): Pair<String, String> {
        val clean = prompt.trim()
        val lower = clean.lowercase()
        val reasoning =
            demoText(
                zh = "分析请求上下文「${clean.take(40)}」→ 检索本地工作区符号与约束 → 生成可验证的工程建议（离线演示引擎模拟）。",
                zhHant = "分析請求上下文「${clean.take(40)}」→ 檢索工作區符號與約束 → 產生可驗證的工程建議。",
                en = "Inspecting request \"${clean.take(40)}\" -> checking workspace symbols and constraints -> drafting verifiable engineering response (offline demo).",
            )
        val reply =
            when {
                "mermaid" in lower || "公式" in clean || "math" in lower || "latex" in lower ->
                    demoText(
                        zh = "这是离线演示模式实时生成的公式与图表响应：\n\n满足延迟上界 ${'$'}L_{99} = \\mu + 2.33\\sigma${'$'}：\n\n```mermaid\nflowchart LR\n  Input[用户提问] --> Parse[本地 AST]\n  Parse --> Render[离线渲染]\n  Render --> Done[60fps 呈现]\n```\n\n整个流式过程 100% 在设备内存完成，未发起任何网络请求。",
                        zhHant = "這是離線演示模式即時產生的公式與圖表回應：\n\n滿足延遲上界 ${'$'}L_{99} = \\mu + 2.33\\sigma${'$'}：\n\n```mermaid\nflowchart LR\n  Input[使用者提問] --> Parse[本機 AST]\n  Parse --> Render[離線渲染]\n  Render --> Done[60fps 呈現]\n```",
                        en = "Live offline demo response with inline math ${'$'}L_{99} = \\mu + 2.33\\sigma${'$'} and Mermaid:\n\n```mermaid\nflowchart LR\n  Input[User Prompt] --> Parse[Local AST]\n  Parse --> Render[Offline Render]\n  Render --> Done[60fps View]\n```\n\nStreamed 100% locally with zero network traffic.",
                    )
                "diff" in lower || "审查" in clean || "review" in lower || "bug" in lower ->
                    demoText(
                        zh = "已针对你的问题完成静态走查（离线演示），建议按最小补丁收敛状态变更：\n\n```diff\n- if retryCount > 0 { sleep(5 * time.Second) }\n+ backoff := min(30*time.Second, 500*time.Millisecond<<min(retryCount, 6))\n+ sleepWithContext(ctx, jitter(backoff))\n```\n\n- **并发安全**：避免在持锁路径阻塞等待。\n- **可观测性**：保留单调时钟耗时用于诊断面板。",
                        zhHant = "已針對你的問題完成靜態走查（離線演示），建議按最小補丁收斂狀態變更：\n\n```diff\n- if retryCount > 0 { sleep(5 * time.Second) }\n+ backoff := min(30*time.Second, 500*time.Millisecond<<min(retryCount, 6))\n+ sleepWithContext(ctx, jitter(backoff))\n```",
                        en = "Completed an offline static audit for your prompt. Recommended minimal patch:\n\n```diff\n- if retryCount > 0 { sleep(5 * time.Second) }\n+ backoff := min(30*time.Second, 500*time.Millisecond<<min(retryCount, 6))\n+ sleepWithContext(ctx, jitter(backoff))\n```\n\n- **Concurrency**: Keep backoff waits strictly outside mutex locks.\n- **Observability**: Track monotonic elapsed durations cleanly.",
                    )
                else ->
                    demoText(
                        zh = "已收到你的离线演示消息：**「${clean.take(64)}」**\n\n在真实配对模式下，Modex 会把这条指令经由局域网 TLS 1.3 或端到端加密中继实时发往电脑端 Codex 共享桌面，并回传代码改动、命令输出与安全审批卡片。\n\n```kotlin\n// Offline Demo Mode — zero network calls\nval result = DemoGateway.handlePrompt(length = ${clean.length}, offline = true)\n```\n\n你还可以继续测试**发送排队消息、模型/强度切换、长按撤销本轮、账户配额切号或打开设置中的网络诊断与外部推送渠道**。",
                        zhHant = "已收到你的離線演示訊息：**「${clean.take(64)}」**\n\n在真實配對模式下，Modex 會透過區域網路 TLS 1.3 或端對端加密中繼即時送往電腦端 Codex，並回傳程式碼改動與安全審批卡片。\n\n```kotlin\nval result = DemoGateway.handlePrompt(length = ${clean.length}, offline = true)\n```",
                        en = "Received your offline demo message: **\"${clean.take(64)}\"**\n\nWhen paired with a real host, Modex routes this prompt over pinned LAN TLS 1.3 or E2EE relay directly to desktop Codex and streams back edits, command output, and interactive approval cards.\n\n```kotlin\n// Offline Demo Mode — zero network calls\nval result = DemoGateway.handlePrompt(length = ${clean.length}, offline = true)\n```\n\nYou can also try **queued messages, model/effort switching, reverting a turn, switching demo accounts in Quota, or exploring Tools & Push Channels**.",
                        ja = "オフラインデモメッセージを受信しました：**「${clean.take(64)}」**\n\n実際のホストとペアリングすると、LAN TLS 1.3 または E2EE 中継経由でデスクトップ Codex とリアルタイム同期します。",
                    )
            }
        return reasoning to reply
    }
}
