package main

import (
	"errors"
	"strings"
	"time"
	"unicode"
)

type threadSectionRef struct {
	ID         string `json:"id"`
	Name       string `json:"name"`
	Appearance *struct {
		Color string `json:"color"`
		Icon  string `json:"icon"`
	} `json:"appearance"`
}

type threadSummary struct {
	ID, Name, ProjectID, Preview, Cwd string
	CreatedAt                         int64
	UpdatedAt                         int64
	Model                             string
	Status                            struct {
		Type        string
		ActiveFlags []string
	}
	ForkedFromID       string
	ParentThreadID     string
	AttachedToThreadID string
	Ephemeral          bool
	GitInfo            struct{ Branch string }
	Section            *threadSectionRef `json:"section"`
	SectionEnteredAt   *int64            `json:"sectionEnteredAt"`
}

// thread/list can return multiple revisions of the same conversation. Compact
// a display page in place, keeping the first position and the freshest status.
func uniqueThreadSummaries(rows []threadSummary) []threadSummary {
	byID := make(map[string]int, len(rows))
	out := rows[:0]
	for _, row := range rows {
		if row.ID == "" {
			continue
		}
		if i, ok := byID[row.ID]; ok {
			if row.UpdatedAt > out[i].UpdatedAt {
				out[i] = row
			}
			continue
		}
		byID[row.ID] = len(out)
		out = append(out, row)
	}
	return out
}

func (t threadSummary) card(projects []projectRecord) Chat {
	title := strings.TrimSpace(t.Name)
	if title == "" {
		title = strings.SplitN(strings.TrimSpace(t.Preview), "\n", 2)[0]
	}
	if title == "" {
		title = "未命名对话"
	}
	if runes := []rune(title); len(runes) > 54 {
		title = string(runes[:54]) + "…"
	}
	return Chat{ID: t.ID, Title: title, Project: projectID(t.ProjectID, t.Cwd, projects), Active: t.Status.Type == "active", Created: t.CreatedAt, Updated: t.UpdatedAt, Model: t.Model}
}

// Read receipts mirror Codex Desktop via thread/list readStates and
// thread/readState/update (triggered on open, turn completion, or explicit menu actions).
type readReceipt struct {
	FirstUnread *struct{ Type string }
	Revision    string
}

func (t threadSummary) listCard(projects []projectRecord, state readReceipt) Chat {
	chat := t.card(projects)
	chat.Fork = t.ForkedFromID != ""
	chat.Unread = state.FirstUnread != nil && (state.FirstUnread.Type == "threadStart" || state.FirstUnread.Type == "turn")
	switch t.Status.Type {
	case "active":
		chat.State = "running"
		for _, flag := range t.Status.ActiveFlags {
			if flag == "waitingOnUserInput" {
				chat.State = "question"
				break
			}
			if flag == "waitingOnApproval" {
				chat.State = "approval"
			}
		}
	case "idle":
		chat.State = "idle"
	case "systemError":
		chat.State = "error"
	}
	if b := strings.TrimSpace(t.GitInfo.Branch); len(b) > 0 && len(b) <= 200 &&
		!strings.HasPrefix(b, "/") && !strings.ContainsAny(b, "\\:") &&
		strings.IndexFunc(b, func(r rune) bool { return unicode.IsControl(r) || unicode.Is(unicode.Cf, r) }) == -1 {
		chat.Branch = b
	}
	if t.Section != nil && validEntityID(t.Section.ID) {
		chat.SectionID = t.Section.ID
		chat.Pinned = t.Section.ID == pinnedSectionID
	}
	return chat
}

func validEntityID(s string) bool {
	if s == "" || len(s) > 150 {
		return false
	}
	return strings.IndexFunc(s, func(r rune) bool {
		return unicode.IsControl(r) || unicode.Is(unicode.Cf, r) || unicode.IsSpace(r)
	}) == -1
}

func validSwitchHandle(s string) bool {
	if len(s) < 16 || len(s) > 128 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_') {
			return false
		}
	}
	return true
}

func validLabelName(s string) bool {
	trimmed := strings.TrimSpace(s)
	if trimmed == "" || len([]rune(trimmed)) > 120 {
		return false
	}
	return strings.IndexFunc(trimmed, func(r rune) bool {
		return unicode.IsControl(r) || unicode.Is(unicode.Cf, r)
	}) == -1
}

func cleanSectionToken(s string) string {
	s = strings.TrimSpace(s)
	if s == "" || len(s) > 64 {
		return ""
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '#' || c == '.') {
			return ""
		}
	}
	return s
}

func (c *rpc) listSections() ([]ThreadSection, error) {
	const pageSize = 100
	params := wire{"limit": pageSize}
	seen := map[string]bool{}
	cursors := map[string]bool{}
	sections := []ThreadSection{}
	for range 4 {
		var page struct {
			Data       []threadSectionRef `json:"data"`
			NextCursor string             `json:"nextCursor"`
		}
		if err := c.callWithTimeout("threadSection/list", params, &page, overviewEnrichTimeout); err != nil {
			return nil, err
		}
		for _, item := range page.Data {
			if !validEntityID(item.ID) || seen[item.ID] {
				continue
			}
			seen[item.ID] = true
			name := cleanThreadTitle(item.Name)
			if runes := []rune(name); len(runes) > 120 {
				name = string(runes[:120]) + "…"
			}
			if name == "" {
				if item.ID == pinnedSectionID {
					name = "Pinned"
				} else {
					continue
				}
			}
			sec := ThreadSection{ID: item.ID, Name: name}
			if item.Appearance != nil {
				sec.Color = cleanSectionToken(item.Appearance.Color)
				sec.Icon = cleanSectionToken(item.Appearance.Icon)
			}
			sections = append(sections, sec)
		}
		if page.NextCursor == "" || len(page.NextCursor) > 4096 || cursors[page.NextCursor] {
			break
		}
		cursors[page.NextCursor] = true
		params["cursor"] = page.NextCursor
	}
	return sections, nil
}

// Fetch canonical server-side section_position ordering for pinned threads and
// custom sections, merging pinned threads that fall outside the recent page.
func (c *rpc) applySectionOrder(chats *[]Chat, sections []ThreadSection, projects []projectRecord) {
	byID := make(map[string]int, len(*chats))
	for i, ch := range *chats {
		byID[ch.ID] = i
	}
	var sectionIDs []string
	seenSec := map[string]bool{}
	for _, sec := range sections {
		if sec.ID == pinnedSectionID {
			sectionIDs = append(sectionIDs, sec.ID)
			seenSec[sec.ID] = true
			break
		}
	}
	if !seenSec[pinnedSectionID] {
		sectionIDs = append(sectionIDs, pinnedSectionID)
		seenSec[pinnedSectionID] = true
	}
	for _, sec := range sections {
		if seenSec[sec.ID] {
			continue
		}
		if len(sectionIDs) >= 16 {
			break
		}
		seenSec[sec.ID] = true
		sectionIDs = append(sectionIDs, sec.ID)
	}
	deadline := time.Now().Add(1500 * time.Millisecond)
	for _, secID := range sectionIDs {
		if time.Now().After(deadline) {
			break
		}
		var page struct {
			Data       []threadSummary        `json:"data"`
			ReadStates map[string]readReceipt `json:"readStates"`
		}
		params := wire{
			"sectionId":          secID,
			"sortKey":            "section_position",
			"limit":              100,
			"useStateDbOnly":     true,
			"currentAccountOnly": true,
			"archived":           false,
		}
		if err := c.callWithTimeout("thread/list", params, &page, overviewEnrichTimeout); err != nil {
			if c.accountStale || !errors.Is(err, errRPC) {
				return
			}
			continue
		}
		for pos, item := range page.Data {
			if item.ID == "" {
				continue
			}
			p := pos
			if idx, ok := byID[item.ID]; ok {
				(*chats)[idx].SectionID = secID
				(*chats)[idx].Pinned = secID == pinnedSectionID
				(*chats)[idx].SectionPosition = &p
				continue
			}
			if secID == pinnedSectionID {
				card := item.listCard(projects, page.ReadStates[item.ID])
				card.SectionID = secID
				card.Pinned = true
				card.SectionPosition = &p
				byID[item.ID] = len(*chats)
				*chats = append(*chats, card)
			}
		}
	}
}

// The overview is cached across peers. Redact on a copy so a limited
// pairing cannot learn private Git metadata or another thread's activity.
func visibleCards(chats []Chat, a access) []Chat {
	out := make([]Chat, len(chats))
	for i, ch := range chats {
		if !a.permits(ch.ID) {
			ch.Unread = false
			ch.State = ""
			ch.PendingQuestionIDs = nil
			ch.Fork = false
			ch.QueuedCount = 0
			ch.RunningCommand = false
			ch.Pinned = false
			ch.SectionID = ""
			ch.SectionPosition = nil
		}
		if !a.permitsWorkspace(ch.ID, "search") {
			ch.Branch = ""
		}
		out[i] = ch
	}
	return out
}

func countPendingAttention(chats []Chat) int {
	n := 0
	for _, ch := range chats {
		if ch.State == "approval" || ch.State == "question" {
			n++
		}
	}
	return n
}

func validSortKey(raw string) (string, error) {
	switch raw {
	case "", "updated_at":
		return "updated_at", nil
	case "created_at":
		return "created_at", nil
	default:
		return "", errInput
	}
}

func (c *rpc) archivedCount() *int {
	var page struct {
		Data []struct{ ID string }
	}
	if c.callWithTimeout("thread/list", wire{"currentAccountOnly": true, "archived": true, "limit": 50}, &page, overviewEnrichTimeout) != nil {
		return nil
	}
	n := len(page.Data)
	return &n
}

type threadPage struct {
	Chats  []Chat `json:"chats"`
	Cursor string `json:"cursor"`
}

// Searches are restricted to full access. Never return the search snippet,
// local paths or details of a different signed-in account.
func (c *rpc) browse(term, cursor string, archived bool, projects []projectRecord) (threadPage, error) {
	return c.browseSorted(term, cursor, archived, "", projects)
}

func (c *rpc) browseSorted(term, cursor string, archived bool, sortKey string, projects []projectRecord) (threadPage, error) {
	result := threadPage{Chats: []Chat{}}
	term = strings.TrimSpace(term)
	if len(term) > 512 || len(cursor) > 4096 {
		return result, errInput
	}
	key, err := validSortKey(sortKey)
	if err != nil {
		return result, err
	}
	params := wire{"currentAccountOnly": true, "archived": archived, "limit": 40, "sortKey": key, "sortDirection": "desc"}
	if cursor != "" {
		params["cursor"] = cursor
	}
	if term != "" {
		params["searchTerm"] = term
		var page struct {
			Data       []struct{ Thread threadSummary }
			NextCursor string
		}
		if err := c.call("thread/search", params, &page); err != nil {
			return result, err
		}
		for _, item := range page.Data {
			card := item.Thread.listCard(projects, readReceipt{})
			card.IsArchived = archived
			result.Chats = append(result.Chats, card)
		}
		result.Cursor = page.NextCursor
	} else {
		var page struct {
			Data       []threadSummary
			ReadStates map[string]readReceipt
			NextCursor string
		}
		if err := c.call("thread/list", params, &page); err != nil {
			return result, err
		}
		for _, item := range uniqueThreadSummaries(page.Data) {
			card := item.listCard(projects, page.ReadStates[item.ID])
			card.IsArchived = archived
			result.Chats = append(result.Chats, card)
		}
		result.Cursor = page.NextCursor
	}
	return result, nil
}
func (a action) organize() bool {
	switch a.Kind {
	case "rename", "archive", "unarchive", "delete", "moveProject", "markRead", "markUnread", "pinThread", "unpinThread", "moveSection":
		return true
	}
	return false
}
func (a action) sectionAdmin() bool {
	switch a.Kind {
	case "createSection", "updateSection", "deleteSection":
		return true
	}
	return false
}
func (g *gateway) organizeChat(device string, grant access, a action) (response, error) {
	var r response
	if grant.Scope != "*" {
		return r, errDenied
	}
	c, err := g.connected(grant, "")
	if err != nil {
		return r, err
	}
	defer c.ws.Close()
	if !g.claim("request:" + a.RequestID) {
		return r, errChanged
	}
	return g.organizeChatWithRPC(c, device, grant, a)
}

func (g *gateway) organizeChatWithRPC(c *rpc, device string, grant access, a action) (response, error) {
	var r response
	if grant.Scope != "*" {
		return r, errDenied
	}
	lookup := func(archived bool) (threadSummary, readReceipt, bool, error) {
		var page struct {
			Data       []threadSummary
			ReadStates map[string]readReceipt
		}
		if err := c.call("thread/list", wire{"limit": 1, "includedThreadIds": []string{a.Thread}, "currentAccountOnly": true, "archived": archived}, &page); err != nil {
			return threadSummary{}, readReceipt{}, false, err
		}
		if len(page.Data) != 1 || page.Data[0].ID != a.Thread {
			return threadSummary{}, readReceipt{}, false, nil
		}
		return page.Data[0], page.ReadStates[a.Thread], true, nil
	}
	var t threadSummary
	var receipt readReceipt
	var found bool
	var err error
	if a.Kind == "delete" {
		// Allow deleting either active-list (idle) or archived threads.
		t, receipt, found, err = lookup(false)
		if err != nil {
			return r, err
		}
		if !found {
			t, receipt, found, err = lookup(true)
			if err != nil {
				return r, err
			}
		}
	} else {
		t, receipt, found, err = lookup(a.Kind == "unarchive")
		if err != nil {
			return r, err
		}
	}
	if !found || g.accessFor(device, grant.Account) != grant {
		return r, errDenied
	}
	if (a.Kind == "archive" || a.Kind == "delete") && t.Status.Type == "active" {
		return r, errChanged
	}
	params := wire{"threadId": a.Thread}
	var method string
	switch a.Kind {
	case "archive":
		method = "thread/archive"
	case "unarchive":
		method = "thread/unarchive"
	case "delete":
		method = "thread/delete"
	case "rename":
		method = "thread/name/set"
		params["name"] = strings.TrimSpace(a.Text)
	case "moveProject":
		targetProject := strings.TrimSpace(a.Project)
		if targetProject != "" {
			projects, err := c.allProjects()
			if err != nil {
				return r, err
			}
			valid := false
			for _, p := range projects {
				if p.ID == targetProject {
					valid = true
					break
				}
			}
			if !valid {
				return r, errChanged
			}
		}
		method = "thread/metadata/update"
		params["projectId"] = targetProject
	case "markRead", "markUnread":
		if a.Kind == "markRead" && receipt.FirstUnread == nil {
			r.Thread = a.Thread
			return r, nil
		}
		if receipt.Revision == "" {
			return r, errChanged
		}
		method = "thread/readState/update"
		opType := "read"
		if a.Kind == "markUnread" {
			opType = "unread"
		}
		params["expectedRevision"] = receipt.Revision
		params["operation"] = wire{"type": opType}
	case "pinThread":
		method = "thread/section/move"
		params["sectionId"] = pinnedSectionID
		if a.Turn != "" {
			params["beforeThreadId"] = a.Turn
		} else {
			params["beforeThreadId"] = nil
		}
	case "unpinThread":
		method = "thread/section/move"
		params["sectionId"] = nil
		params["beforeThreadId"] = nil
	case "moveSection":
		targetSection := a.Entry
		beforeThread := a.Turn
		prevSection := ""
		if t.Section != nil {
			prevSection = t.Section.ID
		}
		if targetSection == "" {
			method = "thread/section/move"
			params["sectionId"] = nil
			params["beforeThreadId"] = nil
		} else if beforeThread != "" && targetSection != pinnedSectionID && targetSection != prevSection {
			// Codex Desktop quirk: moving a thread into a different non-pinned
			// section with a non-null beforeThreadId requires a 2-step append
			// followed by reposition, rolling back on error.
			if err := g.checkOwner(c, device, grant); err != nil {
				return r, err
			}
			defer g.invalidate()
			r.Thread = a.Thread
			if err := c.call("thread/section/move", wire{
				"threadId":       a.Thread,
				"sectionId":      targetSection,
				"beforeThreadId": nil,
			}, nil); err != nil {
				return r, err
			}
			if ownerErr := g.checkOwner(c, device, grant); ownerErr != nil {
				return r, ownerErr
			}
			if err := c.call("thread/section/move", wire{
				"threadId":       a.Thread,
				"sectionId":      targetSection,
				"beforeThreadId": beforeThread,
			}, nil); err != nil {
				var rollback any
				if prevSection != "" {
					rollback = prevSection
				}
				_ = c.call("thread/section/move", wire{
					"threadId":       a.Thread,
					"sectionId":      rollback,
					"beforeThreadId": nil,
				}, nil)
				return r, err
			}
			return r, nil
		} else {
			method = "thread/section/move"
			params["sectionId"] = targetSection
			if beforeThread != "" {
				params["beforeThreadId"] = beforeThread
			} else {
				params["beforeThreadId"] = nil
			}
		}
	default:
		return r, errInput
	}
	if err := g.checkOwner(c, device, grant); err != nil {
		return r, err
	}
	defer g.invalidate()
	if a.Kind == "archive" || a.Kind == "unarchive" || a.Kind == "delete" {
		defer g.invalidateArchivedCache()
	}
	if a.Kind == "archive" || a.Kind == "delete" {
		g.stopRealtimeForThread(a.Thread, "thread_"+a.Kind)
		g.forgetThread(a.Thread)
	}
	r.Thread = a.Thread
	callErr := c.call(method, params, nil)
	if a.Kind == "rename" && errors.Is(callErr, errRetryableRename) {
		time.Sleep(500 * time.Millisecond)
		if ownerErr := g.checkOwner(c, device, grant); ownerErr != nil {
			return r, ownerErr
		}
		callErr = c.call(method, params, nil)
		if errors.Is(callErr, errRetryableRename) {
			callErr = errChanged
		}
	}
	return r, callErr
}

func (g *gateway) organizeSectionWithRPC(c *rpc, device string, grant access, a action) (response, error) {
	var r response
	if grant.Scope != "*" {
		return r, errDenied
	}
	if (a.Kind == "updateSection" || a.Kind == "deleteSection") && a.Entry == pinnedSectionID {
		return r, errInput
	}
	if err := g.checkOwner(c, device, grant); err != nil {
		return r, err
	}
	defer g.invalidate()
	defer g.invalidateSectionsCache()
	switch a.Kind {
	case "createSection":
		var out struct {
			Section struct {
				ID string `json:"id"`
			} `json:"section"`
		}
		if err := c.call("threadSection/create", wire{"name": strings.TrimSpace(a.Text)}, &out); err != nil {
			return r, err
		}
		if validEntityID(out.Section.ID) {
			r.Outcome = out.Section.ID
		} else {
			r.Outcome = "created"
		}
		return r, nil
	case "updateSection":
		if err := c.call("threadSection/update", wire{
			"sectionId": a.Entry,
			"name":      strings.TrimSpace(a.Text),
		}, nil); err != nil {
			return r, err
		}
		r.Outcome = "updated"
		return r, nil
	case "deleteSection":
		if err := c.call("threadSection/delete", wire{"sectionId": a.Entry}, nil); err != nil {
			return r, err
		}
		r.Outcome = "deleted"
		return r, nil
	default:
		return r, errInput
	}
}
