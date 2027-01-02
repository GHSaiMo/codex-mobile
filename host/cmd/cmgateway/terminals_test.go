package main

import (
	"encoding/json"
	"strings"
	"testing"

	"github.com/gorilla/websocket"
)

func TestTerminalProjection(t *testing.T) {
	p := hostTerminal{ItemID: "item-private", ProcessID: "process-private", Command: "sleep 60", Cwd: "/private/root"}
	page := terminalPage{Data: []hostTerminal{p}}
	a := access{Account: "test", Scope: "a", Review: true, TerminalStop: true}
	v := page.rows("a", 72, a)[0]
	b, _ := json.Marshal(v)
	if v.Version != "" || v.Command != "" || strings.Contains(string(b), "private") || strings.Contains(string(b), "sleep") {
		t.Fatal("sensitive terminal data", v)
	}
	a.TerminalCommands = true
	a.TerminalStop = false
	read := page.rows("a", 72, a)[0]
	b, _ = json.Marshal(read)
	if read.Command != p.Command || read.Version != "" || strings.Contains(string(b), "private") {
		t.Fatal("bad read grant")
	}
	a.TerminalStop = true
	p.Command = strings.Repeat("a", 8193)
	if long := p.present("a", 72, a); long.Command != "" || long.Version != "" {
		t.Fatal("truncated command would be ambiguous")
	}
	if _, err := new(rpc).taskBoard(a, "a"); err != errDenied {
		t.Fatal("single-thread access should not return other tasks")
	}
}

func TestStopTerminalIdentity(t *testing.T) {
	a := access{Account: "test", Scope: "a", TerminalCommands: true, TerminalStop: true}
	p := hostTerminal{ItemID: "i", ProcessID: "p", Command: "sleep 60", Cwd: "/local"}
	v := p.present("a", 72, a)
	req := action{Kind: "stopTerminal", Thread: "a", RequestID: random(16), Entry: v.ID, Version: v.Version}
	if req.validate() != nil {
		t.Fatal("expected stop")
	}
	for _, bad := range []func(*action){func(a *action) { a.Turn = "turn" }, func(a *action) { a.Text = "kill" }, func(a *action) { a.Entry = "p" }, func(a *action) { a.Version = "" }, func(a *action) { a.Project = "extra" }, func(a *action) { a.Goal = &goalChange{} }, func(a *action) { a.Skills = []string{"x"} }} {
		r := req
		bad(&r)
		if r.validate() != errInput {
			t.Fatal("accepted invalid stop", r)
		}
	}
	page := terminalPage{Data: []hostTerminal{p}}
	for _, bad := range []func(*access){func(a *access) { a.Scope = "other" }, func(a *access) { a.TerminalStop = false }, func(a *access) { a.TerminalCommands = false }} {
		g := a
		bad(&g)
		gw := gateway{peers: []device{{ID: "p"}}}
		if _, err := gw.mutate("p", g, req); err != errDenied {
			t.Fatal("implicit authorization", err)
		}
		if _, err := page.target(req, 72, g); err != errDenied {
			t.Fatal("scope", err)
		}
	}
	if _, err := page.target(req, 73, a); err != errChanged {
		t.Fatal("stale server")
	}
	other := req
	other.Thread = "b"
	broad := a
	broad.Scope = "*"
	if _, err := page.target(other, 72, broad); err != errChanged {
		t.Fatal("wrong thread")
	}
	for _, update := range []func(*hostTerminal){func(p *hostTerminal) { p.ItemID = "replacement" }, func(p *hostTerminal) { p.ProcessID = "new" }, func(p *hostTerminal) { p.Command = "sleep 61" }, func(p *hostTerminal) { p.Cwd = "/other" }, func(p *hostTerminal) { n := uint32(14); p.OSPID = &n }} {
		q := p
		update(&q)
		if _, err := (terminalPage{Data: []hostTerminal{q}}).target(req, 72, a); err != errChanged {
			t.Fatal("identity changed", q)
		}
	}
	for _, pg := range []terminalPage{{}, {Data: []hostTerminal{p, p}}, {Data: []hostTerminal{p}, NextCursor: "n"}} {
		if _, err := pg.target(req, 72, a); err != errChanged {
			t.Fatal("ambiguous or absent target")
		}
	}
	cpu := 13.5
	p.CPUPercent = &cpu
	pg := terminalPage{Data: []hostTerminal{{ItemID: "x", ProcessID: "other", Command: "sleep 60"}, p}}
	if process, err := pg.target(req, 72, a); err != nil || process != "p" {
		t.Fatal("identity lost after reordering or CPU change", err)
	}
}

func TestStopTerminalRechecksOwnerBeforeTerminate(t *testing.T) {
	acctA := desktopAccount{Type: "chatgpt", Email: "a@example.test"}
	acctB := desktopAccount{Type: "chatgpt", Email: "b@example.test"}
	grant := fullAccess(acctA.key())
	p := hostTerminal{ItemID: "item-1", ProcessID: "proc-1", Command: "sleep 60", Cwd: "/work"}
	v := p.present("thread-1", 72, grant)
	req := action{Kind: "stopTerminal", Thread: "thread-1", RequestID: random(16), Entry: v.ID, Version: v.Version}

	for _, tc := range []struct {
		name           string
		switchAccount  bool
		markStale      bool
		wantErr        error
		wantTerminated bool
	}{
		{"matching account terminates", false, false, nil, true},
		{"account switched mid-call denied", true, false, errDenied, false},
		{"stale account rejected", false, true, errDesktopUnavailable, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			g := &gateway{peers: []device{{ID: "dev-1"}}}
			terminated := false
			accountReads := 0
			c, closeRPC := dialTestWS(t, func(ws *websocket.Conn) {
				for {
					var call struct {
						ID     int
						Method string
					}
					if ws.ReadJSON(&call) != nil {
						return
					}
					var res wire
					switch call.Method {
					case "account/read":
						accountReads++
						if tc.switchAccount && accountReads >= 2 {
							res = wire{"account": wire{"type": acctB.Type, "email": acctB.Email}}
						} else {
							res = wire{"account": wire{"type": acctA.Type, "email": acctA.Email}}
						}
					case "thread/list":
						res = wire{"data": []wire{{"id": "thread-1"}}}
					case "thread/backgroundTerminals/list":
						if tc.markStale {
							_ = ws.WriteJSON(wire{"method": "account/updated"})
						}
						res = wire{"data": []wire{{"itemId": p.ItemID, "processId": p.ProcessID, "command": p.Command, "cwd": p.Cwd}}}
					case "thread/backgroundTerminals/terminate":
						terminated = true
						res = wire{"terminated": true}
					default:
						t.Errorf("unexpected method %s", call.Method)
						return
					}
					if ws.WriteJSON(wire{"id": call.ID, "result": res}) != nil {
						return
					}
				}
			})
			defer closeRPC()
			c.pid = 72
			c.watchingAccount = true

			_, err := g.stopTerminal(c, "dev-1", grant, req)
			if err != tc.wantErr {
				t.Fatalf("stopTerminal err=%v, want %v", err, tc.wantErr)
			}
			if terminated != tc.wantTerminated {
				t.Fatalf("terminated=%v, want %v", terminated, tc.wantTerminated)
			}
		})
	}
}
