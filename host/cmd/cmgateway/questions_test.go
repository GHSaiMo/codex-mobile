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
	s.changes(wire{"kind": "turn", "turn": turn{ID: "older", Status: "completed"}})
	if len(s.pending()) != 1 {
		t.Fatal("old completion closed a newer question")
	}
	s.changes(wire{"kind": "turn", "turn": turn{ID: "turn", Status: "completed"}})
	if len(s.pending()) != 0 {
		t.Fatal("turn completed")
	}
	event["turnId"] = "turn"
	if len(s.changes(event)) != 0 || len(s.pending()) != 0 {
		t.Fatal("late replay reopened a completed turn")
	}
}

func TestUnansweredQuestionHistory(t *testing.T) {
	asked, answered := testQuestionItem("a"), testQuestionItem("b")
	reply := entry{ID: "reply", Role: "user", answered: []questionAnswer{{answerKey("b", 1), "Notes?", "none"}}}
	invalid := testQuestionItem("invalid")
	invalid.ask[0].Options = []string{"same", "same"}
	for _, status := range []string{"inProgress", "unknown", "completed", "failed", "interrupted"} {
		v := turn{ID: "turn", Status: status, Items: []entry{asked, reply, answered, invalid, {ID: "text", Role: "assistant", Text: asked.Text}}}
		v.HasMoreItems = true
		v.markUnanswered("chat")
		if v.Items[0].UnansweredQuestion {
			t.Fatal("inferred a missing answer on a partial page")
		}
		v.HasMoreItems = false
		v.markUnanswered("chat")
		h := cloneHistory(history{Turns: []turn{v}})
		b, err := json.Marshal(h)
		want := 0
		if settled(status) {
			want = 1
		}
		if err != nil || v.Items[0].UnansweredQuestion != settled(status) ||
			strings.Count(string(b), `"unansweredQuestion":true`) != want ||
			strings.Contains(string(b), `"unansweredQuestion":false`) {
			t.Fatalf("unexpected history for %s: %s", status, b)
		}
		if status == "inProgress" && h.matchesStatus("idle") {
			t.Fatal("cached active question outlived the turn")
		}
	}
}

// iOS reconciles a completed turn with /v1/items and caches the replacement
// rows. Exercise that read separately from the live completion and snapshot.
func TestQuestionItemRefresh(t *testing.T) {
	for _, mode := range []string{"expired", "active", "answered", "lateReply", "olderPage", "foreign", "unknown", "plain", "changed"} {
		t.Run(mode, func(t *testing.T) {
			row := func(id, title string) wire {
				return wire{"turnId": "turn", "item": wire{"id": id, "type": "agentMessage", "delivery": "async",
					"questions": []wire{{"title": title, "options": []string{"A", "B"}}}}}
			}
			q := row("q", "Choose?")
			end := wire{"turnId": "turn", "item": wire{"id": "end", "type": "agentMessage", "text": "done"}}
			answer, _ := json.Marshal([]questionAnswer{{answerKey("q", 0), "Choose?", "A"}})
			reply := wire{"turnId": "turn", "item": wire{"id": "answer", "type": "userMessage",
				"content": []wire{{"type": "text", "text": answerOpen + string(answer) + answerClose}}}}
			c, closeWS := dialTestWS(t, func(ws *websocket.Conn) {
				reads := 0
				for {
					var req struct {
						ID     int
						Method string
						Params wire
					}
					if ws.ReadJSON(&req) != nil {
						return
					}
					if req.Params["threadId"] != "chat" {
						t.Error("wrong thread")
						return
					}
					result := wire{}
					switch req.Method {
					case "thread/turns/list":
						if req.Params["itemsView"] != "notLoaded" || mode == "plain" || mode == "answered" {
							t.Error("unnecessary history lookup")
						}
						status := "completed"
						if mode == "active" {
							status = "inProgress"
						}
						headers := []wire{{"id": "new", "status": "completed"}}
						if mode != "unknown" {
							headers = append(headers, wire{"id": "turn", "status": status})
						}
						result["data"] = headers
					case "thread/items/list":
						if req.Params["turnId"] != "turn" || req.Params["deferImages"] != true || req.Params["deferOutput"] == nil {
							t.Error("wrong turn or missing deferral")
						}
						if cur, hasCursor := req.Params["cursor"]; hasCursor && cur == nil {
							t.Error("nil cursor must be omitted instead of serialized as null")
						}
						reads++
						switch {
						case mode == "plain":
							result["data"] = []wire{end}
						case mode == "answered":
							result["data"] = []wire{end, reply, q}
						case reads == 1 && mode == "olderPage":
							result["data"] = []wire{q}
						case reads > 1 && mode == "changed":
							result["data"] = []wire{end, row("q", "Different?")}
						case reads > 1 && (mode == "lateReply" || mode == "foreign" || mode == "olderPage"):
							if req.Params["cursor"] == "older" {
								result["data"] = []wire{q}
							} else {
								newer := end
								if mode == "lateReply" {
									newer = reply
								}
								if mode == "foreign" {
									newer = wire{"turnId": "other", "item": end["item"]}
								}
								result["data"], result["nextCursor"] = []wire{newer}, "older"
							}
						default:
							result["data"] = []wire{end, q}
						}
					default:
						t.Error("unexpected method", req.Method)
						return
					}
					if ws.WriteJSON(wire{"id": req.ID, "result": result}) != nil {
						return
					}
				}
			})
			defer closeWS()
			before := ""
			if mode == "olderPage" {
				before = "end"
			}
			page, err := c.turnItemsPage("chat", "turn", "", before, 200, access{})
			if err != nil || page.TurnID != "turn" || len(page.Items) == 0 || page.HasMore {
				t.Fatalf("refresh failed: %v", err)
			}
			b, err := json.Marshal(page)
			want := mode == "expired" || mode == "olderPage"
			if err != nil || strings.Contains(string(b), `"unansweredQuestion":true`) != want ||
				page.Items[0].UnansweredQuestion != want || (want && page.Items[0].ID != "q") ||
				(mode == "olderPage" && len(page.Items) != 1) {
				t.Fatalf("wrong refreshed page: %s", b)
			}
		})
	}
}

// An incremental reconnect only includes the most recent anchor and new items.
// The older question and its possible answer are on different deferred pages.
func TestAsyncQuestionsReconnect(t *testing.T) {
	for _, mode := range []string{"live", "ended", "answered", "duringRead", "nextTurn", "foreignPage", "brokenCursor"} {
		t.Run(mode, func(t *testing.T) {
			account := desktopAccount{Type: "chatgpt", Email: "u@test", ID: "acc1"}
			g := &gateway{peers: []device{{ID: "phone"}}}
			grant := g.accessFor("phone", account.key())
			c, closeWS := dialTestWS(t, func(ws *websocket.Conn) {
				defer ws.Close()
				question := wire{"id": "before", "type": "agentMessage", "delivery": "async", "phase": "final_answer",
					"questions": []wire{{"title": "Choose?", "options": []string{"A", "B"}}}}
				completion := wire{"method": "turn/completed", "params": wire{"threadId": "chat", "turn": wire{
					"id": "turn", "status": "completed", "items": []wire{{"id": "last", "type": "agentMessage", "text": "done"}},
				}}}
				for {
					var req struct {
						ID     int
						Method string
						Params wire
					}
					if ws.ReadJSON(&req) != nil {
						return
					}
					done := false
					result := wire{}
					switch req.Method {
					case "collaborationMode/list":
					case "thread/resume":
						result = wire{"thread": wire{"id": "chat", "status": wire{"type": "active"}}, "itemsRevision": "R"}
					case "account/read":
						result = wire{"account": wire{"type": account.Type, "email": account.Email, "id": account.ID}}
					case "thread/turns/list":
						status := "inProgress"
						if mode == "ended" {
							status = "completed"
						}
						result = wire{"data": []wire{{"id": "turn", "status": status}}}
					case "thread/items/read":
						result = wire{"data": []wire{{"turnId": "turn", "item": wire{"id": "anchor", "type": "agentMessage", "text": "after"}}}}
					case "thread/items/list":
						if req.Params["turnId"] != "turn" || req.Params["threadId"] != "chat" || req.Params["deferImages"] != true || req.Params["deferOutput"] == nil {
							t.Error("question read must stay within the turn and defer large output")
							return
						}
						if req.Params["sortDirection"] == "asc" {
							result = wire{"data": []wire{}}
						} else if req.Params["cursor"] != "older" {
							if cur, _ := req.Params["cursor"].(map[string]any); cur["itemId"] != "anchor" {
								t.Error("expected anchor cursor")
								return
							}
							data := []wire{{"turnId": "turn", "item": wire{"type": "commandExecution", "id": "tool"}}}
							if mode == "answered" {
								answer, _ := json.Marshal([]questionAnswer{{answerKey("before", 0), "Choose?", "A"}})
								data = append(data, wire{"turnId": "turn", "item": wire{"type": "userMessage", "id": "reply",
									"content": []wire{{"type": "text", "text": answerOpen + string(answer) + answerClose}}}})
							}
							result = wire{"data": data, "nextCursor": "older"}
						} else {
							turnID := "turn"
							if mode == "foreignPage" {
								turnID = "other"
							}
							result = wire{"data": []wire{{"turnId": turnID, "item": question}}}
							if mode == "brokenCursor" {
								result["nextCursor"] = "older"
							}
							if mode == "duringRead" || mode == "nextTurn" {
								_ = ws.WriteJSON(completion)
								if mode == "nextTurn" {
									_ = ws.WriteJSON(wire{"method": "turn/started", "params": wire{"threadId": "chat",
										"turn": wire{"id": "next", "status": "inProgress"}}})
									question["id"] = "new-question"
									_ = ws.WriteJSON(wire{"method": "item/completed", "params": wire{"threadId": "chat",
										"turnId": "next", "item": question}})
									question["id"] = "before"
								}
							} else if mode == "live" {
								_ = ws.WriteJSON(wire{"method": "turn/completed", "params": wire{"threadId": "chat",
									"turn": wire{"id": "older", "status": "completed"}}})
							}
							done = true
						}
					default:
						t.Error("unexpected RPC", req.Method)
						return
					}
					_ = ws.WriteJSON(wire{"id": req.ID, "result": result})
					if done {
						if mode != "ended" && mode != "duringRead" && mode != "nextTurn" {
							_ = ws.WriteJSON(completion)
						}
						return
					}
				}
			})
			defer closeWS()
			req := httptest.NewRequest("GET", "https://gateway/v1/events?thread=chat&itemWindow=200&sinceRev=v3:R:11&anchorTurn=turn&anchorItem=anchor", nil)
			req.RemoteAddr = "127.0.0.1:12345"
			rec := httptest.NewRecorder()
			g.events(rec, req, c, "phone", grant, "chat")
			body := rec.Body.String()
			if !strings.Contains(body, `"kind":"sync"`) || !strings.Contains(body, `"status":"completed"`) || strings.Contains(body, `"id":"older"`) {
				t.Fatalf("missing turn update: %s", body)
			}
			if strings.Contains(body, `"sourceItem":"before"`) != (mode == "live") {
				t.Fatalf("wrong form state: %s", body)
			}
			if mode == "nextTurn" {
				start := strings.Index(body, `"id":"next"`)
				if start < 0 || strings.Index(body, `"sourceItem":"new-question"`) < start {
					t.Fatalf("next turn not replayed before its form: %s", body)
				}
			}
			wantHistory := mode == "live" || mode == "ended" || mode == "duringRead" || mode == "nextTurn"
			if strings.Contains(body, `"unansweredQuestion":true`) != wantHistory ||
				strings.Contains(body, `"id":"before"`) != wantHistory {
				t.Fatalf("wrong terminal marker: %s", body)
			}
		})
	}
}

func TestAsyncQuestionsWindow(t *testing.T) {
	for _, status := range []string{"completed", "inProgress"} {
		question := testQuestionItem("visible")
		tail := turn{ID: "turn", Status: status, HasMoreItems: true, ItemsCursor: "prev", Items: []entry{question}}
		c, closeWS := dialTestWS(t, func(ws *websocket.Conn) {
			defer ws.Close()
			var req struct {
				ID     int
				Method string
				Params wire
			}
			if ws.ReadJSON(&req) != nil || req.Method != "thread/items/list" || req.Params["cursor"] != "prev" {
				t.Error("missing window continuation")
				return
			}
			_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{
				{"turnId": "turn", "item": wire{"type": "agentMessage", "id": "outside", "delivery": "async",
					"questions": []wire{{"title": "Earlier?"}}}},
				{"turnId": "turn", "item": wire{"type": "agentMessage", "id": "secret", "delivery": "async",
					"questions": []wire{{"title": "Hidden?", "isSecret": true}}}},
			}}})
		})
		s := c.restoreQuestions("chat", &tail, "")
		closeWS()
		if len(tail.Items) != 1 || tail.Items[0].ID != "visible" || tail.Items[0].UnansweredQuestion != settled(status) {
			t.Fatalf("window changed or premature unanswered marker: %+v", tail)
		}
		p := s.pending()
		if status == "inProgress" {
			if len(p) != 2 || p[0].SourceItem != "outside" || p[1].SourceItem != "visible" {
				t.Fatalf("bad active window: %+v", p)
			}
		} else if len(p) != 0 {
			t.Fatal("answered after completion")
		}
	}
}

// Async replies are user messages to a single live turn. No JSON-RPC
// approval, new turn or fallback write may ever be attempted.
func TestAsyncSteerReceipt(t *testing.T) {
	item := testQuestionItem("call_1")
	p, _ := item.asyncPrompt("chat", "turn", 42)
	a := fullAccess(digest([]byte("test\x00example\x00\x00")))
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
			g := gateway{peers: []device{{ID: "phone"}}}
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
