package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"regexp"
	"slices"
	"strings"
	"time"
)

// A watcher does not subscribe to individual threads. It can see status changes
// without turn/completed, and can also see events for unlisted worker threads.
// Track replies only across consecutive, account-scoped thread/list results.
type watchedReply struct {
	turnID    string
	updatedAt int64
	idleSince time.Time
}

type pushRead func(context.Context, string, any, any) error

// Capture the revision before account/read and thread/list. A lifecycle notice
// can arrive while the watcher is blocked waiting for any of these reads.
func (m *muxedWSConn) replyReader() pushRead {
	revision := m.visibilityRevision.Load()
	return func(ctx context.Context, method string, params, out any) error {
		if ctx.Err() != nil || revision != m.visibilityRevision.Load() {
			return errChanged
		}
		if err := m.call(ctx, method, params, out); err != nil {
			return err
		}
		if revision != m.visibilityRevision.Load() {
			return errChanged
		}
		return ctx.Err()
	}
}

// A new thread's active event can beat its first appearance in thread/list.
// Request one early poll, without using the event as evidence of visibility.
func needsReplyPoll(notice wsRPCNotice, replies map[string]watchedReply) bool {
	if replies == nil || notice.method != "thread/status/changed" {
		return false
	}
	var p struct {
		ThreadID string
		Status   struct{ Type string }
	}
	return json.Unmarshal(notice.params, &p) == nil && p.Status.Type == "active" &&
		p.ThreadID != "" && replies[p.ThreadID].turnID == ""
}

func (pm *pushManager) reconcileReplies(ctx context.Context, read pushRead, prev map[string]watchedReply, threads []threadSummary) map[string]watchedReply {
	if !pm.settings.Get().allowsEvent("completed") || !slices.ContainsFunc(pm.channels.ListEnabled(), func(ch pushChannel) bool {
		return matchesChannelEvents(ch, pushPayload{Category: pushCategoryCompleted})
	}) {
		return nil
	}

	// Bound all optional reads for this poll together. Delivery uses the longer
	// lived session context, just like the other alerts.
	check, cancel := context.WithTimeout(ctx, overviewEnrichTimeout)
	defer cancel()
	now := pm.now()
	next := make(map[string]watchedReply)
	for _, t := range uniqueThreadSummaries(slices.Clone(threads)) {
		if !validEntityID(t.ID) || t.ID == "." || t.ID == ".." ||
			t.Ephemeral || t.ParentThreadID != "" || t.AttachedToThreadID != "" {
			continue
		}
		w := prev[t.ID]
		switch t.Status.Type {
		case "active":
			// Queued turns can start without an observable idle interval.
			if w.turnID == "" || !w.idleSince.IsZero() || w.updatedAt != t.UpdatedAt {
				turn := latestPushTurn(check, read, t.ID, "notLoaded")
				switch {
				case turn.Status == "inProgress" && turn.ID != "":
					w = watchedReply{turnID: turn.ID, updatedAt: t.UpdatedAt}
				case w.turnID != "" && (turn.ID == "" || (turn.ID == w.turnID && turn.Status == "completed")):
					// Preserve tracked state across transient read timeouts or when the
					// same turn finished between thread/list and thread/turns/list.
					w.updatedAt = t.UpdatedAt
					w.idleSince = time.Time{}
				default:
					continue
				}
			}
			next[t.ID] = w
		case "idle":
			if w.turnID == "" {
				continue
			}
			// Wait through a poll interval in case the next turn starts immediately.
			if w.idleSince.IsZero() {
				w.idleSince = now
			}
			if now.Sub(w.idleSince) < watcherActivePollInterval {
				next[t.ID] = w
				continue
			}
			if confirmedPushReply(check, read, t.ID, w.turnID) {
				key := fmt.Sprintf("completed:%s:%s", t.ID, w.turnID)
				pm.dispatchEvent(ctx, "completed", key, pm.buildEventPayload("completed", t.ID, pushThreadTitle(t), "", ""))
			} else if check.Err() == context.DeadlineExceeded && now.Sub(w.idleSince) < 2*watcherActivePollInterval {
				next[t.ID] = w
			}
		}
	}
	return next
}

type pushTurn struct {
	ID, Status string
	Items      []struct {
		Type, Text      string
		Phase, Delivery *string
	}
}

var skipPushCompletion = regexp.MustCompile(`^::\s*SKIP_COMPLETION\s*::$`)

// Match the desktop's answer lookup. Older providers omit phase. Async
// messages, commentary and partial answers are not terminal replies.
func (turn pushTurn) hasVisibleReply() bool {
	for i := len(turn.Items) - 1; i >= 0; i-- {
		item := turn.Items[i]
		if item.Type != "agentMessage" || (item.Delivery != nil && *item.Delivery != "") || (item.Phase != nil && *item.Phase != "final_answer") {
			continue
		}
		text := strings.TrimSpace(item.Text)
		if text == "" {
			continue
		}
		if strings.Contains(text, "<decision>DONT_NOTIFY</decision>") || skipPushCompletion.MatchString(text) {
			return false
		}
		if strings.HasPrefix(text, "{") {
			var directive struct{ Type string }
			if json.Unmarshal([]byte(text), &directive) == nil && directive.Type == "skip_notification" {
				return false
			}
		}
		return true
	}
	return false
}

func latestPushTurn(ctx context.Context, read pushRead, threadID, view string) pushTurn {
	var page struct{ Data []pushTurn }
	params := wire{"threadId": threadID, "limit": 1, "sortDirection": "desc", "itemsView": view, "deferImages": true}
	if ctx.Err() != nil || read(ctx, "thread/turns/list", params, &page) != nil || len(page.Data) != 1 {
		return pushTurn{}
	}
	return page.Data[0]
}

func confirmedPushReply(ctx context.Context, read pushRead, threadID, turnID string) bool {
	turn := latestPushTurn(ctx, read, threadID, "summary")
	if turn.ID != turnID || turn.Status != "completed" || !turn.hasVisibleReply() {
		return false
	}

	var queue struct {
		Data       []struct{}
		NextCursor string
	}
	if read(ctx, "thread/queue/list", wire{"threadId": threadID, "limit": 1}, &queue) != nil ||
		queue.Data == nil || len(queue.Data) != 0 || queue.NextCursor != "" {
		return false
	}
	// Only an explicit null (or -32601 on older desktop builds without goals)
	// means no goal. A missing field or other error proves nothing.
	type goal struct{ Status string }
	result := struct{ Goal *goal }{Goal: &goal{}}
	if err := read(ctx, "thread/goal/get", wire{"threadId": threadID}, &result); err != nil {
		if !errors.Is(err, errRPCMethodNotFound) {
			return false
		}
		result.Goal = nil
	}
	// Only active goals continue automatically.
	if result.Goal != nil {
		switch result.Goal.Status {
		case "complete", "paused", "blocked", "budgetLimited", "usageLimited":
		default:
			return false
		}
	}
	return pushSubagentsIdle(ctx, read, threadID)
}

// Check descendants at any depth, scoped to this conversation. A task in
// another conversation must never block this one's notification.
func pushSubagentsIdle(ctx context.Context, read pushRead, threadID string) bool {
	params := wire{
		"ancestorThreadId": threadID, "sourceKinds": []string{"subAgentThreadSpawn"},
		"currentAccountOnly": true, "archived": false, "useStateDbOnly": true, "limit": 100,
	}
	for {
		var page struct {
			Data       []struct{ Status struct{ Type string } }
			NextCursor string
		}
		if ctx.Err() != nil || read(ctx, "thread/list", params, &page) != nil || page.Data == nil {
			return false
		}
		for _, child := range page.Data {
			switch child.Status.Type {
			case "idle", "notLoaded", "systemError":
			default:
				return false
			}
		}
		if page.NextCursor == "" {
			return true
		}
		if params["cursor"] == page.NextCursor {
			return false
		}
		params["cursor"] = page.NextCursor
	}
}
