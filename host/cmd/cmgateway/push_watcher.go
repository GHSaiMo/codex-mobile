package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/gorilla/websocket"
)

const (
	watcherActivePollInterval = 2500 * time.Millisecond
	watcherIdlePollInterval   = 5 * time.Second
	watcherReconnectBackoff   = 2 * time.Second
	watcherNewThreadDelay     = 350 * time.Millisecond
)

var errRPCMethodNotFound = fmt.Errorf("%w: method not found", errRPC)

type watchedThreadState struct {
	State string // "running" | "approval" | "question" | "idle" | "error"
	Title string
	Epoch uint64
}

func isWatchedActiveState(state string) bool {
	return state == "running" || state == "approval" || state == "question"
}

func canonicalPushDedupKey(eventType, threadID string, epoch uint64) string {
	if epoch == 0 {
		epoch = 1
	}
	return fmt.Sprintf("%s:%s:ep%d", eventType, threadID, epoch)
}

func (g *gateway) deletePushDevice(deviceID string) {
	if deviceID == "" {
		return
	}
	g.pushMu.Lock()
	pm := g.push
	g.pushMu.Unlock()
	if pm != nil {
		_ = pm.devices.Delete(deviceID)
		return
	}
	if _, err := os.Stat(filepath.Join(stateDir(g.dir), "push_devices.json")); err == nil {
		_ = newPushDeviceStore(g.dir).Delete(deviceID)
	}
}

type deferredPushApproval struct {
	dedupKey     string
	threadID     string
	payload      pushPayload
	suppressedAt time.Time
	dueAt        time.Time
	timer        *time.Timer
}

type pushManager struct {
	gateway    *gateway
	settings   *pushSettingsStore
	devices    *pushDeviceStore
	channels   *pushChannelStore
	dispatcher *pushDispatcher
	presence   *desktopPresenceDetector
	dedup      *pushDedupCache
	nowFunc    func() time.Time

	stateMu     sync.Mutex
	seeded      bool
	account     string
	threads     map[string]watchedThreadState
	questionIDs map[string][]string

	deferredMu sync.Mutex
	deferred   map[string]*deferredPushApproval
	closed     bool

	// Optional test hook invoked when an event passes all rule gates and is dispatched.
	onDispatch func(payload pushPayload)
}

func (g *gateway) pushMgr() *pushManager {
	g.pushMu.Lock()
	defer g.pushMu.Unlock()
	if g.push != nil {
		return g.push
	}
	store := newPushChannelStore(g.dir)
	opts := pushDispatcherOptions{
		GatewayPort: func() int {
			p, err := strconv.Atoi(strings.TrimSpace(port))
			if err != nil {
				return 47357
			}
			return p
		},
		LocalAdminPort: func() int {
			g.mu.Lock()
			defer g.mu.Unlock()
			return g.localPort
		},
	}
	disp := newPushDispatcher(store, opts)
	gwID := ""
	if g.e2eeID != nil {
		gwID = g.e2eeID.GatewayID()
	}
	disp.SetGatewayIdentity(gwID, g.hostname)
	if envBoolTrue("MODEX_PUSH_REDACT") {
		disp.SetRedact(true)
	}
	pm := &pushManager{
		gateway:    g,
		settings:   newPushSettingsStore(g.dir),
		devices:    newPushDeviceStore(g.dir),
		channels:   store,
		dispatcher: disp,
		presence:   newDesktopPresenceDetector(),
		dedup:      newPushDedupCache(time.Now),
		nowFunc:    time.Now,
		threads:    make(map[string]watchedThreadState),
		deferred:   make(map[string]*deferredPushApproval),
	}
	g.push = pm
	return pm
}

func envBoolTrue(key string) bool {
	switch strings.ToLower(strings.TrimSpace(os.Getenv(key))) {
	case "1", "true", "yes", "on":
		return true
	default:
		return false
	}
}

func (pm *pushManager) now() time.Time {
	if pm != nil && pm.nowFunc != nil {
		return pm.nowFunc()
	}
	return time.Now()
}

func (pm *pushManager) gatewayName() string {
	if pm == nil || pm.gateway == nil {
		return "Modex"
	}
	if name := strings.TrimSpace(pm.gateway.hostname); name != "" {
		return name
	}
	return "Modex"
}

func (pm *pushManager) gatewayID() string {
	if pm == nil || pm.gateway == nil || pm.gateway.e2eeID == nil {
		return ""
	}
	return pm.gateway.e2eeID.GatewayID()
}

// classifyWatchedState maps Codex App Server ThreadStatus to Modex's push state machine.
func classifyWatchedState(statusType string, activeFlags []string) string {
	switch statusType {
	case "active":
		for _, flag := range activeFlags {
			if flag == "waitingOnUserInput" {
				return "question"
			}
			if flag == "waitingOnApproval" {
				return "approval"
			}
		}
		return "running"
	case "systemError":
		return "error"
	case "idle", "notLoaded":
		return "idle"
	default:
		return "idle"
	}
}

func cleanPushThreadTitle(raw string) string {
	t := sanitizePushText(raw)
	if t == "" {
		return pushUntitledThreadMsg
	}
	return truncateRunes(t, 64)
}

func pushThreadTitle(t threadSummary) string {
	title := strings.TrimSpace(t.Name)
	if title == "" {
		title = strings.SplitN(strings.TrimSpace(t.Preview), "\n", 2)[0]
	}
	return cleanPushThreadTitle(title)
}

func (pm *pushManager) buildEventPayload(eventType, threadID, threadTitle, detail, riskLevel string) pushPayload {
	redacted := pm.dispatcher != nil && pm.dispatcher.Redact()
	titleSafe := cleanPushThreadTitle(threadTitle)
	detailSafe := truncateRunes(sanitizePushText(detail), 220)
	gwName := pm.gatewayName()
	if redacted {
		gwName = ""
	}

	buildCopy := func(lang string) (string, string) {
		bucket := normalizePushLangBucket(lang)
		switch eventType {
		case "approval":
			var t, b string
			switch bucket {
			case "zh-Hant":
				t = "等待審批"
				b = "Codex 需要確認操作"
			case "ja":
				t = "承認待ち"
				b = "Codex が操作の承認を求めています"
			case "en":
				t = "Approval Required"
				b = "Codex is waiting for your approval"
			default:
				t = "等待审批"
				b = "Codex 需要确认操作"
			}
			if !redacted && detailSafe != "" {
				b = detailSafe
			}
			return t, b
		case "question":
			var t, b string
			switch bucket {
			case "zh-Hant":
				t = "等待回答"
				b = "Codex 有問題需要你的輸入"
			case "ja":
				t = "入力待ち"
				b = "Codex が回答を待っています"
			case "en":
				t = "Input Needed"
				b = "Codex has a question for you"
			default:
				t = "等待回答"
				b = "Codex 有问题需要你的输入"
			}
			if !redacted && detailSafe != "" {
				b = detailSafe
			}
			return t, b
		case "completed":
			switch bucket {
			case "zh-Hant":
				return "Codex 已回覆", "開啟對話查看回覆"
			case "ja":
				return "Codex からの返信", "会話を開いて返信を確認できます"
			case "en":
				return "Codex replied", "Open the conversation to read the reply."
			default:
				return "Codex 已回复", "打开对话查看回复"
			}
		case "error":
			var t, b string
			switch bucket {
			case "zh-Hant":
				t = "任務異常"
				b = "Codex 執行過程中發生錯誤"
			case "ja":
				t = "タスクエラー"
				b = "Codex の実行中にエラーが発生しました"
			case "en":
				t = "Task Failed"
				b = "Codex encountered an error"
			default:
				t = "任务异常"
				b = "Codex 执行过程中发生错误"
			}
			if !redacted && detailSafe != "" {
				b = detailSafe
			}
			return t, b
		default:
			return "Modex", detailSafe
		}
	}

	title, body := buildCopy("zh")
	category := pushCategoryCompleted
	level := "active"
	sound := "glass"
	actionLabel := ""
	switch eventType {
	case "approval":
		category = pushCategoryApproval
		level = "timeSensitive"
		sound = "alarm"
		actionLabel = "command"
	case "question":
		category = pushCategoryQuestion
		level = "timeSensitive"
		sound = "alarm"
		actionLabel = "question"
	case "completed":
		category = pushCategoryCompleted
		level = "active"
		sound = "glass"
	case "error":
		category = pushCategoryError
		level = "timeSensitive"
		sound = "suspense"
	}

	meta := sanitizePushMeta(&pushMeta{
		EventType:       eventType,
		ThreadTitle:     titleSafe,
		ActionLabel:     actionLabel,
		CommandOrTarget: detailSafe,
		RiskLevel:       riskLevel,
	}, redacted)

	return pushPayload{
		Title:       title,
		Body:        body,
		Group:       "Modex",
		Level:       level,
		Sound:       sound,
		Category:    category,
		ThreadID:    threadID,
		GatewayID:   pm.gatewayID(),
		GatewayName: gwName,
		Meta:        meta,
		Localize:    buildCopy,
	}
}

func (pm *pushManager) buildDismissApprovalPayload(threadID string) pushPayload {
	return pushPayload{
		Silent:   true,
		Action:   "dismiss_approval",
		Category: pushCategoryApproval,
		ThreadID: threadID,
	}
}

// evaluateDesktopSuppression decides whether a push should be muted or deferred based on host desktop presence.
func (pm *pushManager) evaluateDesktopSuppression(settings pushSettings, isApprovalOrQuestion bool) (suppressed bool, delaySec int) {
	if !settings.DesktopActiveMute {
		return false, 0
	}
	if isApprovalOrQuestion && !settings.DesktopActiveMuteApprovals {
		return false, 0
	}
	if pm.presence == nil {
		return false, 0
	}
	threshold := time.Duration(clampDesktopIdleSeconds(settings.DesktopIdleSeconds)) * time.Second
	active, _, supported, fgSupported, fgIsCodex, _, _ := evaluatePresenceSnapshot(pm.presence.Snapshot(), threshold)
	if !supported || !active {
		return false, 0
	}
	if isApprovalOrQuestion {
		if fgSupported && !fgIsCodex {
			// User is active on desktop but working in another app — deliver approval immediately.
			return false, 0
		}
		return true, clampDesktopApprovalDelaySeconds(settings.DesktopApprovalDelaySeconds)
	}
	return true, 0
}

func (pm *pushManager) dispatchEvent(ctx context.Context, eventType, dedupKey string, payload pushPayload) {
	if pm == nil {
		return
	}
	if payload.Silent && payload.Action == "dismiss_approval" {
		cancelledUnpushed := pm.cancelDeferredApproval(payload.ThreadID)
		if cancelledUnpushed {
			return
		}
		pm.deliverNow(ctx, payload)
		return
	}

	settings := pm.settings.Get()
	if !settings.allowsEvent(eventType) {
		return
	}
	if suppressed, _ := shouldSuppressForQuietHours(settings, payload, pm.now()); suppressed {
		return
	}

	isAttn := eventType == "approval" || eventType == "question"
	if suppressed, delaySec := pm.evaluateDesktopSuppression(settings, isAttn); suppressed {
		if !isAttn || delaySec == 0 {
			// Permanent mute while desktop active; claim dedup key so polls don't re-trigger.
			pm.dedup.Mark(dedupKey)
			return
		}
		pm.scheduleDeferredApproval(dedupKey, payload, time.Duration(delaySec)*time.Second)
		return
	}

	if !pm.dedup.TryNotify(dedupKey, pushDedupTTL) {
		return
	}
	pm.deliverNow(ctx, payload)
}

func (pm *pushManager) deliverNow(ctx context.Context, payload pushPayload) {
	if pm.onDispatch != nil {
		pm.onDispatch(payload)
	}
	if pm.dispatcher == nil || !pm.dispatcher.Store().HasEnabledChannels() {
		return
	}
	go func(p pushPayload) {
		sendCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
		defer cancel()
		_, _ = pm.dispatcher.Send(sendCtx, p)
	}(payload)
}

func (pm *pushManager) scheduleDeferredApproval(dedupKey string, payload pushPayload, delay time.Duration) {
	now := pm.now()
	pm.deferredMu.Lock()
	if pm.closed || pm.dedup.IsNotified(dedupKey, pushDedupTTL) {
		pm.deferredMu.Unlock()
		return
	}
	if _, exists := pm.deferred[dedupKey]; exists {
		pm.deferredMu.Unlock()
		return
	}
	entry := &deferredPushApproval{
		dedupKey:     dedupKey,
		threadID:     payload.ThreadID,
		payload:      payload,
		suppressedAt: now,
		dueAt:        now.Add(delay),
	}
	// Async questions do not pause the turn. Recheck them on a fresh poll
	// before releasing the delayed alert, never from a stale timer.
	if !strings.HasPrefix(dedupKey, asyncPushPrefix) {
		entry.timer = time.AfterFunc(delay, func() {
			pm.fireDeferredApproval(dedupKey)
		})
	}
	pm.deferred[dedupKey] = entry
	pm.deferredMu.Unlock()
}

func (pm *pushManager) fireDeferredApproval(dedupKey string) {
	pm.deferredMu.Lock()
	entry, ok := pm.deferred[dedupKey]
	if !ok {
		pm.deferredMu.Unlock()
		return
	}
	// The watcher holds no state lock while scheduling or firing alerts.
	pm.stateMu.Lock()
	cur, exists := pm.threads[entry.threadID]
	ids, tracked := pm.questionIDs[entry.threadID]
	unknown := pm.questionIDs == nil || (tracked && ids == nil)
	pm.stateMu.Unlock()
	id, async := strings.CutPrefix(dedupKey, asyncPushPrefix)
	if async && unknown {
		// An interrupted read gives no evidence for sending or expiring it.
		pm.deferredMu.Unlock()
		return
	}
	delete(pm.deferred, dedupKey)
	if entry.timer != nil {
		entry.timer.Stop()
	}
	pm.deferredMu.Unlock()

	if async {
		if !isWatchedActiveState(cur.State) || !slices.Contains(ids, id) {
			return
		}
	} else if !exists || (cur.State != "approval" && cur.State != "question") {
		return
	}
	settings := pm.settings.Get()
	eventType := eventGroupForCategory(entry.payload.Category)
	if !settings.allowsEvent(eventType) {
		return
	}
	if suppressed, _ := shouldSuppressForQuietHours(settings, entry.payload, pm.now()); suppressed {
		return
	}
	if !pm.dedup.TryNotify(dedupKey, pushDedupTTL) {
		return
	}
	pm.deliverNow(context.Background(), entry.payload)
}

func (pm *pushManager) checkDeferredApprovals() {
	pm.deferredMu.Lock()
	if len(pm.deferred) == 0 {
		pm.deferredMu.Unlock()
		return
	}
	keys := make([]string, 0, len(pm.deferred))
	dueTimes := make([]time.Time, 0, len(pm.deferred))
	for k, e := range pm.deferred {
		keys = append(keys, k)
		dueTimes = append(dueTimes, e.dueAt)
	}
	pm.deferredMu.Unlock()

	settings := pm.settings.Get()
	suppressed, _ := pm.evaluateDesktopSuppression(settings, true)
	now := pm.now()
	for i, k := range keys {
		if !suppressed || (!dueTimes[i].IsZero() && !now.Before(dueTimes[i])) {
			pm.fireDeferredApproval(k)
		}
	}
}

// cancelDeferredApproval stops any pending delayed approval for threadID.
// Returns true if a deferred approval was cancelled before ever being delivered.
func (pm *pushManager) cancelDeferredApproval(threadID string) bool {
	if threadID == "" {
		return false
	}
	pm.deferredMu.Lock()
	cancelled := 0
	allUnpushed := true
	for k, e := range pm.deferred {
		if e.threadID != threadID || strings.HasPrefix(k, asyncPushPrefix) {
			continue
		}
		if e.timer != nil {
			e.timer.Stop()
		}
		delete(pm.deferred, k)
		cancelled++
		if pm.dedup.IsNotified(k, pushDedupTTL) {
			allUnpushed = false
		}
	}
	pm.deferredMu.Unlock()
	return cancelled > 0 && allUnpushed
}

func (pm *pushManager) clearDeferred() {
	pm.deferredMu.Lock()
	for k, e := range pm.deferred {
		if e.timer != nil {
			e.timer.Stop()
		}
		delete(pm.deferred, k)
	}
	pm.deferredMu.Unlock()
}

func (pm *pushManager) closeDeferred() {
	pm.deferredMu.Lock()
	pm.closed = true
	for k, e := range pm.deferred {
		if e.timer != nil {
			e.timer.Stop()
		}
		delete(pm.deferred, k)
	}
	pm.deferredMu.Unlock()
}

func (pm *pushManager) hasDeferred() bool {
	pm.deferredMu.Lock()
	n := len(pm.deferred)
	pm.deferredMu.Unlock()
	return n > 0
}

// reconcileThreads updates tracked thread states and fires alerts on real transitions.
// On the first call (or after an account switch), it seeds baseline states and dedup keys
// without emitting any historical notifications. Returns true if any thread is active.
func (pm *pushManager) reconcileThreads(ctx context.Context, account string, summaries []threadSummary) bool {
	anyActive := false
	type transition struct {
		eventType string
		dedupKey  string
		payload   pushPayload
	}
	var toDispatch []transition

	pm.stateMu.Lock()
	accountChanged := account != "" && pm.account != "" && pm.account != account
	if !pm.seeded || accountChanged {
		pm.threads = make(map[string]watchedThreadState, len(summaries))
		pm.account = account
		pm.questionIDs = nil
		for _, t := range summaries {
			if t.ID == "" {
				continue
			}
			st := classifyWatchedState(t.Status.Type, t.Status.ActiveFlags)
			pm.threads[t.ID] = watchedThreadState{State: st, Title: pushThreadTitle(t), Epoch: 1}
			if st == "approval" || st == "question" || st == "error" {
				pm.dedup.Mark(canonicalPushDedupKey(st, t.ID, 1))
			}
			if isWatchedActiveState(st) {
				anyActive = true
			}
		}
		pm.seeded = true
		pm.stateMu.Unlock()
		if accountChanged {
			pm.clearDeferred()
		}
		return anyActive
	}

	if account != "" {
		pm.account = account
	}
	seen := make(map[string]struct{}, len(summaries))
	for _, t := range summaries {
		if t.ID == "" {
			continue
		}
		seen[t.ID] = struct{}{}
		nextState := classifyWatchedState(t.Status.Type, t.Status.ActiveFlags)
		cleanTitle := pushThreadTitle(t)
		prev, existed := pm.threads[t.ID]
		if cleanTitle == pushUntitledThreadMsg && prev.Title != "" {
			cleanTitle = prev.Title
		}

		prevState := prev.State
		if !existed {
			prevState = "idle"
		}
		epoch := prev.Epoch
		if epoch == 0 {
			epoch = 1
		}
		if prevState != nextState && (nextState == "running" || (!isWatchedActiveState(prevState) && isWatchedActiveState(nextState))) {
			epoch++
		}
		pm.threads[t.ID] = watchedThreadState{State: nextState, Title: cleanTitle, Epoch: epoch}

		if isWatchedActiveState(nextState) {
			anyActive = true
		}

		if prevState == nextState {
			continue
		}

		// Leaving approval -> recall Bark notification & cancel deferred timers.
		if prevState == "approval" && nextState != "approval" {
			toDispatch = append(toDispatch, transition{
				eventType: "dismiss_approval",
				payload:   pm.buildDismissApprovalPayload(t.ID),
			})
		}

		switch nextState {
		case "approval":
			dk := canonicalPushDedupKey("approval", t.ID, epoch)
			toDispatch = append(toDispatch, transition{
				eventType: "approval",
				dedupKey:  dk,
				payload:   pm.buildEventPayload("approval", t.ID, cleanTitle, "", ""),
			})
		case "question":
			dk := canonicalPushDedupKey("question", t.ID, epoch)
			toDispatch = append(toDispatch, transition{
				eventType: "question",
				dedupKey:  dk,
				payload:   pm.buildEventPayload("question", t.ID, cleanTitle, "", ""),
			})
		case "error":
			if isWatchedActiveState(prevState) {
				dk := canonicalPushDedupKey("error", t.ID, epoch)
				toDispatch = append(toDispatch, transition{
					eventType: "error",
					dedupKey:  dk,
					payload:   pm.buildEventPayload("error", t.ID, cleanTitle, "", ""),
				})
			}
		}
	}

	// Prune vanished threads if map grows large.
	if len(pm.threads) > 256 {
		for id := range pm.threads {
			if _, ok := seen[id]; !ok {
				delete(pm.threads, id)
			}
		}
	}
	pm.stateMu.Unlock()

	for _, tr := range toDispatch {
		pm.dispatchEvent(ctx, tr.eventType, tr.dedupKey, tr.payload)
	}
	return anyActive
}

// handleWatcherNotification reacts immediately to App Server push notifications on the persistent WS.
// Returns true if an immediate thread/list reconciliation should be triggered.
func (pm *pushManager) handleWatcherNotification(ctx context.Context, method string, id json.RawMessage, rawParams json.RawMessage) bool {
	if method == "account/updated" {
		pm.stateMu.Lock()
		pm.seeded = false
		pm.account = ""
		pm.questionIDs = nil
		pm.threads = make(map[string]watchedThreadState)
		pm.stateMu.Unlock()
		pm.clearDeferred()
		return true
	}

	var p struct {
		ThreadID  string `json:"threadId"`
		TurnID    string `json:"turnId"`
		Command   string `json:"command"`
		Reason    string `json:"reason"`
		Message   string `json:"message"`
		WillRetry bool   `json:"willRetry"`
		RequestID json.RawMessage
		Turn      struct {
			ID     string `json:"id"`
			Status string `json:"status"`
		} `json:"turn"`
		Status struct {
			Type        string   `json:"type"`
			ActiveFlags []string `json:"activeFlags"`
		} `json:"status"`
		Questions []struct {
			Question string `json:"question"`
		} `json:"questions"`
	}
	_ = json.Unmarshal(rawParams, &p)

	switch method {
	case "thread/status/changed":
		if p.ThreadID != "" && p.Status.Type != "" {
			nextState := classifyWatchedState(p.Status.Type, p.Status.ActiveFlags)
			pm.stateMu.Lock()
			if !pm.seeded {
				pm.stateMu.Unlock()
				return true
			}
			prev := pm.threads[p.ThreadID]
			epoch := prev.Epoch
			if epoch == 0 {
				epoch = 1
			}
			if prev.State != nextState && (nextState == "running" || (!isWatchedActiveState(prev.State) && isWatchedActiveState(nextState))) {
				epoch++
			}
			pm.threads[p.ThreadID] = watchedThreadState{State: nextState, Title: prev.Title, Epoch: epoch}
			pm.stateMu.Unlock()

			if prev.State == "approval" && nextState != "approval" {
				pm.dispatchEvent(ctx, "dismiss_approval", "", pm.buildDismissApprovalPayload(p.ThreadID))
			}
			if prev.State != nextState {
				switch nextState {
				case "approval":
					dk := canonicalPushDedupKey("approval", p.ThreadID, epoch)
					pm.dispatchEvent(ctx, "approval", dk, pm.buildEventPayload("approval", p.ThreadID, prev.Title, "", ""))
				case "question":
					dk := canonicalPushDedupKey("question", p.ThreadID, epoch)
					pm.dispatchEvent(ctx, "question", dk, pm.buildEventPayload("question", p.ThreadID, prev.Title, "", ""))
				case "error":
					if isWatchedActiveState(prev.State) {
						dk := canonicalPushDedupKey("error", p.ThreadID, epoch)
						pm.dispatchEvent(ctx, "error", dk, pm.buildEventPayload("error", p.ThreadID, prev.Title, "", ""))
					}
				}
			}
		}
		return true

	case commandReview, fileReview:
		if p.ThreadID == "" {
			return false
		}
		pm.stateMu.Lock()
		if !pm.seeded {
			pm.stateMu.Unlock()
			return true
		}
		prev := pm.threads[p.ThreadID]
		if prev.State == "approval" {
			pm.stateMu.Unlock()
			return false
		}
		epoch := prev.Epoch
		if epoch == 0 {
			epoch = 1
		}
		if !isWatchedActiveState(prev.State) {
			epoch++
		}
		pm.threads[p.ThreadID] = watchedThreadState{State: "approval", Title: prev.Title, Epoch: epoch}
		pm.stateMu.Unlock()

		detail := p.Command
		if detail == "" {
			detail = p.Reason
		}
		dk := canonicalPushDedupKey("approval", p.ThreadID, epoch)
		pm.dispatchEvent(ctx, "approval", dk, pm.buildEventPayload("approval", p.ThreadID, prev.Title, detail, ""))
		return false

	case questionReview:
		if p.ThreadID == "" {
			return false
		}
		pm.stateMu.Lock()
		if !pm.seeded {
			pm.stateMu.Unlock()
			return true
		}
		prev := pm.threads[p.ThreadID]
		if prev.State == "question" {
			pm.stateMu.Unlock()
			return false
		}
		epoch := prev.Epoch
		if epoch == 0 {
			epoch = 1
		}
		if !isWatchedActiveState(prev.State) {
			epoch++
		}
		pm.threads[p.ThreadID] = watchedThreadState{State: "question", Title: prev.Title, Epoch: epoch}
		pm.stateMu.Unlock()

		detail := ""
		if len(p.Questions) > 0 {
			detail = p.Questions[0].Question
		}
		dk := canonicalPushDedupKey("question", p.ThreadID, epoch)
		pm.dispatchEvent(ctx, "question", dk, pm.buildEventPayload("question", p.ThreadID, prev.Title, detail, ""))
		return false

	case resolved:
		if p.ThreadID != "" {
			pm.stateMu.Lock()
			if pm.seeded {
				prev := pm.threads[p.ThreadID]
				if prev.State == "approval" || prev.State == "question" {
					epoch := prev.Epoch
					if epoch == 0 {
						epoch = 1
					}
					pm.threads[p.ThreadID] = watchedThreadState{State: "running", Title: prev.Title, Epoch: epoch + 1}
				}
			}
			pm.stateMu.Unlock()
			pm.dispatchEvent(ctx, "dismiss_approval", "", pm.buildDismissApprovalPayload(p.ThreadID))
			return true
		}
		return false

	case "turn/completed":
		if p.ThreadID == "" {
			return false
		}
		pm.stateMu.Lock()
		if !pm.seeded {
			pm.stateMu.Unlock()
			return true
		}
		prev := pm.threads[p.ThreadID]
		epoch := prev.Epoch
		if epoch == 0 {
			epoch = 1
		}
		wasApproval := prev.State == "approval"
		wasActive := isWatchedActiveState(prev.State)
		switch p.Turn.Status {
		case "completed":
			// Keep approval recall immediate. Only a visible thread can trigger a reply check.
			pm.threads[p.ThreadID] = watchedThreadState{State: "idle", Title: prev.Title, Epoch: epoch}
		case "failed":
			pm.threads[p.ThreadID] = watchedThreadState{State: "error", Title: prev.Title, Epoch: epoch}
		}
		pm.stateMu.Unlock()
		if wasApproval {
			pm.dispatchEvent(ctx, "dismiss_approval", "", pm.buildDismissApprovalPayload(p.ThreadID))
		}
		if wasActive && p.Turn.Status == "failed" {
			dk := canonicalPushDedupKey("error", p.ThreadID, epoch)
			pm.dispatchEvent(ctx, "error", dk, pm.buildEventPayload("error", p.ThreadID, prev.Title, p.Message, ""))
		}
		return true

	case "error":
		if p.ThreadID != "" && !p.WillRetry {
			pm.stateMu.Lock()
			if !pm.seeded {
				pm.stateMu.Unlock()
				return true
			}
			prev := pm.threads[p.ThreadID]
			if prev.State == "error" {
				pm.stateMu.Unlock()
				return true
			}
			wasApproval := prev.State == "approval"
			epoch := prev.Epoch
			if epoch == 0 {
				epoch = 1
			}
			pm.threads[p.ThreadID] = watchedThreadState{State: "error", Title: prev.Title, Epoch: epoch}
			pm.stateMu.Unlock()
			if wasApproval {
				pm.dispatchEvent(ctx, "dismiss_approval", "", pm.buildDismissApprovalPayload(p.ThreadID))
			}
			dk := canonicalPushDedupKey("error", p.ThreadID, epoch)
			pm.dispatchEvent(ctx, "error", dk, pm.buildEventPayload("error", p.ThreadID, prev.Title, p.Message, ""))
			return true
		}
		return false
	}
	return false
}

// --- Single-Reader Persistent App Server WS Client (shared by push watcher & realtime) ---

type wsRPCReply struct {
	result json.RawMessage
	err    error
}

type wsRPCNotice struct {
	id     json.RawMessage
	method string
	params json.RawMessage
}

type muxedWSConn struct {
	ws       *websocket.Conn
	pid      int
	writeMu  sync.Mutex
	nextID   int
	pendMu   sync.Mutex
	pending  map[string]chan wsRPCReply
	notices  chan wsRPCNotice
	closing  chan struct{}
	done     chan struct{}
	closeOne sync.Once

	visibilityRevision atomic.Uint64
}

func isCriticalLifecycleNotice(method string) bool {
	switch method {
	case "account/updated", "thread/archived", "thread/deleted",
		"thread/realtime/closed", "thread/realtime/error":
		return true
	default:
		return false
	}
}

func newMuxedWSConn(c *rpc, noticeBuf int) *muxedWSConn {
	if noticeBuf <= 0 {
		noticeBuf = 64
	}
	c.ws.SetReadDeadline(time.Time{})
	m := &muxedWSConn{
		ws:      c.ws,
		pid:     c.pid,
		nextID:  c.n,
		pending: make(map[string]chan wsRPCReply),
		notices: make(chan wsRPCNotice, noticeBuf),
		closing: make(chan struct{}),
		done:    make(chan struct{}),
	}
	go m.readLoop()
	return m
}

func (m *muxedWSConn) enqueueNotice(notice wsRPCNotice) bool {
	// The watcher may still be reading a turn when access to it changes.
	switch notice.method {
	case "account/updated", "thread/archived", "thread/deleted":
		m.visibilityRevision.Add(1)
	}
	if !isCriticalLifecycleNotice(notice.method) {
		select {
		case m.notices <- notice:
		case <-m.closing:
			return false
		default:
			// Never stall the reader loop if non-critical audio/delta frames saturate the buffer.
		}
		return true
	}
	select {
	case m.notices <- notice:
		return true
	case <-m.closing:
		return false
	default:
	}

	// Drain buffered notices without blocking readLoop, evicting the oldest
	// non-critical frame first while preserving critical lifecycle ordering.
	// If the buffer is already 100% critical notices, evict the oldest so
	// readLoop never deadlocks pending RPC callers.
	capacity := cap(m.notices)
	if capacity <= 0 {
		return true
	}
	buf := make([]wsRPCNotice, 0, capacity)
	for len(buf) < capacity {
		select {
		case item := <-m.notices:
			buf = append(buf, item)
		default:
			goto drained
		}
	}
drained:
	evicted := false
	for i := range buf {
		if !isCriticalLifecycleNotice(buf[i].method) {
			buf = append(buf[:i], buf[i+1:]...)
			evicted = true
			break
		}
	}
	if !evicted && len(buf) >= capacity {
		buf = buf[1:]
	}
	buf = append(buf, notice)
	for _, item := range buf {
		select {
		case m.notices <- item:
		case <-m.closing:
			return false
		default:
		}
	}
	return true
}

func (m *muxedWSConn) readLoop() {
	defer func() {
		m.closeAllPending(errors.New("websocket closed"))
		close(m.done)
		close(m.notices)
	}()
	for {
		var env struct {
			ID     json.RawMessage `json:"id"`
			Method string          `json:"method"`
			Params json.RawMessage `json:"params"`
			Error  json.RawMessage `json:"error"`
			Result json.RawMessage `json:"result"`
		}
		if err := m.ws.ReadJSON(&env); err != nil {
			return
		}
		if env.Method != "" {
			notice := wsRPCNotice{id: env.ID, method: env.Method, params: env.Params}
			if !m.enqueueNotice(notice) {
				return
			}
			continue
		}
		idKey := strings.TrimSpace(string(env.ID))
		if idKey == "" {
			continue
		}
		m.pendMu.Lock()
		ch, ok := m.pending[idKey]
		if ok {
			delete(m.pending, idKey)
		}
		m.pendMu.Unlock()
		if !ok {
			continue
		}
		var rep wsRPCReply
		if len(env.Error) > 0 && string(env.Error) != "null" {
			var rpcErr struct{ Code int }
			if json.Unmarshal(env.Error, &rpcErr) == nil && rpcErr.Code == -32601 {
				rep.err = errRPCMethodNotFound
			} else {
				rep.err = errRPC
			}
		} else {
			rep.result = env.Result
		}
		select {
		case ch <- rep:
		default:
		}
	}
}

func (m *muxedWSConn) closeAllPending(err error) {
	m.pendMu.Lock()
	for id, ch := range m.pending {
		delete(m.pending, id)
		select {
		case ch <- wsRPCReply{err: err}:
		default:
		}
	}
	m.pendMu.Unlock()
}

func (m *muxedWSConn) call(ctx context.Context, method string, params, out any) error {
	ch := make(chan wsRPCReply, 1)

	m.writeMu.Lock()
	m.nextID++
	reqID := m.nextID
	idKey := strconv.Itoa(reqID)

	m.pendMu.Lock()
	select {
	case <-m.done:
		m.pendMu.Unlock()
		m.writeMu.Unlock()
		return errors.New("websocket closed")
	default:
		m.pending[idKey] = ch
	}
	m.pendMu.Unlock()

	deadline := time.Now().Add(8 * time.Second)
	if dl, ok := ctx.Deadline(); ok && dl.Before(deadline) {
		deadline = dl
	}
	_ = m.ws.SetWriteDeadline(deadline)
	err := m.ws.WriteJSON(map[string]any{"id": reqID, "method": method, "params": params})
	m.writeMu.Unlock()
	if err != nil {
		m.pendMu.Lock()
		delete(m.pending, idKey)
		m.pendMu.Unlock()
		return err
	}

	timer := time.NewTimer(8 * time.Second)
	defer timer.Stop()
	select {
	case rep := <-ch:
		if rep.err != nil {
			return rep.err
		}
		if out != nil && len(rep.result) > 0 {
			return json.Unmarshal(rep.result, out)
		}
		return nil
	case <-ctx.Done():
		m.pendMu.Lock()
		delete(m.pending, idKey)
		m.pendMu.Unlock()
		return ctx.Err()
	case <-m.done:
		return errors.New("websocket closed")
	case <-timer.C:
		m.pendMu.Lock()
		delete(m.pending, idKey)
		m.pendMu.Unlock()
		return errors.New("rpc timeout")
	}
}

func (m *muxedWSConn) Close() {
	m.closeOne.Do(func() {
		close(m.closing)
		_ = m.ws.Close()
	})
}

func (g *gateway) discoverDesktopSocket() string {
	paths, _ := filepath.Glob(filepath.Join(g.dir, "run", "run-*", "rpc.sock"))
	sort.SliceStable(paths, func(i, j int) bool {
		a, ea := os.Stat(paths[i])
		b, eb := os.Stat(paths[j])
		return ea == nil && (eb != nil || a.ModTime().After(b.ModTime()))
	})
	for _, p := range paths {
		if _, err := privateSocket(p); err == nil {
			return p
		}
	}
	control := filepath.Join(filepath.Dir(g.dir), ".codex", "app-server-control", "app-server-control.sock")
	if _, err := privateSocket(control); err == nil {
		return control
	}
	return ""
}

// watchNotifications runs a persistent background App Server watcher with hybrid WS notifications
// + thread/list reconciliation (2.5s active / 5s idle) to deliver gateway-driven push alerts.
func (g *gateway) watchNotifications(ctx context.Context) {
	pm := g.pushMgr()
	defer pm.closeDeferred()
	var questions questionWatch

	for {
		if ctx.Err() != nil {
			return
		}
		sockPath := g.discoverDesktopSocket()
		if sockPath == "" {
			if !sleepCtx(ctx, watcherReconnectBackoff) {
				return
			}
			continue
		}
		c, err := dial(sockPath)
		if err != nil {
			if !sleepCtx(ctx, watcherReconnectBackoff) {
				return
			}
			continue
		}
		if err := g.runWatcherSession(ctx, pm, c, sockPath, &questions); err != nil && ctx.Err() == nil {
			log.Printf("push watcher: reconnecting after session end: %v", err)
		}
		if !sleepCtx(ctx, watcherReconnectBackoff) {
			return
		}
	}
}

func (g *gateway) runWatcherSession(ctx context.Context, pm *pushManager, c *rpc, sockPath string, questions *questionWatch) error {
	// Match the regular RPC limit for paged thread/items/list responses.
	c.ws.SetReadLimit(128 << 20)
	conn := newMuxedWSConn(c, 64)
	defer conn.Close()

	defer questions.disconnect()
	defer pm.clearPendingQuestions()
	var replies map[string]watchedReply
	var replyAccount string
	reconcile := func() (bool, error) {
		revision := conn.visibilityRevision.Load()
		rCtx, cancel := context.WithTimeout(ctx, 6*time.Second)
		defer cancel()
		readReply := conn.replyReader()
		var acctReply accountReadReply
		if err := conn.call(rCtx, "account/read", map[string]bool{"refreshToken": false}, &acctReply); err != nil {
			return false, err
		}
		acctKey := acctReply.identity().key()
		if acctKey != replyAccount {
			replies = nil
			replyAccount = acctKey
		}
		if acctKey == "" {
			*questions = questionWatch{}
			pm.clearPendingQuestions()
			return false, nil
		}
		var page struct {
			Data []threadSummary `json:"data"`
		}
		if err := conn.call(rCtx, "thread/list", wire{
			"currentAccountOnly": true,
			"archived":           false,
			"limit":              40,
			"sortKey":            "updated_at",
			"sortDirection":      "desc",
		}, &page); err != nil {
			return false, err
		}
		page.Data = uniqueThreadSummaries(page.Data)
		anyActive := pm.reconcileThreads(ctx, acctKey, page.Data)
		valid := func() bool { return conn.visibilityRevision.Load() == revision }
		questions.poll(ctx, pm, acctKey, page.Data, func(ctx context.Context, method string, params, out any) error {
			if !valid() || ctx.Err() != nil {
				return errChanged
			}
			return conn.call(ctx, method, params, out)
		}, valid)
		pm.checkDeferredApprovals()
		replies = pm.reconcileReplies(ctx, readReply, replies, page.Data)
		return anyActive || len(replies) > 0, nil
	}

	anyActive, err := reconcile()
	if err != nil {
		return err
	}

	nextInterval := func(active bool) time.Duration {
		if active || pm.hasDeferred() {
			return watcherActivePollInterval
		}
		return watcherIdlePollInterval
	}

	pollTimer := time.NewTimer(nextInterval(anyActive))
	defer pollTimer.Stop()

	for {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-conn.done:
			return errors.New("app server socket closed")
		case notice, ok := <-conn.notices:
			if !ok {
				return errors.New("app server notices closed")
			}
			if notice.method == "account/updated" {
				questions.disconnect()
				replies = nil
			}
			if pm.handleWatcherNotification(ctx, notice.method, notice.id, notice.params) || questionUpdate(notice) {
				active, err := reconcile()
				if err != nil {
					return err
				}
				delay := nextInterval(active)
				if needsReplyPoll(notice, replies) {
					delay = watcherNewThreadDelay
				}
				resetTimer(pollTimer, delay)
			}
		case <-pollTimer.C:
			if curSock := g.discoverDesktopSocket(); curSock != "" && curSock != sockPath {
				return errors.New("desktop socket rotated")
			}
			active, err := reconcile()
			if err != nil {
				return err
			}
			resetTimer(pollTimer, nextInterval(active))
		}
	}
}

func sleepCtx(ctx context.Context, d time.Duration) bool {
	t := time.NewTimer(d)
	defer t.Stop()
	select {
	case <-ctx.Done():
		return false
	case <-t.C:
		return true
	}
}

func resetTimer(t *time.Timer, d time.Duration) {
	if !t.Stop() {
		select {
		case <-t.C:
		default:
		}
	}
	t.Reset(d)
}
