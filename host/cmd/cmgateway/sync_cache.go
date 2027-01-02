package main

import (
	"encoding/json"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	defaultSyncItemWindow  = 200
	minSyncItemWindow      = 40
	maxSyncItemWindow      = 400
	defaultTurnItemsLimit  = 120
	maxTurnItemsLimit      = 200
	maxHistoryCacheEntries = 32
	maxChangesPageEntries  = 32
	maxChangesTurnEntries  = 256
	syncCacheTTL           = 5 * time.Minute
)

type historyCacheKey struct {
	pid        int
	account    string
	threadID   string
	cursor     string
	itemWindow int
	cmdDetails bool
	richTools  bool
}

type cachedHistoryEntry struct {
	itemsRevision string
	value         history
	cachedAt      time.Time
	lastUsed      time.Time
}

type changesPageCacheKey struct {
	pid      int
	account  string
	threadID string
	cursor   string
}

type cachedChangesPageEntry struct {
	itemsRevision string
	value         appliedPage
	cachedAt      time.Time
	lastUsed      time.Time
}

type changesTurnCacheKey struct {
	pid      int
	account  string
	threadID string
	turnID   string
}

type cachedChangesTurnEntry struct {
	items    []appliedChange
	partial  bool
	lastUsed time.Time
}

type syncCache struct {
	mu            sync.Mutex
	history       map[historyCacheKey]*cachedHistoryEntry
	changesPages  map[changesPageCacheKey]*cachedChangesPageEntry
	changesTurns  map[changesTurnCacheKey]*cachedChangesTurnEntry
	modesPID      int
	modesValue    bool
	modesCachedAt time.Time
}

func (g *gateway) getSyncCache() *syncCache {
	g.syncMu.Lock()
	defer g.syncMu.Unlock()
	if g.sync == nil {
		g.sync = &syncCache{
			history:      make(map[historyCacheKey]*cachedHistoryEntry),
			changesPages: make(map[changesPageCacheKey]*cachedChangesPageEntry),
			changesTurns: make(map[changesTurnCacheKey]*cachedChangesTurnEntry),
		}
	}
	return g.sync
}

func (sc *syncCache) supportsModesCached(c *rpc) bool {
	if c.pid <= 0 {
		return c.supportsModes()
	}
	now := time.Now()
	sc.mu.Lock()
	if sc.modesPID == c.pid && now.Sub(sc.modesCachedAt) < 10*time.Minute {
		v := sc.modesValue
		sc.mu.Unlock()
		return v
	}
	sc.mu.Unlock()

	v := c.supportsModes()
	sc.mu.Lock()
	sc.modesPID = c.pid
	sc.modesValue = v
	sc.modesCachedAt = time.Now()
	sc.mu.Unlock()
	return v
}

func cloneTurn(src turn) turn {
	out := src
	if src.Items != nil {
		out.Items = make([]entry, len(src.Items))
		for i, it := range src.Items {
			cp := it
			if len(it.Images) > 0 {
				cp.Images = append([]imageRef(nil), it.Images...)
			}
			if len(it.ask) > 0 {
				cp.ask = append([]asyncQuestion(nil), it.ask...)
			}
			if len(it.answered) > 0 {
				cp.answered = append([]questionAnswer(nil), it.answered...)
			}
			out.Items[i] = cp
		}
	}
	return out
}

func cloneHistory(src history) history {
	out := src
	if src.Turns != nil {
		out.Turns = make([]turn, len(src.Turns))
		for i, t := range src.Turns {
			out.Turns[i] = cloneTurn(t)
		}
	}
	return out
}

// A status-only transition need not change the persisted item revision.
func (h history) matchesStatus(status string) bool {
	if status == "" || len(h.Turns) == 0 {
		return true
	}
	return (h.Turns[len(h.Turns)-1].Status == "inProgress") == (status == "active")
}

func cloneAppliedPage(src appliedPage) appliedPage {
	out := src
	if src.Items != nil {
		out.Items = append([]appliedChange(nil), src.Items...)
	}
	return out
}

func (sc *syncCache) getHistory(key historyCacheKey, itemsRevision string) (history, bool) {
	if key.pid <= 0 || key.account == "" || itemsRevision == "" {
		return history{}, false
	}
	now := time.Now()
	sc.mu.Lock()
	defer sc.mu.Unlock()
	e, ok := sc.history[key]
	if !ok || e.itemsRevision != itemsRevision || now.Sub(e.cachedAt) > syncCacheTTL {
		return history{}, false
	}
	e.lastUsed = now
	return cloneHistory(e.value), true
}

func (sc *syncCache) putHistory(key historyCacheKey, itemsRevision string, h history) {
	if key.pid <= 0 || key.account == "" || itemsRevision == "" {
		return
	}
	now := time.Now()
	sc.mu.Lock()
	defer sc.mu.Unlock()
	if len(sc.history) >= maxHistoryCacheEntries {
		var oldestKey historyCacheKey
		var oldestTime time.Time
		first := true
		for k, v := range sc.history {
			if first || v.lastUsed.Before(oldestTime) {
				oldestKey = k
				oldestTime = v.lastUsed
				first = false
			}
		}
		if !first {
			delete(sc.history, oldestKey)
		}
	}
	h.ItemsRevision = itemsRevision
	sc.history[key] = &cachedHistoryEntry{
		itemsRevision: itemsRevision,
		value:         cloneHistory(h),
		cachedAt:      now,
		lastUsed:      now,
	}
}

func (sc *syncCache) invalidateThread(threadID string) {
	if threadID == "" {
		return
	}
	sc.mu.Lock()
	defer sc.mu.Unlock()
	for k := range sc.history {
		if k.threadID == threadID {
			delete(sc.history, k)
		}
	}
	for k := range sc.changesPages {
		if k.threadID == threadID {
			delete(sc.changesPages, k)
		}
	}
	for k := range sc.changesTurns {
		if k.threadID == threadID {
			delete(sc.changesTurns, k)
		}
	}
}

func (sc *syncCache) getChangesPage(key changesPageCacheKey, itemsRevision string) (appliedPage, bool) {
	if key.pid <= 0 || key.account == "" || itemsRevision == "" {
		return appliedPage{}, false
	}
	now := time.Now()
	sc.mu.Lock()
	defer sc.mu.Unlock()
	e, ok := sc.changesPages[key]
	if !ok || e.itemsRevision != itemsRevision || now.Sub(e.cachedAt) > syncCacheTTL {
		return appliedPage{}, false
	}
	e.lastUsed = now
	return cloneAppliedPage(e.value), true
}

func (sc *syncCache) putChangesPage(key changesPageCacheKey, itemsRevision string, page appliedPage) {
	if key.pid <= 0 || key.account == "" || itemsRevision == "" {
		return
	}
	now := time.Now()
	sc.mu.Lock()
	defer sc.mu.Unlock()
	if len(sc.changesPages) >= maxChangesPageEntries {
		var oldestKey changesPageCacheKey
		var oldestTime time.Time
		first := true
		for k, v := range sc.changesPages {
			if first || v.lastUsed.Before(oldestTime) {
				oldestKey = k
				oldestTime = v.lastUsed
				first = false
			}
		}
		if !first {
			delete(sc.changesPages, oldestKey)
		}
	}
	sc.changesPages[key] = &cachedChangesPageEntry{
		itemsRevision: itemsRevision,
		value:         cloneAppliedPage(page),
		cachedAt:      now,
		lastUsed:      now,
	}
}

func (sc *syncCache) getCompletedTurnChanges(key changesTurnCacheKey) ([]appliedChange, bool, bool) {
	if key.pid <= 0 || key.account == "" || key.turnID == "" {
		return nil, false, false
	}
	sc.mu.Lock()
	defer sc.mu.Unlock()
	e, ok := sc.changesTurns[key]
	if !ok {
		return nil, false, false
	}
	e.lastUsed = time.Now()
	return append([]appliedChange(nil), e.items...), e.partial, true
}

func (sc *syncCache) putCompletedTurnChanges(key changesTurnCacheKey, items []appliedChange, partial bool) {
	if key.pid <= 0 || key.account == "" || key.turnID == "" {
		return
	}
	now := time.Now()
	sc.mu.Lock()
	defer sc.mu.Unlock()
	if len(sc.changesTurns) >= maxChangesTurnEntries {
		var oldestKey changesTurnCacheKey
		var oldestTime time.Time
		first := true
		for k, v := range sc.changesTurns {
			if first || v.lastUsed.Before(oldestTime) {
				oldestKey = k
				oldestTime = v.lastUsed
				first = false
			}
		}
		if !first {
			delete(sc.changesTurns, oldestKey)
		}
	}
	sc.changesTurns[key] = &cachedChangesTurnEntry{
		items:    append([]appliedChange(nil), items...),
		partial:  partial,
		lastUsed: now,
	}
}

type rawThreadItemEntry struct {
	TurnID         string          `json:"turnId"`
	OutputDeferred bool            `json:"outputDeferred"`
	Item           json.RawMessage `json:"item"`
}

type threadItemsListResp struct {
	Data       []rawThreadItemEntry `json:"data"`
	NextCursor string               `json:"nextCursor"`
}

type turnItemsPage struct {
	TurnID  string  `json:"turnId"`
	Items   []entry `json:"items"`
	Cursor  string  `json:"cursor"`
	HasMore bool    `json:"hasMore"`
}

var defaultDeferOutput = map[string]bool{
	"commandExecution": true,
	"mcpToolCall":      true,
}

func parseSyncItemWindow(raw string) int {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return 0
	}
	n, err := strconv.Atoi(raw)
	if err != nil || n <= 0 {
		return 0
	}
	if n < minSyncItemWindow {
		return minSyncItemWindow
	}
	if n > maxSyncItemWindow {
		return maxSyncItemWindow
	}
	return n
}

func summaryUserPrompt(rt rawTurn, a access) (entry, bool) {
	for _, raw := range rt.Items {
		if e, ok := displayFor(raw, rt.ID, a); ok && e.Role == "user" {
			return e, true
		}
	}
	return entry{}, false
}

func containsEntryID(items []entry, id string) bool {
	for _, it := range items {
		if it.ID == id {
			return true
		}
	}
	return false
}

func appendTurnError(dst *turn, rt rawTurn) {
	if rt.Error == nil {
		return
	}
	dst.ErrorKind = classifyTurnError(rt.Error)
	errID := rt.ID + "-error"
	if !containsEntryID(dst.Items, errID) {
		dst.Items = append(dst.Items, entry{ID: errID, Role: "error", Text: "本轮执行失败，请在电脑上查看详情。"})
	}
}

// historyWindowedFor loads recent turns using Codex App Server's lightweight
// summary turn headers + bounded item window with deferred command/MCP outputs.
// Falls back cleanly to historyFor when connected to older App Server builds
// that do not implement thread/items/list.
func (c *rpc) historyWindowedFor(id string, a access, itemWindow int) (history, error) {
	if itemWindow < minSyncItemWindow {
		itemWindow = defaultSyncItemWindow
	} else if itemWindow > maxSyncItemWindow {
		itemWindow = maxSyncItemWindow
	}

	var sumPage struct {
		Data          []rawTurn `json:"data"`
		NextCursor    string    `json:"nextCursor"`
		ItemsRevision string    `json:"itemsRevision"`
	}
	if err := c.call("thread/turns/list", wire{
		"threadId":      id,
		"limit":         12,
		"itemsView":     "summary",
		"sortDirection": "desc",
		"deferImages":   true,
	}, &sumPage); err != nil {
		return c.historyFor(id, "", a)
	}
	if len(sumPage.Data) == 0 {
		return history{Turns: []turn{}, Cursor: sumPage.NextCursor, ItemsRevision: sumPage.ItemsRevision}, nil
	}

	latest := sumPage.Data[0]
	var latestItemsResp threadItemsListResp
	if err := c.call("thread/items/list", wire{
		"threadId":      id,
		"turnId":        latest.ID,
		"limit":         itemWindow,
		"sortDirection": "desc",
		"deferImages":   true,
		"deferOutput":   defaultDeferOutput,
	}, &latestItemsResp); err != nil {
		return c.historyFor(id, "", a)
	}

	latestTurn := turn{
		ID:        latest.ID,
		Status:    latest.Status,
		StartedAt: latest.StartedAt,
		Items:     make([]entry, 0, len(latestItemsResp.Data)+2),
	}
	for i := len(latestItemsResp.Data) - 1; i >= 0; i-- {
		rawEntry := latestItemsResp.Data[i]
		if e, ok := displayEntryFor(rawEntry.Item, latest.ID, a, rawEntry.OutputDeferred); ok {
			latestTurn.Items = append(latestTurn.Items, e)
		}
	}
	if latestItemsResp.NextCursor != "" {
		latestTurn.HasMoreItems = true
		latestTurn.ItemsCursor = latestItemsResp.NextCursor
		if prompt, ok := summaryUserPrompt(latest, a); ok && !containsEntryID(latestTurn.Items, prompt.ID) {
			latestTurn.Items = append([]entry{prompt}, latestTurn.Items...)
		}
	}
	appendTurnError(&latestTurn, latest)
	latestTurn.markUnanswered(id)

	// Build remaining turns (summaryPage.Data[1..]) in descending order first, then reverse.
	descTurns := make([]turn, len(sumPage.Data))
	descTurns[0] = latestTurn

	if len(sumPage.Data) > 1 {
		if latestItemsResp.NextCursor != "" || len(latestItemsResp.Data) >= itemWindow {
			// Latest turn alone filled the item window (e.g. a massive active turn).
			// Keep lightweight summary items for earlier turns and mark them expandable on demand.
			for i := 1; i < len(sumPage.Data); i++ {
				t := sumPage.Data[i].viewFor(a)
				t.HasMoreItems = true
				descTurns[i] = t
			}
		} else {
			// Normal conversation: fetch up to itemWindow recent items across the thread in 1 RPC.
			var threadItemsResp threadItemsListResp
			if err := c.call("thread/items/list", wire{
				"threadId":      id,
				"limit":         itemWindow,
				"sortDirection": "desc",
				"deferImages":   true,
				"deferOutput":   defaultDeferOutput,
			}, &threadItemsResp); err != nil {
				for i := 1; i < len(sumPage.Data); i++ {
					t := sumPage.Data[i].viewFor(a)
					t.HasMoreItems = true
					descTurns[i] = t
				}
			} else {
				turnIdxByID := make(map[string]int, len(sumPage.Data))
				for i, rt := range sumPage.Data {
					turnIdxByID[rt.ID] = i
				}
				grouped := make([][]entry, len(sumPage.Data))
				oldestHitIdx := 0
				for i := len(threadItemsResp.Data) - 1; i >= 0; i-- {
					rawEntry := threadItemsResp.Data[i]
					idx, ok := turnIdxByID[rawEntry.TurnID]
					if !ok || idx == 0 {
						continue
					}
					if idx > oldestHitIdx {
						oldestHitIdx = idx
					}
					if e, ok := displayEntryFor(rawEntry.Item, rawEntry.TurnID, a, rawEntry.OutputDeferred); ok {
						grouped[idx] = append(grouped[idx], e)
					}
				}
				for i := 1; i < len(sumPage.Data); i++ {
					rt := sumPage.Data[i]
					switch {
					case threadItemsResp.NextCursor == "" || i < oldestHitIdx:
						t := turn{ID: rt.ID, Status: rt.Status, StartedAt: rt.StartedAt, Items: grouped[i]}
						if t.Items == nil {
							t.Items = []entry{}
						}
						if len(t.Items) == 0 && len(rt.Items) > 0 {
							t = rt.viewFor(a)
						} else {
							appendTurnError(&t, rt)
							t.markUnanswered(id)
						}
						descTurns[i] = t
					case i == oldestHitIdx:
						t := turn{ID: rt.ID, Status: rt.Status, StartedAt: rt.StartedAt, Items: grouped[i], HasMoreItems: true}
						if t.Items == nil {
							t.Items = []entry{}
						}
						if prompt, ok := summaryUserPrompt(rt, a); ok && !containsEntryID(t.Items, prompt.ID) {
							t.Items = append([]entry{prompt}, t.Items...)
						}
						appendTurnError(&t, rt)
						descTurns[i] = t
					default:
						t := rt.viewFor(a)
						t.HasMoreItems = true
						descTurns[i] = t
					}
				}
			}
		}
	}

	out := history{
		Turns:         make([]turn, 0, len(descTurns)),
		Cursor:        sumPage.NextCursor,
		ItemsRevision: sumPage.ItemsRevision,
	}
	for i := len(descTurns) - 1; i >= 0; i-- {
		out.Turns = append(out.Turns, descTurns[i])
	}
	return out, nil
}

// historyDeltaFor attempts to catch up a client that already holds cached turns up to
// (anchorTurn, anchorItem) by fetching only updated/new items inside anchorTurn.
// Returns (deltaTurn, itemsRevision, ok). When ok is false, the caller should emit a full
// (windowed) snapshot instead.
func (c *rpc) historyDeltaFor(id string, a access, anchorTurn, anchorItem string, limit int) (turn, string, bool) {
	if anchorTurn == "" || anchorItem == "" {
		return turn{}, "", false
	}
	if limit < minSyncItemWindow {
		limit = defaultSyncItemWindow
	} else if limit > maxSyncItemWindow {
		limit = maxSyncItemWindow
	}

	var headPage struct {
		Data          []rawTurn `json:"data"`
		ItemsRevision string    `json:"itemsRevision"`
	}
	if err := c.call("thread/turns/list", wire{
		"threadId":      id,
		"limit":         2,
		"itemsView":     "notLoaded",
		"sortDirection": "desc",
	}, &headPage); err != nil || len(headPage.Data) == 0 {
		return turn{}, "", false
	}
	latest := headPage.Data[0]
	if latest.ID != anchorTurn {
		return turn{}, "", false
	}

	// Re-read the anchor item itself in case it transitioned from inProgress -> completed
	// or accumulated streaming text before settling.
	var anchorRead struct {
		Data []rawThreadItemEntry `json:"data"`
	}
	if err := c.call("thread/items/read", wire{
		"threadId":    id,
		"turnId":      anchorTurn,
		"itemIds":     []string{anchorItem},
		"deferImages": true,
		"deferOutput": defaultDeferOutput,
	}, &anchorRead); err != nil || len(anchorRead.Data) == 0 {
		return turn{}, "", false
	}

	var afterPage threadItemsListResp
	if err := c.call("thread/items/list", wire{
		"threadId":      id,
		"turnId":        anchorTurn,
		"cursor":        wire{"type": "item", "itemId": anchorItem},
		"limit":         limit,
		"sortDirection": "asc",
		"deferImages":   true,
		"deferOutput":   defaultDeferOutput,
	}, &afterPage); err != nil || afterPage.NextCursor != "" {
		return turn{}, "", false
	}

	delta := turn{
		ID:        latest.ID,
		Status:    latest.Status,
		StartedAt: latest.StartedAt,
		Items:     make([]entry, 0, len(afterPage.Data)+1),
	}
	for _, rawEntry := range anchorRead.Data {
		if e, ok := displayEntryFor(rawEntry.Item, anchorTurn, a, rawEntry.OutputDeferred); ok {
			delta.Items = append(delta.Items, e)
		}
	}
	for _, rawEntry := range afterPage.Data {
		if e, ok := displayEntryFor(rawEntry.Item, anchorTurn, a, rawEntry.OutputDeferred); ok {
			if !containsEntryID(delta.Items, e.ID) {
				delta.Items = append(delta.Items, e)
			}
		}
	}
	appendTurnError(&delta, latest)
	return delta, headPage.ItemsRevision, true
}

// turnItemsPage serves GET /v1/items?thread=<tid>&turn=<turnId>&cursor=<c>&before=<itemId>&limit=<N>.
func (c *rpc) turnItemsPage(tid, turnID, cursor, beforeItem string, limit int, a access) (turnItemsPage, error) {
	if !validEntityID(turnID) || len(cursor) > 4096 || (beforeItem != "" && !validEntityID(beforeItem)) {
		return turnItemsPage{}, errInput
	}
	if limit <= 0 {
		limit = defaultTurnItemsLimit
	} else if limit > maxTurnItemsLimit {
		limit = maxTurnItemsLimit
	}
	params := wire{
		"threadId":      tid,
		"turnId":        turnID,
		"limit":         limit,
		"sortDirection": "desc",
		"deferImages":   true,
		"deferOutput":   defaultDeferOutput,
	}
	if cursor != "" {
		params["cursor"] = cursor
	} else if beforeItem != "" {
		params["cursor"] = wire{"type": "item", "itemId": beforeItem}
	}
	var resp threadItemsListResp
	if err := c.call("thread/items/list", params, &resp); err != nil {
		return turnItemsPage{}, err
	}
	items := make([]entry, 0, len(resp.Data))
	for i := len(resp.Data) - 1; i >= 0; i-- {
		rawEntry := resp.Data[i]
		if rawEntry.TurnID != turnID {
			return turnItemsPage{}, errChanged
		}
		if e, ok := displayEntryFor(rawEntry.Item, turnID, a, rawEntry.OutputDeferred); ok {
			items = append(items, e)
		}
	}
	c.markPageQuestions(tid, turnID, items)
	return turnItemsPage{
		TurnID:  turnID,
		Items:   items,
		Cursor:  resp.NextCursor,
		HasMore: resp.NextCursor != "",
	}, nil
}

// readSingleItem serves GET /v1/item?thread=<tid>&turn=<turnId>&item=<itemId>
// to hydrate deferred command/MCP output on demand while strictly enforcing access grants.
func (c *rpc) readSingleItem(tid, turnID, itemID string, a access) (entry, error) {
	if !validEntityID(turnID) || !validEntityID(itemID) {
		return entry{}, errInput
	}
	var resp struct {
		Data []rawThreadItemEntry `json:"data"`
	}
	if err := c.call("thread/items/read", wire{
		"threadId":    tid,
		"turnId":      turnID,
		"itemIds":     []string{itemID},
		"deferImages": true,
	}, &resp); err != nil {
		return entry{}, err
	}
	for _, rawEntry := range resp.Data {
		if e, ok := displayEntryFor(rawEntry.Item, turnID, a, false); ok && e.ID == itemID {
			return e, nil
		}
	}
	return entry{}, errChanged
}

// cachedAppliedChanges avoids re-reading tens of megabytes of thread history when
// the thread's itemsRevision has not changed, and memoizes immutable completed turns.
func (g *gateway) cachedAppliedChanges(c *rpc, a access, thread, cursor string) (appliedPage, error) {
	if len(cursor) > 4096 {
		return appliedPage{Items: []appliedChange{}}, errInput
	}
	sc := g.getSyncCache()
	var rev string
	if c.pid > 0 && a.Account != "" {
		var probe struct {
			ItemsRevision string `json:"itemsRevision"`
		}
		if c.call("thread/turns/list", wire{
			"threadId":      thread,
			"limit":         1,
			"itemsView":     "notLoaded",
			"sortDirection": "desc",
		}, &probe) == nil {
			rev = probe.ItemsRevision
		}
	}
	pageKey := changesPageCacheKey{pid: c.pid, account: a.Account, threadID: thread, cursor: cursor}
	if cached, ok := sc.getChangesPage(pageKey, rev); ok {
		return cached, nil
	}

	result := appliedPage{Items: []appliedChange{}}
	cur := cursor
	for range 4 {
		var page struct {
			Data       []rawTurn
			NextCursor string
		}
		params := wire{"threadId": thread, "sortDirection": "desc", "limit": 12, "itemsView": "full", "deferImages": true}
		if cur != "" {
			params["cursor"] = cur
		}
		if err := c.call("thread/turns/list", params, &page); err != nil {
			return appliedPage{}, err
		}
		for _, t := range page.Data {
			if t.ID == "" {
				continue
			}
			turnKey := changesTurnCacheKey{pid: c.pid, account: a.Account, threadID: thread, turnID: t.ID}
			if t.Status == "completed" {
				if cachedItems, cachedPartial, hit := sc.getCompletedTurnChanges(turnKey); hit {
					if cachedPartial {
						result.Partial = true
					}
					for _, item := range cachedItems {
						if len(result.Items) >= 400 {
							result.Partial = true
							break
						}
						result.Items = append(result.Items, item)
					}
					continue
				}
				var turnOnly appliedPage
				turnOnly.appendTurn(t)
				sc.putCompletedTurnChanges(turnKey, turnOnly.Items, turnOnly.Partial)
				if turnOnly.Partial {
					result.Partial = true
				}
				for _, item := range turnOnly.Items {
					if len(result.Items) >= 400 {
						result.Partial = true
						break
					}
					result.Items = append(result.Items, item)
				}
				continue
			}
			result.appendTurn(t)
		}
		result.Cursor = page.NextCursor
		if result.Cursor != "" && (result.Cursor == cur || len(result.Cursor) > 4096) {
			return appliedPage{}, errChanged
		}
		if result.Cursor == "" || len(result.Items) > 0 {
			break
		}
		cur = result.Cursor
	}
	sc.putChangesPage(pageKey, rev, result)
	return result, nil
}
