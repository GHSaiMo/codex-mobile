package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/gorilla/websocket"
)

func testQuestionItem(id string) entry {
	data, _ := json.Marshal(wire{
		"id": id, "type": "agentMessage", "delivery": "async",
		"questions": []wire{{"title": "Table or list?", "options": []string{"table", "list"}}, {"title": "Notes?"}},
	})
	item, _ := display(data, "turn")
	return item
}

func TestAsyncQuestions(t *testing.T) {
	const thread = "one"
	item := testQuestionItem("call_1")
	if item.Role != "assistant" || !strings.Contains(item.Text, "- table") || !strings.Contains(item.Text, "Notes?") {
		t.Fatal("question fallback")
	}
	s := questionsFor(thread, 1, turn{ID: "turn", Status: "inProgress", Items: []entry{item}})
	pending := s.pending()
	if len(pending) != 1 || len(pending[0].Questions) != 2 {
		t.Fatal("missing group")
	}
	p := pending[0]
	reply := reviewReply{ID: p.ID, Version: p.Version, Decision: "answer", Answers: map[string]string{"async.0": "list", "async.1": "<custom>"}}
	if !reply.async() || (access{}).canReply(&reply) {
		t.Fatal("chat reply and RPC approval must remain separate")
	}
	text, err := s.replyText(reply)
	if err != nil {
		t.Fatal(err)
	}
	answers := parseAnswers(text)
	if len(answers) != 2 || answers[0].Item != `["request_user_input_async","call_1",0]` || answers[1].Item != `["request_user_input_async","call_1",1]` || answers[0].Question != "Table or list?" || answers[1].Answer != "<custom>" {
		t.Fatal("wrong answer mapping")
	}
	for _, tc := range []struct {
		thread, turn, status string
		pid                  int
	}{
		{"other", "turn", "inProgress", 1}, {thread, "other", "inProgress", 1}, {thread, "turn", "completed", 1}, {thread, "turn", "inProgress", 2},
	} {
		next := questionsFor(tc.thread, tc.pid, turn{ID: tc.turn, Status: tc.status, Items: []entry{item}})
		if _, err := next.replyText(reply); err != errChanged {
			t.Fatal("accepted stale question")
		}
	}
	altered := testQuestionItem("call_1")
	altered.ask[0].Options[0] = "replace"
	s.observe(altered)
	if _, err := s.replyText(reply); err != errChanged {
		t.Fatal("changed choices accepted")
	}
	s.observe(item)
	delete(reply.Answers, "async.1")
	if _, err := s.replyText(reply); err != errInput {
		t.Fatal("missing answer")
	}
	reply.Answers["async.1"] = "more"
	raw, _ := json.Marshal(wire{"id": "u", "type": "userMessage", "content": []wire{{"type": "text", "text": text}}})
	user, ok := display(raw, "turn")
	if !ok || user.Text != "list\n<custom>" {
		t.Fatal("internal answer markup visible")
	}
	ev := s.changes(wire{"kind": "item", "turnId": "turn", "item": user})
	if len(ev) != 1 || ev[0]["kind"] != "resolved" || ev[0]["reviewID"] != p.ID {
		t.Fatal("missing desktop resolution")
	}
	if _, err := s.replyText(reply); err != errChanged {
		t.Fatal("already answered")
	}
	next := questionsFor(thread, 1, turn{ID: "turn", Status: "inProgress", Items: []entry{user, item}})
	if len(next.pending()) != 0 {
		t.Fatal("replay reopened answered question")
	}
}

func TestLiveAsyncQuestions(t *testing.T) {
	s := questionsFor("chat", 1, turn{ID: "turn", Status: "inProgress"})
	item := testQuestionItem("call_2")
	event := wire{"kind": "item", "turnId": "turn", "item": item}
	if len(s.changes(event)) != 1 || len(s.changes(event)) != 0 {
		t.Fatal("live duplicate")
	}
	event["turnId"] = "other"
	event["item"] = testQuestionItem("other")
	if len(s.changes(event)) != 0 {
		t.Fatal("wrong turn")
	}
	secret := testQuestionItem("call_3")
	secret.ask[0].IsSecret = true
	s.observe(secret)
	if len(s.pending()) != 1 {
		t.Fatal("secret question")
	}
	s.changes(wire{"kind": "turn", "turn": turn{ID: "turn", Status: "completed"}})
	if len(s.pending()) != 0 {
		t.Fatal("turn completed")
	}
}

// Async replies are user messages to a single live turn. No JSON-RPC
// approval, new turn or fallback write may ever be attempted.
func TestAsyncSteerReceipt(t *testing.T) {
	item := testQuestionItem("call_1")
	p, _ := item.asyncPrompt("chat", "turn", 42)
	a := access{Scope: "chat", Account: digest([]byte("test\x00example\x00\x00"))}
	req := action{Kind: "review", Thread: "chat", Turn: "turn", RequestID: random(16), Reply: &reviewReply{
		Decision: "answer", ID: p.ID, Version: p.Version, Answers: map[string]string{"async.0": "table", "async.1": "custom"},
	}}
	if req.validate() != nil {
		t.Fatal("phone form rejected")
	}
	for _, tc := range []struct {
		mode   string
		writes int32
		want   error
	}{
		{"same", 1, nil}, {"ended", 0, errChanged}, {"answered", 0, errChanged}, {"mismatch", 1, errChanged},
	} {
		t.Run(tc.mode, func(t *testing.T) {
			var calls atomic.Int32
			s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				up := websocket.Upgrader{}
				conn, e := up.Upgrade(w, r, nil)
				if e != nil {
					t.Error(e)
					return
				}
				defer conn.Close()
				for {
					var msg struct {
						ID     int
						Method string
						Params struct {
							ThreadID, ExpectedTurnID, ClientUserMessageID string
							Input                                         []struct{ Type, Text string }
						}
					}
					if conn.ReadJSON(&msg) != nil {
						return
					}
					var result wire
					switch msg.Method {
					case "thread/resume":
						result = wire{"thread": wire{"id": "chat"}}
					case "thread/turns/list":
						items := []wire{{"id": item.ID, "type": "agentMessage", "questions": item.ask, "delivery": "async"}}
						status := "inProgress"
						if tc.mode == "ended" {
							status = "completed"
						}
						if tc.mode == "answered" {
							b, _ := json.Marshal([]questionAnswer{{answerKey(item.ID, 0), "Table or list?", "list"}})
							items = append(items, wire{"id": "user", "type": "userMessage", "content": []wire{{"type": "text", "text": answerOpen + string(b) + answerClose}}})
						}
						result = wire{"data": []wire{{"id": "turn", "status": status, "items": items}}}
					case "account/read":
						result = wire{"account": wire{"type": "test", "email": "example"}}
					case "turn/steer":
						calls.Add(1)
						par := msg.Params
						if par.ThreadID != "chat" || par.ExpectedTurnID != "turn" || par.ClientUserMessageID != req.RequestID || len(par.Input) != 1 || par.Input[0].Type != "text" || len(parseAnswers(par.Input[0].Text)) != 2 {
							t.Error("incorrect routing")
						}
						result = wire{"turnId": "turn"}
						if tc.mode == "mismatch" {
							result["turnId"] = "different"
						}
					default:
						t.Error("unexpected operation", msg.Method)
						return
					}
					if conn.WriteJSON(wire{"id": msg.ID, "result": result}) != nil {
						return
					}
				}
			}))
			defer s.Close()
			ws, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(s.URL, "http"), nil)
			if err != nil {
				t.Fatal(err)
			}
			defer ws.Close()
			c := &rpc{ws: ws, pid: 42}
			g := gateway{peers: []device{{ID: "phone", Access: a}}}
			receipt, err := g.answerAsync(c, "phone", a, req)
			if err != tc.want || (err == nil && (receipt.Thread != "chat" || receipt.Turn != "turn")) {
				t.Fatal("unexpected receipt", err)
			}
			if _, err = g.answerAsync(c, "phone", a, req); err != errChanged || calls.Load() != tc.writes {
				t.Fatal("duplicate", err, calls.Load())
			}
		})
	}
}
