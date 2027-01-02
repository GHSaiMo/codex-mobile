// Adapted from Multigravity's internal/proxy/attachments.go. See ../../../ios/Multigravity-LICENSE.txt.
package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log"
	"mime"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"
	"unicode/utf8"

	"codex-mobile/host/internal/e2ee"
)

const (
	defaultMaxUploadMB        = 200
	minConfigurableUploadMB   = 10
	maxConfigurableUploadMB   = 4096
	defaultRelayMaxUploadMB   = 64
	minCustomRelayMaxUploadMB = 10
	maxCustomRelayMaxUploadMB = 256
	defaultInboxQuotaMB     = 4096
	defaultInboxTTLDays     = 30
	defaultOrphanGraceTTL   = 24 * time.Hour
	attachmentMetaFilename  = ".attachment_meta.json"
	maxAttachmentsPerMsg    = 24
	maxAttachmentsTotal     = 100 * 1024 * 1024
	maxMediaAttachmentsSum  = 400 * 1024 * 1024
	maxAttachmentNameLen    = 120
	attachmentIDLen         = 16
	headerModexError        = "X-Modex-Error"
	headerModexLang         = "X-Modex-Lang"
)

var attachmentIDPattern = regexp.MustCompile(`^[0-9a-f]{16}$`)

var attachmentExts = buildAttachmentExts()

func buildAttachmentExts() map[string]string {
	m := map[string]string{}
	add := func(kind string, exts ...string) {
		for _, e := range exts {
			m[e] = kind
		}
	}
	add("document", "doc", "docx", "dot", "dotx", "rtf", "odt", "pages", "pdf", "md", "markdown", "txt", "log", "epub")
	add("spreadsheet", "xls", "xlsx", "xlsm", "csv", "tsv", "ods", "numbers")
	add("presentation", "ppt", "pptx", "pps", "ppsx", "odp", "key")
	add("audio", "mp3", "m4a", "wav", "aac", "flac", "ogg", "oga", "opus", "aif", "aiff", "wma", "amr", "caf")
	add("video", "mp4", "mov", "mkv", "webm", "avi", "flv", "wmv", "m4v", "3gp")
	add("design", "psd", "ai", "fig", "sketch", "xd", "blend")
	add("program", "exe", "dll", "dylib", "so", "bin", "apk", "deb", "rpm", "msi", "app", "dmg")
	add("archive", "zip", "tar", "gz", "tgz", "7z", "rar")
	add("image", "png", "jpg", "jpeg", "webp", "gif", "heic", "heif", "avif", "bmp", "tif", "tiff", "svg")
	add("code",
		"py", "js", "mjs", "cjs", "ts", "tsx", "jsx", "go", "rs", "java", "kt", "kts", "swift", "m", "mm",
		"c", "cc", "cpp", "cxx", "h", "hpp", "cs", "rb", "php", "lua", "dart", "scala", "r", "rmd", "rmarkdown", "pl",
		"sh", "bash", "zsh", "bat", "ps1", "sql", "vue", "svelte", "gradle", "proto",
		"json", "jsonl", "yaml", "yml", "toml", "ini", "cfg", "conf", "xml", "html", "htm", "css", "scss",
		"less", "ipynb", "dockerfile", "makefile")
	return m
}

var extraAttachmentMimeTypes = map[string]string{
	".pdf":       "application/pdf",
	".zip":       "application/zip",
	".png":       "image/png",
	".jpg":       "image/jpeg",
	".jpeg":      "image/jpeg",
	".webp":      "image/webp",
	".gif":       "image/gif",
	".heic":      "image/heic",
	".heif":      "image/heif",
	".avif":      "image/avif",
	".bmp":       "image/bmp",
	".tif":       "image/tiff",
	".tiff":      "image/tiff",
	".amr":       "audio/amr",
	".aac":       "audio/aac",
	".aif":       "audio/aiff",
	".aiff":      "audio/aiff",
	".ogg":       "audio/ogg",
	".oga":       "audio/ogg",
	".opus":      "audio/opus",
	".flac":      "audio/flac",
	".caf":       "audio/x-caf",
	".wma":       "audio/x-ms-wma",
	".m4a":       "audio/mp4",
	".mp3":       "audio/mpeg",
	".wav":       "audio/wav",
	".weba":      "audio/webm",
	".mp4":       "video/mp4",
	".webm":      "video/webm",
	".mov":       "video/quicktime",
	".m4v":       "video/x-m4v",
	".mkv":       "video/x-matroska",
	".avi":       "video/x-msvideo",
	".flv":       "video/x-flv",
	".wmv":       "video/x-ms-wmv",
	".mpeg":      "video/mpeg",
	".mpg":       "video/mpeg",
	".3gp":       "video/3gpp",
	".md":        "text/markdown; charset=utf-8",
	".markdown":  "text/markdown; charset=utf-8",
	".txt":       "text/plain; charset=utf-8",
	".log":       "text/plain; charset=utf-8",
	".json":      "application/json; charset=utf-8",
	".yaml":      "text/yaml; charset=utf-8",
	".yml":       "text/yaml; charset=utf-8",
	".docx":      "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
	".xlsx":      "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
	".pptx":      "application/vnd.openxmlformats-officedocument.presentationml.presentation",
	".r":         "text/plain; charset=utf-8",
	".rmd":       "text/markdown; charset=utf-8",
	".rmarkdown": "text/markdown; charset=utf-8",
}

func attachmentKind(name string) string {
	ext := strings.ToLower(strings.TrimPrefix(filepath.Ext(name), "."))
	if ext == "" {
		ext = strings.ToLower(name)
	}
	if k, ok := attachmentExts[ext]; ok {
		return k
	}
	if ext != "" {
		return ext
	}
	return "file"
}

func attachmentMimeForName(name string) string {
	ext := strings.ToLower(filepath.Ext(name))
	if t, ok := extraAttachmentMimeTypes[ext]; ok {
		return t
	}
	if t := mime.TypeByExtension(ext); t != "" {
		return t
	}
	return "application/octet-stream"
}

func isActiveWebAttachment(name, mimeType string) bool {
	switch strings.ToLower(filepath.Ext(name)) {
	case ".html", ".htm", ".xhtml", ".svg", ".svgz", ".xml", ".xsl", ".xslt",
		".js", ".mjs", ".cjs", ".mhtml", ".mht", ".swf":
		return true
	}
	media := strings.ToLower(strings.TrimSpace(mimeType))
	if semi := strings.IndexByte(media, ';'); semi >= 0 {
		media = strings.TrimSpace(media[:semi])
	}
	switch media {
	case "text/html", "application/xhtml+xml", "image/svg+xml",
		"text/xml", "application/xml", "text/xsl", "application/xslt+xml",
		"text/javascript", "application/javascript", "application/x-javascript",
		"text/ecmascript", "application/ecmascript",
		"application/x-shockwave-flash", "multipart/related":
		return true
	}
	return false
}

func isLargeMediaKind(kind string) bool {
	return kind == "audio" || kind == "video"
}

func estimateAttachmentTokens(name string, size int64) int64 {
	if size <= 0 {
		return 0
	}
	ext := strings.ToLower(strings.TrimPrefix(filepath.Ext(name), "."))
	switch ext {
	case "pdf":
		est := size / 24
		if est < 250 {
			return 250
		}
		if est > 500_000 {
			return 500_000
		}
		return est
	case "docx", "doc", "pptx", "ppt", "xlsx", "xls", "xlsm", "odt", "rtf", "epub":
		est := size / 10
		if est < 150 {
			return 150
		}
		if est > 500_000 {
			return 500_000
		}
		return est
	case "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "avif":
		est := size / 1500
		if est < 258 {
			return 258
		}
		if est > 2048 {
			return 2048
		}
		return est
	case "mp3", "m4a", "wav", "aac", "ogg", "amr", "flac":
		est := size / 512
		if est < 64 {
			return 64
		}
		if est > 200_000 {
			return 200_000
		}
		return est
	case "mp4", "mov", "webm", "mkv":
		est := size / 1200
		if est < 256 {
			return 256
		}
		if est > 300_000 {
			return 300_000
		}
		return est
	case "zip", "tar", "gz", "tgz", "7z", "rar", "exe", "dmg", "apk", "bin":
		return 0
	default:
		est := size / 4
		if est < 1 {
			return 1
		}
		return est
	}
}

func sanitizeAttachmentName(raw string) string {
	name := strings.ReplaceAll(raw, "\\", "/")
	if i := strings.LastIndex(name, "/"); i >= 0 {
		name = name[i+1:]
	}
	name = strings.Map(func(r rune) rune {
		if unicode.IsControl(r) || r == 0x7f || r == '\u202e' {
			return -1
		}
		switch r {
		case ':', '*', '?', '"', '<', '>', '|':
			return -1
		}
		return r
	}, name)
	name = strings.TrimSpace(strings.Trim(strings.TrimSpace(name), "."))
	if name == "" {
		return "file"
	}
	if len(name) > maxAttachmentNameLen {
		ext := filepath.Ext(name)
		if len(ext) > 16 {
			ext = ""
		}
		stem := name[:maxAttachmentNameLen-len(ext)]
		for !utf8.ValidString(stem) && len(stem) > 0 {
			stem = stem[:len(stem)-1]
		}
		stem = strings.TrimRight(stem, ". ")
		if ext == "" {
			name = stem
		} else {
			name = stem + ext
		}
		name = strings.TrimSpace(strings.Trim(strings.TrimSpace(name), "."))
		if name == "" {
			return "file"
		}
	}
	return name
}

func envIntOrDefault(key string, def int) int {
	if v := strings.TrimSpace(os.Getenv(key)); v != "" {
		if n, err := strconv.Atoi(v); err == nil && n > 0 {
			return n
		}
	}
	return def
}

// EffectiveMaxUploadMB returns the active direct LAN upload ceiling in MiB.
func EffectiveMaxUploadMB() int {
	raw := envIntOrDefault("MODEX_MAX_UPLOAD_MB", defaultMaxUploadMB)
	if raw < minConfigurableUploadMB {
		return minConfigurableUploadMB
	}
	if raw > maxConfigurableUploadMB {
		return maxConfigurableUploadMB
	}
	return raw
}

func extractModexRelayHostname(hostOrURL string) string {
	s := strings.TrimSpace(hostOrURL)
	if s == "" {
		return ""
	}
	if !strings.Contains(s, "://") {
		s = "https://" + s
	}
	u, err := url.Parse(s)
	if err != nil {
		return ""
	}
	return strings.ToLower(strings.TrimSuffix(strings.TrimSpace(u.Hostname()), "."))
}

// isOfficialModexRelayHost reports whether hostOrURL belongs to the official managed
// Modex relay pool (*.modex.page). Official relay hosts are unconditionally capped at 64 MiB.
func isOfficialModexRelayHost(hostOrURL string) bool {
	host := extractModexRelayHostname(hostOrURL)
	if host == "" {
		return false
	}
	return host == "modex.page" || strings.HasSuffix(host, ".modex.page")
}

// isSelfHostedRelayConfigured reports whether the gateway points MODEX_RELAY_DISPATCHER
// at a user-owned non-official relay dispatcher.
func isSelfHostedRelayConfigured() bool {
	if strings.EqualFold(strings.TrimSpace(os.Getenv("MODEX_RELAY_DISABLE")), "1") ||
		strings.EqualFold(strings.TrimSpace(os.Getenv("MODEX_RELAY_DISABLE")), "true") {
		return false
	}
	dispatcher := strings.TrimSpace(os.Getenv("MODEX_RELAY_DISPATCHER"))
	if dispatcher == "" {
		return false
	}
	return !isOfficialModexRelayHost(dispatcher)
}

func rawCustomRelayMaxUploadMB() int {
	raw := strings.TrimSpace(os.Getenv("MODEX_CUSTOM_RELAY_MAX_MB"))
	if raw == "" {
		return 0
	}
	v, err := strconv.Atoi(raw)
	if err != nil || v <= 0 {
		return 0
	}
	if v < minCustomRelayMaxUploadMB {
		return minCustomRelayMaxUploadMB
	}
	if v > maxCustomRelayMaxUploadMB {
		return maxCustomRelayMaxUploadMB
	}
	return v
}

// EffectiveRelayMaxUploadMB returns the active per-file relay limit in MiB.
// Official shared relays always stay hard-capped at 64 MiB; self-hosted relays honor
// MODEX_CUSTOM_RELAY_MAX_MB in [10, 256] (defaulting to 64 MiB when unset).
func EffectiveRelayMaxUploadMB() int {
	if !isSelfHostedRelayConfigured() {
		return defaultRelayMaxUploadMB
	}
	if custom := rawCustomRelayMaxUploadMB(); custom > 0 {
		return custom
	}
	return defaultRelayMaxUploadMB
}

// EffectiveRelayMaxUploadMBForHost returns the active per-file relay limit in MiB for a specific
// host or relay URL. Official *.modex.page hosts are always clamped to 64 MiB.
func EffectiveRelayMaxUploadMBForHost(hostOrURL string) int {
	if strings.TrimSpace(hostOrURL) != "" && isOfficialModexRelayHost(hostOrURL) {
		return defaultRelayMaxUploadMB
	}
	return EffectiveRelayMaxUploadMB()
}

// AttachmentInboxDir returns the host inbox directory where mobile-uploaded attachments live.
// It deliberately sits outside ~/.codex-mobile so Codex can read uploaded files directly.
func AttachmentInboxDir() (string, error) {
	if d := strings.TrimSpace(os.Getenv("MODEX_INBOX_DIR")); d != "" {
		return filepath.Clean(d), nil
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(home, "Modex", "Inbox"), nil
}

// Attachment describes an uploaded file in ~/Modex/Inbox/<yyyy-MM>/<id16>-<name>.
type Attachment struct {
	ID              string `json:"id"`
	Path            string `json:"path"`
	Name            string `json:"name"`
	Size            int64  `json:"size"`
	Mime            string `json:"mime"`
	SHA256          string `json:"sha256"`
	Kind            string `json:"kind"`
	EstimatedTokens int64  `json:"estimatedTokens,omitempty"`
	Line            string `json:"line"`
}

func attachmentFromPath(path string) (Attachment, bool) {
	base := filepath.Base(path)
	if len(base) <= attachmentIDLen+1 || base[attachmentIDLen] != '-' {
		return Attachment{}, false
	}
	id := base[:attachmentIDLen]
	if !attachmentIDPattern.MatchString(id) {
		return Attachment{}, false
	}
	st, err := os.Lstat(path)
	if err != nil || !st.Mode().IsRegular() {
		return Attachment{}, false
	}
	name := base[attachmentIDLen+1:]
	att := Attachment{
		ID:              id,
		Path:            path,
		Name:            name,
		Size:            st.Size(),
		Mime:            attachmentMimeForName(name),
		Kind:            attachmentKind(name),
		EstimatedTokens: estimateAttachmentTokens(name, st.Size()),
	}
	att.Line = attachmentLine(att)
	return att, true
}

func humanFileSize(n int64) string {
	switch {
	case n >= 1<<20:
		return fmt.Sprintf("%.1f MB", float64(n)/(1<<20))
	case n >= 1<<10:
		return fmt.Sprintf("%.0f KB", float64(n)/(1<<10))
	}
	return fmt.Sprintf("%d B", n)
}

func attachmentLine(a Attachment) string {
	ext := strings.TrimPrefix(strings.ToLower(filepath.Ext(a.Name)), ".")
	if ext == "" {
		ext = a.Kind
	}
	return fmt.Sprintf("- %s (%s, %s)", a.Path, ext, humanFileSize(a.Size))
}

const attachmentHeaderCanonical = "📎 附件（已上传到本机，可直接读取）："

func attachmentHeaderForLang(lang string) string {
	low := strings.ToLower(strings.TrimSpace(lang))
	switch {
	case strings.HasPrefix(low, "zh-hant") || strings.HasPrefix(low, "zh-tw") || strings.HasPrefix(low, "zh-hk") || strings.HasPrefix(low, "zh-mo"):
		return "📎 附件（已上傳至本機，可直接讀取）："
	case strings.HasPrefix(low, "ja"):
		return "📎 添付ファイル（ローカルにアップロード済み・読み取り可能）："
	case strings.HasPrefix(low, "en"):
		return "📎 Attachments (uploaded locally, ready to read):"
	default:
		return attachmentHeaderCanonical
	}
}

func formatAttachmentBlockForLang(atts []Attachment, lang string) string {
	var b strings.Builder
	b.WriteString(attachmentHeaderForLang(lang))
	for _, a := range atts {
		b.WriteString("\n")
		b.WriteString(attachmentLine(a))
	}
	return b.String()
}

func appendAttachmentBlockToText(text string, atts []Attachment, lang string) string {
	if len(atts) == 0 {
		return text
	}
	block := formatAttachmentBlockForLang(atts, lang)
	if strings.TrimSpace(text) == "" {
		return block
	}
	return strings.TrimRight(text, "\n") + "\n\n" + block
}

func isRelayAttachmentRequest(r *http.Request) bool {
	if r == nil {
		return false
	}
	return e2ee.IsRelayTransport(r.Context()) || e2ee.IsE2EEDecrypted(r.Context())
}

func maxUploadBytesForRequest(r *http.Request) (maxBytes int64, relayCapped bool) {
	directCap := int64(EffectiveMaxUploadMB()) * 1024 * 1024
	if !isRelayAttachmentRequest(r) {
		return directCap, false
	}
	host := ""
	if r != nil {
		host = r.Host
	}
	relayCap := int64(EffectiveRelayMaxUploadMBForHost(host)) * 1024 * 1024
	if directCap > relayCap {
		return relayCap, true
	}
	return directCap, false
}

func tooLargeAttachmentMessage(limitBytes int64, relayCapped bool) string {
	limitMB := limitBytes / (1024 * 1024)
	if limitMB < 1 {
		limitMB = 1
	}
	if relayCapped {
		directMB := EffectiveMaxUploadMB()
		if directMB < int(limitMB) {
			directMB = int(limitMB)
		}
		return fmt.Sprintf("当前通过中继连接，单文件上限 %dMB（局域网直连最高支持 %dMB）", limitMB, directMB)
	}
	return fmt.Sprintf("文件超过 %dMB 上限", limitMB)
}

func writeAttachmentError(w http.ResponseWriter, status int, code, msg string) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	if strings.TrimSpace(code) != "" {
		w.Header().Set(headerModexError, code)
	}
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(map[string]string{"error": code, "message": msg})
}

func findAttachmentInInbox(inbox, id string) (Attachment, string, bool) {
	if !attachmentIDPattern.MatchString(id) || inbox == "" {
		return Attachment{}, "", false
	}
	resolvedInbox, err := filepath.EvalSymlinks(inbox)
	if err != nil {
		return Attachment{}, "", false
	}
	topEntries, err := os.ReadDir(resolvedInbox)
	if err != nil {
		return Attachment{}, "", false
	}
	prefix := id + "-"
	for _, top := range topEntries {
		if !top.IsDir() || top.Name() == ".tmp" {
			continue
		}
		subDir := filepath.Join(resolvedInbox, top.Name())
		subInfo, err := os.Lstat(subDir)
		if err != nil || !subInfo.IsDir() || subInfo.Mode()&os.ModeSymlink != 0 {
			continue
		}
		files, err := os.ReadDir(subDir)
		if err != nil {
			continue
		}
		for _, f := range files {
			if !strings.HasPrefix(f.Name(), prefix) {
				continue
			}
			m := filepath.Join(subDir, f.Name())
			st, err := os.Lstat(m)
			if err != nil || !st.Mode().IsRegular() {
				continue
			}
			resolvedMatch, err := filepath.EvalSymlinks(m)
			if err != nil || !hostContains(resolvedInbox, resolvedMatch) {
				continue
			}
			rel, err := filepath.Rel(resolvedInbox, resolvedMatch)
			if err != nil || !filepath.IsLocal(rel) || rel == "." {
				continue
			}
			if a, ok := attachmentFromPath(resolvedMatch); ok {
				return a, filepath.ToSlash(rel), true
			}
		}
	}
	return Attachment{}, "", false
}

func openInboxRegularFile(inbox, relPath string) (*os.File, os.FileInfo, error) {
	resolvedInbox, err := filepath.EvalSymlinks(inbox)
	if err != nil {
		return nil, nil, err
	}
	root, err := os.OpenRoot(resolvedInbox)
	if err != nil {
		return nil, nil, err
	}
	defer root.Close()
	f, err := root.Open(filepath.FromSlash(relPath))
	if err != nil {
		return nil, nil, err
	}
	fi, err := f.Stat()
	if err != nil || !fi.Mode().IsRegular() {
		_ = f.Close()
		if err != nil {
			return nil, nil, err
		}
		return nil, nil, errors.New("not a regular file")
	}
	return f, fi, nil
}

// Inbox quota tracking & commit serialization
var (
	inboxCommitMu     sync.Mutex
	inboxQuotaMu      sync.Mutex
	trackedInboxDir   string
	trackedInboxBytes int64
	trackedInboxInit  bool
)

func inboxSizeScan(inbox string) int64 {
	var total int64
	_ = filepath.WalkDir(inbox, func(_ string, d fs.DirEntry, err error) error {
		if err != nil {
			return nil
		}
		if d.IsDir() {
			if d.Name() == ".tmp" {
				return filepath.SkipDir
			}
			return nil
		}
		if strings.HasPrefix(d.Name(), "upload-") && strings.HasSuffix(d.Name(), ".tmp") {
			return nil
		}
		if d.Name() == attachmentMetaFilename || d.Name() == attachmentMetaFilename+".tmp" || strings.HasPrefix(d.Name(), ".cm-") {
			return nil
		}
		if info, err := d.Info(); err == nil {
			total += info.Size()
		}
		return nil
	})
	return total
}

func inboxSize(inbox string) int64 {
	clean := filepath.Clean(inbox)
	inboxQuotaMu.Lock()
	defer inboxQuotaMu.Unlock()
	if !trackedInboxInit || trackedInboxDir != clean {
		trackedInboxDir = clean
		trackedInboxBytes = inboxSizeScan(clean)
		trackedInboxInit = true
	}
	return trackedInboxBytes
}

func commitInboxBytes(inbox string, delta, quota int64) bool {
	clean := filepath.Clean(inbox)
	inboxQuotaMu.Lock()
	defer inboxQuotaMu.Unlock()
	if !trackedInboxInit || trackedInboxDir != clean {
		trackedInboxDir = clean
		trackedInboxBytes = inboxSizeScan(clean)
		trackedInboxInit = true
	}
	if quota > 0 && delta > 0 && (trackedInboxBytes >= quota || trackedInboxBytes+delta > quota) {
		return false
	}
	trackedInboxBytes += delta
	if trackedInboxBytes < 0 {
		trackedInboxBytes = 0
	}
	return true
}

func invalidateInboxSizeCache(inbox string) {
	clean := filepath.Clean(inbox)
	inboxQuotaMu.Lock()
	if trackedInboxDir == clean {
		trackedInboxInit = false
	}
	inboxQuotaMu.Unlock()
}

// Attachment lifecycle metadata (.attachment_meta.json)
type attachmentLifecycleMeta struct {
	Sent       bool     `json:"sent,omitempty"`
	SentAt     int64    `json:"sentAt,omitempty"`
	OrphanedAt int64    `json:"orphanedAt,omitempty"`
	Devices    []string `json:"devices,omitempty"`
}

type attachmentMetaDiskSnapshot struct {
	Version int                                 `json:"version"`
	Items   map[string]*attachmentLifecycleMeta `json:"items"`
}

var (
	attachmentMetaMu    sync.Mutex
	attachmentMetaCache = make(map[string]map[string]*attachmentLifecycleMeta)
)

func loadAttachmentMetaLocked(inbox string) map[string]*attachmentLifecycleMeta {
	clean := filepath.Clean(inbox)
	if items, ok := attachmentMetaCache[clean]; ok {
		return items
	}
	items := make(map[string]*attachmentLifecycleMeta)
	p := filepath.Join(clean, attachmentMetaFilename)
	if raw, err := os.ReadFile(p); err == nil {
		var snap attachmentMetaDiskSnapshot
		if json.Unmarshal(raw, &snap) == nil && snap.Items != nil {
			for k, v := range snap.Items {
				id := strings.ToLower(strings.TrimSpace(k))
				if v != nil && attachmentIDPattern.MatchString(id) {
					items[id] = v
				}
			}
		}
	}
	attachmentMetaCache[clean] = items
	return items
}

func saveAttachmentMetaLocked(inbox string, items map[string]*attachmentLifecycleMeta) {
	clean := filepath.Clean(inbox)
	if err := os.MkdirAll(clean, 0o700); err != nil {
		return
	}
	raw, err := json.Marshal(attachmentMetaDiskSnapshot{Version: 1, Items: items})
	if err != nil {
		return
	}
	_ = save(filepath.Join(clean, attachmentMetaFilename), raw)
}

func recordAttachmentUploadedInInbox(inbox, id, deviceID string) {
	if inbox == "" || !attachmentIDPattern.MatchString(id) {
		return
	}
	attachmentMetaMu.Lock()
	defer attachmentMetaMu.Unlock()
	items := loadAttachmentMetaLocked(inbox)
	cur := items[id]
	dirty := false
	if cur == nil {
		cur = &attachmentLifecycleMeta{}
		items[id] = cur
		dirty = true
	}
	if cur.OrphanedAt != 0 {
		cur.OrphanedAt = 0
		dirty = true
	}
	if deviceID != "" {
		found := false
		for _, d := range cur.Devices {
			if d == deviceID {
				found = true
				break
			}
		}
		if !found {
			cur.Devices = append(cur.Devices, deviceID)
			dirty = true
		}
	}
	if dirty {
		saveAttachmentMetaLocked(inbox, items)
	}
}

func attachmentOwnedByDeviceInInbox(inbox, id, deviceID string) bool {
	if inbox == "" || deviceID == "" || !attachmentIDPattern.MatchString(id) {
		return false
	}
	attachmentMetaMu.Lock()
	defer attachmentMetaMu.Unlock()
	items := loadAttachmentMetaLocked(inbox)
	cur := items[id]
	if cur == nil {
		return false
	}
	for _, d := range cur.Devices {
		if d == deviceID {
			return true
		}
	}
	return false
}

func markAttachmentsSentInInbox(inbox string, ids []string) {
	if inbox == "" || len(ids) == 0 {
		return
	}
	now := time.Now().Unix()
	attachmentMetaMu.Lock()
	defer attachmentMetaMu.Unlock()
	items := loadAttachmentMetaLocked(inbox)
	dirty := false
	for _, rawID := range ids {
		id := strings.ToLower(strings.TrimSpace(rawID))
		if !attachmentIDPattern.MatchString(id) {
			continue
		}
		cur := items[id]
		if cur == nil {
			items[id] = &attachmentLifecycleMeta{Sent: true, SentAt: now}
			dirty = true
			continue
		}
		if !cur.Sent || cur.OrphanedAt != 0 {
			cur.Sent = true
			if cur.SentAt == 0 {
				cur.SentAt = now
			}
			cur.OrphanedAt = 0
			dirty = true
		}
	}
	if dirty {
		saveAttachmentMetaLocked(inbox, items)
	}
}

func resolveAttachmentRefsForDevice(ids []string, deviceID string, fullAccess bool) ([]Attachment, error) {
	if len(ids) == 0 {
		return nil, nil
	}
	if len(ids) > maxAttachmentsPerMsg {
		return nil, errInput
	}
	inbox, err := AttachmentInboxDir()
	if err != nil {
		return nil, err
	}
	var out []Attachment
	var total int64
	hasMedia := false
	seen := map[string]bool{}
	for _, rawID := range ids {
		id := strings.ToLower(strings.TrimSpace(rawID))
		if !attachmentIDPattern.MatchString(id) {
			return nil, errInput
		}
		if seen[id] {
			continue
		}
		seen[id] = true
		a, _, ok := findAttachmentInInbox(inbox, id)
		if !ok {
			return nil, errChanged
		}
		if !fullAccess && !attachmentOwnedByDeviceInInbox(inbox, id, deviceID) {
			return nil, errDenied
		}
		total += a.Size
		if isLargeMediaKind(a.Kind) {
			hasMedia = true
		}
		out = append(out, a)
	}
	singleLimit := int64(EffectiveMaxUploadMB()) * 1024 * 1024
	totalLimit := singleLimit * 2
	if totalLimit < maxAttachmentsTotal {
		totalLimit = maxAttachmentsTotal
	}
	if hasMedia && totalLimit < maxMediaAttachmentsSum {
		totalLimit = maxMediaAttachmentsSum
	}
	if total > totalLimit {
		return nil, errInput
	}
	sentIDs := make([]string, 0, len(out))
	for _, a := range out {
		sentIDs = append(sentIDs, a.ID)
	}
	markAttachmentsSentInInbox(inbox, sentIDs)
	return out, nil
}

// CleanupAttachmentInbox removes expired attachment files (30 days for sent, 24h for unsent orphans)
// and stale temp upload files.
func CleanupAttachmentInbox(inbox string, ttl time.Duration) int {
	if inbox == "" {
		return 0
	}
	now := time.Now()
	sentCutoff := now.Add(-ttl)
	orphanTTL := defaultOrphanGraceTTL
	if ttl < orphanTTL {
		orphanTTL = ttl
	}
	orphanCutoff := now.Add(-orphanTTL)
	tmpTTL := 6 * time.Hour
	if ttl < tmpTTL {
		tmpTTL = ttl
	}
	tmpCutoff := now.Add(-tmpTTL)
	tmpDir := filepath.Clean(filepath.Join(inbox, ".tmp"))

	attachmentMetaMu.Lock()
	metaItems := loadAttachmentMetaLocked(inbox)
	snapshot := make(map[string]attachmentLifecycleMeta, len(metaItems))
	for id, m := range metaItems {
		if m != nil {
			snapshot[id] = *m
		}
	}
	attachmentMetaMu.Unlock()

	removed := 0
	var removedIDs []string
	presentIDs := make(map[string]struct{}, len(snapshot))
	_ = filepath.WalkDir(inbox, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return nil
		}
		if d.IsDir() {
			if filepath.Clean(p) == tmpDir {
				return filepath.SkipDir
			}
			return nil
		}
		name := d.Name()
		if name == attachmentMetaFilename || name == attachmentMetaFilename+".tmp" || strings.HasPrefix(name, ".cm-") {
			return nil
		}
		var attID string
		if idPart, _, ok := strings.Cut(name, "-"); ok {
			low := strings.ToLower(idPart)
			if attachmentIDPattern.MatchString(low) {
				attID = low
			}
		}
		info, err := d.Info()
		if err != nil {
			return nil
		}
		expired := false
		if meta, ok := snapshot[attID]; ok {
			if meta.Sent {
				expired = info.ModTime().Before(sentCutoff)
			} else if meta.OrphanedAt > 0 {
				expired = time.Unix(meta.OrphanedAt, 0).Before(orphanCutoff)
			} else {
				expired = info.ModTime().Before(orphanCutoff)
			}
		} else {
			expired = info.ModTime().Before(sentCutoff)
		}
		if expired {
			if os.Remove(p) == nil {
				removed++
				if attID != "" {
					removedIDs = append(removedIDs, attID)
				}
				return nil
			}
		}
		if attID != "" {
			presentIDs[attID] = struct{}{}
		}
		return nil
	})

	if entries, err := os.ReadDir(tmpDir); err == nil {
		for _, e := range entries {
			full := filepath.Join(tmpDir, e.Name())
			if info, err := e.Info(); err == nil && info.ModTime().Before(tmpCutoff) {
				_ = os.RemoveAll(full)
			}
		}
	}

	if entries, err := os.ReadDir(inbox); err == nil {
		for _, e := range entries {
			if !e.IsDir() || e.Name() == ".tmp" {
				continue
			}
			dirPath := filepath.Join(inbox, e.Name())
			if sub, err := os.ReadDir(dirPath); err == nil && len(sub) == 0 {
				_ = os.Remove(dirPath)
			}
		}
	}

	if removed > 0 {
		invalidateInboxSizeCache(inbox)
	}
	var staleIDs []string
	for id := range snapshot {
		if _, alive := presentIDs[id]; !alive {
			staleIDs = append(staleIDs, id)
		}
	}
	if len(removedIDs) > 0 || len(staleIDs) > 0 {
		attachmentMetaMu.Lock()
		items := loadAttachmentMetaLocked(inbox)
		dirty := false
		for _, id := range removedIDs {
			if _, ok := items[id]; ok {
				delete(items, id)
				dirty = true
			}
		}
		for _, id := range staleIDs {
			if _, ok := items[id]; ok {
				delete(items, id)
				dirty = true
			}
		}
		if dirty {
			saveAttachmentMetaLocked(inbox, items)
		}
		attachmentMetaMu.Unlock()
	}
	return removed
}

func (g *gateway) watchAttachmentsInbox(ctx context.Context) {
	ttl := time.Duration(envIntOrDefault("MODEX_INBOX_TTL_DAYS", defaultInboxTTLDays)) * 24 * time.Hour
	runOnce := func() {
		if inbox, err := AttachmentInboxDir(); err == nil && inbox != "" {
			_ = CleanupAttachmentInbox(inbox, ttl)
		}
		_ = CleanupZipEntryCache(g.zipEntryCacheDir(), defaultZipCacheTTL, defaultZipCacheMaxBytes)
	}
	runOnce()
	ticker := time.NewTicker(6 * time.Hour)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			runOnce()
		}
	}
}

func (g *gateway) checkAttachmentGrant(w http.ResponseWriter, r *http.Request, device string) (access, bool) {
	a, err := g.resolveAccess(device)
	if err != nil {
		fail(w, err)
		return access{}, false
	}
	if version := r.Header.Get("X-Modex-Grant"); version != "" && version != a.version() {
		fail(w, errChanged)
		return access{}, false
	}
	if a.Scope == "" || a.Account == "" {
		fail(w, errDenied)
		return access{}, false
	}
	if !g.routeAllowsReq(r, device) {
		fail(w, errDenied)
		return access{}, false
	}
	return a, true
}

// handleAttachmentUpload implements POST /v1/attachments.
// Body is the raw file stream; X-File-Name carries the URL-encoded original filename.
func (g *gateway) handleAttachmentUpload(w http.ResponseWriter, r *http.Request, device string) {
	if r.Method != http.MethodPost {
		w.WriteHeader(http.StatusMethodNotAllowed)
		return
	}
	if _, ok := g.checkAttachmentGrant(w, r, device); !ok {
		return
	}

	// Override the 8s/25s server timeouts for large file streams on LAN.
	rc := http.NewResponseController(w)
	_ = rc.SetReadDeadline(time.Now().Add(5 * time.Minute))
	_ = rc.SetWriteDeadline(time.Now().Add(5 * time.Minute))

	relay := isRelayAttachmentRequest(r)
	rawName := r.Header.Get("X-File-Name")
	if unescaped, err := url.PathUnescape(rawName); err == nil {
		rawName = unescaped
	}
	name := sanitizeAttachmentName(rawName)
	kind := attachmentKind(name)

	maxBytes, relayCapped := maxUploadBytesForRequest(r)
	if r.ContentLength > maxBytes {
		writeAttachmentError(w, http.StatusRequestEntityTooLarge, "too_large",
			tooLargeAttachmentMessage(maxBytes, relayCapped))
		return
	}

	inbox, err := AttachmentInboxDir()
	if err != nil {
		writeAttachmentError(w, http.StatusInternalServerError, "inbox_unavailable", "电脑端收件箱不可用")
		return
	}
	tmpDir := filepath.Join(inbox, ".tmp")
	if err := os.MkdirAll(tmpDir, 0o700); err != nil {
		writeAttachmentError(w, http.StatusInternalServerError, "inbox_unavailable", "电脑端收件箱不可用")
		return
	}
	quota := int64(envIntOrDefault("MODEX_INBOX_QUOTA_MB", defaultInboxQuotaMB)) * 1024 * 1024
	if inboxSize(inbox) >= quota {
		writeAttachmentError(w, http.StatusInsufficientStorage, "quota_exceeded", "电脑端收件箱已满")
		return
	}

	tmp, err := os.CreateTemp(tmpDir, "upload-*.tmp")
	if err != nil {
		writeAttachmentError(w, http.StatusInternalServerError, "inbox_unavailable", "电脑端收件箱不可用")
		return
	}
	tmpPath := tmp.Name()
	committed := false
	defer func() {
		_ = tmp.Close()
		if !committed {
			_ = os.Remove(tmpPath)
		}
	}()
	_ = tmp.Chmod(0o600)

	hasher := sha256.New()
	body := http.MaxBytesReader(w, r.Body, maxBytes)
	n, err := io.Copy(io.MultiWriter(tmp, hasher), body)
	if err != nil {
		var tooLarge *http.MaxBytesError
		if errors.As(err, &tooLarge) {
			effectiveLimit := maxBytes
			if tooLarge.Limit > 0 && tooLarge.Limit < effectiveLimit {
				effectiveLimit = tooLarge.Limit
			}
			writeAttachmentError(w, http.StatusRequestEntityTooLarge, "too_large",
				tooLargeAttachmentMessage(effectiveLimit, relayCapped || relay))
			return
		}
		writeAttachmentError(w, http.StatusBadRequest, "read_failed", "上传中断")
		return
	}
	if n == 0 {
		writeAttachmentError(w, http.StatusBadRequest, "empty_file", "文件为空")
		return
	}
	if err := tmp.Close(); err != nil {
		writeAttachmentError(w, http.StatusInternalServerError, "write_failed", "附件保存失败")
		return
	}

	sum := hex.EncodeToString(hasher.Sum(nil))
	id := sum[:attachmentIDLen]

	inboxCommitMu.Lock()
	att, _, exists := findAttachmentInInbox(inbox, id)
	if !exists {
		if !commitInboxBytes(inbox, n, quota) {
			inboxCommitMu.Unlock()
			writeAttachmentError(w, http.StatusInsufficientStorage, "quota_exceeded", "电脑端收件箱已满")
			return
		}
		monthDir := filepath.Join(inbox, time.Now().Format("2006-01"))
		if err := os.MkdirAll(monthDir, 0o700); err != nil {
			commitInboxBytes(inbox, -n, 0)
			inboxCommitMu.Unlock()
			writeAttachmentError(w, http.StatusInternalServerError, "write_failed", "附件保存失败")
			return
		}
		finalPath := filepath.Join(monthDir, id+"-"+name)
		if err := os.Rename(tmpPath, finalPath); err != nil {
			commitInboxBytes(inbox, -n, 0)
			inboxCommitMu.Unlock()
			writeAttachmentError(w, http.StatusInternalServerError, "write_failed", "附件保存失败")
			return
		}
		committed = true
		finalPath = canonicalIfPresent(finalPath)
		att = Attachment{
			ID:              id,
			Path:            finalPath,
			Name:            name,
			Size:            n,
			Mime:            attachmentMimeForName(name),
			Kind:            kind,
			EstimatedTokens: estimateAttachmentTokens(name, n),
		}
	} else {
		now := time.Now()
		_ = os.Chtimes(att.Path, now, now)
	}
	inboxCommitMu.Unlock()
	att.SHA256 = sum
	att.Line = attachmentLine(att)
	recordAttachmentUploadedInInbox(inbox, id, device)
	g.stamp(device, r)
	log.Printf("attachments: stored id=%s name=%s size=%d relay=%t dedup=%t", id, att.Name, att.Size, relay, exists)
	jsonOut(w, att)
}

// handleAttachmentRoute handles:
//   - GET /v1/attachments/{id}
//   - GET /v1/attachments/{id}/wechat-archive
//   - GET /v1/attachments/{id}/wechat-archive/entry?entry=<path>
func (g *gateway) handleAttachmentRoute(w http.ResponseWriter, r *http.Request, device string) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		w.WriteHeader(http.StatusMethodNotAllowed)
		return
	}
	a, ok := g.checkAttachmentGrant(w, r, device)
	if !ok {
		return
	}

	rest := strings.TrimPrefix(r.URL.Path, "/v1/attachments/")
	parts := strings.Split(rest, "/")
	if len(parts) == 0 || !attachmentIDPattern.MatchString(parts[0]) {
		http.NotFound(w, r)
		return
	}
	id := parts[0]
	inbox, err := AttachmentInboxDir()
	if err != nil {
		writeAttachmentError(w, http.StatusInternalServerError, "inbox_unavailable", "电脑端收件箱不可用")
		return
	}
	if a.Scope != "*" && !attachmentOwnedByDeviceInInbox(inbox, id, device) {
		fail(w, errDenied)
		return
	}
	att, relPath, exists := findAttachmentInInbox(inbox, id)
	if !exists {
		writeAttachmentError(w, http.StatusNotFound, "not_found", "附件不存在或已过期")
		return
	}

	g.stamp(device, r)

	switch {
	case len(parts) == 1:
		rc := http.NewResponseController(w)
		_ = rc.SetWriteDeadline(time.Now().Add(5 * time.Minute))
		f, fi, err := openInboxRegularFile(inbox, relPath)
		if err != nil {
			writeAttachmentError(w, http.StatusNotFound, "not_found", "附件不存在或已过期")
			return
		}
		defer f.Close()
		w.Header().Set("Content-Security-Policy", "sandbox; default-src 'none'")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		encoded := url.PathEscape(att.Name)
		if isActiveWebAttachment(att.Name, att.Mime) {
			w.Header().Set("Content-Type", "application/octet-stream")
			w.Header().Set("Content-Disposition", fmt.Sprintf("attachment; filename*=UTF-8''%s", encoded))
		} else {
			w.Header().Set("Content-Type", att.Mime)
			w.Header().Set("Content-Disposition", fmt.Sprintf("inline; filename*=UTF-8''%s", encoded))
		}
		http.ServeContent(w, r, att.Name, fi.ModTime(), f)

	case len(parts) == 2 && parts[1] == "wechat-archive":
		if r.Method != http.MethodGet {
			w.WriteHeader(http.StatusMethodNotAllowed)
			return
		}
		archive, err := parseWeChatZipInInbox(inbox, relPath, att.Name)
		if err != nil {
			writeAttachmentError(w, http.StatusBadRequest, "invalid_archive", err.Error())
			return
		}
		jsonOutReq(w, r, archive)

	case len(parts) == 3 && parts[1] == "wechat-archive" && parts[2] == "entry":
		entryPath := strings.TrimSpace(r.URL.Query().Get("entry"))
		if entryPath == "" {
			writeAttachmentError(w, http.StatusBadRequest, "missing_entry", "缺少压缩包内文件路径")
			return
		}
		rc := http.NewResponseController(w)
		_ = rc.SetWriteDeadline(time.Now().Add(3 * time.Minute))
		g.serveWeChatZipEntry(w, r, inbox, relPath, entryPath)

	default:
		http.NotFound(w, r)
	}
}
