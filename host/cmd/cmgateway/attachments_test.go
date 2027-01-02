package main

import (
	"archive/zip"
	"bytes"
	"crypto/tls"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"codex-mobile/host/internal/e2ee"
)

func buildTestWeChatZip(t *testing.T, entries map[string][]byte) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for name, content := range entries {
		w, err := zw.Create(name)
		if err != nil {
			t.Fatalf("create zip entry %s: %v", name, err)
		}
		if _, err := w.Write(content); err != nil {
			t.Fatalf("write zip entry %s: %v", name, err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatalf("close zip: %v", err)
	}
	return buf.Bytes()
}

func makeAttachmentTestGateway(t *testing.T) (*gateway, string, string, string) {
	t.Helper()
	dir := t.TempDir()
	inbox := filepath.Join(t.TempDir(), "inbox")
	t.Setenv("MODEX_INBOX_DIR", inbox)
	t.Setenv("MODEX_MAX_UPLOAD_MB", "50")

	g, _, err := load(dir)
	if err != nil {
		t.Fatalf("load gateway: %v", err)
	}
	tok := random(32)
	devID := "dev-att-1"
	devKey := make([]byte, e2ee.KeySize)
	for i := range devKey {
		devKey[i] = byte(i + 1)
	}
	peer := device{
		ID:      devID,
		Name:    "Test iPhone",
		Digest:  digest([]byte(tok)),
		E2EEKey: base64.RawURLEncoding.EncodeToString(devKey),
		Created: time.Now(),
	}
	if err := g.persist([]device{peer}); err != nil {
		t.Fatalf("persist peer: %v", err)
	}
	g.updated = time.Now()
	g.cached = Overview{Connected: true, desktop: true, account: "acct-1"}
	return g, devID, tok, inbox
}

func newLANMobileReq(method, target string, body []byte, token, grant string) *http.Request {
	req := httptest.NewRequest(method, "https://127.0.0.1:47357"+target, bytes.NewReader(body))
	req.RemoteAddr = "127.0.0.1:54321"
	req.TLS = &tls.ConnectionState{Version: tls.VersionTLS13}
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	if grant != "" {
		req.Header.Set("X-Modex-Grant", grant)
	}
	return req
}

func TestAttachmentUploadDedupDownloadAndCleanup(t *testing.T) {
	g, devID, tok, inbox := makeAttachmentTestGateway(t)
	grantVer := g.access(devID).version()

	payload := []byte("hello modex attachment payload 12345")
	req := newLANMobileReq(http.MethodPost, "/v1/attachments", payload, tok, grantVer)
	req.Header.Set("X-File-Name", url.PathEscape("../../evil/\u202e聊天记录.zip"))
	rec := httptest.NewRecorder()
	g.mobile(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("upload status=%d body=%s", rec.Code, rec.Body.String())
	}
	var att Attachment
	if err := json.Unmarshal(rec.Body.Bytes(), &att); err != nil {
		t.Fatalf("decode attachment: %v", err)
	}
	if !attachmentIDPattern.MatchString(att.ID) {
		t.Fatalf("unexpected attachment id %q", att.ID)
	}
	if att.Name != "聊天记录.zip" {
		t.Fatalf("expected sanitized name 聊天记录.zip, got %q", att.Name)
	}
	if att.Size != int64(len(payload)) || att.Kind != "archive" {
		t.Fatalf("unexpected metadata: %+v", att)
	}
	if !strings.HasPrefix(att.Line, "- "+att.Path+" (zip, ") {
		t.Fatalf("unexpected line %q", att.Line)
	}

	// Re-upload identical payload -> deduplicated same ID & path.
	req2 := newLANMobileReq(http.MethodPost, "/v1/attachments", payload, tok, grantVer)
	req2.Header.Set("X-File-Name", url.PathEscape("copy.zip"))
	rec2 := httptest.NewRecorder()
	g.mobile(rec2, req2)
	if rec2.Code != http.StatusOK {
		t.Fatalf("dedup upload status=%d", rec2.Code)
	}
	var att2 Attachment
	if err := json.Unmarshal(rec2.Body.Bytes(), &att2); err != nil {
		t.Fatalf("decode dedup: %v", err)
	}
	if att2.ID != att.ID || att2.Path != att.Path {
		t.Fatalf("expected dedup match %s/%s, got %s/%s", att.ID, att.Path, att2.ID, att2.Path)
	}

	// Download via GET /v1/attachments/{id}
	dlReq := newLANMobileReq(http.MethodGet, "/v1/attachments/"+att.ID, nil, tok, grantVer)
	dlRec := httptest.NewRecorder()
	g.mobile(dlRec, dlReq)
	if dlRec.Code != http.StatusOK {
		t.Fatalf("download status=%d body=%s", dlRec.Code, dlRec.Body.String())
	}
	if !bytes.Equal(dlRec.Body.Bytes(), payload) {
		t.Fatalf("downloaded bytes mismatch")
	}
	if dlRec.Header().Get("X-Content-Type-Options") != "nosniff" {
		t.Fatalf("missing nosniff header")
	}

	// Empty file rejected with 400
	emptyReq := newLANMobileReq(http.MethodPost, "/v1/attachments", nil, tok, grantVer)
	emptyReq.Header.Set("X-File-Name", "empty.txt")
	emptyRec := httptest.NewRecorder()
	g.mobile(emptyRec, emptyReq)
	if emptyRec.Code != http.StatusBadRequest {
		t.Fatalf("expected 400 for empty upload, got %d", emptyRec.Code)
	}

	// Stale grant rejected with 409
	staleReq := newLANMobileReq(http.MethodPost, "/v1/attachments", payload, tok, "wrong-grant")
	staleReq.Header.Set("X-File-Name", "a.txt")
	staleRec := httptest.NewRecorder()
	g.mobile(staleRec, staleReq)
	if staleRec.Code != http.StatusConflict {
		t.Fatalf("expected 409 for stale grant, got %d", staleRec.Code)
	}

	// Cleanup sweeps unsent attachment once older than orphan TTL
	oldTime := time.Now().Add(-48 * time.Hour)
	if err := os.Chtimes(att.Path, oldTime, oldTime); err != nil {
		t.Fatalf("chtimes: %v", err)
	}
	if removed := CleanupAttachmentInbox(inbox, 30*24*time.Hour); removed != 1 {
		t.Fatalf("expected 1 orphaned file cleaned up, got %d", removed)
	}
	if _, err := os.Stat(att.Path); !os.IsNotExist(err) {
		t.Fatalf("expected file removed after cleanup")
	}
}

func TestAttachmentSingleThreadScopeIsolation(t *testing.T) {
	g, dev1, tok1, _ := makeAttachmentTestGateway(t)
	grantVer := g.access(dev1).version()

	tok2 := random(32)
	dev2 := "dev-att-2"
	g.mu.Lock()
	g.peers = append(g.peers, device{
		ID:     dev2,
		Name:   "Second Paired Phone",
		Digest: digest([]byte(tok2)),
	})
	g.mu.Unlock()

	// dev1 uploads a file
	req := newLANMobileReq(http.MethodPost, "/v1/attachments", []byte("secret-from-dev1"), tok1, grantVer)
	req.Header.Set("X-File-Name", "secret.pdf")
	rec := httptest.NewRecorder()
	g.mobile(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("dev1 upload failed: %d", rec.Code)
	}
	var att Attachment
	_ = json.Unmarshal(rec.Body.Bytes(), &att)

	// Paired dev2 has full access and can download & resolve attachments on the shared host
	dlReq := newLANMobileReq(http.MethodGet, "/v1/attachments/"+att.ID, nil, tok2, grantVer)
	dlRec := httptest.NewRecorder()
	g.mobile(dlRec, dlReq)
	if dlRec.Code != http.StatusOK {
		t.Fatalf("expected 200 for paired full-access device download, got %d", dlRec.Code)
	}
	// Unit-level isolation guard still denies non-full callers for other devices' uploads
	if _, err := resolveAttachmentRefsForDevice([]string{att.ID}, dev2, false); err != errDenied {
		t.Fatalf("expected errDenied for scoped ref, got %v", err)
	}
	// dev1 (full) can resolve it
	resolved, err := resolveAttachmentRefsForDevice([]string{att.ID}, dev1, true)
	if err != nil || len(resolved) != 1 || resolved[0].ID != att.ID {
		t.Fatalf("expected dev1 resolve success, got %+v err=%v", resolved, err)
	}
}

func TestWeChatZipArchiveParseAndEntryServe(t *testing.T) {
	g, devID, tok, _ := makeAttachmentTestGateway(t)
	grantVer := g.access(devID).version()

	chatLog := strings.Join([]string{
		"·[聊天记录]",
		"·张三",
		"2026年12月25日 09:30",
		"    大家看一下最新方案",
		"·李四",
		"2026年12月25日 09:32",
		"    [图片] img/photo.png",
		"·王五",
		"2026年12月26日 10:15",
		"    [文件] docs/spec.pdf",
	}, "\n")
	pngBytes := []byte("\x89PNG\r\n\x1a\nfake-png-body")
	pdfBytes := []byte("%PDF-1.4\nfake-pdf")
	zipData := buildTestWeChatZip(t, map[string][]byte{
		"聊天记录.txt":      []byte(chatLog),
		"img/photo.png": pngBytes,
		"docs/spec.pdf": pdfBytes,
	})

	upReq := newLANMobileReq(http.MethodPost, "/v1/attachments", zipData, tok, grantVer)
	upReq.Header.Set("X-File-Name", url.PathEscape("聊天记录.zip"))
	upRec := httptest.NewRecorder()
	g.mobile(upRec, upReq)
	if upRec.Code != http.StatusOK {
		t.Fatalf("zip upload status=%d body=%s", upRec.Code, upRec.Body.String())
	}
	var att Attachment
	_ = json.Unmarshal(upRec.Body.Bytes(), &att)

	// Parse archive via GET /v1/attachments/{id}/wechat-archive
	parseReq := newLANMobileReq(http.MethodGet, "/v1/attachments/"+att.ID+"/wechat-archive", nil, tok, grantVer)
	parseRec := httptest.NewRecorder()
	g.mobile(parseRec, parseReq)
	if parseRec.Code != http.StatusOK {
		t.Fatalf("wechat-archive status=%d body=%s", parseRec.Code, parseRec.Body.String())
	}
	var archive WeChatChatArchive
	if err := json.Unmarshal(parseRec.Body.Bytes(), &archive); err != nil {
		t.Fatalf("decode archive: %v", err)
	}
	if !archive.IsWeChatArchive || !archive.IsMultiDay || archive.MessageCount != 3 {
		t.Fatalf("unexpected archive metadata: %+v", archive)
	}
	if archive.Messages[0].Kind != "text" || archive.Messages[0].Sender != "张三" {
		t.Fatalf("unexpected msg[0]: %+v", archive.Messages[0])
	}
	if archive.Messages[1].Kind != "image" || archive.Messages[1].MediaEntry != "img/photo.png" {
		t.Fatalf("unexpected msg[1]: %+v", archive.Messages[1])
	}
	if archive.Messages[2].Kind != "file" || archive.Messages[2].MediaEntry != "docs/spec.pdf" {
		t.Fatalf("unexpected msg[2]: %+v", archive.Messages[2])
	}

	// Serve embedded image entry
	entryReq := newLANMobileReq(
		http.MethodGet,
		"/v1/attachments/"+att.ID+"/wechat-archive/entry?entry="+url.QueryEscape("img/photo.png"),
		nil, tok, grantVer,
	)
	entryRec := httptest.NewRecorder()
	g.mobile(entryRec, entryReq)
	if entryRec.Code != http.StatusOK {
		t.Fatalf("entry serve status=%d body=%s", entryRec.Code, entryRec.Body.String())
	}
	if !bytes.Equal(entryRec.Body.Bytes(), pngBytes) {
		t.Fatalf("entry bytes mismatch")
	}

	// Zip-slip path rejected cleanly
	badEntryReq := newLANMobileReq(
		http.MethodGet,
		"/v1/attachments/"+att.ID+"/wechat-archive/entry?entry="+url.QueryEscape("../../etc/passwd"),
		nil, tok, grantVer,
	)
	badEntryRec := httptest.NewRecorder()
	g.mobile(badEntryRec, badEntryReq)
	if badEntryRec.Code != http.StatusNotFound {
		t.Fatalf("expected 404 for traversal entry, got %d", badEntryRec.Code)
	}
}

func TestActionAttachmentValidationAndLocalization(t *testing.T) {
	reqID := random(16)
	validID := "0123456789abcdef"

	// Allowed: attachment-only message with empty text on start/steer/standalone/create/enqueue
	for _, tc := range []action{
		{Kind: "start", Thread: "t1", RequestID: reqID, Attachments: []string{validID}},
		{Kind: "steer", Thread: "t1", Turn: "turn1", RequestID: reqID, Attachments: []string{validID}},
		{Kind: "standalone", RequestID: reqID, Attachments: []string{validID}},
		{Kind: "create", Project: "p1", RequestID: reqID, Attachments: []string{validID}},
		{Kind: "enqueue", Thread: "t1", Turn: "turn1", RequestID: reqID, Attachments: []string{validID}},
	} {
		if err := tc.validate(); err != nil {
			t.Fatalf("expected valid action %s, got %v", tc.Kind, err)
		}
	}

	// Rejected: invalid ID, too many IDs, or non-message actions
	tooMany := make([]string, maxAttachmentsPerMsg+1)
	for i := range tooMany {
		tooMany[i] = validID
	}
	for _, tc := range []action{
		{Kind: "start", Thread: "t1", RequestID: reqID, Attachments: []string{"not-hex-16"}},
		{Kind: "start", Thread: "t1", RequestID: reqID, Attachments: tooMany},
		{Kind: "interrupt", Thread: "t1", Turn: "turn1", RequestID: reqID, Attachments: []string{validID}},
		{Kind: "rename", Thread: "t1", Text: "New", RequestID: reqID, Attachments: []string{validID}},
		{Kind: "deleteQueued", Thread: "t1", Turn: "turn1", Entry: "e1", Version: strings.Repeat("a", 64), RequestID: reqID, Attachments: []string{validID}},
	} {
		if err := tc.validate(); err != errInput {
			t.Fatalf("expected errInput for %s, got %v", tc.Kind, err)
		}
	}

	att := Attachment{ID: validID, Path: "/tmp/Inbox/2026-12/" + validID + "-聊天记录.zip", Name: "聊天记录.zip", Size: 2048, Kind: "archive"}
	enBlock := appendAttachmentBlockToText("Please summarize", []Attachment{att}, "en-US")
	if !strings.Contains(enBlock, "📎 Attachments (uploaded locally, ready to read):") || !strings.Contains(enBlock, att.Path) {
		t.Fatalf("unexpected EN block: %q", enBlock)
	}
	zhBlock := appendAttachmentBlockToText("", []Attachment{att}, "zh-Hans")
	if !strings.HasPrefix(zhBlock, attachmentHeaderCanonical+"\n- "+att.Path) {
		t.Fatalf("unexpected ZH block: %q", zhBlock)
	}
}

func TestAttachmentUploadViaE2EERelay(t *testing.T) {
	g, devID, tok, _ := makeAttachmentTestGateway(t)
	grantVer := g.access(devID).version()
	key, ok := g.e2eeKeyByDevice(devID)
	if !ok {
		t.Fatal("missing device key")
	}
	h := g.newE2EEHandler()

	payload := []byte("encrypted-zip-via-relay")
	meta := e2ee.InnerHTTPReqMeta{
		Method: http.MethodPost,
		Path:   "/v1/attachments",
		Headers: map[string]string{
			"Authorization": "Bearer " + tok,
			"X-Modex-Grant": grantVer,
			"X-File-Name":   url.PathEscape("聊天记录.zip"),
			"Content-Type":  "application/octet-stream",
		},
		TSMs:  time.Now().UnixMilli(),
		ReqID: random(16),
	}
	plainReq, err := e2ee.EncodeBinaryHTTPRequest(meta, payload, false)
	if err != nil {
		t.Fatalf("encode bin2: %v", err)
	}
	encReq, err := e2ee.Encrypt(key, plainReq, e2ee.FrameAAD(devID, "c2s"))
	if err != nil {
		t.Fatalf("encrypt: %v", err)
	}
	outerReq := httptest.NewRequest(http.MethodPost, "https://relay.modex.page/v1/e2ee/rpc", bytes.NewReader(encReq))
	outerReq = outerReq.WithContext(e2ee.WithRelayTransport(outerReq.Context()))
	outerReq.Header.Set(e2ee.HeaderDeviceID, devID)
	outerReq.Header.Set(e2ee.HeaderAcceptEnc, "bin2,flate")

	rec := httptest.NewRecorder()
	e2ee.RelayGuardMiddleware(h).ServeHTTP(rec, outerReq)
	if rec.Code != http.StatusOK {
		t.Fatalf("relay outer status=%d body=%s", rec.Code, rec.Body.String())
	}
	plainResp, err := e2ee.Decrypt(key, rec.Body.Bytes(), e2ee.FrameAAD(devID, "s2c"))
	if err != nil {
		t.Fatalf("decrypt resp: %v", err)
	}
	status, _, body, err := e2ee.DecodeBinaryHTTPResponse(plainResp)
	if err != nil {
		t.Fatalf("decode resp: %v", err)
	}
	if status != http.StatusOK {
		t.Fatalf("inner status=%d body=%s", status, string(body))
	}
	var att Attachment
	if err := json.Unmarshal(body, &att); err != nil {
		t.Fatalf("unmarshal att: %v", err)
	}
	if att.Name != "聊天记录.zip" || att.Size != int64(len(payload)) {
		t.Fatalf("unexpected relay attachment: %+v", att)
	}
}

func TestAttachmentDownloadSanitizesActiveWebContent(t *testing.T) {
	g, devID, tok, _ := makeAttachmentTestGateway(t)
	grantVer := g.access(devID).version()

	cases := []struct {
		name            string
		body            []byte
		wantType        string
		wantDisposition string
	}{
		{"poc.html", []byte("<html><script>alert(1)</script></html>"), "application/octet-stream", "attachment;"},
		{"icon.svg", []byte(`<svg xmlns="http://www.w3.org/2000/svg" onload="alert(1)"/>`), "application/octet-stream", "attachment;"},
		{"data.xml", []byte(`<?xml version="1.0"?><x/>`), "application/octet-stream", "attachment;"},
		{"app.js", []byte("alert(1)"), "application/octet-stream", "attachment;"},
		{"safe.pdf", []byte("%PDF-1.7\n%%EOF\n"), "application/pdf", "inline;"},
		{"photo.png", []byte("\x89PNG\r\n\x1a\n12345678"), "image/png", "inline;"},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			upReq := newLANMobileReq(http.MethodPost, "/v1/attachments", tc.body, tok, grantVer)
			upReq.Header.Set("X-File-Name", url.PathEscape(tc.name))
			upRec := httptest.NewRecorder()
			g.mobile(upRec, upReq)
			if upRec.Code != http.StatusOK {
				t.Fatalf("upload %s status=%d body=%s", tc.name, upRec.Code, upRec.Body.String())
			}
			var att Attachment
			if err := json.Unmarshal(upRec.Body.Bytes(), &att); err != nil {
				t.Fatal(err)
			}
			dlReq := newLANMobileReq(http.MethodGet, "/v1/attachments/"+att.ID, nil, tok, grantVer)
			dlRec := httptest.NewRecorder()
			g.mobile(dlRec, dlReq)
			if dlRec.Code != http.StatusOK {
				t.Fatalf("download %s status=%d", tc.name, dlRec.Code)
			}
			if got := dlRec.Header().Get("Content-Security-Policy"); got != "sandbox; default-src 'none'" {
				t.Fatalf("%s CSP=%q", tc.name, got)
			}
			if got := dlRec.Header().Get("X-Content-Type-Options"); got != "nosniff" {
				t.Fatalf("%s nosniff=%q", tc.name, got)
			}
			if got := dlRec.Header().Get("Content-Type"); got != tc.wantType {
				t.Fatalf("%s Content-Type=%q want %q", tc.name, got, tc.wantType)
			}
			if got := dlRec.Header().Get("Content-Disposition"); !strings.HasPrefix(got, tc.wantDisposition) {
				t.Fatalf("%s Content-Disposition=%q want prefix %q", tc.name, got, tc.wantDisposition)
			}
			if !bytes.Equal(dlRec.Body.Bytes(), tc.body) {
				t.Fatalf("%s body mismatch", tc.name)
			}
		})
	}
}

func TestAttachmentConcurrentIdenticalUploadsGlobDirAndMetaPrune(t *testing.T) {
	dir := t.TempDir()
	// Include glob metacharacters in inbox path to verify ReadDir-based lookup.
	inbox := filepath.Join(t.TempDir(), "inbox-[v1]*")
	t.Setenv("MODEX_INBOX_DIR", inbox)
	t.Setenv("MODEX_MAX_UPLOAD_MB", "50")
	invalidateInboxSizeCache(inbox)

	g, _, err := load(dir)
	if err != nil {
		t.Fatal(err)
	}
	tok := random(32)
	devID := "dev-race-1"
	if err := g.persist([]device{{ID: devID, Name: "Phone", Digest: digest([]byte(tok)), Created: time.Now()}}); err != nil {
		t.Fatal(err)
	}
	g.updated = time.Now()
	g.cached = Overview{Connected: true, desktop: true, account: "acct-1"}
	grantVer := g.access(devID).version()

	payload := bytes.Repeat([]byte("concurrent-dedup-payload-"), 128)
	const workers = 12
	results := make([]Attachment, workers)
	errs := make([]error, workers)
	var wg sync.WaitGroup
	start := make(chan struct{})
	for i := 0; i < workers; i++ {
		wg.Add(1)
		go func(idx int) {
			defer wg.Done()
			<-start
			req := newLANMobileReq(http.MethodPost, "/v1/attachments", payload, tok, grantVer)
			req.Header.Set("X-File-Name", url.PathEscape("copy-"+string(rune('a'+idx))+".txt"))
			rec := httptest.NewRecorder()
			g.mobile(rec, req)
			if rec.Code != http.StatusOK {
				errs[idx] = os.ErrInvalid
				return
			}
			errs[idx] = json.Unmarshal(rec.Body.Bytes(), &results[idx])
		}(i)
	}
	close(start)
	wg.Wait()

	for i, e := range errs {
		if e != nil {
			t.Fatalf("worker %d failed: %v", i, e)
		}
		if results[i].ID != results[0].ID || results[i].Path != results[0].Path {
			t.Fatalf("worker %d diverged: got %+v, want %+v", i, results[i], results[0])
		}
	}
	// Quota accounting must count payload exactly once, not 12x.
	if got := inboxSize(inbox); got != int64(len(payload)) {
		t.Fatalf("tracked inboxSize=%d, want %d (single dedup copy)", got, len(payload))
	}
	// Only one file should exist in the month directory.
	monthEntries, err := os.ReadDir(filepath.Dir(results[0].Path))
	if err != nil || len(monthEntries) != 1 {
		t.Fatalf("expected 1 file in month dir, got %d (err=%v)", len(monthEntries), err)
	}

	// Externally deleting the file and running CleanupAttachmentInbox must prune stale metadata.
	if err := os.Remove(results[0].Path); err != nil {
		t.Fatal(err)
	}
	CleanupAttachmentInbox(inbox, 30*24*time.Hour)
	if attachmentOwnedByDeviceInInbox(inbox, results[0].ID, devID) {
		t.Fatalf("expected stale metadata for externally removed file %s to be pruned", results[0].ID)
	}
}

func TestCustomRelayMaxUploadMBPolicy(t *testing.T) {
	t.Setenv("MODEX_MAX_UPLOAD_MB", "")
	t.Setenv("MODEX_RELAY_DISABLE", "")
	t.Setenv("MODEX_RELAY_DISPATCHER", "")
	t.Setenv("MODEX_CUSTOM_RELAY_MAX_MB", "200")

	// Official default dispatcher ignores MODEX_CUSTOM_RELAY_MAX_MB.
	if got := EffectiveRelayMaxUploadMB(); got != defaultRelayMaxUploadMB {
		t.Fatalf("official default EffectiveRelayMaxUploadMB() = %d, want %d", got, defaultRelayMaxUploadMB)
	}

	// Explicit official dispatcher URL also ignores MODEX_CUSTOM_RELAY_MAX_MB.
	t.Setenv("MODEX_RELAY_DISPATCHER", "https://dispatcher.modex.page")
	if got := EffectiveRelayMaxUploadMB(); got != defaultRelayMaxUploadMB {
		t.Fatalf("explicit official dispatcher EffectiveRelayMaxUploadMB() = %d, want %d", got, defaultRelayMaxUploadMB)
	}

	// Self-hosted dispatcher unlocks MODEX_CUSTOM_RELAY_MAX_MB (clamped to [10, 256]).
	t.Setenv("MODEX_RELAY_DISPATCHER", "https://dispatcher.myrelay.example.com")
	if got := EffectiveRelayMaxUploadMB(); got != 200 {
		t.Fatalf("self-hosted EffectiveRelayMaxUploadMB() = %d, want 200", got)
	}

	// Request arriving over custom host gets 200 MiB, while official host stays 64 MiB.
	customReq := httptest.NewRequest(http.MethodPost, "https://r-1234abcd.myrelay.example.com/v1/attachments", nil)
	customReq = customReq.WithContext(e2ee.WithRelayTransport(customReq.Context()))
	if lim, capped := maxUploadBytesForRequest(customReq); lim != 200*1024*1024 || capped {
		t.Fatalf("custom relay (direct=200, relay=200) = (%d, %v), want (200MiB, false)", lim, capped)
	}

	t.Setenv("MODEX_MAX_UPLOAD_MB", "300")
	if lim, capped := maxUploadBytesForRequest(customReq); lim != 200*1024*1024 || !capped {
		t.Fatalf("custom relay (direct=300, relay=200) = (%d, %v), want (200MiB, true)", lim, capped)
	}

	officialReq := httptest.NewRequest(http.MethodPost, "https://r-1234abcd.hk1.modex.page/v1/attachments", nil)
	officialReq = officialReq.WithContext(e2ee.WithRelayTransport(officialReq.Context()))
	if lim, capped := maxUploadBytesForRequest(officialReq); lim != 64*1024*1024 || !capped {
		t.Fatalf("official relay host must stay capped at 64MiB, got (%d, %v)", lim, capped)
	}

	// Clamping bounds.
	t.Setenv("MODEX_CUSTOM_RELAY_MAX_MB", "999")
	if got := EffectiveRelayMaxUploadMB(); got != maxCustomRelayMaxUploadMB {
		t.Fatalf("upper clamp = %d, want %d", got, maxCustomRelayMaxUploadMB)
	}
	t.Setenv("MODEX_CUSTOM_RELAY_MAX_MB", "4")
	if got := EffectiveRelayMaxUploadMB(); got != minCustomRelayMaxUploadMB {
		t.Fatalf("lower clamp = %d, want %d", got, minCustomRelayMaxUploadMB)
	}
}
