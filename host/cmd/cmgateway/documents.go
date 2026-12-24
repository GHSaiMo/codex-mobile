package main

import (
	"archive/zip"
	"bytes"
	"context"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strings"
)

const documentLimit = 10 << 20

type documentFile struct {
	Name string `json:"name"`
	Data []byte `json:"data"`
}

// Keep the reply attachment surface narrower than project code search.
// HTML is returned as UTF-8 source and never opened in a web view.
func textDocument(name string) bool {
	switch strings.ToLower(filepath.Ext(name)) {
	case ".md", ".mdx", ".markdown", ".rmd", ".rst", ".txt", ".csv", ".tsv", ".htm", ".html":
		return true
	}
	return false
}

func documentPath(name string) bool {
	if !eligiblePath(name) {
		return false
	}
	switch strings.ToLower(filepath.Ext(name)) {
	case ".pdf", ".pptx", ".docx", ".xlsx", ".png", ".jpg", ".jpeg":
		return true
	}
	return textDocument(name)
}

func documentFormat(name string, data []byte) bool {
	if len(data) == 0 || len(data) > documentLimit {
		return false
	}
	ext := strings.ToLower(filepath.Ext(name))
	switch ext {
	case ".png", ".jpg", ".jpeg":
		return supportedImage(data, false) && (bytes.HasPrefix(data, []byte("\x89PNG")) == (ext == ".png"))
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

// Read only links in the specified saved assistant item. The client cannot
// select a different turn or use a filename from a search result as proof.
var documentLink = regexp.MustCompile(`\[[^\]\r\n]*\]\(\s*(?:<([^<>\r\n]+)>|((?:[^\s<>()]|\([^\s<>()]*\))+))\s*\)`)

func linkedDocument(text, ref string) bool {
	if len(text) > 512<<10 || len(ref) == 0 || len(ref) > 1024 || !validReference(ref) {
		return false
	}
	for _, m := range documentLink.FindAllStringSubmatch(text, 128) {
		raw := m[1] + m[2]
		if windowsHost && len(filepath.VolumeName(raw)) == 2 && filepath.IsAbs(raw) {
			raw = "file:///" + filepath.ToSlash(raw)
		}
		u, err := url.Parse(raw)
		if err != nil || u.Host != "" || u.User != nil || u.RawQuery != "" || (u.Scheme != "" && u.Scheme != "file" && u.Scheme != "sandbox") {
			continue
		}
		if fileRef(strings.TrimPrefix(u.Path, "./")) == fileRef(ref) {
			return true
		}
	}
	return false
}

func (c *rpc) readDocument(ctx context.Context, thread, dir string, q url.Values) (documentFile, error) {
	var none documentFile
	turn, item, ref := q.Get("turn"), q.Get("item"), q.Get("q")
	if len(turn) == 0 || len(turn) > 150 || len(item) == 0 || len(item) > 300 || len(ref) > 1024 {
		return none, errInput
	}
	var result struct {
		Data []struct {
			TurnID string
			Item   struct{ Type, ID, Text string }
		}
	}
	params := wire{"threadId": thread, "turnId": turn, "itemIds": []string{item}, "deferImages": true}
	if err := c.call("thread/items/read", params, &result); err != nil {
		return none, err
	}
	if len(result.Data) != 1 || result.Data[0].TurnID != turn {
		return none, errDenied
	}
	source := result.Data[0].Item
	if source.Type != "agentMessage" || source.ID != item || !linkedDocument(source.Text, ref) {
		return none, errDenied
	}
	return loadDocument(ctx, dir, ref)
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
