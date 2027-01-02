package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func writeHeartbeat(t *testing.T, home, id, text string) string {
	t.Helper()
	dir := filepath.Join(home, "automations", id)
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	name := filepath.Join(dir, "automation.toml")
	if err := os.WriteFile(name, []byte(text), 0600); err != nil {
		t.Fatal(err)
	}
	return name
}

const sampleTask = `version = 1
id = "workdays"
kind = "heartbeat"
name = "Release checklist"
prompt = """Check the build.
Report blocked changes."""
rrule = "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR;BYHOUR=9;BYMINUTE=30"
status = "PAUSED"
notification_policy = "failed_runs_only"
target_thread_id = "one"
created_at = 10
updated_at = 20
`

func TestLocalTaskBoundary(t *testing.T) {
	root := t.TempDir()
	if rows, partial, e := localHeartbeats(root); e != nil || partial || len(rows) != 0 {
		t.Fatal("missing optional folder")
	}
	writeHeartbeat(t, root, "workdays", sampleTask)
	writeHeartbeat(t, root, "other", strings.Replace(sampleTask, "heartbeat", "cron", 1))
	writeHeartbeat(t, root, "old", strings.Replace(sampleTask, "PAUSED", "DELETED", 1))
	target := writeHeartbeat(t, t.TempDir(), "outside", strings.Replace(sampleTask, "workdays", "outside", 1))
	if err := os.Symlink(filepath.Dir(target), filepath.Join(root, "automations", "outside")); err != nil {
		t.Fatal(err)
	}
	rows, partial, e := localHeartbeats(root)
	if e != nil || partial || len(rows) != 1 || rows[0].Prompt != "Check the build.\nReport blocked changes." || rows[0].ID != "workdays" {
		t.Fatal(e, rows)
	}
	link := filepath.Join(root, "automations", "untrusted", "automation.toml")
	if e := os.Mkdir(filepath.Dir(link), 0700); e != nil {
		t.Fatal(e)
	}
	if e := os.Symlink(target, link); e != nil {
		t.Fatal(e)
	}
	writeHeartbeat(t, root, "impostor", sampleTask)
	writeHeartbeat(t, root, "invalid", "[")
	writeHeartbeat(t, root, "huge", strings.Repeat("z", 128<<10+1))
	if rows, partial, e := localHeartbeats(root); e != nil || !partial || len(rows) != 1 {
		t.Fatal("unsafe file accepted")
	}
	root2 := t.TempDir()
	if err := os.Symlink(filepath.Join(root, "automations"), filepath.Join(root2, "automations")); err != nil {
		t.Fatal(err)
	}
	if _, _, err := localHeartbeats(root2); err != errDenied {
		t.Fatal("symlinked root")
	}
}
func TestScheduleWriteScope(t *testing.T) {
	req := action{Kind: "resumeSchedule", Thread: "one", RequestID: random(16), Entry: random(32), Version: random(32)}
	req.Version = digest([]byte("version"))
	req.Entry = digest([]byte("entry"))
	if req.validate() != nil {
		t.Fatal("normal request")
	}
	for _, a := range []access{{Scope: "*", Account: "x", Schedules: true}, {Scope: "*", Account: "x", ScheduleAdmin: true}, {Scope: "one", Account: "x", Schedules: true, ScheduleAdmin: true}} {
		g := gateway{peers: []device{{ID: "p"}}}
		if _, err := g.mutate("p", a, req); err != errDenied {
			t.Fatal("missing grant")
		}
	}
	for _, edit := range []func(*action){func(a *action) { a.Text = "replace" }, func(a *action) { a.Version = "" }, func(a *action) { a.Entry = "../task" }, func(a *action) { a.Project = "other" }, func(a *action) { a.Kind = "deleteSchedule" }, func(a *action) { a.Schedule = &suggestion{} }, func(a *action) { a.Mode = &modeChange{} }, func(a *action) { a.Goal = &goalChange{} }} {
		cp := req
		edit(&cp)
		if cp.validate() != errInput {
			t.Fatal("invalid action accepted")
		}
	}
}
func TestHeartbeatUpdateAndConfirmation(t *testing.T) {
	root := t.TempDir()
	writeHeartbeat(t, root, "workdays", sampleTask)
	rows, _, _ := localHeartbeats(root)
	if len(rows) != 1 {
		t.Fatal("no heartbeat")
	}
	old := rows[0]
	req := action{Kind: "resumeSchedule", Thread: old.Thread, Entry: old.key, Version: old.revision}
	next, args, err := desiredSchedule(req, rows)
	if err != nil || args["mode"] != "update" || args["status"] != "ACTIVE" || args["prompt"] != old.Prompt || args["rrule"] != old.Rule || args["destination"] != "thread" || args["id"] != "workdays" {
		t.Fatal(err, args)
	}
	if _, ok := args["notificationPolicy"]; ok {
		t.Fatal("lost notification setting")
	}
	if _, ok := args["targetThreadId"]; ok {
		t.Fatal("rebind")
	}
	if next.confirmed(rows) || !next.confirmed([]heartbeat{next}) {
		t.Fatal("missing readback check")
	}
	wrong := next
	wrong.Thread = "other"
	if next.confirmed([]heartbeat{wrong}) {
		t.Fatal("rebound task")
	}
	req.Kind = "unmuteSchedule"
	unmuted, args, err := desiredSchedule(req, rows)
	if value, ok := args["notificationPolicy"]; !ok || value != nil || err != nil || unmuted.Status != "PAUSED" {
		t.Fatal("unmute")
	}
	req.Kind = "editSchedule"
	req.Schedule = old.timing()
	req.Schedule.Name = "Revised"
	req.Text = "New prompt"
	revised, args, err := desiredSchedule(req, rows)
	if err != nil || revised.Rule != old.Rule || revised.Status != old.Status || revised.Notification != old.Notification || args["name"] != "Revised" {
		t.Fatal("edit")
	}
	writeHeartbeat(t, root, "workdays", sampleTask+"\n# changed on the desktop\n")
	current, _, _ := localHeartbeats(root)
	if _, _, err := desiredSchedule(req, current); err != errChanged {
		t.Fatal("stale write")
	}
	req.Thread = "different"
	if _, _, err := desiredSchedule(req, rows); err != errChanged {
		t.Fatal("wrong thread")
	}
	req = action{Kind: "createSchedule", Thread: old.Thread, RequestID: random(16), Schedule: old.timing(), Text: "Test"}
	if _, _, err := desiredSchedule(req, rows); err != errChanged {
		t.Fatal("duplicate")
	}
	req.Schedule.Name = "New"
	h, args, err := desiredSchedule(req, rows)
	if err != nil || args["status"] != "PAUSED" || args["mode"] != "create" || args["id"] != nil {
		t.Fatal("unsafe create")
	}
	if h.confirmed([]heartbeat{h, h}) {
		t.Fatal("ambiguous readback")
	}
	b, _ := json.Marshal(scheduledItem{ID: h.key, Chat: Chat{ID: h.Thread}, Timing: h.timing()})
	if strings.Contains(string(b), "FREQ=") || strings.Contains(string(b), "automation.toml") {
		t.Fatal("raw rule exposed")
	}
}
func TestHeartbeatRecurrence(t *testing.T) {
	for k, v := range map[string]string{
		"RRULE:FREQ=MINUTELY;INTERVAL=30":           "minutes",
		"FREQ=WEEKLY;BYDAY=SU;BYHOUR=7;BYMINUTE=15": "weekly",
		"FREQ=HOURLY;BYMINUTE=0;INTERVAL=3":         "hourly",
		"FREQ=DAILY;BYHOUR=14;BYMINUTE=55":          "daily",
	} {
		s := (heartbeat{Rule: k}).timing()
		if s == nil || s.Frequency != v {
			t.Fatal(k, s)
		}
	}
	for _, v := range []string{"FREQ=MINUTELY;INTERVAL=0", "FREQ=DAILY;BYHOUR=14", "FREQ=HOURLY;BYMINUTE=1;INTERVAL=25", "FREQ=MINUTELY;COUNT=10", "FREQ=WEEKLY;BYHOUR=11;BYDAY=TU,FR;BYMINUTE=5", "FREQ=DAILY;BYMINUTE=0;BYHOUR=1;BYHOUR=2", "DTSTART:19700101T000000Z\nRRULE:FREQ=HOURLY;BYMINUTE=0"} {
		if (heartbeat{Rule: v}).timing() != nil {
			t.Fatal("lossy schedule accepted", v)
		}
	}
}

func TestUpdateScheduleFailsFastOnToolError(t *testing.T) {
	home := t.TempDir()
	gwDir := filepath.Join(home, ".codex-mobile")
	codexDir := filepath.Join(home, ".codex")
	if err := os.MkdirAll(gwDir, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(codexDir, 0o700); err != nil {
		t.Fatal(err)
	}
	writeHeartbeat(t, codexDir, "workdays", sampleTask)
	rows, _, err := localHeartbeats(codexDir)
	if err != nil || len(rows) != 1 {
		t.Fatalf("seed heartbeat: err=%v len=%d", err, len(rows))
	}
	old := rows[0]

	accKey := (desktopAccount{Type: "chatgpt", Email: "u@test", ID: "acc1"}).key()
	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		up := websocket.Upgrader{}
		ws, err := up.Upgrade(w, r, nil)
		if err != nil {
			return
		}
		defer ws.Close()
		for {
			var req struct {
				ID     int
				Method string
			}
			if ws.ReadJSON(&req) != nil {
				return
			}
			switch req.Method {
			case "mcpServerStatus/list":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{{
					"name": "codex_app",
					"tools": wire{"automation_update": wire{"inputSchema": wire{
						"properties": wire{
							"kind": wire{"const": "heartbeat"},
							"mode": wire{"enum": []string{"create", "update", "suggested_create"}},
						},
					}}},
				}}}})
			case "config/read":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"layers": []wire{{
					"name": wire{"type": "user", "file": filepath.Join(codexDir, "config.toml")},
				}}}})
			case "account/read":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"account": wire{"type": "chatgpt", "email": "u@test", "id": "acc1"}}})
			case "thread/list":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{{"id": old.Thread}}}})
			case "mcpServer/tool/call":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"isError": true}})
			}
		}
	}))
	defer s.Close()

	ws, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(s.URL, "http"), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer ws.Close()

	g := &gateway{dir: gwDir, peers: []device{{ID: "dev1"}}}
	grant := g.accessFor("dev1", accKey)
	c := &rpc{ws: ws, pid: 55}
	req := action{Kind: "resumeSchedule", Thread: old.Thread, Entry: old.key, Version: old.revision}

	started := time.Now()
	if _, err := g.updateSchedule(c, "dev1", grant, req); err == nil {
		t.Fatal("expected error when automation_update returns isError=true")
	}
	if elapsed := time.Since(started); elapsed > 400*time.Millisecond {
		t.Fatalf("updateSchedule should fail fast on tool error instead of polling 840ms, took %v", elapsed)
	}
}
