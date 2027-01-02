package main

import (
	"encoding/json"
	"fmt"
	"slices"
	"strconv"
	"strings"
)

// A nonblocking desktop question is an async agentMessage. Unlike a blocking
// item/tool/requestUserInput, it has no JSON-RPC request to approve or resolve.
type asyncQuestion struct {
	Title    string
	Options  []string
	IsSecret bool
}

type questionAnswer struct {
	Item     string `json:"questionItemId"`
	Question string `json:"question"`
	Answer   string `json:"answer"`
}

const answerOpen = "<send_user_message_question_reply>"
const answerClose = "</send_user_message_question_reply>"

func parseAnswers(text string) []questionAnswer {
	text = strings.TrimSpace(text)
	if !strings.HasPrefix(text, answerOpen) || !strings.HasSuffix(text, answerClose) || len(text) > 256<<10 {
		return nil
	}
	var answers []questionAnswer
	if json.Unmarshal([]byte(text[len(answerOpen):len(text)-len(answerClose)]), &answers) != nil || len(answers) > 128 {
		return nil
	}
	for _, a := range answers {
		if !printable(a.Item) || !printable(a.Question) || strings.TrimSpace(a.Answer) == "" {
			return nil
		}
	}
	return answers
}

func answerKey(item string, index int) string {
	key, _ := json.Marshal([]any{"request_user_input_async", item, index})
	return string(key)
}

func (item entry) asyncPrompt(thread, turn string, pid int) (review, bool) {
	if len(item.ask) == 0 || len(item.ask) > 12 || thread == "" || turn == "" || !printable(item.ID) {
		return review{}, false
	}
	id, _ := json.Marshal([]string{"async", thread, turn, item.ID})
	r := review{ID: digest(id), Turn: turn, Kind: "questions", SourceItem: item.ID}
	for i, source := range item.ask {
		if source.IsSecret || !printable(source.Title) || len(source.Options) > 50 {
			return review{}, false
		}
		q := question{ID: "async." + strconv.Itoa(i), Question: source.Title, IsOther: true}
		seen := map[string]bool{}
		for _, opt := range source.Options {
			if !printable(opt) || seen[opt] {
				return review{}, false
			}
			seen[opt] = true
			q.Options = append(q.Options, questionOption{Label: opt})
		}
		r.Questions = append(r.Questions, q)
	}
	data, _ := json.Marshal([]any{pid, r})
	r.Version = digest(data)
	return r, true
}

// Both replay and live delivery use the same matching rules. One desktop
// answer can cover multiple messages, or arrive before a replayed question.
type questionSet struct {
	thread, turn string
	pid          int
	items        []entry
	answers      map[string]string
	partial      bool
}

// Question-only reads must use the same projection as the conversation, but
// needn't hydrate, sanitize or retain unrelated tool output.
func (s *questionSet) observeRaw(raw json.RawMessage) {
	var meta struct{ Type, Delivery string }
	if json.Unmarshal(raw, &meta) != nil || (meta.Type != "userMessage" && !(meta.Type == "agentMessage" && meta.Delivery == "async")) {
		return
	}
	if item, ok := display(raw, s.turn); ok {
		s.observe(item)
	}
}

func (s *questionSet) observe(item entry) {
	if len(item.ask) > 0 {
		for i, old := range s.items {
			if old.ID == item.ID {
				s.items[i] = item
				return
			}
		}
		s.items = append(s.items, item)
	}
	for _, a := range item.answered {
		if s.answers == nil {
			s.answers = make(map[string]string)
		}
		s.answers[a.Item] = a.Question
	}
}

func (s *questionSet) unanswered(item entry) (review, bool) {
	r, ok := item.asyncPrompt(s.thread, s.turn, s.pid)
	if !ok {
		return review{}, false
	}
	// Never resubmit a partly answered group to another client.
	for i, q := range r.Questions {
		if s.answers[answerKey(item.ID, i)] == q.Question {
			return review{}, false
		}
	}
	return r, true
}

func (s *questionSet) pending() []review {
	var result []review
	for _, item := range s.items {
		if r, ok := s.unanswered(item); ok {
			result = append(result, r)
		}
	}
	return result
}

func questionsFor(thread string, pid int, t turn) questionSet {
	s := questionSet{thread: thread, pid: pid}
	if t.Status == "inProgress" {
		s.turn = t.ID
		s.partial = t.HasMoreItems
		for _, item := range t.Items {
			s.observe(item)
		}
	}
	return s
}

// A missing answer is meaningful only for a complete turn. Never annotate
// summary rows, isolated pages or a failed replay of earlier items.
func (t *turn) markUnanswered(thread string) {
	if !t.HasMoreItems {
		s := questionSet{thread: thread, turn: t.ID}
		s.finish(t)
	}
}

// A turn/completed notice can contain just the last item. Include the original
// question in the update so clients can replace the existing row by ID.
func (s *questionSet) finish(t *turn) {
	if s.partial || s.turn != t.ID || !settled(t.Status) {
		return
	}
	for _, item := range t.Items {
		s.observe(item)
	}
	var missing []entry
	for _, item := range s.items {
		if _, ok := s.unanswered(item); !ok {
			continue
		}
		if i := slices.IndexFunc(t.Items, func(e entry) bool { return e.ID == item.ID }); i >= 0 {
			if len(t.Items[i].ask) > 0 {
				t.Items[i].UnansweredQuestion = true
			}
		} else if !t.HasMoreItems {
			item.UnansweredQuestion = true
			missing = append(missing, item)
		}
	}
	if len(missing) > 0 {
		t.Items = append(missing, t.Items...)
	}
}

// /v1/items replaces live rows after completion, and can also be an isolated
// older page. Only a settled turn and a complete answer scan can prove absence.
func (c *rpc) markPageQuestions(thread, turnID string, items []entry) {
	page := questionSet{thread: thread, turn: turnID}
	for _, item := range items {
		page.observe(item)
	}
	candidates := page.pending()
	if len(candidates) == 0 || !c.questionTurnSettled(thread, turnID) {
		return
	}
	// The answer may be on either side of this page, or may have arrived
	// between the first item read and the terminal status check.
	all := questionSet{thread: thread, turn: turnID}
	if !c.readEarlierQuestions(&all, nil) {
		return
	}
	versions := make(map[string]string)
	for _, r := range all.pending() {
		versions[r.SourceItem] = r.Version
	}
	for _, r := range candidates {
		if versions[r.SourceItem] == r.Version {
			if i := slices.IndexFunc(items, func(e entry) bool { return e.ID == r.SourceItem }); i >= 0 {
				items[i].UnansweredQuestion = true
			}
		}
	}
}

func (c *rpc) questionTurnSettled(thread, turnID string) bool {
	params := wire{"threadId": thread, "sortDirection": "desc", "itemsView": "notLoaded", "limit": 64}
	for range 16 {
		var page struct {
			Data       []struct{ ID, Status string }
			NextCursor string
		}
		if c.call("thread/turns/list", params, &page) != nil {
			return false
		}
		for _, t := range page.Data {
			if t.ID == turnID {
				return settled(t.Status)
			}
		}
		if page.NextCursor == "" || page.NextCursor == params["cursor"] || len(page.NextCursor) > 4096 {
			return false
		}
		params["cursor"] = page.NextCursor
	}
	return false
}

// The visible tail alone cannot restore unanswered forms. Read the omitted
// prefix of this turn only, keeping the phone's normal delta/window unchanged.
func (c *rpc) restoreQuestions(thread string, t *turn, anchor string) questionSet {
	if t.ID == "" || (t.Status != "inProgress" && !settled(t.Status)) {
		return questionsFor(thread, c.pid, *t)
	}
	var cursor any
	if anchor != "" {
		cursor = wire{"type": "item", "itemId": anchor}
	} else if t.HasMoreItems && t.ItemsCursor != "" && (t.Status == "inProgress" ||
		slices.ContainsFunc(t.Items, func(e entry) bool { return len(e.ask) > 0 })) {
		cursor = t.ItemsCursor
	} else {
		return questionsFor(thread, c.pid, *t)
	}
	s := questionSet{thread: thread, turn: t.ID, pid: c.pid}
	if !c.readEarlierQuestions(&s, cursor) {
		// Don't block text replay or infer an unanswered question from a
		// truncated scan. Live items still arrive on the same subscription.
		s = questionsFor(thread, c.pid, *t)
		s.partial = true
		return s
	}
	if settled(t.Status) {
		s.finish(t)
		return questionsFor(thread, c.pid, *t)
	}
	for _, item := range t.Items {
		s.observe(item)
	}
	return s
}

func (c *rpc) readEarlierQuestions(s *questionSet, cursor any) bool {
	// Bound work on unusually large turns and malformed cursor cycles.
	for range 16 {
		var page threadItemsListResp
		params := wire{
			"threadId": s.thread, "turnId": s.turn,
			"limit": maxSyncItemWindow, "sortDirection": "desc",
			"deferImages": true, "deferOutput": defaultDeferOutput,
		}
		if cursor != nil {
			params["cursor"] = cursor
		}
		err := c.call("thread/items/list", params, &page)
		if err != nil || page.Data == nil {
			return false
		}
		for _, row := range page.Data {
			if row.TurnID != s.turn {
				return false
			}
			s.observeRaw(row.Item)
		}
		if page.NextCursor == "" {
			slices.Reverse(s.items)
			return true
		}
		if page.NextCursor == cursor || len(page.NextCursor) > 4096 {
			return false
		}
		cursor = page.NextCursor
	}
	return false
}

// Use the existing questions wire format so previously paired phones can
// render and submit their form. The client never supplies a desktop call ID.
func (s *questionSet) changes(e wire) []wire {
	if t, ok := e["turn"].(turn); ok {
		if t.Status != "inProgress" && t.ID != s.turn {
			return nil
		}
		if s.turn != t.ID || t.Status != "inProgress" {
			*s = questionsFor(s.thread, s.pid, t)
			var events []wire
			for _, r := range s.pending() {
				events = append(events, wire{"kind": "review", "review": r})
			}
			return events
		}
	}
	item, ok := e["item"].(entry)
	if !ok || s.turn == "" || e["turnId"] != s.turn || (len(item.ask) == 0 && len(item.answered) == 0) {
		return nil
	}
	before := s.pending()
	s.observe(item)
	after := s.pending()
	var events []wire
	previous, current := make(map[string]string, len(before)), make(map[string]string, len(after))
	for _, r := range before {
		previous[r.ID] = r.Version
	}
	for _, r := range after {
		current[r.ID] = r.Version
	}
	for _, r := range before {
		if current[r.ID] == "" {
			events = append(events, wire{"kind": "resolved", "reviewID": r.ID})
		}
	}
	for _, r := range after {
		if previous[r.ID] != r.Version {
			events = append(events, wire{"kind": "review", "review": r})
		}
	}
	return events
}

func (r *reviewReply) async() bool {
	return r != nil && r.Decision == "answer" && r.PatchVersion == "" && r.Answers["async.0"] != ""
}

func (s *questionSet) replyText(reply reviewReply) (string, error) {
	for _, r := range s.pending() {
		if r.ID != reply.ID {
			continue
		}
		if _, err := r.result(reply); err != nil {
			return "", err
		}
		var result []questionAnswer
		for i, q := range r.Questions {
			answer := strings.TrimSpace(reply.Answers[q.ID])
			if !printable(answer) {
				return "", errInput
			}
			result = append(result, questionAnswer{Item: answerKey(r.SourceItem, i), Question: q.Question, Answer: answer})
		}
		b, err := json.Marshal(result)
		if err != nil || len(b) > 63000 {
			return "", errInput
		}
		return fmt.Sprintf("%s\n%s\n%s\n", answerOpen, b, answerClose), nil
	}
	return "", errChanged
}

func (g *gateway) answerAsync(c *rpc, device string, a access, req action) (response, error) {
	var reply response
	if !a.permits(req.Thread) || !req.Reply.async() {
		return reply, errDenied
	}
	if err := c.resume(req.Thread); err != nil {
		return reply, err
	}
	var page struct{ Data []rawTurn }
	if err := c.call("thread/turns/list", wire{"threadId": req.Thread, "limit": 1, "itemsView": "full", "sortDirection": "desc", "deferImages": true}, &page); err != nil {
		return reply, err
	}
	if len(page.Data) != 1 || page.Data[0].ID != req.Turn || page.Data[0].Status != "inProgress" {
		return reply, errChanged
	}
	s := questionsFor(req.Thread, c.pid, page.Data[0].view())
	text, err := s.replyText(*req.Reply)
	if err != nil {
		return reply, err
	}
	if c.accountKey() != a.Account || g.accessFor(device, a.Account) != a {
		return reply, errDenied
	}
	if !g.claim("question:" + req.Reply.Version) {
		return reply, errChanged
	}
	defer g.invalidate()
	var receipt struct{ TurnID string }
	params := wire{"threadId": req.Thread, "expectedTurnId": req.Turn, "clientUserMessageId": req.RequestID,
		"input": []wire{{"type": "text", "text": text, "text_elements": []any{}}}}
	if err = c.call("turn/steer", params, &receipt); err != nil {
		return reply, err
	}
	if receipt.TurnID != req.Turn {
		return reply, errChanged
	}
	return response{Thread: req.Thread, Turn: req.Turn}, nil
}
