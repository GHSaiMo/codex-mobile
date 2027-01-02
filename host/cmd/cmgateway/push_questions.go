package main

import (
	"context"
	"encoding/json"
	"errors"
	"slices"
)

// Async prompts have no request ID or waitingOnUserInput transition. The
// watcher is not subscribed to each conversation, so item events only shorten
// the time to the next read. Never trust a notice alone to authorize a push.
const asyncPushPrefix = "async-question:"

func questionUpdate(n wsRPCNotice) bool {
	if n.method != "item/completed" {
		return false
	}
	var p struct {
		Item struct{ Type, Delivery string }
	}
	return json.Unmarshal(n.params, &p) == nil && (p.Item.Type == "userMessage" ||
		(p.Item.Type == "agentMessage" && p.Item.Delivery == "async"))
}

type questionWatch struct {
	account string
	active  map[string]*watchedQuestions
	start   int
}

type watchedQuestions struct {
	set              questionSet
	revision, anchor string
	pending          []string
	baseline         bool
}

type questionRead func(context.Context, string, any, any) error

// Keep the notification baseline across a transport reconnect. The new
// server must independently confirm which questions are still actionable.
func (w *questionWatch) disconnect() {
	for _, q := range w.active {
		*q = watchedQuestions{pending: q.pending, baseline: q.baseline}
	}
}

func questionHead(ctx context.Context, read questionRead, thread string) (turn, revision string) {
	var page struct {
		ItemsRevision string
		Data          []struct{ ID, Status string }
	}
	params := wire{"threadId": thread, "limit": 1, "sortDirection": "desc", "itemsView": "notLoaded"}
	if read(ctx, "thread/turns/list", params, &page) != nil || len(page.Data) != 1 || page.Data[0].Status != "inProgress" || !validEntityID(page.Data[0].ID) {
		return "", ""
	}
	return page.Data[0].ID, page.ItemsRevision
}

// Read only the current turn header and items appended since the last scan.
// A missing anchor (e.g. after rollback) forces a clean read on the next poll.
func (w *watchedQuestions) update(ctx context.Context, read questionRead, thread string) bool {
	turn, revision := questionHead(ctx, read, thread)
	if turn == "" {
		return false
	}
	if w.set.turn != turn {
		w.set = questionSet{thread: thread, turn: turn}
		w.revision, w.anchor = "", ""
	}
	if w.revision != "" && revision == w.revision {
		return true
	}

	// A turn can complete, or a desktop answer/tool item can arrive, while paging.
	// Allow one fast incremental catch-up when the same turn is still active so
	// busy tool streams do not transiently drop pendingQuestionIDs.
	for attempt := 0; attempt < 2; attempt++ {
		query := wire{"threadId": thread, "turnId": turn, "limit": defaultTurnItemsLimit,
			"sortDirection": "asc", "deferImages": true, "deferOutput": defaultDeferOutput}
		if w.anchor != "" {
			query["cursor"] = wire{"type": "item", "itemId": w.anchor}
		}
		for {
			var items threadItemsListResp
			if ctx.Err() != nil {
				return false
			}
			if err := read(ctx, "thread/items/list", query, &items); err != nil || items.Data == nil {
				if errors.Is(err, errRPC) {
					w.set = questionSet{}
				}
				return false
			}
			for _, row := range items.Data {
				var item struct{ ID string }
				if row.TurnID != turn || json.Unmarshal(row.Item, &item) != nil || !validEntityID(item.ID) {
					return false
				}
				w.set.observeRaw(row.Item)
				w.anchor = item.ID
			}
			if items.NextCursor == "" {
				break
			}
			if len(items.Data) == 0 || len(items.NextCursor) > 4096 || items.NextCursor == query["cursor"] {
				return false
			}
			query["cursor"] = items.NextCursor
		}
		if len(w.set.items) == 0 {
			w.revision = revision
			return true
		}
		t, rev := questionHead(ctx, read, thread)
		if t != turn {
			return false
		}
		if rev == revision {
			w.revision = revision
			return true
		}
		revision = rev
	}
	return false
}

func (w *questionWatch) poll(ctx context.Context, pm *pushManager, account string, threads []threadSummary, read questionRead, valid func() bool) {
	check, cancel := context.WithTimeout(ctx, overviewEnrichTimeout)
	defer cancel()
	seed := w.account != account || w.active == nil
	if seed {
		w.active = nil
	}
	next := make(map[string]*watchedQuestions)
	pending := make(map[string][]string)
	// Rotate the first read so a slow conversation cannot starve the rest.
	for i := range threads {
		t := threads[(w.start+i)%len(threads)]
		if t.Status.Type != "active" || t.Ephemeral || t.ParentThreadID != "" || t.AttachedToThreadID != "" ||
			!validEntityID(t.ID) || t.ID == "." || t.ID == ".." || next[t.ID] != nil {
			continue
		}
		q := w.active[t.ID]
		if q == nil {
			q = &watchedQuestions{baseline: seed}
		}
		next[t.ID] = q
		pending[t.ID] = nil // unknown until the complete read succeeds
		if check.Err() != nil || !valid() || !q.update(check, read, t.ID) {
			continue
		}
		ids := []string{}
		for _, r := range q.set.pending() {
			ids = append(ids, r.ID)
		}
		pending[t.ID] = ids
	}
	if !valid() || ctx.Err() != nil {
		pm.clearPendingQuestions()
		return
	}
	w.account, w.active = account, next
	if len(threads) > 0 {
		w.start = (w.start + 1) % len(threads)
	}
	pm.stateMu.Lock()
	pm.questionIDs = pending
	pm.stateMu.Unlock()
	for thread, ids := range pending {
		if ids == nil {
			continue
		}
		q := next[thread]
		pm.stateMu.Lock()
		state := pm.threads[thread]
		pm.stateMu.Unlock()
		for _, id := range ids {
			if !valid() || ctx.Err() != nil {
				pm.clearPendingQuestions()
				return
			}
			if q.baseline || slices.Contains(q.pending, id) || !isWatchedActiveState(state.State) {
				continue
			}
			// The transcript and choices stay on the host. External channels
			// receive the standard localized question alert and conversation link.
			pm.dispatchEvent(ctx, "question", asyncPushPrefix+id, pm.buildEventPayload("question", thread, state.Title, "", ""))
		}
		q.pending, q.baseline = ids, false
	}
}

func (pm *pushManager) clearPendingQuestions() {
	pm.stateMu.Lock()
	pm.questionIDs = nil
	pm.stateMu.Unlock()
}

// The same snapshot powers local alerts, even without external channels.
// Never mutate the overview shared across paired devices.
func (pm *pushManager) addPendingQuestions(chats []Chat, a access) {
	pm.stateMu.Lock()
	defer pm.stateMu.Unlock()
	if pm.account != a.Account {
		return
	}
	for i, ch := range chats {
		if ch.Active && a.permits(ch.ID) {
			chats[i].PendingQuestionIDs = pm.questionIDs[ch.ID]
		}
	}
}
