package main

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"image"
	"image/jpeg"
	"net/http"
	"net/http/httptest"
	"net/url"

	"github.com/gorilla/websocket"
	"strings"
	"testing"
)

func TestPhotoValidation(t *testing.T) {
	var buf bytes.Buffer
	if e := jpeg.Encode(&buf, image.NewRGBA(image.Rect(0, 0, 2, 2)), nil); e != nil {
		t.Fatal(e)
	}
	img := buf.Bytes()
	a := action{Kind: "start", Thread: "a", RequestID: random(16), Images: [][]byte{img}}
	if e := a.validate(); e != nil {
		t.Fatal(e)
	}
	for _, draft := range []action{
		{Kind: "standalone", Images: a.Images, RequestID: random(16)},
		{Kind: "create", Project: "app", Images: a.Images, RequestID: random(16)},
	} {
		if err := draft.validate(); err != nil {
			t.Fatal("photo-only first turn", err)
		}
	}
	inputs, e := a.input(nil)
	if e != nil || len(inputs) != 1 || inputs[0]["type"] != "image" || inputs[0]["url"] != "data:image/jpeg;base64,"+base64.StdEncoding.EncodeToString(img) {
		t.Fatal("photo was not encoded")
	}
	for _, bad := range [][][]byte{{[]byte("file:///tmp/photo")}, {[]byte("https://example.invalid")}, {img, img, img, img}, {bytes.Repeat(img, 3000)}} {
		a.Images = bad
		if a.validate() == nil {
			t.Fatal("invalid upload")
		}
	}
	a.Kind = "interrupt"
	a.Turn = "t"
	a.Images = [][]byte{img}
	if a.validate() == nil {
		t.Fatal("unexpected attachment on stop")
	}
}
func TestPhotoHistory(t *testing.T) {
	e, ok := display(json.RawMessage(`{"type":"userMessage","id":"m","content":[{"type":"image","imageRef":{"turnId":"t","itemId":"m","index":2}},{"type":"localImage","path":"/tmp/confidential.png"},{"type":"image","url":"https://example.invalid"}]}`), "t")
	if !ok || len(e.Images) != 1 || e.Images[0].Index != 2 {
		t.Fatal("missing reference")
	}
	out, _ := json.Marshal(e)
	if strings.Contains(string(out), "confidential") || strings.Contains(string(out), "example.invalid") {
		t.Fatal("path or remote URL forwarded")
	}
}

func TestInlineHistoryIndex(t *testing.T) {
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, image.NewRGBA(image.Rect(0, 0, 2, 2)), nil); err != nil {
		t.Fatal(err)
	}
	inline := "data:image/jpeg;base64," + base64.StdEncoding.EncodeToString(buf.Bytes())
	raw, _ := json.Marshal(wire{"type": "userMessage", "id": "item", "content": []wire{
		{"type": "text", "text": "sample"},
		{"type": "image", "url": inline},
		{"type": "image", "url": "https://example.invalid"},
		{"type": "image", "imageRef": wire{"itemId": "item", "turnId": "other", "index": 3}},
	}})
	entry, ok := display(raw, "turn")
	if !ok || len(entry.Images) != 1 || entry.Images[0].Index != 1 || entry.Images[0].TurnID != "turn" || entry.Images[0].ItemID != "item" {
		t.Fatal("inline image index")
	}
	encoded, _ := json.Marshal(entry)
	if strings.Contains(string(encoded), "base64") || strings.Contains(string(encoded), "example.invalid") {
		t.Fatal("raw image forwarded")
	}
}
func TestLoadSavedPhoto(t *testing.T) {
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, image.NewRGBA(image.Rect(0, 0, 3, 3)), nil); err != nil {
		t.Fatal(err)
	}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		upgrader := websocket.Upgrader{}
		ws, e := upgrader.Upgrade(w, r, nil)
		if e != nil {
			t.Error(e)
			return
		}
		defer ws.Close()
		for _, location := range []string{"data:image/jpeg;base64," + base64.StdEncoding.EncodeToString(buf.Bytes()), "https://example.invalid/image"} {
			var req struct {
				ID     int
				Method string
				Params struct {
					ThreadID, TurnID, ItemID, SourceKey string
					Index                               int
				}
			}
			if ws.ReadJSON(&req) != nil || req.Method != "thread/images/read" || req.Params.ThreadID != "a" || req.Params.TurnID != "t" || req.Params.ItemID != "i" || req.Params.SourceKey != "k" || req.Params.Index != 2 {
				t.Error("invalid image request")
				return
			}
			if ws.WriteJSON(wire{"id": req.ID, "result": wire{"url": location}}) != nil {
				return
			}
		}
	}))
	defer server.Close()
	ws, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(server.URL, "http"), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer ws.Close()
	c := rpc{ws: ws}
	query := url.Values{"turn": {"t"}, "item": {"i"}, "index": {"2"}, "source": {"k"}}
	v, err := c.readImage("a", query)
	if err != nil || !bytes.Equal(v.(wire)["image"].([]byte), buf.Bytes()) {
		t.Fatal("read image", err)
	}
	if _, err = c.readImage("a", query); err != errInput {
		t.Fatal("remote reference should be rejected")
	}
}
