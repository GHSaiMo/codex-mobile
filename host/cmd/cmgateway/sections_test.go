package main

import (
	"bytes"
	"encoding/json"
	"net/http/httptest"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func TestThreadSectionDecodeAndVisibleCardsScrubbing(t *testing.T) {
	posZero := 0
	pinned := threadSummary{
		ID:      "t-pin",
		Name:    "Pinned Chat",
		Section: &threadSectionRef{ID: pinnedSectionID, Name: "Pinned"},
	}
	custom := threadSummary{
		ID:   "t-sec",
		Name: "Work Chat",
		Section: &threadSectionRef{
			ID:   "sec-work",
			Name: "Work",
			Appearance: &struct {
				Color string `json:"color"`
				Icon  string `json:"icon"`
			}{Color: "indigo", Icon: "briefcase"},
		},
	}

	cPin := pinned.listCard(nil, readReceipt{})
	cPin.SectionPosition = &posZero
	if !cPin.Pinned || cPin.SectionID != pinnedSectionID || cPin.SectionPosition == nil || *cPin.SectionPosition != 0 {
		t.Fatalf("pinned card mismatch: %+v", cPin)
	}
	rawJSON, err := json.Marshal(cPin)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Contains(rawJSON, []byte(`"pinned":true`)) ||
		!bytes.Contains(rawJSON, []byte(`"sectionId":"`+pinnedSectionID+`"`)) ||
		!bytes.Contains(rawJSON, []byte(`"sectionPosition":0`)) {
		t.Fatalf("sectionPosition=0 or pinned fields omitted from JSON: %s", rawJSON)
	}

	cSec := custom.listCard(nil, readReceipt{})
	posOne := 1
	cSec.SectionPosition = &posOne
	if cSec.Pinned || cSec.SectionID != "sec-work" {
		t.Fatalf("custom section card mismatch: %+v", cSec)
	}

	original := []Chat{cPin, cSec}

	// Overview-only pairing must scrub section metadata from every chat.
	scrubbedAll := visibleCards(original, access{})
	for _, ch := range scrubbedAll {
		if ch.Pinned || ch.SectionID != "" || ch.SectionPosition != nil {
			t.Fatalf("overview-only leaked section metadata: %+v", ch)
		}
	}
	// Single-thread pairing retains only permitted thread's section metadata.
	single := visibleCards(original, access{Account: "acct-a", Scope: "t-pin"})
	if !single[0].Pinned || single[0].SectionID != pinnedSectionID || single[0].SectionPosition == nil || *single[0].SectionPosition != 0 {
		t.Fatalf("permitted thread lost section metadata: %+v", single[0])
	}
	if single[1].Pinned || single[1].SectionID != "" || single[1].SectionPosition != nil {
		t.Fatalf("unpermitted sibling leaked section metadata: %+v", single[1])
	}
	// Cached overview slice must remain untouched.
	if original[0].SectionID != pinnedSectionID || original[1].SectionID != "sec-work" {
		t.Fatal("visibleCards mutated cached overview slice")
	}

	// Overview.applyExtendedAccess scrubs Sections for limited scope and projects new grants only on full scope.
	ov := Overview{
		desktop:  true,
		account:  "acct-a",
		Scope:    "t-pin",
		Sections: []ThreadSection{{ID: pinnedSectionID, Name: "Pinned"}, {ID: "sec-work", Name: "Secret"}},
	}
	ov.applyExtendedAccess(access{Account: "acct-a", Scope: "t-pin", AccountSwitch: true, ResetCredit: true})
	if ov.AccountSwitch || ov.ResetCredit || ov.Sections != nil {
		t.Fatalf("limited scope leaked extended access or sections: %+v", ov)
	}
	ovFull := Overview{
		desktop:  true,
		account:  "acct-a",
		Scope:    "*",
		Sections: []ThreadSection{{ID: pinnedSectionID, Name: "Pinned"}},
	}
	ovFull.applyExtendedAccess(access{Account: "acct-a", Scope: "*", AccountSwitch: true, ResetCredit: true})
	if !ovFull.AccountSwitch || !ovFull.ResetCredit || len(ovFull.Sections) != 1 {
		t.Fatalf("full scope missing extended access or sections: %+v", ovFull)
	}
}

func TestListSectionsAndApplySectionOrder(t *testing.T) {
	var seenQueries []wire
	c, cleanup := dialTestWS(t, func(ws *websocket.Conn) {
		for {
			var req struct {
				ID     int
				Method string
				Params wire
			}
			if ws.ReadJSON(&req) != nil {
				return
			}
			switch req.Method {
			case "threadSection/list":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{
					"data": []wire{
						{"id": pinnedSectionID, "name": "Pinned"},
						{
							"id":         "sec-alpha",
							"name":       "Alpha\nTeam",
							"appearance": wire{"color": "teal", "icon": "folder.fill"},
						},
						{
							"id":         "sec-bad-appearance",
							"name":       "Clean",
							"appearance": wire{"color": "bad color;inject", "icon": "../bad"},
						},
					},
				}})
			case "thread/list":
				seenQueries = append(seenQueries, req.Params)
				secID, _ := req.Params["sectionId"].(string)
				switch secID {
				case pinnedSectionID:
					_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{
						"data": []wire{
							{"id": "t-older-pin", "name": "Older Pinned", "updatedAt": 100, "status": wire{"type": "idle"}, "section": wire{"id": pinnedSectionID, "name": "Pinned"}},
							{"id": "t-recent-pin", "name": "Recent Pinned", "updatedAt": 900, "status": wire{"type": "idle"}, "section": wire{"id": pinnedSectionID, "name": "Pinned"}},
						},
					}})
				case "sec-alpha":
					_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{
						"data": []wire{
							{"id": "t-work", "name": "Work Item", "updatedAt": 800, "status": wire{"type": "idle"}, "section": wire{"id": "sec-alpha", "name": "Alpha Team"}},
						},
					}})
				default:
					_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{}}})
				}
			}
		}
	})
	defer cleanup()

	sections, err := c.listSections()
	if err != nil {
		t.Fatalf("listSections failed: %v", err)
	}
	if len(sections) != 3 {
		t.Fatalf("expected 3 sections, got %+v", sections)
	}
	if sections[1].Color != "teal" || sections[1].Icon != "folder.fill" || strings.Contains(sections[1].Name, "\n") {
		t.Fatalf("unexpected custom section: %+v", sections[1])
	}
	if sections[2].Color != "" || sections[2].Icon != "" {
		t.Fatalf("unsafe appearance tokens were not rejected: %+v", sections[2])
	}

	chats := []Chat{
		{ID: "t-recent-pin", Title: "Recent Pinned", Updated: 900},
		{ID: "t-work", Title: "Work Item", Updated: 800},
		{ID: "t-plain", Title: "Plain", Updated: 700},
	}
	c.applySectionOrder(&chats, sections, nil)

	if len(chats) != 4 {
		t.Fatalf("expected older pinned thread merged into chats (len=4), got %d: %+v", len(chats), chats)
	}
	byID := map[string]Chat{}
	for _, ch := range chats {
		byID[ch.ID] = ch
	}
	if !byID["t-older-pin"].Pinned || byID["t-older-pin"].SectionPosition == nil || *byID["t-older-pin"].SectionPosition != 0 {
		t.Fatalf("t-older-pin position mismatch: %+v", byID["t-older-pin"])
	}
	if !byID["t-recent-pin"].Pinned || byID["t-recent-pin"].SectionPosition == nil || *byID["t-recent-pin"].SectionPosition != 1 {
		t.Fatalf("t-recent-pin position mismatch: %+v", byID["t-recent-pin"])
	}
	if byID["t-work"].Pinned || byID["t-work"].SectionID != "sec-alpha" || byID["t-work"].SectionPosition == nil || *byID["t-work"].SectionPosition != 0 {
		t.Fatalf("t-work section metadata mismatch: %+v", byID["t-work"])
	}
	if byID["t-plain"].Pinned || byID["t-plain"].SectionID != "" || byID["t-plain"].SectionPosition != nil {
		t.Fatalf("t-plain unexpectedly gained section metadata: %+v", byID["t-plain"])
	}
	if len(seenQueries) == 0 || seenQueries[0]["sortKey"] != "section_position" || seenQueries[0]["useStateDbOnly"] != true || seenQueries[0]["currentAccountOnly"] != true {
		t.Fatalf("unexpected section_position query params: %+v", seenQueries)
	}

	// Older server returning RPC error for threadSection/list degrades gracefully.
	oldRPC, oldCleanup := dialTestWS(t, func(ws *websocket.Conn) {
		var req struct{ ID int }
		if ws.ReadJSON(&req) == nil {
			_ = ws.WriteJSON(wire{"id": req.ID, "error": wire{"code": -32601, "message": "method not found"}})
		}
	})
	defer oldCleanup()
	if secs, err := oldRPC.listSections(); err != errRPC || secs != nil {
		t.Fatalf("expected errRPC/nil for unsupported server, got secs=%+v err=%v", secs, err)
	}
}

func TestPinUnpinAndMoveSectionWithDesktopTwoStepQuirk(t *testing.T) {
	acct := desktopAccount{Email: "user@example.test", ID: "ws-1"}
	grant := access{Scope: "*", Account: acct.key()}
	g := gateway{peers: []device{{ID: "phone", Access: grant}}, updated: time.Now()}

	// Validation checks.
	reqID := random(16)
	validActions := []action{
		{Kind: "pinThread", Thread: "t1", RequestID: reqID},
		{Kind: "pinThread", Thread: "t1", Turn: "t2", RequestID: reqID},
		{Kind: "unpinThread", Thread: "t1", RequestID: reqID},
		{Kind: "moveSection", Thread: "t1", Entry: "sec-1", RequestID: reqID},
		{Kind: "moveSection", Thread: "t1", Entry: "sec-1", Turn: "t2", RequestID: reqID},
		{Kind: "moveSection", Thread: "t1", Entry: "", RequestID: reqID},
	}
	for _, a := range validActions {
		if err := a.validate(); err != nil {
			t.Fatalf("valid action rejected (%+v): %v", a, err)
		}
	}
	invalidActions := []action{
		{Kind: "pinThread", Thread: "t1", Turn: "t1", RequestID: reqID},
		{Kind: "pinThread", Thread: "t1", Entry: "bad", RequestID: reqID},
		{Kind: "unpinThread", Thread: "t1", Turn: "t2", RequestID: reqID},
		{Kind: "moveSection", Thread: "t1", Entry: "", Turn: "t2", RequestID: reqID},
		{Kind: "moveSection", Thread: "t1", Entry: "sec\n1", RequestID: reqID},
		{Kind: "moveSection", Thread: "t1", Entry: "sec-1", Turn: "t1", RequestID: reqID},
		{Kind: "moveSection", Thread: "t1", Entry: "sec-1", Text: "extra", RequestID: reqID},
	}
	for _, a := range invalidActions {
		if err := a.validate(); err == nil {
			t.Fatalf("invalid action accepted: %+v", a)
		}
	}

	var moves []string
	failOnBefore := ""
	threadSections := map[string]string{
		"t1": "",
		"t2": "sec-a",
		"t3": "sec-a",
	}

	c, cleanup := dialTestWS(t, func(ws *websocket.Conn) {
		for {
			var req struct {
				ID     int
				Method string
				Params struct {
					ThreadID       string   `json:"threadId"`
					SectionID      *string  `json:"sectionId"`
					BeforeThreadID *string  `json:"beforeThreadId"`
					IncludedIDs    []string `json:"includedThreadIds"`
				}
			}
			if ws.ReadJSON(&req) != nil {
				return
			}
			switch req.Method {
			case "account/read":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"account": acct}})
			case "thread/list":
				tid := ""
				if len(req.Params.IncludedIDs) == 1 {
					tid = req.Params.IncludedIDs[0]
				}
				row := wire{"id": tid, "status": wire{"type": "idle"}}
				if sec := threadSections[tid]; sec != "" {
					row["section"] = wire{"id": sec, "name": sec}
				}
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{row}}})
			case "thread/section/move":
				sec := "<nil>"
				if req.Params.SectionID != nil {
					sec = *req.Params.SectionID
				}
				before := "<nil>"
				if req.Params.BeforeThreadID != nil {
					before = *req.Params.BeforeThreadID
				}
				moves = append(moves, req.Params.ThreadID+"->"+sec+"@"+before)
				if failOnBefore != "" && before == failOnBefore {
					_ = ws.WriteJSON(wire{"id": req.ID, "error": wire{"code": -32000, "message": "reposition failed"}})
					continue
				}
				if req.Params.SectionID == nil {
					threadSections[req.Params.ThreadID] = ""
				} else {
					threadSections[req.Params.ThreadID] = *req.Params.SectionID
				}
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{}})
			}
		}
	})
	defer cleanup()

	// Non-* scope denied.
	if _, err := g.organizeChatWithRPC(c, "phone", access{Scope: "t1", Account: acct.key()}, action{Kind: "pinThread", Thread: "t1"}); err != errDenied {
		t.Fatalf("expected errDenied for non-* scope, got %v", err)
	}

	// Pin with beforeThreadId (single-step because pinnedSectionID).
	g.updated = time.Now()
	if _, err := g.organizeChatWithRPC(c, "phone", grant, action{Kind: "pinThread", Thread: "t1", Turn: "t2"}); err != nil {
		t.Fatalf("pinThread failed: %v", err)
	}
	if !g.updated.IsZero() {
		t.Fatal("pinThread did not invalidate overview cache")
	}

	// Unpin.
	if _, err := g.organizeChatWithRPC(c, "phone", grant, action{Kind: "unpinThread", Thread: "t1"}); err != nil {
		t.Fatalf("unpinThread failed: %v", err)
	}

	// Same-section reorder (t2 already in sec-a) -> single-step.
	if _, err := g.organizeChatWithRPC(c, "phone", grant, action{Kind: "moveSection", Thread: "t2", Entry: "sec-a", Turn: "t3"}); err != nil {
		t.Fatalf("same-section moveSection failed: %v", err)
	}

	// Cross-section move into different non-pinned section with beforeThreadId -> 2-step append + reposition.
	if _, err := g.organizeChatWithRPC(c, "phone", grant, action{Kind: "moveSection", Thread: "t2", Entry: "sec-b", Turn: "t9"}); err != nil {
		t.Fatalf("cross-section 2-step moveSection failed: %v", err)
	}

	// Cross-section move where step 2 fails -> rolls back to previous section (sec-b).
	failOnBefore = "t-fail"
	if _, err := g.organizeChatWithRPC(c, "phone", grant, action{Kind: "moveSection", Thread: "t2", Entry: "sec-c", Turn: "t-fail"}); err != errRPC {
		t.Fatalf("expected errRPC on failed step 2, got %v", err)
	}
	failOnBefore = ""

	// Remove from section.
	if _, err := g.organizeChatWithRPC(c, "phone", grant, action{Kind: "moveSection", Thread: "t2", Entry: ""}); err != nil {
		t.Fatalf("remove from section failed: %v", err)
	}

	want := []string{
		"t1->" + pinnedSectionID + "@t2",
		"t1-><nil>@<nil>",
		"t2->sec-a@t3",
		"t2->sec-b@<nil>",
		"t2->sec-b@t9",
		"t2->sec-c@<nil>",
		"t2->sec-c@t-fail",
		"t2->sec-b@<nil>",
		"t2-><nil>@<nil>",
	}
	if !reflect.DeepEqual(moves, want) {
		t.Fatalf("unexpected move RPC sequence:\n got: %v\nwant: %v", moves, want)
	}
}

func TestSectionAndProjectAdminActions(t *testing.T) {
	acct := desktopAccount{Email: "user@example.test", ID: "ws-1"}
	grant := access{Scope: "*", Account: acct.key()}
	g := gateway{peers: []device{{ID: "phone", Access: grant}}, updated: time.Now()}
	reqID := random(16)

	// Built-in pinned section MUST NOT be deleted or renamed.
	for _, bad := range []action{
		{Kind: "deleteSection", Entry: pinnedSectionID, RequestID: reqID},
		{Kind: "updateSection", Entry: pinnedSectionID, Text: "Custom", RequestID: reqID},
		{Kind: "createSection", Text: "   ", RequestID: reqID},
		{Kind: "createSection", Text: "bad\nname", RequestID: reqID},
		{Kind: "createSection", Text: strings.Repeat("a", 121), RequestID: reqID},
		{Kind: "reorderProject", Project: "p1", Entry: "p1", RequestID: reqID},
		{Kind: "reorderProject", Project: "p1", Entry: "bad id", RequestID: reqID},
		{Kind: "renameProject", Project: "p1", Text: "   ", RequestID: reqID},
		{Kind: "renameProject", Project: "p1", Text: "ok", Entry: "extra", RequestID: reqID},
		{Kind: "deleteProject", Project: "", RequestID: reqID},
		{Kind: "deleteProject", Project: "p1", Text: "extra", RequestID: reqID},
	} {
		if err := bad.validate(); err == nil {
			t.Fatalf("invalid admin action accepted: %+v", bad)
		}
	}

	var calls []string
	c, cleanup := dialTestWS(t, func(ws *websocket.Conn) {
		for {
			var req struct {
				ID     int
				Method string
				Params wire
			}
			if ws.ReadJSON(&req) != nil {
				return
			}
			switch req.Method {
			case "account/read":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"account": acct}})
			case "threadSection/create":
				calls = append(calls, "secCreate:"+req.Params["name"].(string))
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"section": wire{"id": "sec-new-1", "name": req.Params["name"]}}})
			case "threadSection/update":
				if _, hasApp := req.Params["appearance"]; hasApp {
					t.Errorf("threadSection/update must omit appearance to preserve it")
				}
				calls = append(calls, "secUpdate:"+req.Params["sectionId"].(string)+"="+req.Params["name"].(string))
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"section": wire{"id": req.Params["sectionId"], "name": req.Params["name"]}}})
			case "threadSection/delete":
				calls = append(calls, "secDelete:"+req.Params["sectionId"].(string))
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{}})
			case "project/move":
				before := "<nil>"
				if b, ok := req.Params["beforeProjectId"].(string); ok {
					before = b
				}
				calls = append(calls, "projMove:"+req.Params["projectId"].(string)+"@"+before)
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{}})
			case "project/update":
				if _, hasRoots := req.Params["roots"]; hasRoots {
					t.Errorf("project/update must NEVER forward roots from mobile")
				}
				if _, hasMeta := req.Params["metadata"]; hasMeta {
					t.Errorf("project/update must NEVER forward metadata from mobile")
				}
				calls = append(calls, "projRename:"+req.Params["projectId"].(string)+"="+req.Params["name"].(string))
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"project": wire{"id": req.Params["projectId"], "name": req.Params["name"]}}})
			case "project/delete":
				calls = append(calls, "projDelete:"+req.Params["projectId"].(string))
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{}})
			}
		}
	})
	defer cleanup()

	// Section CRUD.
	res, err := g.organizeSectionWithRPC(c, "phone", grant, action{Kind: "createSection", Text: "  Focus  ", RequestID: reqID})
	if err != nil || res.Outcome != "sec-new-1" {
		t.Fatalf("createSection mismatch: res=%+v err=%v", res, err)
	}
	res, err = g.organizeSectionWithRPC(c, "phone", grant, action{Kind: "updateSection", Entry: "sec-new-1", Text: "Deep Work", RequestID: reqID})
	if err != nil || res.Outcome != "updated" {
		t.Fatalf("updateSection mismatch: res=%+v err=%v", res, err)
	}
	if _, err := g.organizeSectionWithRPC(c, "phone", grant, action{Kind: "deleteSection", Entry: pinnedSectionID, RequestID: reqID}); err != errInput {
		t.Fatalf("expected errInput deleting pinned section, got %v", err)
	}
	res, err = g.organizeSectionWithRPC(c, "phone", grant, action{Kind: "deleteSection", Entry: "sec-new-1", RequestID: reqID})
	if err != nil || res.Outcome != "deleted" {
		t.Fatalf("deleteSection mismatch: res=%+v err=%v", res, err)
	}

	// Project organize actions.
	res, err = g.organizeProjectWithRPC(c, "phone", grant, action{Kind: "reorderProject", Project: "proj-2", Entry: "proj-1", RequestID: reqID})
	if err != nil || res.Outcome != "moved" {
		t.Fatalf("reorderProject positioned failed: res=%+v err=%v", res, err)
	}
	res, err = g.organizeProjectWithRPC(c, "phone", grant, action{Kind: "reorderProject", Project: "proj-2", Entry: "", RequestID: reqID})
	if err != nil || res.Outcome != "moved" {
		t.Fatalf("reorderProject append failed: res=%+v err=%v", res, err)
	}
	res, err = g.organizeProjectWithRPC(c, "phone", grant, action{Kind: "renameProject", Project: "proj-2", Text: "  Mobile App  ", RequestID: reqID})
	if err != nil || res.Outcome != "renamed" {
		t.Fatalf("renameProject failed: res=%+v err=%v", res, err)
	}
	res, err = g.organizeProjectWithRPC(c, "phone", grant, action{Kind: "deleteProject", Project: "proj-2", RequestID: reqID})
	if err != nil || res.Outcome != "deleted" {
		t.Fatalf("deleteProject failed: res=%+v err=%v", res, err)
	}

	want := []string{
		"secCreate:Focus",
		"secUpdate:sec-new-1=Deep Work",
		"secDelete:sec-new-1",
		"projMove:proj-2@proj-1",
		"projMove:proj-2@<nil>",
		"projRename:proj-2=Mobile App",
		"projDelete:proj-2",
	}
	if !reflect.DeepEqual(calls, want) {
		t.Fatalf("unexpected RPC sequence:\n got: %v\nwant: %v", calls, want)
	}

	// Strict JSON decoder on /v1/action rejects unknown fields such as host roots.
	dec := json.NewDecoder(strings.NewReader(`{"kind":"renameProject","project":"proj-2","text":"Safe","roots":[{"path":"/etc"}],"requestId":"` + reqID + `"}`))
	dec.DisallowUnknownFields()
	var parsed action
	if dec.Decode(&parsed) == nil {
		t.Fatal("action JSON decoder must reject roots field from mobile")
	}
}

func TestEventsInvalidateOnSectionAndProjectNotifications(t *testing.T) {
	acct := desktopAccount{Email: "user@example.test", ID: "ws-1"}
	grant := access{Scope: "*", Account: acct.key()}

	for _, method := range []string{"thread/section/changed", "project/changed", "thread/project/updated"} {
		t.Run(method, func(t *testing.T) {
			g := gateway{peers: []device{{ID: "phone", Access: grant}}, updated: time.Now()}
			sent := make(chan struct{})
			c, cleanup := dialTestWS(t, func(ws *websocket.Conn) {
				for {
					var req struct {
						ID     int
						Method string
					}
					if ws.ReadJSON(&req) != nil {
						return
					}
					switch req.Method {
					case "collaborationMode/list":
						_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{}}})
					case "thread/resume":
						_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"thread": wire{"id": "t1"}}})
					case "account/read":
						_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"account": acct}})
					case "thread/turns/list":
						_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{}}})
						_ = ws.WriteJSON(wire{"method": method, "params": wire{"threadId": "t1", "projectId": "p1"}})
						close(sent)
						return
					}
				}
			})
			defer cleanup()

			req := httptest.NewRequest("GET", "https://gateway/v1/events?thread=t1", nil)
			req.RemoteAddr = "127.0.0.1:10002"
			w := httptest.NewRecorder()
			done := make(chan struct{})
			go func() {
				g.events(w, req, c, "phone", grant, "t1")
				close(done)
			}()
			<-sent
			<-done
			if !g.updated.IsZero() {
				t.Fatalf("notification %s did not invalidate overview cache", method)
			}
		})
	}
}
