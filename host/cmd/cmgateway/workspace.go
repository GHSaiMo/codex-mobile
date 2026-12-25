package main

import (
	"bytes"
	"context"
	"errors"
	"io"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"
)

type workspaceHit struct {
	Path string `json:"relativePath"`
	ID   string `json:"uri"`
	Line int    `json:"lineNumber,omitempty"`
	Text string `json:"snippet,omitempty"`
}
type workspaceResult struct {
	Items   []workspaceHit `json:"items"`
	Partial bool           `json:"partial"`
}
type fileView struct {
	Path    string `json:"relativePath"`
	Content string `json:"content"`
}

func eligiblePath(path string) bool {
	if !safeRelative(path) {
		return false
	}
	for _, part := range strings.Split(strings.ToLower(path), "/") {
		switch part {
		case "secrets", "build", "dist", "deriveddata", "pods", "target", "out", "coverage", "__pycache__", "venv", "__snapshots__", "keychain":
			return false
		}
	}
	name := strings.ToLower(filepath.Base(path))
	if strings.Contains(name, "secret") || strings.Contains(name, "credential") || strings.HasPrefix(name, "id_") || strings.HasPrefix(name, "auth.") || strings.HasSuffix(name, ".min.js") {
		return false
	}
	return true
}
func sourcePath(path string) bool {
	if !eligiblePath(path) {
		return false
	}
	name := strings.ToLower(filepath.Base(path))
	switch name {
	case "readme", "license", "dockerfile", "makefile", "go.mod":
		return true
	}
	switch strings.ToLower(filepath.Ext(name)) {
	case ".c", ".cc", ".cpp", ".h", ".hpp", ".m", ".mm", ".swift", ".kt", ".kts", ".java", ".scala", ".go", ".rs", ".cs", ".csx", ".rb", ".py", ".pyi", ".js", ".cjs", ".mjs", ".ts", ".tsx", ".jsx", ".css", ".scss", ".less", ".vue", ".svelte", ".html", ".htm", ".php", ".dart", ".sql", ".lua", ".r", ".sh", ".bash", ".zsh", ".ps1", ".md", ".mdx", ".markdown", ".rmd", ".rst", ".txt", ".xml", ".json", ".yml", ".yaml", ".toml", ".proto", ".gradle", ".graphql", ".ex", ".exs", ".clj", ".zig", ".fs", ".hs", ".jl", ".pl", ".groovy", ".strings", ".xcconfig":
		return true
	}
	return false
}

func indexedFiles(ctx context.Context, dir string, include func(string) bool) ([]string, error) {
	// Fixed local, read-only Git invocation. Device input only filters the
	// resulting list. Do not execute repository fsmonitor hooks or descend
	// into submodules. Git excludes ignored untracked files.
	cmd, err := gitIndexCommand(ctx, dir)
	if err != nil {
		return nil, err
	}
	pipe, err := cmd.StdoutPipe()
	if err != nil {
		return nil, err
	}
	if err = cmd.Start(); err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return nil, errGitUnavailable
		}
		return nil, err
	}
	const capBytes = 8 << 20
	raw, readErr := io.ReadAll(io.LimitReader(pipe, capBytes+1))
	if readErr != nil || len(raw) > capBytes {
		pipe.Close()
		_ = cmd.Wait()
		return nil, errors.New("workspace index unavailable")
	}
	if err = cmd.Wait(); err != nil {
		return nil, err
	}
	var names []string
	seen := map[string]bool{}
	for name := range strings.SplitSeq(string(raw), "\x00") {
		if !seen[name] && include(name) {
			names = append(names, name)
			seen[name] = true
		}
	}
	return names, nil
}

// Never open a caller-supplied path. Reject symlinks and hard links even
// within the root and non-regular files.
func indexedData(root *os.Root, path string, maxSize int64) ([]byte, bool) {
	if !eligiblePath(path) {
		return nil, false
	}
	for parent := filepath.Dir(path); parent != "."; parent = filepath.Dir(parent) {
		st, err := root.Lstat(parent)
		if err != nil || !st.IsDir() {
			return nil, false
		}
	}
	before, err := root.Lstat(path)

	if err != nil || !before.Mode().IsRegular() || before.Size() > maxSize {
		return nil, false
	}
	f, err := openIndexed(root, path)
	if err != nil {
		return nil, false
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil || !os.SameFile(st, before) || !st.Mode().IsRegular() {
		return nil, false
	}
	if !singleLink(f, st) {
		return nil, false
	}
	data, err := io.ReadAll(io.LimitReader(f, maxSize+1))
	if err != nil || int64(len(data)) > maxSize {
		return nil, false
	}
	return data, true
}
func sourceText(root *os.Root, path string) ([]byte, bool) {
	if !sourcePath(path) {
		return nil, false
	}
	return indexedText(root, path)
}

func validTextDocumentBytes(data []byte) bool {
	if len(data) > 128<<10 || !utf8.Valid(data) || bytes.Count(data, []byte{'\n'})+bytes.Count(data, []byte{'\r'})-bytes.Count(data, []byte("\r\n")) > 3000 {
		return false
	}
	for line := range bytes.SplitSeq(data, []byte{'\n'}) {
		if len(line) > 8192 {
			return false
		}
	}
	if bytes.IndexFunc(data, func(r rune) bool {
		return unicode.In(r, unicode.Bidi_Control) || (unicode.IsControl(r) && r != '\t' && r != '\r' && r != '\n')
	}) >= 0 {
		return false
	}
	return true
}

func indexedText(root *os.Root, path string) ([]byte, bool) {
	data, ok := indexedData(root, path, 128<<10)
	if !ok || !validTextDocumentBytes(data) {
		return nil, false
	}
	return data, true
}

func workspacePattern(q url.Values) (*regexp.Regexp, error) {
	if q.Get("kind") == "resolve" {
		ref := q.Get("q")
		if ref == "" || len(ref) > 1024 || !validReference(ref) || q.Get("regex") != "" {
			return nil, errInput
		}
		return nil, nil
	}
	pattern := strings.TrimSpace(q.Get("q"))
	if len(pattern) > 128 || !utf8.ValidString(pattern) || strings.ContainsAny(pattern, "\n\r\x00") {
		return nil, errInput
	}
	switch q.Get("kind") {
	case "code":
		if pattern == "" {
			return nil, errInput
		}
	case "files":
		if q.Get("regex") == "1" {
			return nil, errInput
		}
	case "preview":
		if len(q.Get("entry")) != 128 || pattern != "" {
			return nil, errInput
		}
		return nil, nil
	default:
		return nil, errInput
	}
	if q.Get("regex") != "1" {
		pattern = regexp.QuoteMeta(pattern)
	}
	if q.Get("case") != "1" {
		pattern = "(?i)" + pattern
	}
	expr, err := regexp.Compile(pattern)
	if err != nil {
		return nil, errInput
	}
	return expr, nil
}

func scanWorkspace(ctx context.Context, thread, dir string, q url.Values) (any, error) {
	expr, err := workspacePattern(q)
	if err != nil {
		return nil, err
	}
	names, err := indexedFiles(ctx, dir, sourcePath)
	if err != nil {
		return nil, err
	}
	root, err := os.OpenRoot(dir)
	if err != nil {
		return nil, errDenied
	}
	defer root.Close()
	result := workspaceResult{Items: []workspaceHit{}}
	kind := q.Get("kind")
	target := q.Get("entry")
	budget := 32 << 20
	for _, path := range names {
		if ctx.Err() != nil || budget <= 0 || len(result.Items) >= 100 {
			result.Partial = true
			break
		}
		if kind == "files" && !expr.MatchString(path) {
			continue
		}
		// A Markdown link is untrusted. Only compare it to the exact names in
		// the filtered Git index. Never use the supplied string to open a file.
		if kind == "resolve" && !matchesReference(q.Get("q"), dir, path) {
			continue
		}
		id := digest([]byte(thread + "\x00" + dir + "\x00" + path))
		if kind == "preview" && id != target[:64] {
			continue
		}
		data, ok := sourceText(root, path)
		if !ok {
			continue
		}
		budget -= len(data)
		key := id + digest(data)
		switch kind {
		case "preview":
			if key != target {
				return nil, errChanged
			}
			return fileView{Path: path, Content: string(data)}, nil
		case "files", "resolve":
			result.Items = append(result.Items, workspaceHit{Path: path, ID: key})
		case "code":
			line := 0
			clean := bytes.ReplaceAll(data, []byte("\r\n"), []byte("\n"))
			clean = bytes.ReplaceAll(clean, []byte("\r"), []byte("\n"))
			for row := range bytes.SplitSeq(clean, []byte{'\n'}) {
				line++
				if len(result.Items) >= 100 || ctx.Err() != nil {
					result.Partial = true
					break
				}
				if loc := expr.FindIndex(row); loc != nil {
					result.Items = append(result.Items, workspaceHit{Path: path, ID: key, Line: line, Text: lineExcerpt(string(row), loc[0])})
				}
			}
		}
	}
	if kind == "preview" {
		return nil, errChanged
	}
	return result, nil
}

func lineExcerpt(row string, offset int) string {
	if utf8.RuneCountInString(row) <= 240 {
		return row
	}
	start := max(0, utf8.RuneCountInString(row[:offset])-60)
	text := []rune(row)
	end := min(len(text), start+240)
	out := string(text[start:end])
	if start > 0 {
		out = "…" + out
	}
	if end < len(text) {
		out += "…"
	}
	return out
}

var documentSlots = make(chan struct{}, 6)

func (g *gateway) workspaceRead(ctx context.Context, c *rpc, thread string, q url.Values) (any, error) {
	if q.Get("kind") == "document" {
		select {
		case documentSlots <- struct{}{}:
			defer func() { <-documentSlots }()
		case <-ctx.Done():
			return nil, errChanged
		}
		ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
		defer cancel()
		// Verified document & image links read directly through Codex App Server RPC
		// (fs/getMetadata + fs/readFile) first, avoiding LaunchAgent TCC hangs on ~/Documents.
		// Only fall back to Git workspace indexing if the RPC path fails.
		result, _, err := c.readDocumentScoped(ctx, thread, "", q)
		if err == nil {
			return result, nil
		}
		if err == errInput {
			return nil, err
		}
		dir, dirErr := c.workspaceRoot(thread)
		if dirErr != nil {
			return nil, err
		}
		before, statErr := os.Lstat(dir)
		if statErr != nil || !before.IsDir() {
			return nil, err
		}
		result, usedWorkspace, fallbackErr := c.readDocumentScoped(ctx, thread, dir, q)
		if fallbackErr != nil {
			return nil, fallbackErr
		}
		if usedWorkspace {
			current, err := c.workspaceRoot(thread)
			if err != nil || current != dir {
				return nil, errDenied
			}
			after, err := os.Lstat(current)
			if err != nil || !os.SameFile(before, after) {
				return nil, errDenied
			}
		}
		return result, nil
	}
	if !g.scanning.TryLock() {
		return nil, errChanged
	}
	defer g.scanning.Unlock()
	dir, err := c.workspaceRoot(thread)
	if err != nil {
		return nil, err
	}
	before, err := os.Lstat(dir)
	if err != nil || !before.IsDir() {
		return nil, errDenied
	}
	ctx, cancel := context.WithTimeout(ctx, 4*time.Second)
	defer cancel()
	result, err := scanWorkspace(ctx, thread, dir, q)
	if err != nil {
		return nil, err
	}
	// A thread can move to a different workspace while the scan runs.
	current, err := c.workspaceRoot(thread)
	if err != nil || current != dir {
		return nil, errDenied
	}
	after, err := os.Lstat(current)
	if err != nil || !os.SameFile(before, after) {
		return nil, errDenied
	}
	return result, nil
}
