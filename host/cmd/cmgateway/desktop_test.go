package main

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestLocalDiagnostics(t *testing.T) {
	o := Overview{Connected: true, pid: 572100, endpoint: "private-path"}
	if !strings.Contains(o.describe(), "尚未确认") {
		t.Fatal("a daemon alone does not verify a GUI connection")
	}
	data, err := json.Marshal(o)
	if err != nil || strings.Contains(string(data), "572100") || strings.Contains(string(data), "private-path") {
		t.Fatal("diagnostic detail leaked")
	}
}
