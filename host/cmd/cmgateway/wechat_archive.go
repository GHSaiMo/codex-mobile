// Adapted from Multigravity's internal/proxy/wechat_archive.go. See ../../../ios/Multigravity-LICENSE.txt.
package main

import (
	"archive/zip"
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"hash/fnv"
	"io"
	"mime"
	"net/http"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"
)

const (
	maxWeChatArchiveTextBytes          = 16 * 1024 * 1024
	maxWeChatZipEntryMemBytes          = 16 * 1024 * 1024
	maxWeChatZipEntryReadBytes         = 64 * 1024 * 1024
	maxWeChatZipEntries                = 10000
	maxWeChatZipTotalUncompressedBytes = uint64(2 * 1024 * 1024 * 1024)
	defaultZipCacheTTL                 = 6 * time.Hour
	defaultZipCacheMaxBytes            = 256 * 1024 * 1024
)

// WeChatChatArchive is the structured representation of a WeChat exported chat ZIP.
type WeChatChatArchive struct {
	IsWeChatArchive bool                `json:"is_wechat_archive"`
	Title           string              `json:"title"`
	DateRange       string              `json:"date_range"`
	IsMultiDay      bool                `json:"is_multi_day"`
	FileName        string              `json:"file_name"`
	MessageCount    int                 `json:"message_count"`
	RawText         string              `json:"raw_text,omitempty"`
	Messages        []WeChatChatMessage `json:"messages"`
	Entries         []WeChatZipFileInfo `json:"entries,omitempty"`
}

// WeChatZipFileInfo describes a file inside a ZIP archive (also used for generic ZIP listing).
type WeChatZipFileInfo struct {
	Path string `json:"path"`
	Name string `json:"name"`
	Size uint64 `json:"size"`
}

// WeChatChatMessage represents a single parsed chat message in a WeChat archive.
type WeChatChatMessage struct {
	ID            int    `json:"id"`
	Sender        string `json:"sender"`
	SenderInitial string `json:"sender_initial"`
	ColorIndex    int    `json:"color_index"`
	Timestamp     string `json:"timestamp"`
	DisplayTime   string `json:"display_time"`
	Kind          string `json:"kind"` // text, image, video, file, sticker, voice, missing_image, missing_video, missing_file, link
	Text          string `json:"text"`
	MediaEntry    string `json:"media_entry,omitempty"`
	MediaName     string `json:"media_name,omitempty"`
	MediaSize     uint64 `json:"media_size,omitempty"`
	DurationLabel string `json:"duration_label,omitempty"`
}

var (
	weChatTimestampRe = regexp.MustCompile(`^(\d{4})年(\d{1,2})月(\d{1,2})日\s+(\d{1,2}):(\d{2})(?::(\d{2}))?$`)
	weChatTagRe       = regexp.MustCompile(`^\[(图片|视频|文件|动画表情|语音|链接|聊天记录)\](?:\s*(.*))?$`)
	safeZipExtRe      = regexp.MustCompile(`^\.[a-z0-9]{1,10}$`)
)

func normalizeZipEntryPath(name string) string {
	clean := strings.ReplaceAll(name, "\\", "/")
	clean = strings.TrimPrefix(clean, "./")
	clean = path.Clean(clean)
	clean = strings.TrimLeft(clean, "/")
	if clean == "" || clean == "." || clean == ".." || strings.HasPrefix(clean, "../") {
		return ""
	}
	return clean
}

func weChatSenderInitial(sender string) string {
	s := strings.TrimSpace(sender)
	if s == "" {
		return "?"
	}
	for _, r := range s {
		if r == '.' || r == '-' || r == '_' {
			continue
		}
		return strings.ToUpper(string(r))
	}
	r, _ := utf8.DecodeRuneInString(s)
	if r == utf8.RuneError {
		return "?"
	}
	return strings.ToUpper(string(r))
}

func weChatSenderColorIndex(sender string) int {
	h := fnv.New32a()
	_, _ = h.Write([]byte(strings.TrimSpace(sender)))
	return int(h.Sum32() % 8)
}

func parseWeChatTime(line string) (time.Time, bool) {
	m := weChatTimestampRe.FindStringSubmatch(strings.TrimSpace(line))
	if m == nil {
		return time.Time{}, false
	}
	year, _ := strconv.Atoi(m[1])
	month, _ := strconv.Atoi(m[2])
	day, _ := strconv.Atoi(m[3])
	hour, _ := strconv.Atoi(m[4])
	minute, _ := strconv.Atoi(m[5])
	sec := 0
	if m[6] != "" {
		sec, _ = strconv.Atoi(m[6])
	}
	if month < 1 || month > 12 || day < 1 || day > 31 || hour > 23 || minute > 59 || sec > 59 {
		return time.Time{}, false
	}
	return time.Date(year, time.Month(month), day, hour, minute, sec, 0, time.Local), true
}

func isWeChatSenderLine(line string) (string, bool) {
	trimmed := strings.TrimLeft(line, " \t\u00a0")
	if !strings.HasPrefix(trimmed, "·") {
		return "", false
	}
	sender := strings.TrimSpace(strings.TrimPrefix(trimmed, "·"))
	if sender == "" || sender == "[聊天记录]" {
		return "", false
	}
	return sender, true
}

func stripWeChatIndent(line string) string {
	if strings.HasPrefix(line, "    ") {
		return line[4:]
	}
	if strings.HasPrefix(line, "\t") {
		return line[1:]
	}
	return strings.TrimLeft(line, " ")
}

type zipEntryLookup struct {
	byPath map[string]*zip.File
	byBase map[string]*zip.File
	list   []WeChatZipFileInfo
}

func buildZipEntryLookup(files []*zip.File) zipEntryLookup {
	lookup := zipEntryLookup{
		byPath: make(map[string]*zip.File, len(files)),
		byBase: make(map[string]*zip.File, len(files)),
	}
	for _, f := range files {
		if f.FileInfo().IsDir() {
			continue
		}
		norm := normalizeZipEntryPath(f.Name)
		if norm == "" {
			continue
		}
		lookup.byPath[norm] = f
		base := path.Base(norm)
		if _, exists := lookup.byBase[base]; !exists {
			lookup.byBase[base] = f
		}
		lookup.byBase[strings.ToLower(base)] = f
		lookup.list = append(lookup.list, WeChatZipFileInfo{
			Path: norm,
			Name: base,
			Size: f.UncompressedSize64,
		})
	}
	return lookup
}

func (l zipEntryLookup) findMedia(ref string) (*zip.File, string) {
	clean := normalizeZipEntryPath(strings.TrimSpace(ref))
	if clean == "" {
		return nil, ""
	}
	if f, ok := l.byPath[clean]; ok {
		return f, normalizeZipEntryPath(f.Name)
	}
	base := path.Base(clean)
	if f, ok := l.byBase[base]; ok {
		return f, normalizeZipEntryPath(f.Name)
	}
	if f, ok := l.byBase[strings.ToLower(base)]; ok {
		return f, normalizeZipEntryPath(f.Name)
	}
	return nil, ""
}

func parseWeChatChatLog(rawText string, lookup zipEntryLookup, zipFileName string) (*WeChatChatArchive, error) {
	cleaned := strings.TrimPrefix(rawText, "\ufeff")
	cleaned = strings.ReplaceAll(cleaned, "\r\n", "\n")
	cleaned = strings.ReplaceAll(cleaned, "\r", "\n")
	lines := strings.Split(cleaned, "\n")

	hasBanner := false
	startIdx := 0
	for i, line := range lines {
		t := strings.TrimSpace(line)
		if t == "" {
			continue
		}
		if t == "·[聊天记录]" || t == "[聊天记录]" {
			hasBanner = true
			startIdx = i + 1
		} else {
			startIdx = i
		}
		break
	}

	type rawMsg struct {
		sender string
		ts     time.Time
		lines  []string
	}
	var parsed []rawMsg
	var current *rawMsg

	for i := startIdx; i < len(lines); i++ {
		if i+1 < len(lines) {
			if sender, ok := isWeChatSenderLine(lines[i]); ok {
				if ts, okTS := parseWeChatTime(lines[i+1]); okTS {
					if current != nil {
						parsed = append(parsed, *current)
					}
					current = &rawMsg{sender: sender, ts: ts}
					i++
					continue
				}
			}
		}
		if current != nil {
			current.lines = append(current.lines, stripWeChatIndent(lines[i]))
		}
	}
	if current != nil {
		parsed = append(parsed, *current)
	}

	if !hasBanner && len(parsed) == 0 {
		return &WeChatChatArchive{
			IsWeChatArchive: false,
			Title:           zipFileName,
			FileName:        zipFileName,
			Messages:        []WeChatChatMessage{},
			Entries:         lookup.list,
		}, nil
	}

	var minTime, maxTime time.Time
	for idx, m := range parsed {
		if idx == 0 || m.ts.Before(minTime) {
			minTime = m.ts
		}
		if idx == 0 || m.ts.After(maxTime) {
			maxTime = m.ts
		}
	}

	isMultiDay := false
	isCrossYear := false
	dateRange := ""
	if len(parsed) > 0 {
		minY, minM, minD := minTime.Date()
		maxY, maxM, maxD := maxTime.Date()
		isMultiDay = minY != maxY || minM != maxM || minD != maxD
		isCrossYear = minY != maxY
		if isMultiDay {
			dateRange = fmt.Sprintf("%d年%d月%d日 至 %d年%d月%d日", minY, int(minM), minD, maxY, int(maxM), maxD)
		} else {
			dateRange = fmt.Sprintf("%d年%d月%d日", minY, int(minM), minD)
		}
	}

	messages := make([]WeChatChatMessage, 0, len(parsed))
	for idx, m := range parsed {
		bodyLines := m.lines
		for len(bodyLines) > 0 && strings.TrimSpace(bodyLines[0]) == "" {
			bodyLines = bodyLines[1:]
		}
		for len(bodyLines) > 0 && strings.TrimSpace(bodyLines[len(bodyLines)-1]) == "" {
			bodyLines = bodyLines[:len(bodyLines)-1]
		}
		body := strings.ReplaceAll(strings.Join(bodyLines, "\n"), "\u2005", " ")
		trimmedBody := strings.TrimSpace(body)

		displayTime := m.ts.Format("15:04")
		if isCrossYear {
			displayTime = fmt.Sprintf("%d年%d月%d日 %s", m.ts.Year(), int(m.ts.Month()), m.ts.Day(), m.ts.Format("15:04"))
		} else if isMultiDay {
			displayTime = fmt.Sprintf("%d月%d日 %s", int(m.ts.Month()), m.ts.Day(), m.ts.Format("15:04"))
		}

		msg := WeChatChatMessage{
			ID:            idx + 1,
			Sender:        m.sender,
			SenderInitial: weChatSenderInitial(m.sender),
			ColorIndex:    weChatSenderColorIndex(m.sender),
			Timestamp:     m.ts.Format("2006-01-02 15:04"),
			DisplayTime:   displayTime,
			Kind:          "text",
			Text:          trimmedBody,
		}

		if tagMatch := weChatTagRe.FindStringSubmatch(trimmedBody); tagMatch != nil {
			tagType := tagMatch[1]
			arg := strings.TrimSpace(tagMatch[2])
			switch tagType {
			case "图片":
				if arg != "" {
					if f, norm := lookup.findMedia(arg); f != nil {
						msg.Kind = "image"
						msg.MediaEntry = norm
						msg.MediaName = path.Base(norm)
						msg.MediaSize = f.UncompressedSize64
						msg.Text = ""
					} else {
						msg.Kind = "missing_image"
						msg.MediaName = arg
						msg.Text = "[图片]"
					}
				} else {
					msg.Kind = "missing_image"
					msg.Text = "[图片]"
				}
			case "视频":
				if arg != "" {
					if f, norm := lookup.findMedia(arg); f != nil {
						msg.Kind = "video"
						msg.MediaEntry = norm
						msg.MediaName = path.Base(norm)
						msg.MediaSize = f.UncompressedSize64
						msg.Text = ""
					} else {
						msg.Kind = "missing_video"
						msg.MediaName = arg
						msg.Text = "[视频]"
					}
				} else {
					msg.Kind = "missing_video"
					msg.Text = "[视频]"
				}
			case "文件":
				if arg != "" {
					if f, norm := lookup.findMedia(arg); f != nil {
						msg.Kind = "file"
						msg.MediaEntry = norm
						msg.MediaName = path.Base(norm)
						msg.MediaSize = f.UncompressedSize64
						msg.Text = msg.MediaName
					} else {
						msg.Kind = "missing_file"
						msg.MediaName = arg
						msg.Text = "[文件] " + arg
					}
				} else {
					msg.Kind = "missing_file"
					msg.Text = "[文件]"
				}
			case "动画表情":
				msg.Kind = "sticker"
				msg.Text = arg
			case "语音":
				msg.Kind = "voice"
				msg.Text = arg
			case "链接":
				msg.Kind = "link"
				msg.Text = arg
			case "聊天记录":
				msg.Kind = "text"
				if arg != "" {
					msg.Text = "[聊天记录] " + arg
				} else {
					msg.Text = "[聊天记录]"
				}
			}
		}
		messages = append(messages, msg)
	}

	return &WeChatChatArchive{
		IsWeChatArchive: true,
		Title:           "群聊的聊天记录",
		DateRange:       dateRange,
		IsMultiDay:      isMultiDay,
		FileName:        zipFileName,
		MessageCount:    len(messages),
		RawText:         strings.TrimSpace(cleaned),
		Messages:        messages,
		Entries:         lookup.list,
	}, nil
}

func findWeChatLogEntry(files []*zip.File) *zip.File {
	var best *zip.File
	for _, f := range files {
		if f.FileInfo().IsDir() {
			continue
		}
		norm := normalizeZipEntryPath(f.Name)
		if norm == "" {
			continue
		}
		base := path.Base(norm)
		if base == "聊天记录.txt" {
			return f
		}
		if strings.HasSuffix(strings.ToLower(base), ".txt") && best == nil {
			best = f
		}
	}
	return best
}

func openZipInInbox(inbox, relPath string) (*os.File, os.FileInfo, *zip.Reader, error) {
	f, fi, err := openInboxRegularFile(inbox, relPath)
	if err != nil {
		return nil, nil, nil, err
	}
	zr, err := zip.NewReader(f, fi.Size())
	if err != nil {
		_ = f.Close()
		return nil, nil, nil, err
	}
	if len(zr.File) > maxWeChatZipEntries {
		_ = f.Close()
		return nil, nil, nil, fmt.Errorf("zip archive contains too many entries (%d > %d)", len(zr.File), maxWeChatZipEntries)
	}
	var totalUncompressed uint64
	for _, entry := range zr.File {
		if entry.UncompressedSize64 > maxWeChatZipTotalUncompressedBytes ||
			totalUncompressed > maxWeChatZipTotalUncompressedBytes-entry.UncompressedSize64 {
			_ = f.Close()
			return nil, nil, nil, errors.New("zip archive exceeds total uncompressed size limit")
		}
		totalUncompressed += entry.UncompressedSize64
	}
	return f, fi, zr, nil
}

func parseWeChatZipInInbox(inbox, relPath, displayName string) (*WeChatChatArchive, error) {
	f, _, zr, err := openZipInInbox(inbox, relPath)
	if err != nil {
		return nil, fmt.Errorf("无法打开 ZIP 压缩包: %w", err)
	}
	defer f.Close()

	lookup := buildZipEntryLookup(zr.File)
	logEntry := findWeChatLogEntry(zr.File)
	if logEntry == nil {
		return &WeChatChatArchive{
			IsWeChatArchive: false,
			Title:           displayName,
			FileName:        displayName,
			Messages:        []WeChatChatMessage{},
			Entries:         lookup.list,
		}, nil
	}

	r, err := logEntry.Open()
	if err != nil {
		return nil, fmt.Errorf("无法读取聊天记录文本: %w", err)
	}
	defer r.Close()

	data, err := io.ReadAll(io.LimitReader(r, maxWeChatArchiveTextBytes+1))
	if err != nil {
		return nil, fmt.Errorf("无法读取聊天记录文本: %w", err)
	}
	if len(data) > maxWeChatArchiveTextBytes {
		return nil, errors.New("聊天记录文本超出体积限制")
	}
	return parseWeChatChatLog(string(data), lookup, displayName)
}

func (g *gateway) zipEntryCacheDir() string {
	if g == nil || g.dir == "" {
		return filepath.Join(os.TempDir(), "modex-zip-entries")
	}
	return filepath.Join(stateDir(g.dir), "cache", "zip-entries")
}

var (
	zipCacheMu       sync.Mutex
	zipMaterializeMu sync.Mutex
	zipMaterializing = make(map[string]chan struct{})
)

func openOrMaterializeZipCacheEntry(cacheDir, cacheFile string, target *zip.File) (*os.File, int, string, string) {
	openCached := func() (*os.File, bool) {
		zipCacheMu.Lock()
		defer zipCacheMu.Unlock()
		info, err := os.Stat(cacheFile)
		if err != nil || !info.Mode().IsRegular() || uint64(info.Size()) != target.UncompressedSize64 {
			return nil, false
		}
		cf, err := os.Open(cacheFile)
		if err != nil {
			return nil, false
		}
		return cf, true
	}

	if cf, ok := openCached(); ok {
		return cf, 0, "", ""
	}

	for {
		zipMaterializeMu.Lock()
		if waitCh, busy := zipMaterializing[cacheFile]; busy {
			zipMaterializeMu.Unlock()
			<-waitCh
			if cf, ok := openCached(); ok {
				return cf, 0, "", ""
			}
			continue
		}
		doneCh := make(chan struct{})
		zipMaterializing[cacheFile] = doneCh
		zipMaterializeMu.Unlock()

		release := func() {
			zipMaterializeMu.Lock()
			delete(zipMaterializing, cacheFile)
			close(doneCh)
			zipMaterializeMu.Unlock()
		}

		if cf, ok := openCached(); ok {
			release()
			return cf, 0, "", ""
		}

		src, err := target.Open()
		if err != nil {
			release()
			return nil, http.StatusInternalServerError, "read_failed", "无法解压目标文件"
		}
		tmp, err := os.CreateTemp(cacheDir, ".zip-entry-*.tmp")
		if err != nil {
			_ = src.Close()
			release()
			return nil, http.StatusInternalServerError, "cache_failed", "临时缓存不可用"
		}
		tmpPath := tmp.Name()
		_ = tmp.Chmod(0o600)
		n, copyErr := io.Copy(tmp, io.LimitReader(src, maxWeChatZipEntryReadBytes+1))
		_ = src.Close()
		closeErr := tmp.Close()
		if copyErr != nil || closeErr != nil {
			_ = os.Remove(tmpPath)
			release()
			return nil, http.StatusInternalServerError, "read_failed", "无法解压目标文件"
		}
		if n > maxWeChatZipEntryReadBytes {
			_ = os.Remove(tmpPath)
			release()
			return nil, http.StatusRequestEntityTooLarge, "entry_too_large", "压缩包内文件超过预览体积上限"
		}
		if target.UncompressedSize64 > 0 && uint64(n) != target.UncompressedSize64 {
			_ = os.Remove(tmpPath)
			release()
			return nil, http.StatusBadRequest, "invalid_archive", "压缩包内文件大小校验失败"
		}

		zipCacheMu.Lock()
		renameErr := os.Rename(tmpPath, cacheFile)
		if renameErr != nil {
			_ = os.Remove(tmpPath)
			// On Windows, an active reader holding cacheFile can block replace-rename;
			// reuse the existing valid cache file if present.
			if info, statErr := os.Stat(cacheFile); statErr != nil || !info.Mode().IsRegular() || uint64(info.Size()) != uint64(n) {
				zipCacheMu.Unlock()
				release()
				return nil, http.StatusInternalServerError, "cache_failed", "临时缓存不可用"
			}
		}
		cf, openErr := os.Open(cacheFile)
		zipCacheMu.Unlock()
		release()
		if openErr != nil {
			return nil, http.StatusInternalServerError, "read_failed", "无法读取缓存文件"
		}
		return cf, 0, "", ""
	}
}

func CleanupZipEntryCache(dir string, ttl time.Duration, maxTotalBytes int64) int {
	if dir == "" {
		return 0
	}
	zipCacheMu.Lock()
	defer zipCacheMu.Unlock()
	entries, err := os.ReadDir(dir)
	if err != nil {
		return 0
	}
	now := time.Now()
	cutoff := now.Add(-ttl)
	tmpCutoff := now.Add(-10 * time.Minute)
	type item struct {
		path    string
		size    int64
		modTime time.Time
	}
	var kept []item
	var totalBytes int64
	removed := 0
	for _, e := range entries {
		if e.IsDir() {
			continue
		}
		full := filepath.Join(dir, e.Name())
		info, err := e.Info()
		if err != nil {
			continue
		}
		isTmp := strings.Contains(e.Name(), ".tmp")
		if (isTmp && info.ModTime().Before(tmpCutoff)) || (ttl > 0 && info.ModTime().Before(cutoff)) {
			if os.Remove(full) == nil {
				removed++
			}
			continue
		}
		if !isTmp {
			kept = append(kept, item{path: full, size: info.Size(), modTime: info.ModTime()})
			totalBytes += info.Size()
		}
	}
	if maxTotalBytes > 0 && totalBytes > maxTotalBytes {
		sort.Slice(kept, func(i, j int) bool { return kept[i].modTime.Before(kept[j].modTime) })
		for _, it := range kept {
			if totalBytes <= maxTotalBytes {
				break
			}
			if os.Remove(it.path) == nil {
				totalBytes -= it.size
				removed++
			}
		}
	}
	return removed
}

func isUnsafeInlineZipMedia(baseName, mimeType string) bool {
	ext := strings.ToLower(path.Ext(baseName))
	switch ext {
	case ".html", ".htm", ".xhtml", ".xht", ".shtml", ".mhtml", ".mht",
		".svg", ".svgz", ".xml", ".xsl", ".xslt", ".js", ".mjs", ".cjs", ".swf":
		return true
	}
	mediaType, _, err := mime.ParseMediaType(mimeType)
	if err != nil {
		mediaType = strings.ToLower(strings.TrimSpace(strings.SplitN(mimeType, ";", 2)[0]))
	} else {
		mediaType = strings.ToLower(strings.TrimSpace(mediaType))
	}
	switch mediaType {
	case "text/html", "application/xhtml+xml", "image/svg+xml",
		"text/xml", "application/xml", "text/xsl",
		"text/javascript", "application/javascript", "application/x-javascript",
		"text/ecmascript", "application/ecmascript",
		"application/x-shockwave-flash", "multipart/related":
		return true
	}
	return strings.HasSuffix(mediaType, "+xml")
}

func setZipEntryContentHeaders(w http.ResponseWriter, baseName string) {
	mimeType := attachmentMimeForName(baseName)
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Content-Security-Policy", "sandbox; default-src 'none'")
	if isUnsafeInlineZipMedia(baseName, mimeType) {
		w.Header().Set("Content-Type", "application/octet-stream")
		w.Header().Set("Content-Disposition", fmt.Sprintf("attachment; filename*=UTF-8''%s", url.PathEscape(baseName)))
		return
	}
	w.Header().Set("Content-Type", mimeType)
	w.Header().Set("Content-Disposition", fmt.Sprintf("inline; filename*=UTF-8''%s", url.PathEscape(baseName)))
}

func (g *gateway) serveWeChatZipEntry(w http.ResponseWriter, r *http.Request, inbox, relPath, entryPath string) {
	f, fi, zr, err := openZipInInbox(inbox, relPath)
	if err != nil {
		writeAttachmentError(w, http.StatusBadRequest, "invalid_archive", "无法打开 ZIP 压缩包")
		return
	}
	defer f.Close()

	lookup := buildZipEntryLookup(zr.File)
	target, norm := lookup.findMedia(entryPath)
	if target == nil {
		writeAttachmentError(w, http.StatusNotFound, "entry_not_found", "压缩包中不存在该文件")
		return
	}
	if target.UncompressedSize64 > maxWeChatZipEntryReadBytes {
		writeAttachmentError(w, http.StatusRequestEntityTooLarge, "entry_too_large", "压缩包内文件超过预览体积上限")
		return
	}

	baseName := path.Base(norm)
	if target.UncompressedSize64 <= maxWeChatZipEntryMemBytes {
		src, err := target.Open()
		if err != nil {
			writeAttachmentError(w, http.StatusInternalServerError, "read_failed", "无法解压目标文件")
			return
		}
		defer src.Close()
		raw, err := io.ReadAll(io.LimitReader(src, maxWeChatZipEntryMemBytes+1))
		if err != nil {
			writeAttachmentError(w, http.StatusInternalServerError, "read_failed", "无法解压目标文件")
			return
		}
		if len(raw) > maxWeChatZipEntryMemBytes {
			writeAttachmentError(w, http.StatusRequestEntityTooLarge, "entry_too_large", "压缩包内文件超过预览体积上限")
			return
		}
		setZipEntryContentHeaders(w, baseName)
		http.ServeContent(w, r, baseName, fi.ModTime(), bytes.NewReader(raw))
		return
	}

	// Materialize larger entries (>16 MiB) into private cache so http.ServeContent can stream Range requests.
	cacheDir := g.zipEntryCacheDir()
	if err := os.MkdirAll(cacheDir, 0o700); err != nil {
		writeAttachmentError(w, http.StatusInternalServerError, "cache_failed", "临时缓存不可用")
		return
	}
	keySum := sha256.Sum256([]byte(fmt.Sprintf("%s|%d|%d|%s|%d", relPath, fi.Size(), fi.ModTime().UnixNano(), norm, target.CRC32)))
	ext := strings.ToLower(path.Ext(baseName))
	if !safeZipExtRe.MatchString(ext) {
		ext = ""
	}
	cacheFile := filepath.Join(cacheDir, hex.EncodeToString(keySum[:16])+ext)
	cf, errStatus, errCode, errMsg := openOrMaterializeZipCacheEntry(cacheDir, cacheFile, target)
	if errStatus != 0 {
		writeAttachmentError(w, errStatus, errCode, errMsg)
		return
	}
	defer cf.Close()
	setZipEntryContentHeaders(w, baseName)
	http.ServeContent(w, r, baseName, fi.ModTime(), cf)
}
