package main

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/base64"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"unicode/utf8"
)

const (
	documentLimit     = 10 << 20
	htmlDocumentLimit = 64 << 20
)

type documentFile struct {
	Name string `json:"name"`
	Data []byte `json:"data"`
}

// Keep the reply attachment surface narrower than project code search.
func textDocument(name string) bool {
	switch strings.ToLower(filepath.Ext(name)) {
	case ".md", ".mdx", ".markdown", ".rmd", ".rst", ".txt", ".csv", ".tsv":
		return true
	}
	return false
}

func htmlDocument(name string) bool {
	switch strings.ToLower(filepath.Ext(name)) {
	case ".htm", ".html":
		return true
	}
	return false
}

// Self-contained HTML reports/galleries can embed megabytes of inline base64 images
// on a single line, so validate UTF-8 + non-empty + no NUL bytes up to htmlDocumentLimit
// instead of enforcing the 128 KiB / 8 KiB-per-line source-code ceiling.
func validHTMLDocumentBytes(data []byte) bool {
	return len(data) > 0 && len(data) <= htmlDocumentLimit && utf8.Valid(data) && bytes.IndexByte(data, 0) < 0
}

func isDocumentExt(ext string) bool {
	switch strings.ToLower(ext) {
	case ".pdf", ".pptx", ".docx", ".xlsx", ".png", ".jpg", ".jpeg", ".gif", ".webp",
		".md", ".mdx", ".markdown", ".rmd", ".rst", ".txt", ".csv", ".tsv", ".htm", ".html":
		return true
	}
	return false
}

func documentPath(name string) bool {
	if !eligiblePath(name) {
		return false
	}
	return isDocumentExt(filepath.Ext(name))
}

func documentFormat(name string, data []byte) bool {
	if len(data) == 0 || len(data) > documentLimit {
		return false
	}
	ext := strings.ToLower(filepath.Ext(name))
	switch ext {
	case ".png", ".jpg", ".jpeg", ".gif", ".webp":
		return documentImageFormat(name, data)
	case ".pdf":
		return bytes.HasPrefix(data, []byte("%PDF-")) && bytes.Contains(data[max(0, len(data)-2048):], []byte("%%EOF"))
	}
	main := map[string]string{".docx": "word/document.xml", ".xlsx": "xl/workbook.xml", ".pptx": "ppt/presentation.xml"}[ext]
	if main == "" {
		return false
	}
	archive, err := zip.NewReader(bytes.NewReader(data), int64(len(data)))
	if err != nil || len(archive.File) > 4096 {
		return false
	}
	var types, root bool
	var budget uint64 = 80 << 20
	for _, entry := range archive.File {
		if entry.UncompressedSize64 > budget || !filepath.IsLocal(entry.Name) || strings.Contains(entry.Name, "\\") || strings.HasSuffix(strings.ToLower(entry.Name), "vbaproject.bin") {
			return false
		}
		budget -= entry.UncompressedSize64
		types = types || entry.Name == "[Content_Types].xml"
		root = root || entry.Name == main
	}
	return types && root
}

// Read only links in the specified saved assistant or plan item. The client cannot
// select a different turn or use a filename from a search result as proof.
var documentLink = regexp.MustCompile(`\[[^\]\r\n]*\]\(\s*(?:<([^<>\r\n]+)>|((?:[^\s<>()]|\([^\s<>()]*\))+))(?:\s+(?:"[^"\r\n]*"|'[^'\r\n]*'))?\s*\)`)
var spacedDocumentLink = regexp.MustCompile(`(?i)\[[^\]\r\n]*\]\(\s*((?:file:///|file://localhost/|sandbox:|~/)?(?:[A-Za-z]:[/\\]|/)?[^()<>\r\n]+\.(?:png|jpe?g|gif|webp|md|mdx|markdown|rmd|rst|txt|csv|tsv|htm|html|pdf|docx|pptx|xlsx))(?:#[^()\s<>\r\n]*)?(?:\s+(?:"[^"\r\n]*"|'[^'\r\n]*'))?\s*\)`)
var refDefDocumentLink = regexp.MustCompile(`(?m)^\s*\[[^\]\r\n]+\]:\s*(?:<([^<>\r\n]+)>|(\S+))`)

func matchDocumentCandidate(raw, ref string) bool {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return false
	}
	if windowsHost && len(filepath.VolumeName(raw)) == 2 && filepath.IsAbs(raw) {
		raw = "file:///" + filepath.ToSlash(raw)
	}
	u, err := url.Parse(raw)
	if err != nil || u.User != nil || u.RawQuery != "" || (u.Scheme != "" && u.Scheme != "file" && u.Scheme != "sandbox") {
		return false
	}
	if u.Host != "" && !(strings.EqualFold(u.Scheme, "file") && strings.EqualFold(u.Host, "localhost")) {
		return false
	}
	return fileRef(strings.TrimPrefix(u.Path, "./")) == fileRef(ref)
}

func linkedDocument(text, ref string) bool {
	if len(text) > 512<<10 || len(ref) == 0 || len(ref) > 1024 || !validReference(ref) {
		return false
	}
	for _, m := range documentLink.FindAllStringSubmatch(text, 128) {
		if matchDocumentCandidate(m[1]+m[2], ref) {
			return true
		}
	}
	if isDocumentExt(filepath.Ext(ref)) {
		for _, m := range spacedDocumentLink.FindAllStringSubmatch(text, 64) {
			if matchDocumentCandidate(m[1], ref) {
				return true
			}
		}
	}
	if strings.Contains(text, "]:") {
		for _, m := range refDefDocumentLink.FindAllStringSubmatch(text, 64) {
			if matchDocumentCandidate(m[1]+m[2], ref) {
				return true
			}
		}
	}
	return false
}

// readVerifiedDocumentViaRPC reads an already-verified non-image document through the
// shared Codex App Server (`fs/getMetadata` + `fs/readFile`), avoiding LaunchAgent macOS
// TCC prompts on ~/Documents and supporting standalone / cross-repo verified links.
func (c *rpc) readVerifiedDocumentViaRPC(rawPath, cwd string) (documentFile, error) {
	var none documentFile
	clean, bestRoot, bestRel, err := validateVerifiedLocalPath(rawPath, cwd, isDocumentExt)
	if err != nil {
		return none, err
	}
	if err := c.verifyNoSymlinkPath(clean, bestRoot, bestRel); err != nil {
		return none, err
	}
	isText := textDocument(bestRel)
	isHTML := htmlDocument(bestRel)
	maxBytes := int64(documentLimit)
	if isText {
		maxBytes = 128 << 10
	} else if isHTML {
		maxBytes = int64(htmlDocumentLimit)
	}
	var meta struct {
		IsDirectory bool   `json:"isDirectory"`
		IsFile      bool   `json:"isFile"`
		IsSymlink   bool   `json:"isSymlink"`
		SizeBytes   *int64 `json:"sizeBytes"`
	}
	if err := c.call("fs/getMetadata", wire{"path": clean}, &meta); err != nil {
		return none, err
	}
	if !meta.IsFile || meta.IsDirectory || meta.IsSymlink {
		return none, errDenied
	}
	if meta.SizeBytes != nil && (*meta.SizeBytes > maxBytes || (!isText && *meta.SizeBytes <= 0)) {
		return none, errChanged
	}
	var out struct {
		DataBase64 string `json:"dataBase64"`
	}
	if err := c.call("fs/readFile", wire{"path": clean}, &out); err != nil {
		return none, err
	}
	maxB64 := int((maxBytes*4)/3) + 64
	if len(out.DataBase64) > maxB64 || (!isText && len(out.DataBase64) == 0) {
		return none, errChanged
	}
	data, err := base64.StdEncoding.DecodeString(out.DataBase64)
	if err != nil || int64(len(data)) > maxBytes {
		return none, errChanged
	}
	if isText {
		if !validTextDocumentBytes(data) {
			return none, errChanged
		}
	} else if isHTML {
		if !validHTMLDocumentBytes(data) {
			return none, errChanged
		}
	} else if !documentFormat(bestRel, data) {
		return none, errChanged
	}
	return documentFile{Name: filepath.Base(bestRel), Data: data}, nil
}

func (c *rpc) readDocument(ctx context.Context, thread, dir string, q url.Values) (documentFile, error) {
	file, _, err := c.readDocumentScoped(ctx, thread, dir, q)
	return file, err
}

func (c *rpc) readDocumentScoped(ctx context.Context, thread, dir string, q url.Values) (documentFile, bool, error) {
	var none documentFile
	turn, item, ref, sizeMode := q.Get("turn"), q.Get("item"), q.Get("q"), q.Get("size")
	if len(turn) == 0 || len(turn) > 150 || len(item) == 0 || len(item) > 300 || len(ref) > 1024 || !validImageSize(sizeMode) {
		return none, false, errInput
	}
	var result struct {
		Data []struct {
			TurnID string
			Item   struct{ Type, ID, Text string }
		}
	}
	params := wire{"threadId": thread, "turnId": turn, "itemIds": []string{item}, "deferImages": true}
	if err := c.call("thread/items/read", params, &result); err != nil {
		return none, false, err
	}
	if len(result.Data) != 1 || result.Data[0].TurnID != turn {
		return none, false, errDenied
	}
	source := result.Data[0].Item
	if (source.Type != "agentMessage" && source.Type != "plan") || source.ID != item || !linkedDocument(source.Text, ref) {
		return none, false, errDenied
	}
	cwd := dir
	normalizedRef := fileRef(ref)
	if cwd == "" && !filepath.IsAbs(filepath.FromSlash(normalizedRef)) && !strings.HasPrefix(normalizedRef, "~/") {
		cwd = c.threadCwd(thread)
	}
	if isImageExt(filepath.Ext(ref)) {
		if name, data, err := c.readVerifiedImageViaRPC(ref, cwd, sizeMode); err == nil {
			return documentFile{Name: name, Data: data}, false, nil
		}
		if dir != "" {
			if file, err := loadDocument(ctx, dir, ref); err == nil {
				if sizeMode != "" {
					file.Data = resizeImageBytes(file.Data, sizeMode)
				}
				return file, true, nil
			}
		}
		return none, false, errDenied
	}
	file, rpcErr := c.readVerifiedDocumentViaRPC(ref, cwd)
	if rpcErr == nil {
		return file, false, nil
	}
	if dir != "" {
		if file, err := loadDocument(ctx, dir, ref); err == nil {
			return file, true, nil
		} else if err == errChanged {
			return none, false, errChanged
		}
	}
	if rpcErr == errChanged {
		return none, false, errChanged
	}
	return none, false, errDenied
}

func loadDocument(ctx context.Context, dir, ref string) (documentFile, error) {
	var none documentFile
	names, err := indexedFiles(ctx, dir, documentPath)
	if err != nil {
		return none, err
	}
	for _, name := range names {
		if !matchesReference(ref, dir, name) {
			continue
		}
		root, err := os.OpenRoot(dir)
		if err != nil {
			return none, errDenied
		}
		defer root.Close()
		var data []byte
		var ok bool
		if textDocument(name) {
			data, ok = indexedText(root, name)
		} else if htmlDocument(name) {
			data, ok = indexedData(root, name, htmlDocumentLimit)
			ok = ok && validHTMLDocumentBytes(data)
		} else {
			data, ok = indexedData(root, name, documentLimit)
			ok = ok && documentFormat(name, data)
		}
		if !ok || ctx.Err() != nil {
			return none, errChanged
		}
		return documentFile{filepath.Base(name), data}, nil
	}
	return none, errDenied
}

// File links may arrive as file:///C:/... . A reference is only matched
// against a Git-indexed file. Never open it as a caller-supplied path.
func fileRef(name string) string {
	name = filepath.ToSlash(name)
	if windowsHost && strings.HasPrefix(name, "/") && len(filepath.VolumeName(name[1:])) == 2 {
		name = name[1:]
	}
	return name
}
func validReference(ref string) bool {
	ref = fileRef(ref)
	suffix := ref
	if windowsHost {
		if vol := filepath.VolumeName(ref); vol != "" {
			if len(vol) != 2 || !filepath.IsAbs(ref) {
				return false
			}
			suffix = ref[2:]
		}
	}
	return validFileText(suffix) && filepath.ToSlash(filepath.Clean(ref)) == ref
}
func matchesReference(ref, dir, name string) bool {
	ref = fileRef(ref)
	return ref == name || ref == filepath.ToSlash(filepath.Join(dir, name))
}
