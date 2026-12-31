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
	"os"
	"path/filepath"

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
		{Kind: "enqueue", Thread: "a", Turn: "live", Images: a.Images, RequestID: random(16)},
		{Kind: "enqueue", Thread: "a", Turn: "live", Text: "follow-up", Images: [][]byte{img, img, img, img, img, img}, RequestID: random(16)},
		{Kind: "start", Thread: "a", Images: [][]byte{img, img, img, img, img, img}, RequestID: random(16)},
	} {
		if err := draft.validate(); err != nil {
			t.Fatalf("valid photo upload %s rejected: %v", draft.Kind, err)
		}
	}
	inputs, e := a.input(nil)
	if e != nil || len(inputs) != 1 || inputs[0]["type"] != "image" || inputs[0]["url"] != "data:image/jpeg;base64,"+base64.StdEncoding.EncodeToString(img) {
		t.Fatal("photo was not encoded")
	}
	for _, bad := range [][][]byte{{[]byte("file:///tmp/photo")}, {[]byte("https://example.invalid")}, {img, img, img, img, img, img, img}, {bytes.Repeat(img, 3000)}} {
		a.Images = bad
		if a.validate() == nil {
			t.Fatal("invalid upload")
		}
	}
	if err := (action{Kind: "enqueue", Thread: "a", Turn: "live", Images: [][]byte{img, img, img, img, img, img, img}, RequestID: random(16)}).validate(); err != errInput {
		t.Fatalf("enqueue accepted 7 images: %v", err)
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

func TestImageViewPublishesReferenceOnCompletion(t *testing.T) {
	var n notification
	n.Params.ThreadID, n.Params.TurnID = "thread", "turn"
	n.Params.Item = json.RawMessage(`{"type":"imageView","id":"iv","path":"frames/01.jpg"}`)
	n.Method = "item/started"
	start, ok := n.event("thread")["item"].(entry)
	if !ok || start.ID != "iv" || len(start.Images) != 0 {
		t.Fatalf("expected activity without a premature image reference: %+v", start)
	}
	n.Method = "item/completed"
	done, ok := n.event("thread")["item"].(entry)
	want := imageRef{TurnID: "turn", ItemID: start.ID, SourceKey: "imageView"}
	if !ok || done.ID != start.ID || len(done.Images) != 1 || done.Images[0] != want {
		t.Fatalf("missing completed image reference: %+v", done)
	}
}

func TestReadImageViewAndResize(t *testing.T) {
	dir := t.TempDir()
	var bigBuf bytes.Buffer
	if err := jpeg.Encode(&bigBuf, image.NewRGBA(image.Rect(0, 0, 900, 600)), &jpeg.Options{Quality: 90}); err != nil {
		t.Fatal(err)
	}
	imgPath := filepath.Join(dir, "04.07秒_中文测试.jpg")
	if err := os.WriteFile(imgPath, bigBuf.Bytes(), 0600); err != nil {
		t.Fatal(err)
	}
	symlinkPath := filepath.Join(dir, "link.jpg")
	if err := os.Symlink(imgPath, symlinkPath); err != nil {
		t.Fatal(err)
	}
	hiddenPath := filepath.Join(dir, ".hidden.jpg")
	if err := os.WriteFile(hiddenPath, bigBuf.Bytes(), 0600); err != nil {
		t.Fatal(err)
	}
	fakePath := filepath.Join(dir, "fake.jpg")
	if err := os.WriteFile(fakePath, []byte("%PDF-1.7\n%%EOF\n"), 0600); err != nil {
		t.Fatal(err)
	}
	sshDir := filepath.Join(dir, ".ssh")
	if err := os.MkdirAll(sshDir, 0700); err != nil {
		t.Fatal(err)
	}
	sshImg := filepath.Join(sshDir, "shot.jpg")
	if err := os.WriteFile(sshImg, bigBuf.Bytes(), 0600); err != nil {
		t.Fatal(err)
	}

	// Display attaches non-leaking imageRef for imageView
	e, ok := display(json.RawMessage(`{"type":"imageView","id":"iv1","path":"`+filepath.ToSlash(imgPath)+`"}`), "t1")
	if !ok || len(e.Images) != 1 || e.Images[0].SourceKey != "imageView" || e.Images[0].ItemID != "iv1" {
		t.Fatalf("unexpected imageView entry: %+v", e)
	}

	responses := []wire{
		{"turnId": "t1", "item": wire{"type": "imageView", "id": "iv1", "path": imgPath}},
		{"turnId": "t1", "item": wire{"type": "imageView", "id": "iv1", "path": imgPath}},
		{"turnId": "t1", "item": wire{"type": "imageView", "id": "iv1", "path": symlinkPath}},
		{"turnId": "t1", "item": wire{"type": "imageView", "id": "iv1", "path": hiddenPath}},
		{"turnId": "t1", "item": wire{"type": "imageView", "id": "iv1", "path": fakePath}},
		{"turnId": "t1", "item": wire{"type": "imageView", "id": "iv1", "path": sshImg}},
	}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		upgrader := websocket.Upgrader{}
		ws, err := upgrader.Upgrade(w, r, nil)
		if err != nil {
			t.Error(err)
			return
		}
		defer ws.Close()
		idx := 0
		for {
			var req struct {
				ID     int
				Method string
				Params struct {
					Path string
				}
			}
			if ws.ReadJSON(&req) != nil {
				return
			}
			switch req.Method {
			case "thread/items/read":
				if idx >= len(responses) {
					return
				}
				resp := responses[idx]
				idx++
				if ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{resp}}}) != nil {
					return
				}
			case "fs/getMetadata":
				st, err := os.Lstat(req.Params.Path)
				if err != nil {
					_ = ws.WriteJSON(wire{"id": req.ID, "error": wire{"code": -32000, "message": "not found"}})
					continue
				}
				isSym := st.Mode()&os.ModeSymlink != 0
				sz := st.Size()
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{
					"isFile":      !isSym && st.Mode().IsRegular(),
					"isDirectory": st.IsDir(),
					"isSymlink":   isSym,
					"sizeBytes":   sz,
					"createdAtMs": 1, "modifiedAtMs": 1,
				}})
			case "fs/readFile":
				raw, err := os.ReadFile(req.Params.Path)
				if err != nil {
					_ = ws.WriteJSON(wire{"id": req.ID, "error": wire{"code": -32000, "message": "read error"}})
					continue
				}
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"dataBase64": base64.StdEncoding.EncodeToString(raw)}})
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

	// 1. Full image returns original bytes
	out, err := c.readImage("a", url.Values{"turn": {"t1"}, "item": {"iv1"}, "index": {"0"}, "source": {"imageView"}})
	if err != nil || !bytes.Equal(out.(wire)["image"].([]byte), bigBuf.Bytes()) {
		t.Fatalf("full imageView read failed: %v", err)
	}
	// 2. Thumb downscales to <= 420px
	out, err = c.readImage("a", url.Values{"turn": {"t1"}, "item": {"iv1"}, "index": {"0"}, "source": {"imageView"}, "size": {"thumb"}})
	if err != nil {
		t.Fatalf("thumb imageView read failed: %v", err)
	}
	cfg, _, err := image.DecodeConfig(bytes.NewReader(out.(wire)["image"].([]byte)))
	if err != nil || cfg.Width != 420 || cfg.Height != 280 {
		t.Fatalf("unexpected thumb dimensions: %+v err=%v", cfg, err)
	}
	// 3-6. Unsafe paths all rejected
	for i := 2; i < len(responses); i++ {
		if _, err := c.readImage("a", url.Values{"turn": {"t1"}, "item": {"iv1"}, "index": {"0"}, "source": {"imageView"}}); err == nil {
			t.Fatalf("unsafe imageView case %d should be rejected", i)
		}
	}
	// Invalid size param rejected before RPC
	if _, err := c.readImage("a", url.Values{"turn": {"t1"}, "item": {"iv1"}, "index": {"0"}, "source": {"imageView"}, "size": {"huge"}}); err != errInput {
		t.Fatalf("expected errInput for bad size, got %v", err)
	}
}

func TestReadImageInExternalProject(t *testing.T) {
	// Use synthetic paths outside HOME and the temporary directories. The
	// app server supplies the file bytes, so no mounted drive is required.
	project := fixturePath("/modex-external/project")
	frame := filepath.Join(project, "frames", "测试 01.jpg")
	externalSensitive := fixturePath("/modex-external/.ssh/project")
	nested := filepath.Join(t.TempDir(), ".ssh", "project")
	home, err := os.UserHomeDir()
	if err != nil {
		t.Fatal(err)
	}
	nestedHome := filepath.Join(home, ".ssh", "project")
	homeFrame := filepath.Join(home, "Pictures", "测试 01.jpg")
	jpg := makeTestJPEG(t)
	for _, tc := range []struct {
		name, path, cwd, threadID string
		wantImage                 bool
		wantPath                  string
		forbidThreadRead          bool
	}{
		{"absolute", frame, project, "a", true, frame, false},
		{"relative", "frames/测试 01.jpg", project, "a", true, frame, false},
		{"tilde under home skips thread read", "~/Pictures/测试 01.jpg", project, "a", true, homeFrame, true},
		{"sibling", filepath.Join(project+"-other", "frame.jpg"), project, "a", false, "", false},
		{"sensitive", filepath.Join(project, ".ssh", "frame.jpg"), project, "a", false, "", false},
		{"nested sensitive root", filepath.Join(nested, "frame.jpg"), nested, "a", false, "", false},
		{"file uri nested sensitive root", "file://" + filepath.ToSlash(filepath.Join(nestedHome, "frame.jpg")), nestedHome, "a", false, "", true},
		{"sandbox uri nested sensitive root", "sandbox:" + filepath.ToSlash(filepath.Join(nestedHome, "frame.jpg")), nestedHome, "a", false, "", true},
		{"tilde nested sensitive root", "~/.ssh/project/frame.jpg", nestedHome, "a", false, "", true},
		{"relative under nested sensitive cwd", "frame.jpg", nestedHome, "a", false, "", false},
		{"external sensitive cwd", filepath.Join(externalSensitive, "frame.jpg"), externalSensitive, "a", false, "", false},
		{"different thread", frame, project, "b", false, "", false},
		{"volume root", frame, filepath.Dir(filepath.Dir(project)), "a", false, "", false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			c, closeRPC := dialTestWS(t, func(ws *websocket.Conn) {
				for {
					var req struct {
						ID     int
						Method string
						Params struct{ ThreadID, Path string }
					}
					if ws.ReadJSON(&req) != nil {
						return
					}
					var result wire
					switch req.Method {
					case "thread/items/read":
						item := wire{"type": "imageView", "id": "iv", "path": tc.path}
						result = wire{"data": []wire{{"turnId": "t", "item": item}}}
					case "thread/read":
						if tc.forbidThreadRead {
							t.Errorf("unexpected thread/read for %q", tc.path)
						}
						if req.Params.ThreadID != "a" {
							t.Errorf("unexpected thread %q", req.Params.ThreadID)
						}
						result = wire{"thread": wire{"id": tc.threadID, "cwd": tc.cwd}}
					case "fs/getMetadata", "fs/readFile":
						if !tc.wantImage || req.Params.Path != tc.wantPath {
							t.Errorf("unexpected file request: %s (want %s)", req.Params.Path, tc.wantPath)
							return
						}
						if req.Method == "fs/getMetadata" {
							result = wire{"isFile": true, "sizeBytes": len(jpg)}
						} else {
							result = wire{"dataBase64": base64.StdEncoding.EncodeToString(jpg)}
						}
					default:
						t.Errorf("unexpected request %s", req.Method)
						return
					}
					if ws.WriteJSON(wire{"id": req.ID, "result": result}) != nil {
						return
					}
				}
			})
			defer closeRPC()
			out, err := c.readImage("a", url.Values{"turn": {"t"}, "item": {"iv"}, "index": {"0"}, "source": {"imageView"}, "size": {"thumb"}})
			if tc.wantImage {
				if err != nil || !bytes.Equal(out.(wire)["image"].([]byte), jpg) {
					t.Fatalf("expected project image, got %v", err)
				}
			} else if err != errDenied {
				t.Fatalf("expected access denied, got %v", err)
			}
		})
	}
}
