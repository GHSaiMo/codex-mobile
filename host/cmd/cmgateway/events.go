package main

import (
	"encoding/json"
	"log"
	"net"
	"net/http"
	"strings"
	"sync/atomic"
	"time"
)

type notification struct {
	ID     json.RawMessage
	Method string
	Params struct {
		reviewFields
		Status                                      json.RawMessage
		ThreadSettings                              threadSettings
		Plan                                        []planStep
		ThreadID, TurnID, ItemID, Delta, ThreadName string
		Turn                                        rawTurn
		Item                                        json.RawMessage
		TokenUsage                                  struct {
			Last               struct{ TotalTokens, InputTokens, CachedInputTokens, OutputTokens, ReasoningOutputTokens int64 }
			Total              struct{ TotalTokens int64 }
			ModelContextWindow int64
		}
	}
}

// Ignore unfamiliar payload shapes without dropping the event stream.
// Discard the whole payload on a type error, especially for approval requests.
func (n *notification) UnmarshalJSON(raw []byte) error {
	var envelope struct {
		ID     json.RawMessage
		Method string
		Params json.RawMessage
	}
	if err := json.Unmarshal(raw, &envelope); err != nil {
		return err
	}
	*n = notification{ID: envelope.ID, Method: envelope.Method}
	if len(envelope.Params) > 0 && json.Unmarshal(envelope.Params, &n.Params) != nil {
		*n = notification{Method: envelope.Method}
	}
	return nil
}

func (n notification) event(thread string) wire {
	return n.eventFor(thread, access{})
}

func (n notification) eventFor(thread string, a access) wire {
	p := n.Params
	if p.ThreadID != thread || thread == "" {
		return nil
	}
	switch n.Method {
	case "turn/started", "turn/completed":
		if p.Turn.ID != "" {
			return wire{"kind": "turn", "turn": p.Turn.viewFor(a)}
		}
	case "item/started", "item/completed":
		if p.TurnID == "" {
			return nil
		}
		item, ok := displayFor(p.Item, p.TurnID, a)
		// Concurrent image views can start before thread/items/read can
		// resolve them. Keep their order, but publish each thumbnail only
		// when item/completed replaces the activity with the same ID.
		if n.Method == "item/started" && item.Role == "activity" && len(item.Images) == 1 && item.Images[0].SourceKey == "imageView" {
			item.Images = nil
		}
		if n.Method == "item/started" && (item.Role == "assistant" || item.Role == "plan") {
			// A provider can recycle an item ID after steering. An empty
			// start is an explicit boundary, not a zero-length delta.
			if item.Text == "" {
				return wire{"kind": "textStart", "turnId": p.TurnID, "item": item}
			}
			return wire{"kind": "item", "turnId": p.TurnID, "item": item, "textStart": true}
		}
		if ok {
			return wire{"kind": "item", "turnId": p.TurnID, "item": item}
		}
	case "item/agentMessage/delta", "item/plan/delta":
		if p.TurnID == "" || p.ItemID == "" || p.Delta == "" {
			return nil
		}
		role := "assistant"
		if n.Method == "item/plan/delta" {
			role = "plan"
		}
		return wire{"kind": "delta", "turnId": p.TurnID, "item": entry{ID: p.ItemID, Role: role, Text: p.Delta}}
	case "item/reasoning/summaryTextDelta", "item/reasoning/textDelta":
		if p.TurnID == "" || p.ItemID == "" || p.Delta == "" {
			return nil
		}
		chunk := redactSecrets(redactHomePrefix(stripUnsafeControl(p.Delta, true)))
		if chunk == "" {
			return nil
		}
		return wire{"kind": "delta", "turnId": p.TurnID, "item": entry{ID: p.ItemID, Role: "reasoning", Text: chunk}}
	case "item/commandExecution/outputDelta":
		if !a.allowsCommandDetails() || p.TurnID == "" || p.ItemID == "" || p.Delta == "" {
			return nil
		}
		chunk := truncateUTF8(redactSecrets(redactHomePrefix(stripUnsafeControl(p.Delta, true))), maxToolOutputBytes)
		if chunk == "" {
			return nil
		}
		return wire{"kind": "delta", "turnId": p.TurnID, "item": entry{ID: p.ItemID, Role: "activity", ToolKind: "command", ToolOutput: chunk}}
	case "thread/settings/updated":
		return wire{"kind": "settings", "settings": p.ThreadSettings.visible()}
	case "turn/plan/updated":
		return planEvent(p.TurnID, p.Plan)
	case "thread/tokenUsage/updated":
		u := p.TokenUsage
		if p.TurnID == "" || u.Last.TotalTokens < 0 || u.ModelContextWindow <= 0 {
			return nil
		}
		return wire{"kind": "usage", "turnId": p.TurnID, "tokens": u.Last.TotalTokens, "window": u.ModelContextWindow,
			"input": u.Last.InputTokens, "cached": u.Last.CachedInputTokens, "output": u.Last.OutputTokens, "reasoning": u.Last.ReasoningOutputTokens, "total": u.Total.TotalTokens}
	case "thread/queue/changed":
		return wire{"kind": "queue"}
	case "thread/goal/cleared", "thread/goal/updated":
		return wire{"kind": "goal"}
	case "thread/status/changed":
		return wire{"kind": "changed"}
	case "thread/name/updated":
		evt := wire{"kind": "changed"}
		if title := cleanThreadTitle(p.ThreadName); title != "" {
			evt["title"] = title
		}
		return evt
	}
	return nil
}

// Bound cumulative streamed command output per item so noisy commands cannot
// flood a mobile SSE/NDJSON stream.
type outputLimiter struct {
	sent map[string]int
}

func (l *outputLimiter) trim(e wire) (wire, bool) {
	item, ok := e["item"].(entry)
	if !ok || item.ToolKind != "command" || item.ToolOutput == "" {
		return e, true
	}
	if l.sent == nil {
		l.sent = make(map[string]int)
	}
	used, exists := l.sent[item.ID]
	if !exists && len(l.sent) >= 256 {
		return nil, false
	}
	remaining := maxToolOutputBytes - used
	if remaining <= 0 {
		return nil, false
	}
	if len(item.ToolOutput) > remaining {
		item.ToolOutput = truncateUTF8(item.ToolOutput, remaining)
		l.sent[item.ID] = maxToolOutputBytes
	} else {
		l.sent[item.ID] = used + len(item.ToolOutput)
	}
	e["item"] = item
	return e, item.ToolOutput != ""
}

// Cached transcripts from before unanswered-question or desktop-image support
// can have the same upstream revision but different rows. Refresh once.
const syncProjection = "v3:"

func formatSyncRevision(raw string, a access) string {
	if raw == "" {
		return ""
	}
	return syncProjection + raw + syncRevisionSuffix(a)
}

func syncRevisionSuffix(a access) string {
	c := "0"
	if a.allowsCommandDetails() {
		c = "1"
	}
	r := "0"
	if a.allowsRichTools() {
		r = "1"
	}
	return ":" + c + r
}

// One device stream owns one App Server subscription. Fetch history after
// resume so an event while the app opens a conversation is covered by the page.
func (g *gateway) events(w http.ResponseWriter, r *http.Request, c *rpc, device string, a access, tid string) {
	var early []wire
	var partial pendingText
	restoringQuestions := false
	stale := false
	c.observe = func(n notification) {
		if n.Method == "account/updated" {
			stale = true
			g.invalidateOverviewAux()
		}
		if n.Method == "thread/section/changed" {
			g.invalidateSectionsCache()
			g.invalidate()
		} else if n.Method == "project/changed" || n.Method == "thread/project/updated" {
			g.invalidate()
		}
		if n.Method == "thread/tokenUsage/updated" || n.Method == "turn/plan/updated" || n.Method == "thread/settings/updated" {
			if e := n.eventFor(tid, a); e != nil {
				early = append(early, e)
			}
		}
		switch n.Method {
		case "turn/started":
			// Starts after the snapshot can race the question prefix reads.
			// Earlier starts are already covered by the fetched turn.
			if !restoringQuestions {
				break
			}
			fallthrough
		case "turn/completed":
			if e := n.eventFor(tid, a); e != nil {
				early = append(early, e)
			}
		case "item/started", "item/completed", "item/agentMessage/delta", "item/plan/delta", "item/reasoning/summaryTextDelta", "item/reasoning/textDelta":
			e := n.eventFor(tid, a)
			if item, ok := e["item"].(entry); ok {
				if (n.Method == "item/started" && item.Changes) || len(item.ask) > 0 || len(item.answered) > 0 {
					early = append(early, e)
				}
				if len(item.ask) == 0 && (item.Role == "assistant" || item.Role == "plan" || item.Role == "reasoning") {
					partial.observe(n.Params.TurnID, item, e["kind"] == "delta")
				}
			}
		}
		if e := n.reviewEvent(tid, a, c.pid); e != nil {
			early = append(early, e)
		}
	}

	q := r.URL.Query()
	itemWindow := parseSyncItemWindow(q.Get("itemWindow"))
	sinceRev := q.Get("sinceRev")
	anchorTurn := q.Get("anchorTurn")
	anchorItem := q.Get("anchorItem")
	// A tail delta cannot replace earlier cached messages rendered with a
	// different grant, without unanswered-question labels, or with the old
	// desktop image wrapper. Refresh the window once.
	if len(sinceRev) > 256 ||
		(sinceRev != "" && (!strings.HasPrefix(sinceRev, syncProjection) || !strings.HasSuffix(sinceRev, syncRevisionSuffix(a)))) {
		sinceRev, anchorTurn, anchorItem = "", "", ""
	}
	if !validEntityID(anchorTurn) {
		anchorTurn = ""
	}
	if !validEntityID(anchorItem) {
		anchorItem = ""
	}

	sc := g.getSyncCache()
	supports := sc.supportsModesCached(c)
	settings, err := c.resumeSettings(tid)
	if err != nil {
		fail(w, err)
		return
	}
	if err := g.checkOwner(c, device, a); err != nil {
		fail(w, err)
		return
	}

	effectiveRev := formatSyncRevision(settings.itemsRevision, a)
	cacheKey := historyCacheKey{
		pid:        c.pid,
		account:    a.Account,
		threadID:   tid,
		cursor:     "",
		itemWindow: itemWindow,
		cmdDetails: a.allowsCommandDetails(),
		richTools:  a.allowsRichTools(),
	}

	var (
		useSyncEvent bool
		syncPayload  wire
		initial      history
		latest       turn
		replayEvents []wire
	)

	// Fast Path 1: Client already holds the exact persisted itemsRevision for this grant.
	if itemWindow > 0 && sinceRev != "" && effectiveRev != "" && sinceRev == effectiveRev {
		if settings.threadStatus != "active" {
			useSyncEvent = true
			syncPayload = wire{
				"kind":          "sync",
				"unchanged":     true,
				"itemsRevision": effectiveRev,
			}
		} else if anchorTurn != "" && anchorItem != "" {
			// Active thread with identical persisted revision: do a tiny tail read (~2ms)
			// to catch any in-flight item update and seed pending async questions cleanly.
			if delta, deltaRev, ok := c.historyDeltaFor(tid, a, anchorTurn, anchorItem, itemWindow); ok {
				if rev := formatSyncRevision(deltaRev, a); rev != "" {
					effectiveRev = rev
				}
				partial.mergeTurn(&delta)
				latest = delta
				useSyncEvent = true
				syncPayload = wire{
					"kind":          "sync",
					"itemsRevision": effectiveRev,
					"turn":          delta,
				}
			}
		}
	}

	// Fast Path 2: Client is behind on the same active turn — fetch only new items after anchorItem.
	if !useSyncEvent && itemWindow > 0 && anchorTurn != "" && anchorItem != "" {
		if delta, deltaRev, ok := c.historyDeltaFor(tid, a, anchorTurn, anchorItem, itemWindow); ok {
			// iOS omits sinceRev while running. An anchor-only delta cannot
			// certify older cached rows. Leave their revision for the next open.
			if sinceRev == "" {
				effectiveRev = ""
			} else if rev := formatSyncRevision(deltaRev, a); rev != "" {
				effectiveRev = rev
			}
			partial.mergeTurn(&delta)
			latest = delta
			useSyncEvent = true
			syncPayload = wire{
				"kind":          "sync",
				"itemsRevision": effectiveRev,
				"turn":          delta,
			}
		}
	}

	// Standard Path: Serve from gateway syncCache if revision matches, else fetch windowed/full history.
	if !useSyncEvent {
		if cached, hit := sc.getHistory(cacheKey, settings.itemsRevision); hit && cached.matchesStatus(settings.threadStatus) {
			initial = cached
		} else if itemWindow > 0 {
			initial, err = c.historyWindowedFor(tid, a, itemWindow)
			if err != nil {
				fail(w, err)
				return
			}
			revToCache := initial.ItemsRevision
			if revToCache == "" {
				revToCache = settings.itemsRevision
			}
			sc.putHistory(cacheKey, revToCache, initial)
			if rev := formatSyncRevision(revToCache, a); rev != "" {
				effectiveRev = rev
			}
		} else {
			initial, err = c.historyFor(tid, "", a)
			if err != nil {
				fail(w, err)
				return
			}
			sc.putHistory(cacheKey, settings.itemsRevision, initial)
		}
		initial.ItemsRevision = effectiveRev
		partial.merge(initial)
		if len(initial.Turns) > 0 {
			latest = initial.Turns[len(initial.Turns)-1]
		}
	} else if latest.ID == "" {
		// When sync returned unchanged=true without a delta turn, emit any
		// partial text observed for anchorTurn; delta turns already ran partial.mergeTurn.
		replayEvents = partial.asEvents(anchorTurn)
	}

	questionAnchor := ""
	if useSyncEvent && latest.ID != "" {
		questionAnchor = anchorItem
	}
	restoringQuestions = true
	questions := c.restoreQuestions(tid, &latest, questionAnchor)
	if questionAnchor != "" {
		syncPayload["turn"] = latest
	}

	// Read the desktop tip before folding early notifications. This optional
	// read can itself observe a new turn while restoring a cached conversation.
	predictionLatest := latest
	var gate *predictionGate
	var predictionConn net.Conn
	if !stale && validEntityID(tid) && a.permits(tid) {
		if conn := c.predictionSocket(r.Context(), g.dir); conn != nil {
			defer conn.Close()
			if subscribePredictions(conn, tid) == nil {
				if syncPayload["unchanged"] == true && settings.threadStatus == "idle" {
					predictionLatest = c.predictionHead(tid, settings.itemsRevision)
				}
				gate = &predictionGate{current: predictionLatest.ID}
				if settings.threadStatus != "active" {
					gate.advance(predictionLatest)
				}
				predictionConn = conn
			}
		}
	}

	// A desktop reply or completion can race any of the reads above. Fold
	// these into the initial form state before offering anything actionable.
	replay := early[:0]
	for _, e := range early {
		if item, ok := e["item"].(entry); ok && (len(item.ask) > 0 || len(item.answered) > 0) {
			if e["turnId"] != questions.turn {
				continue
			}
			questions.observe(item)
		}
		if t, ok := e["turn"].(turn); ok {
			switch {
			case t.Status == "inProgress" && t.ID != questions.turn:
				// Replay the new turn before its form so the phone can verify the turn ID.
			case t.ID == questions.turn && settled(t.Status):
				questions.finish(&t)
				e["turn"] = t
			default:
				continue
			}
			questions = questionsFor(tid, c.pid, t)
			if gate != nil {
				gate.advance(t)
				predictionLatest = t
			}
		}
		replay = append(replay, e)
	}

	c.observe = nil
	partial = pendingText{}
	if stale {
		// account/updated can also mean a token refresh. Discard this
		// snapshot and require a new, fully checked subscription.
		g.invalidate()
		sc.invalidateThread(tid)
		fail(w, errDesktopUnavailable)
		return
	}
	c.ws.SetReadDeadline(time.Time{})
	w.Header().Set("Content-Type", "application/x-ndjson")
	controller := http.NewResponseController(w)
	send := func(event wire) bool {
		if g.accessFor(device, a.Account) != a || !g.routeAllowsReq(r, device) {
			return false
		}
		_ = controller.SetWriteDeadline(time.Now().Add(20 * time.Second))
		return json.NewEncoder(w).Encode(event) == nil && controller.Flush() == nil
	}

	attachCapabilities := func(evt wire) {
		evt["canReadChanges"] = a.Changes
		evt["canSearchFiles"] = a.Files
		evt["canReadWorkspace"] = a.Workspace && a.Files
		evt["canReadDocuments"] = a.permitsWorkspace(tid, "document")
		evt["canCompact"] = a.Compact
		evt["settings"] = settings.visible()
		evt["canSwitchMode"] = supports
		evt["canFork"] = a.Scope == "*"
		evt["isFork"] = settings.isFork
		if effectiveRev != "" {
			evt["itemsRevision"] = effectiveRev
		}
		if settings.forkedFromID != "" && a.Scope == "*" {
			evt["forkParentId"] = settings.forkedFromID
		}
	}

	if useSyncEvent {
		attachCapabilities(syncPayload)
		if !send(syncPayload) {
			return
		}
		for _, re := range replayEvents {
			if !send(re) {
				return
			}
		}
	} else {
		snap := wire{
			"kind":    "snapshot",
			"history": initial,
		}
		attachCapabilities(snap)
		if !send(snap) {
			return
		}
	}

	for _, e := range replay {
		if !send(e) {
			return
		}
	}
	for _, r := range questions.pending() {
		if !send(wire{"kind": "review", "review": r}) {
			return
		}
	}
	deliver := func(e wire) bool {
		if t, ok := e["turn"].(turn); ok && settled(t.Status) {
			questions.finish(&t)
			e["turn"] = t
		}
		if !send(e) {
			return false
		}
		for _, change := range questions.changes(e) {
			if !send(change) {
				return false
			}
		}
		return true
	}
	streamStart := time.Now()
	closeReason := "unknown"
	var readerCloseReason atomic.Value
	defer func() {
		log.Printf("events: stream closed reason=%s duration=%s windowed=%t syncFastPath=%t",
			closeReason, time.Since(streamStart).Round(time.Millisecond), itemWindow > 0, useSyncEvent)
	}()

	stop := make(chan struct{})
	defer close(stop)
	var predictions <-chan struct{}
	if gate != nil {
		gate.sent(predictionLatest)
		predictions = gate.watch(predictionConn, tid)
	}
	sendPrediction := func() bool {
		if e := gate.next(); e != nil && readerCloseReason.Load() == nil && r.Context().Err() == nil && !send(e) {
			closeReason = "prediction_delivery_failed"
			return false
		}
		return true
	}
	updates := make(chan wire, 32)
	go func() {
		defer close(updates)
		var outLimit outputLimiter
		for {
			var n notification
			if c.ws.ReadJSON(&n) != nil {
				readerCloseReason.Store("upstream_eof")
				return
			}
			if n.Method == "account/updated" || ((n.Method == "thread/archived" || n.Method == "thread/deleted") && n.Params.ThreadID == tid) {
				if n.Method == "account/updated" {
					readerCloseReason.Store("account_updated")
					g.invalidateOverviewAux()
				} else if n.Method == "thread/archived" {
					readerCloseReason.Store("thread_archived")
					g.invalidateArchivedCache()
				} else {
					readerCloseReason.Store("thread_deleted")
					g.invalidateArchivedCache()
				}
				if n.Method == "thread/archived" || n.Method == "thread/deleted" {
					g.forgetThread(tid)
					sc.invalidateThread(tid)
				}
				g.invalidate()
				return
			}
			if n.Method == "thread/section/changed" {
				g.invalidateSectionsCache()
				g.invalidate()
			} else if n.Method == "thread/readState/changed" || n.Method == "thread/name/updated" ||
				n.Method == "project/changed" || n.Method == "thread/project/updated" {
				g.invalidate()
			}
			e := n.reviewEvent(tid, a, c.pid)
			if e == nil {
				e = n.eventFor(tid, a)
				if e != nil && n.Method == "item/commandExecution/outputDelta" {
					var keep bool
					e, keep = outLimit.trim(e)
					if !keep {
						e = nil
					}
				}
			}
			if e != nil {
				if gate != nil {
					if t, ok := e["turn"].(turn); ok {
						gate.advance(t)
					}
				}
				select {
				case updates <- e:
				case <-stop:
					return
				}
			}
		}
	}()
	ticker := time.NewTicker(8 * time.Second)
	defer ticker.Stop()
	renewDur := 4 * time.Minute
	if itemWindow > 0 {
		renewDur = 12 * time.Minute
	}
	renew := time.NewTimer(renewDur)
	defer renew.Stop()
	for {
		select {
		case <-r.Context().Done():
			closeReason = "client_closed"
			return
		case <-renew.C:
			closeReason = "renew_timeout"
			return
		case <-ticker.C:
			if !send(wire{"kind": "ping"}) {
				if g.accessFor(device, a.Account) != a || !g.routeAllowsReq(r, device) {
					closeReason = "access_changed"
				} else {
					closeReason = "ping_write_failed"
				}
				return
			}
		case _, ok := <-predictions:
			if !ok {
				predictions = nil
			}
			if !sendPrediction() {
				return
			}
		case e, ok := <-updates:
			if !ok {
				if rsn, has := readerCloseReason.Load().(string); has && rsn != "" {
					closeReason = rsn
				} else {
					closeReason = "upstream_closed"
				}
				return
			}
			if !deliver(e) {
				if g.accessFor(device, a.Account) != a || !g.routeAllowsReq(r, device) {
					closeReason = "access_changed"
				} else {
					closeReason = "deliver_failed"
				}
				return
			}
			if t, ok := e["turn"].(turn); ok {
				g.invalidate()
				if gate != nil {
					gate.sent(t)
					if !sendPrediction() {
						return
					}
				}
			}
		}
	}
}
