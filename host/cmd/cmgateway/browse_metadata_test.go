package main

import (
	"reflect"
	"testing"
)

func TestChatStatusProjection(t *testing.T) {
	source := threadSummary{ID: "one", Name: "review", ForkedFromID: "private-parent"}
	source.Status.Type = "active"
	source.Status.ActiveFlags = []string{"waitingOnApproval", "waitingOnUserInput"}
	source.GitInfo.Branch = "topic/architecture"
	var state readReceipt
	state.FirstUnread = &struct{ Type string }{"turn"}
	row := source.listCard(nil, state)
	if row.State != "question" || !row.Active || !row.Unread || !row.Fork || row.Branch != "topic/architecture" {
		t.Fatal(row)
	}
	original := []Chat{row}
	for _, a := range []access{{}, {Scope: "*", Workspace: true, Files: true}, {Account: "test", Scope: "other", Workspace: true, Files: true}} {
		v := visibleCards(original, a)
		if len(v) != 1 || v[0].Unread || v[0].Branch != "" || v[0].Fork || v[0].State != "" || !v[0].Active {
			t.Fatal("unrelated chat leaked metadata", v)
		}
	}
	if original[0] != row {
		t.Fatal("peer mutated cached overview")
	}
	a := access{Account: "test", Scope: "one"}
	if v := visibleCards(original, a)[0]; v.Branch != "" || !v.Unread || v.State != "question" {
		t.Fatal(v)
	}
	a.Files = true
	a.Workspace = true
	if v := visibleCards(original, a); !reflect.DeepEqual(v, original) {
		t.Fatal(v)
	}
	source.Status.ActiveFlags = []string{"waitingOnApproval"}
	if source.listCard(nil, readReceipt{}).State != "approval" {
		t.Fatal("approval missing")
	}
	source.Status.ActiveFlags = []string{"unrecognized"}
	if source.listCard(nil, readReceipt{}).State != "running" {
		t.Fatal("unexpected active flag")
	}
	for key, want := range map[string]string{"notLoaded": "", "systemError": "error", "idle": "idle", "future": ""} {
		source.Status.Type = key
		v := source.listCard(nil, readReceipt{})
		if v.State != want || v.Unread || v.Active {
			t.Fatal("bad inactive state", key, v)
		}
	}
	for _, b := range []string{"/Users/local/project", "C:\\repo", "branch\nsecond", "name\u202Ebranch", "git@example.invalid:org/name"} {
		source.GitInfo.Branch = b
		if source.listCard(nil, readReceipt{}).Branch != "" {
			t.Fatal("unsafe branch name", b)
		}
	}
	if v := visibleCards(nil, access{}); v == nil {
		t.Fatal("expected an empty array")
	}
}
