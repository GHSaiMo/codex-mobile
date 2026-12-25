package main

import (
	"encoding/json"
	"github.com/gorilla/websocket"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func sampleApproval() notification {
	var n notification
	n.ID = json.RawMessage(`"opaque"`)
	n.Method = commandReview
	n.Params.ThreadID = "chat"
	n.Params.TurnID = "turn"
	n.Params.ItemID = "call"
	n.Params.StartedAtMs = 123456
	n.Params.Kind = "command"
	n.Params.EnvironmentID = "local"
	n.Params.Command = "printf sample"
	n.Params.Cwd = "/tmp/test"
	n.Params.AvailableDecisions = []json.RawMessage{json.RawMessage(`"accept"`), json.RawMessage(`"acceptForSession"`), json.RawMessage(`"cancel"`), json.RawMessage(`{"other":1}`)}
	return n
}
func TestApprovalConstraints(t *testing.T) {
	n := sampleApproval()
	r, ok := n.prompt("chat", access{Review: true}, 42)
	if !ok || r.Kind != "command" || strings.Join(r.Choices, ",") != "accept,cancel" {
		t.Fatal(r)
	}
	if n.reviewEvent("other", access{Review: true}, 42) != nil {
		t.Fatal("wrong thread")
	}
	hidden, _ := json.Marshal(n.reviewEvent("chat", access{Review: false}, 42))
	for _, v := range []string{"printf", "/tmp/", "opaque", "accept", "choices"} {
		if strings.Contains(string(hidden), v) {
			t.Fatal("disclosed command")
		}
	}
	reply := reviewReply{ID: r.ID, Version: r.Version, Decision: "accept"}
	if _, err := r.result(reply); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 10; i++ {
		m := sampleApproval()
		pid := 42
		switch i {
		case 0:
			m.Params.Command = "changed"
		case 1:
			m.Params.ApprovalID = "new callback"
		case 2:
			pid++
		case 3:
			m.Params.AdditionalPermissions = json.RawMessage(`{}`)
		case 4:
			m.Params.NetworkApprovalContext = json.RawMessage(`{}`)
		case 5:
			m.Params.Command = "abc\u202e"
		case 6:
			m.Params.EnvironmentID = "other"
		case 7:
			m.Params.Kind = "stdin"
		case 8:
			m.Method = fileReview
		case 9:
			m.Params.StartedAtMs = 0
		}
		altered, _ := m.prompt("chat", access{Review: true}, pid)
		if _, err := altered.result(reply); err == nil {
			t.Fatal("stale response", i)
		}
		if i >= 3 && (altered.Kind != "desktop" || altered.Command != "") {
			t.Fatal("untrusted approval", i)
		}
	}
	for _, v := range []string{"decline", "acceptForSession", "unknown"} {
		reply.Decision = v
		if _, err := r.result(reply); err == nil {
			t.Fatal(v)
		}
	}
	n.Method = resolved
	n.Params.RequestID = n.ID
	if n.reviewEvent("chat", access{Review: false}, 42)["reviewID"] != r.ID {
		t.Fatal("resolution mismatch")
	}
}
func TestQuestionConstraints(t *testing.T) {
	n := sampleApproval()
	n.Method = questionReview
	n.Params.Questions = []question{{ID: "q", Question: "Format?", Options: []questionOption{{Label: "table"}}}}
	r, _ := n.prompt("chat", access{Review: true}, 1)
	a := reviewReply{ID: r.ID, Version: r.Version, Decision: "answer", Answers: map[string]string{"q": "table"}}
	result, err := r.result(a)
	b, _ := json.Marshal(result)
	if err != nil || string(b) != `{"answers":{"q":{"answers":["table"]}}}` {
		t.Fatal(err, string(b))
	}
	a.Answers["q"] = "custom"
	if _, err = r.result(a); err != errInput {
		t.Fatal("unlisted choice")
	}
	n.Params.Questions[0].IsOther = true
	r, _ = n.prompt("chat", access{Review: true}, 1)
	a.Version = r.Version
	if _, err = r.result(a); err != nil {
		t.Fatal(err)
	}
	n.Params.Questions[0].IsSecret = true
	r, _ = n.prompt("chat", access{Review: true}, 1)
	if r.Kind != "desktop" || len(r.Questions) > 0 {
		t.Fatal("secret question")
	}
}
func TestReviewReplayAndResolution(t *testing.T) {
	for _, desktopFirst := range []bool{true, false} {
		t.Run(map[bool]string{true: "desktop", false: "phone"}[desktopFirst], func(t *testing.T) {
			n := sampleApproval()
			r, _ := n.prompt("chat", access{Review: true}, 42)
			a := access{Account: digest([]byte("test\x00example\x00\x00")), Scope: "chat", Review: true}
			g := gateway{peers: []device{{ID: "phone", Access: a}}}
			req := action{Kind: "review", RequestID: random(16), Thread: "chat", Turn: "turn", Reply: &reviewReply{ID: r.ID, Version: r.Version, Decision: "accept"}}
			if req.validate() != nil {
				t.Fatal("invalid")
			}
			denied := a
			denied.Review = false
			if _, err := g.answer(nil, "phone", denied, req); err != errDenied {
				t.Fatal("review not granted")
			}
			s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, h *http.Request) {
				up := websocket.Upgrader{}
				conn, e := up.Upgrade(w, h, nil)
				if e != nil {
					t.Error(e)
					return
				}
				defer conn.Close()
				closeEvent := wire{"method": resolved, "params": wire{"threadId": "chat", "requestId": n.ID}}
				for i, method := range []string{"thread/resume", "thread/turns/list", "account/read"} {
					var rpcReq struct {
						ID     int
						Method string
					}
					if conn.ReadJSON(&rpcReq) != nil || rpcReq.Method != method {
						t.Error("unexpected request", method)
						return
					}
					var payload wire
					switch i {
					case 0:
						conn.WriteJSON(wire{"id": n.ID, "method": n.Method, "params": n.Params})
						payload = wire{"thread": wire{"id": "chat"}}
					case 1:
						payload = wire{"data": []wire{{"id": "turn", "status": "inProgress"}}}
					case 2:
						if desktopFirst {
							conn.WriteJSON(closeEvent)
						}
						payload = wire{"account": wire{"type": "test", "email": "example"}}
					}
					conn.WriteJSON(wire{"id": rpcReq.ID, "result": payload})
				}
				var answer struct {
					ID     string
					Result map[string]string
				}
				err := conn.ReadJSON(&answer)
				if desktopFirst {
					if err == nil {
						t.Error("stale response")
					}
					return
				}
				if err != nil || answer.ID != "opaque" || answer.Result["decision"] != "accept" || len(answer.Result) != 1 {
					t.Error("reply mismatch")
					return
				}
				conn.WriteJSON(closeEvent)
			}))
			defer s.Close()
			ws, _, e := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(s.URL, "http"), nil)
			if e != nil {
				t.Fatal(e)
			}
			defer ws.Close()
			ans, e := g.answer(&rpc{ws: ws, pid: 42}, "phone", a, req)
			if desktopFirst {
				if e != errChanged {
					t.Fatal(e)
				}
			} else if e != nil || ans.Turn != "turn" {
				t.Fatal(e)
			}
		})
	}
}

func TestMissingGrantReminder(t *testing.T) {
	n := sampleApproval()
	p := pendingFile()
	for _, item := range []struct {
		request notification
		grant   string
	}{{n, "review"}, {p, "patch"}} {
		r, ok := item.request.prompt("chat", access{}, 10)
		if !ok || r.Kind != "desktop" || r.MissingGrant != item.grant || r.Version != "" || r.Reason != "" || r.Command != "" || r.Directory != "" || len(r.Choices)+len(r.Questions) != 0 {
			t.Fatal("unprivileged reminder", r)
		}
	}
	n.Params.NetworkApprovalContext = json.RawMessage(`{}`)
	p.Params.GrantRoot = json.RawMessage(`"/root"`)
	q := sampleApproval()
	q.Method = questionReview
	q.Params.Questions = []question{{ID: "q", Question: "secret", IsSecret: true}}
	for _, request := range []notification{n, p, q} {
		r, ok := request.prompt("chat", access{}, 10)
		if !ok || r.Kind != "desktop" || r.MissingGrant != "" || len(r.Questions) > 0 {
			t.Fatal("suggested a useless grant", r)
		}
	}
}
