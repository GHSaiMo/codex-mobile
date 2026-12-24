package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/gorilla/websocket"
)

func pendingFile() notification {
	var n notification
	n.Method = fileReview
	n.ID = json.RawMessage("0")
	n.Params.ThreadID = "chat"
	n.Params.TurnID = "turn"
	n.Params.ItemID = "patch"
	n.Params.StartedAtMs = 123
	n.Params.Reason = "test"
	return n
}
func patchStarted(path, diff string) notification {
	var n notification
	n.Method = "item/started"
	n.Params.ThreadID = "chat"
	n.Params.TurnID = "turn"
	n.Params.Item, _ = json.Marshal(wire{"id": "patch", "type": "fileChange", "status": "inProgress", "startedAtMs": 122, "completedAtMs": nil, "changes": []wire{{"path": path, "kind": wire{"type": "add"}, "diff": diff}}})
	return n
}

func TestPatchReviewAccess(t *testing.T) {
	n := pendingFile()
	grant := access{Changes: true, PatchApproval: true}
	r, ok := n.prompt("chat", grant, 2)
	if !ok || r.Kind != "patch" || len(r.Version) != 64 || strings.Join(r.Choices, ",") != "accept,decline,cancel" {
		t.Fatal("single-use choices")
	}
	if _, err := r.result(reviewReply{ID: r.ID, Version: r.Version, Decision: "acceptForSession"}); err == nil {
		t.Fatal("persistent grant")
	}
	for _, a := range []access{{}, {Review: true, Changes: true}, {PatchApproval: true}} {
		v, _ := n.prompt("chat", a, 2)
		if v.Kind != "desktop" || v.Reason != "" || v.Version != "" || a.canReply(&reviewReply{PatchVersion: r.Version}) {
			t.Fatal("file permission leak")
		}
	}
	if grant.canReply(&reviewReply{Decision: "accept"}) {
		t.Fatal("file grant allowed command")
	}
	if c, _ := sampleApproval().prompt("chat", grant, 2); c.Kind != "desktop" {
		t.Fatal("command grant leaked")
	}
	for _, change := range []func(*notification){
		func(n *notification) { n.Params.GrantRoot = json.RawMessage(`"/project"`) },
		func(n *notification) { n.Params.GrantRoot = json.RawMessage(`""`) },
		func(n *notification) { n.Params.EnvironmentID = "remote" },
		func(n *notification) { n.Params.AdditionalPermissions = json.RawMessage("{}") },
		func(n *notification) { n.Params.NetworkApprovalContext = json.RawMessage("{}") },
		func(n *notification) { n.Params.StartedAtMs = 0 },
		func(n *notification) { n.Params.Reason = "a\u202eb" },
	} {
		bad := n
		change(&bad)
		v, _ := bad.prompt("chat", grant, 2)
		if v.Kind != "desktop" {
			t.Fatal("unsupported request")
		}
	}
}

func TestPatchReviewProjection(t *testing.T) {
	r, _ := pendingFile().prompt("chat", access{Changes: true, PatchApproval: true}, 2)
	get := func(n notification) (approvalPatch, error) {
		var p patchReplay
		p.observe(n)
		return p.forReview(r)
	}
	base := patchStarted(fixturePath("/a/file"), "hello\n")
	expected, err := get(base)
	if err != nil || expected.Files[0].Name != fixturePath("/a/file") || expected.Files[0].Diff != "hello\n" {
		t.Fatal(expected, err)
	}
	for _, n := range []notification{patchStarted(fixturePath("/b/file"), "hello\n"), patchStarted(fixturePath("/a/file"), "HELLO\n")} {
		next, e := get(n)
		if e != nil || next.Version == expected.Version {
			t.Fatal("wrong patch binding")
		}
	}
	for _, n := range []notification{patchStarted(fixturePath("/a/file"), ""), patchStarted(fixturePath("/a/../file"), "safe"), patchStarted("file", "safe"), patchStarted(fixturePath("/a/\tfile"), "safe"), patchStarted(fixturePath("/a/file"), "a\u202eb"), patchStarted(fixturePath("/a/file"), strings.Repeat("a", 8193)), patchStarted(fixturePath("/a/file"), strings.Repeat("a\n", 2501)), patchStarted(fixturePath("/a/file"), strings.Repeat("a\x00", 8))} {
		if _, e := get(n); e != errChanged {
			t.Fatal("incomplete or misleading patch")
		}
	}
	var p patchReplay
	p.observe(base)
	p.observe(notification{Method: "item/fileChange/patchUpdated"})
	if _, e := p.forReview(r); e != errChanged {
		t.Fatal("patch changed during replay")
	}
	var item patchItem
	raw := `{"type":"fileChange","status":"inProgress","id":"patch","startedAtMs":25,"changes":[{"path":"/secret/a","kind":{"type":"update","move_path":"/secret/b"},"diff":"@@ -1 +1 @@\n-old\n+new\n\nMoved to: /secret/b"}]}`
	if windowsHost {
		raw = strings.ReplaceAll(raw, "/secret/", `C:\\secret\\`)
	}
	if json.Unmarshal([]byte(raw), &item) != nil {
		t.Fatal("fixture")
	}
	read, e := item.preview("patch")
	b, _ := json.Marshal(read)
	if e != nil || strings.Contains(string(b), "/secret/") || read.Files[0].MoveTo != "b" {
		t.Fatal("move destination disclosed")
	}
	base.Params.Item = json.RawMessage(raw)
	result, e := get(base)
	if e != nil || result.Files[0].MoveTo != fixturePath("/secret/b") || result.Files[0].Name != fixturePath("/secret/a") {
		t.Fatal("missing paths")
	}
	base.Params.Item = json.RawMessage(strings.Replace(raw, `"type":"update"`, `"type":"update","unexpected":1`, 1))
	if _, e = get(base); e != errChanged {
		t.Fatal("unknown change accepted")
	}
}

func TestFileReviewReplay(t *testing.T) {
	for _, scenario := range []string{"accept", "decline", "cancel", "desktop", "wrongPath", "stale", "turnEnded", "completed", "otherThread", "otherTurn", "otherRequest", "revoked", "commandOnly", "repeat", "persistent", "staleVersion", "noPreview"} {
		t.Run(scenario, func(t *testing.T) {
			grant := access{Changes: true, PatchApproval: true, Account: digest([]byte("test\x00example\x00\x00")), Scope: "chat"}
			g := gateway{peers: []device{{ID: "phone", Access: grant}}}
			ask := pendingFile()
			item := patchStarted(fixturePath("/project/receipt"), "yes")
			header, _ := ask.prompt("chat", grant, 42)
			var p patchReplay
			p.observe(item)
			preview, e := p.forReview(header)
			if e != nil {
				t.Fatal(e)
			}
			decision := "accept"
			success := scenario == "accept" || scenario == "decline" || scenario == "cancel"
			if success {
				decision = scenario
			}
			req := action{Kind: "review", Thread: "chat", Turn: "turn", RequestID: random(16), Reply: &reviewReply{ID: header.ID, Version: header.Version, Decision: decision, PatchVersion: preview.Version}}
			switch scenario {
			case "wrongPath":
				item = patchStarted(fixturePath("/elsewhere/receipt"), "yes")
			case "stale":
				item = patchStarted(fixturePath("/project/receipt"), "no")
			case "otherThread":
				item.Params.ThreadID = "elsewhere"
			case "otherTurn":
				item.Params.TurnID = "new"
			case "otherRequest":
				ask.ID = json.RawMessage("77")
			case "persistent":
				req.Reply.Decision = "acceptForSession"
			case "completed":
				item.Method = "item/completed"
			case "staleVersion":
				req.Reply.Version = digest([]byte("other"))
			case "revoked":
				g.peers[0].Access = access{}
			case "commandOnly":
				grant.Review = true
				grant.PatchApproval = false
			case "repeat":
				g.claim("review:" + header.Version)
			case "noPreview":
				grant.Review = true
				req.Reply.PatchVersion = ""
			}
			if req.validate() != nil {
				t.Fatal("bad fixture")
			}
			done := make(chan struct{})
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, h *http.Request) {
				defer close(done)
				up := websocket.Upgrader{}
				sock, err := up.Upgrade(w, h, nil)
				if err != nil {
					t.Error(err)
					return
				}
				defer sock.Close()
				resolvedMsg := wire{"method": resolved, "params": wire{"threadId": "chat", "requestId": ask.ID}}
				for _, method := range []string{"thread/resume", "thread/turns/list", "account/read"} {
					var q struct {
						Method string
						ID     int
					}
					if sock.ReadJSON(&q) != nil {
						if scenario != "commandOnly" && scenario != "turnEnded" {
							t.Error("unexpected close", method)
						}
						return
					}
					if q.Method != method {
						t.Error("unexpected method", q.Method)
						return
					}
					var payload wire
					switch method {
					case "thread/resume":
						sock.WriteJSON(wire{"method": item.Method, "params": item.Params})
						sock.WriteJSON(wire{"method": ask.Method, "id": ask.ID, "params": ask.Params})
						payload = wire{"thread": wire{"id": "chat"}}
					case "thread/turns/list":
						status := "inProgress"
						if scenario == "turnEnded" {
							status = "completed"
						}
						payload = wire{"data": []wire{{"id": "turn", "status": status}}}
					case "account/read":
						if scenario == "desktop" {
							sock.WriteJSON(resolvedMsg)
						}
						payload = wire{"account": wire{"type": "test", "email": "example"}}
					}
					sock.WriteJSON(wire{"id": q.ID, "result": payload})
				}
				var answer struct {
					ID     json.RawMessage
					Result map[string]string
				}
				err = sock.ReadJSON(&answer)
				if !success {
					if err == nil {
						t.Error("stale or unauthorized decision sent")
					}
					return
				}
				if err != nil || string(answer.ID) != "0" || len(answer.Result) != 1 || answer.Result["decision"] != decision {
					t.Error("wrong approval", err)
					return
				}
				sock.WriteJSON(resolvedMsg)
			}))
			defer server.Close()
			ws, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(server.URL, "http"), nil)
			if err != nil {
				t.Fatal(err)
			}
			receipt, err := g.answer(&rpc{ws: ws, pid: 42}, "phone", grant, req)
			ws.Close()
			<-done
			if (err == nil) != success || success && (receipt.Thread != "chat" || receipt.Turn != "turn") {
				t.Fatal("incorrect result", err)
			}
		})
	}
}
