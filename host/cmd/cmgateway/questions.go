package main

import (
	"encoding/json"
	"fmt"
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

func (s *questionSet) pending() []review {
	var result []review
	for _, item := range s.items {
		r, ok := item.asyncPrompt(s.thread, s.turn, s.pid)
		if !ok {
			continue
		}
		answered := false
		for i, q := range r.Questions {
			if s.answers[answerKey(item.ID, i)] == q.Question {
				answered = true
				break
			}
		}
		// Never resubmit a partly answered group to another client.
		if !answered {
			result = append(result, r)
		}
	}
	return result
}

func questionsFor(thread string, pid int, t turn) questionSet {
	s := questionSet{thread: thread, turn: t.ID, pid: pid}
	if t.Status == "inProgress" {
		for _, item := range t.Items {
			s.observe(item)
		}
	}
	return s
}

// Use the existing questions wire format so previously paired phones can
// render and submit their form. The client never supplies a desktop call ID.
func (s *questionSet) changes(e wire) []wire {
	if t, ok := e["turn"].(turn); ok {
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
	if !ok || e["turnId"] != s.turn || (len(item.ask) == 0 && len(item.answered) == 0) {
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
