package main

import (
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"reflect"
	"strings"
	"testing"
)

func TestCatalogProjection(t *testing.T) {
	var cursors []string
	requirements := 0
	call := func(method string, p, out any) error {
		switch method {
		case "configRequirements/read":
			requirements++
			return json.Unmarshal([]byte(`{"supportsIndependentSpeedModes":true,"requirements":{"featureRequirements":{"ultrafast_mode":false}}}`), out)
		case "model/list":
			params := p.(wire)
			if params["limit"] != 100 || params["modelProvider"] != "test" {
				t.Fatal(params)
			}
			cursor, _ := params["cursor"].(string)
			cursors = append(cursors, cursor)
			switch cursor {
			case "":
				return json.Unmarshal([]byte(`{"data":[{"id":"a","model":"primary","displayName":"Model A","isDefault":true,"defaultReasoningEffort":"high","supportedReasoningEfforts":[{"reasoningEffort":"high"},{"reasoningEffort":"high"},{"reasoningEffort":"persistent"},{"reasoningEffort":"unknown"}],"serviceTiers":[{"id":"priority","description":"private sentinel"},{"id":"priority"},{"id":"ultrafast"},{"id":"special"}],"inputModalities":["text","image"]},{"model":"secret","hidden":true}],"nextCursor":"next"}`), out)
			case "next":
				return json.Unmarshal([]byte(`{"data":[{"model":"primary"},{"id":"text","inputModalities":["text"]},{"id":"legacy"}]}`), out)
			}
		}
		t.Fatalf("unexpected %s", method)
		return nil
	}
	v, err := catalogRows(call, "test")
	if err != nil || len(v) != 3 || requirements != 1 || !reflect.DeepEqual(cursors, []string{"", "next"}) {
		t.Fatalf("rows=%d cursors=%v requirements=%d err=%v", len(v), cursors, requirements, err)
	}
	if v[0].ID != "primary" || !v[0].Enabled || v[0].Default != "high" || !reflect.DeepEqual(v[0].Options, []string{"high", "persistent"}) || len(v[0].Speeds) != 1 || v[0].Speeds[0] != "priority" || v[0].Images == nil || !*v[0].Images {
		t.Fatal(v[0])
	}
	if v[1].Name != "text" || v[1].Images == nil || *v[1].Images || v[2].Images != nil {
		t.Fatal("image input flag")
	}
	b, _ := json.Marshal(v)
	for _, k := range []string{"secret", "sentinel", "ultrafast", "special", "unknown"} {
		if strings.Contains(string(b), k) {
			t.Errorf("leaked %q", k)
		}
	}
}

func TestCatalogRejectsStaleAndUnconfirmed(t *testing.T) {
	for _, flags := range []string{"missing", "old", "loop"} {
		rows, err := catalogRows(func(method string, p, out any) error {
			if method == "configRequirements/read" {
				if flags == "missing" {
					return errors.New("not available")
				}
				return nil
			}
			cursor := ""
			if flags == "loop" {
				cursor = "next"
			}
			return json.Unmarshal([]byte(`{"data":[{"id":"only","serviceTiers":[{"id":"priority"}]}],"nextCursor":"`+cursor+`"}`), out)
		}, "")
		if flags == "loop" {
			if err != errChanged {
				t.Fatal("cursor loop")
			}
			continue
		}
		if err != nil || len(rows) != 1 || len(rows[0].Speeds) != 0 {
			t.Fatal(rows, err)
		}
	}
	rules := speedRules{SupportsIndependentSpeedModes: true}
	if !rules.allowed("priority") || !rules.allowed("ultrafast") || rules.allowed("other") {
		t.Fatal(rules)
	}
}

func TestInheritedImageModel(t *testing.T) {
	no := false
	rows := []resource{{ID: "text-only", Images: &no}}
	settings := threadSettings{Model: "text-only"}
	photo := action{Images: [][]byte{{1}}}
	if _, check := photo.modelForCheck(threadSettings{}); check {
		t.Fatal("guessed a default model before creating the thread")
	}
	if _, check := (action{Kind: "interrupt"}).modelForCheck(settings); check {
		t.Fatal("stopping must not depend on the model catalog")
	}
	for range 2 {
		model, check := photo.modelForCheck(settings)
		if model != "text-only" || !check || photo.checkCapabilities(rows, model) != errModelUnavailable {
			t.Fatal("inherited model did not reject a photo")
		}
		settings.Model = ""
		settings.CollaborationMode.Settings.Model = "text-only"
	}
}

func TestScopedSpeed(t *testing.T) {
	req := action{Kind: "start", Thread: "t", Text: "test", RequestID: "1234567890123456", Speed: &turnSpeed{Tier: "priority", Model: "a"}}
	for _, scope := range []access{{Account: "a", Scope: "*"}, {Account: "a", Scope: "t", TurnSpeed: true}} {
		g := gateway{peers: []device{{ID: "peer", Access: scope}}}
		if _, err := g.mutate("peer", scope, req); err != errDenied {
			t.Fatal("missing speed authorization", err)
		}
	}
	for _, kind := range []string{"steer", "interrupt", "enqueue", "stopTerminal", "memory", "schedule", "review", "skill", "compact", "standalone", "create"} {
		invalid := req
		invalid.Kind = kind
		if invalid.validateSpeed() == nil {
			t.Fatalf("accepted %q", kind)
		}
	}
	yes, no := true, false
	rows := []resource{{ID: "a", Speeds: []string{"priority"}, Options: []string{"low"}, Images: &yes}, {ID: "b", Images: &no}}
	if req.validate() != nil || req.checkCapabilities(rows, "a") != nil || req.checkCapabilities(rows, "b") != errModelUnavailable {
		t.Fatal("failed to bind current model")
	}
	req.Speed.Tier = "ultrafast"
	if req.checkCapabilities(rows, "a") != errModelUnavailable {
		t.Fatal("downgraded unsupported tier")
	}
	req.Speed.Tier = "default"
	if req.checkCapabilities(rows, "a") != nil {
		t.Fatal("standard not available")
	}
	req.Model = "b"
	if req.validate() != errInput {
		t.Fatal("mismatched model override")
	}
	req.Speed.Model = "b"
	if req.checkCapabilities(rows, "b") != errModelUnavailable {
		t.Fatal("model without speed tiers")
	}
	req.Speed.Tier = "unrecognized"
	if req.validate() != errInput {
		t.Fatal("unknown tier")
	}
	req.Speed = nil
	req.Images = [][]byte{{1}}
	if req.checkCapabilities(rows, "b") != errModelUnavailable {
		t.Fatal("text-only")
	}
	req.Images = nil
	req.Model = "a"
	req.Effort = "high"
	if req.checkCapabilities(rows, "a") != errModelUnavailable {
		t.Fatal("unsupported effort")
	}
	for err, code := range map[error]int{errModelUnavailable: http.StatusUnprocessableEntity, errGitUnavailable: http.StatusFailedDependency} {
		w := httptest.NewRecorder()
		fail(w, err)
		if w.Code != code || w.Body.Len() > 0 {
			t.Fatal(w.Code)
		}
	}
}
