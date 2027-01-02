package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"
	"unicode/utf8"
)

const (
	maxToolDetailBytes = 512
	maxToolOutputBytes = 4096
	maxReasoningBytes  = 32768
)

var (
	genericHomePathRe = regexp.MustCompile(`(^|[\s"'=:(\[,;])(?:/Users/[^/\s"'=:()\[\],;]+|/home/[^/\s"'=:()\[\],;]+|[A-Za-z]:[/\\]Users[/\\][^/\\\s"'=:()\[\],;]+)`)
	pemBlockRe        = regexp.MustCompile(`(?s)-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----.*?-----END [A-Z0-9 ]*PRIVATE KEY-----`)
	pemDanglingRe     = regexp.MustCompile(`(?s)-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----.*`)
	authHeaderRe      = regexp.MustCompile(`(?i)\b(authorization\s*[:=]\s*(?:bearer|basic|token)\s+)([^\s"'` + "`" + `,;]+)`)
	authRawRe         = regexp.MustCompile(`(?i)\b(authorization\s*[:=]\s*["']?)([A-Za-z0-9._~+/=-]{16,})(["']?)`)
	bearerTokenRe     = regexp.MustCompile(`(?i)\b(bearer\s+)([A-Za-z0-9._~+/=-]{12,})`)
	knownTokenRe      = regexp.MustCompile(`\b(?:sk-(?:proj-|ant-|live-|test-)?[A-Za-z0-9_-]{12,}|(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{12,}|github_pat_[A-Za-z0-9_]{12,}|glpat-[A-Za-z0-9_-]{12,}|xox[baprs]-[A-Za-z0-9-]{12,}|AIza[0-9A-Za-z_-]{20,}|(?:AKIA|ASIA)[0-9A-Z]{16}|eyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,})\b`)
	kvSecretRe        = regexp.MustCompile(`(?i)\b([A-Z0-9_]*(?:API_?KEY|SECRET|TOKEN|PASSWORD|PASSWD|AUTH_?HEADER|ACCESS_?KEY|PRIVATE_?KEY|CLIENT_?SECRET|COOKIE|CREDENTIAL|SESSION_?KEY)[A-Z0-9_]*["']?\s*[:=]\s*)(?:"([^"\r\n]+)"|'([^'\r\n]+)'|([^\s"'` + "`" + `,;\)\]}]+))`)
	homePrefixCache   sync.Map
)

// containsFoldASCII performs a zero-allocation ASCII case-insensitive substring check.
// needle must be lowercase ASCII.
func containsFoldASCII(s, needle string) bool {
	n := len(needle)
	if n == 0 {
		return true
	}
	if len(s) < n {
		return false
	}
	first := needle[0]
	firstUpper := first
	if first >= 'a' && first <= 'z' {
		firstUpper = first - ('a' - 'A')
	}
	limit := len(s) - n
	for i := 0; i <= limit; i++ {
		c := s[i]
		if c != first && c != firstUpper {
			continue
		}
		match := true
		for j := 1; j < n; j++ {
			b := s[i+j]
			if b >= 'A' && b <= 'Z' {
				b += 'a' - 'A'
			}
			if b != needle[j] {
				match = false
				break
			}
		}
		if match {
			return true
		}
	}
	return false
}

func mayContainKnownToken(s string) bool {
	return strings.Contains(s, "sk-") ||
		strings.Contains(s, "ghp_") ||
		strings.Contains(s, "gho_") ||
		strings.Contains(s, "ghu_") ||
		strings.Contains(s, "ghs_") ||
		strings.Contains(s, "ghr_") ||
		strings.Contains(s, "github_pat_") ||
		strings.Contains(s, "glpat-") ||
		strings.Contains(s, "xox") ||
		strings.Contains(s, "AIza") ||
		strings.Contains(s, "AKIA") ||
		strings.Contains(s, "ASIA") ||
		strings.Contains(s, "eyJ")
}

func mayContainKVSecret(s string) bool {
	if !strings.ContainsAny(s, ":=") {
		return false
	}
	return containsFoldASCII(s, "key") ||
		containsFoldASCII(s, "secret") ||
		containsFoldASCII(s, "token") ||
		containsFoldASCII(s, "pass") ||
		containsFoldASCII(s, "auth") ||
		containsFoldASCII(s, "cookie") ||
		containsFoldASCII(s, "cred")
}

func redactSecrets(s string) string {
	if s == "" {
		return ""
	}
	if strings.Contains(s, "-----BEGIN ") {
		s = pemBlockRe.ReplaceAllString(s, "[REDACTED PRIVATE KEY]")
		s = pemDanglingRe.ReplaceAllString(s, "[REDACTED PRIVATE KEY]")
	}
	if containsFoldASCII(s, "authorization") {
		s = authHeaderRe.ReplaceAllString(s, "${1}[REDACTED]")
		s = authRawRe.ReplaceAllString(s, "${1}[REDACTED]${3}")
	}
	if containsFoldASCII(s, "bearer") {
		s = bearerTokenRe.ReplaceAllString(s, "${1}[REDACTED]")
	}
	if mayContainKnownToken(s) {
		s = knownTokenRe.ReplaceAllString(s, "[REDACTED]")
	}
	if !mayContainKVSecret(s) {
		return s
	}
	locs := kvSecretRe.FindAllStringSubmatchIndex(s, -1)
	if len(locs) == 0 {
		return s
	}
	var b strings.Builder
	b.Grow(len(s))
	last := 0
	for _, loc := range locs {
		b.WriteString(s[last:loc[0]])
		prefix := s[loc[2]:loc[3]]
		var val, quote string
		switch {
		case loc[4] >= 0:
			val, quote = s[loc[4]:loc[5]], `"`
		case loc[6] >= 0:
			val, quote = s[loc[6]:loc[7]], `'`
		case loc[8] >= 0:
			val = s[loc[8]:loc[9]]
		}
		lower := strings.ToLower(strings.TrimSpace(val))
		if strings.HasPrefix(val, "[REDACTED") || strings.HasPrefix(val, "$") ||
			lower == "true" || lower == "false" || lower == "null" || lower == "nil" || lower == "none" {
			b.WriteString(s[loc[0]:loc[1]])
		} else {
			b.WriteString(prefix)
			b.WriteString(quote)
			b.WriteString("[REDACTED]")
			b.WriteString(quote)
		}
		last = loc[1]
	}
	b.WriteString(s[last:])
	return b.String()
}

func truncateUTF8(s string, maxBytes int) string {
	if maxBytes <= 0 || len(s) <= maxBytes {
		return s
	}
	n := maxBytes
	for n > 0 && !utf8.RuneStart(s[n]) {
		n--
	}
	return s[:n] + "…"
}

func preTruncateForClean(s string, maxBytes int) string {
	if maxBytes <= 0 {
		return s
	}
	preLimit := maxBytes * 3
	if minLimit := maxBytes + 4096; preLimit < minLimit {
		preLimit = minLimit
	}
	if len(s) <= preLimit {
		return s
	}
	n := preLimit
	for n > 0 && !utf8.RuneStart(s[n]) {
		n--
	}
	return s[:n]
}

func homePrefixCandidates() []string {
	home, err := os.UserHomeDir()
	if err != nil || len(home) <= 1 {
		return nil
	}
	if cached, ok := homePrefixCache.Load(home); ok {
		return cached.([]string)
	}
	clean := filepath.Clean(home)
	candidates := []string{clean}
	if real := canonicalIfPresent(clean); real != "" && real != clean && len(real) > 1 {
		candidates = append(candidates, real)
	}
	if slash := filepath.ToSlash(clean); slash != clean {
		candidates = append(candidates, slash)
	}
	sort.Slice(candidates, func(i, j int) bool { return len(candidates[i]) > len(candidates[j]) })
	homePrefixCache.Store(home, candidates)
	return candidates
}

func redactHomePrefix(s string) string {
	if s == "" {
		return ""
	}
	for _, prefix := range homePrefixCandidates() {
		if strings.Contains(s, prefix) {
			s = strings.ReplaceAll(s, prefix, "~")
		}
	}
	if !strings.Contains(s, "Users/") && !strings.Contains(s, "Users\\") && !strings.Contains(s, "/home/") {
		return s
	}
	return genericHomePathRe.ReplaceAllString(s, "${1}~")
}

func stripUnsafeControl(s string, allowNewline bool) string {
	if s == "" {
		return ""
	}
	fastClean := true
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c >= 0x20 && c <= 0x7e {
			continue
		}
		if c == '\t' || (allowNewline && c == '\n') {
			continue
		}
		fastClean = false
		break
	}
	if fastClean {
		return s
	}
	s = strings.ReplaceAll(s, "\r\n", "\n")
	s = strings.ReplaceAll(s, "\r", "\n")
	return strings.Map(func(r rune) rune {
		if r == '\t' {
			return r
		}
		if r == '\n' {
			if allowNewline {
				return r
			}
			return ' '
		}
		if unicode.IsControl(r) || unicode.In(r, unicode.Cf) {
			return -1
		}
		return r
	}, s)
}

func cleanToolDetail(s string, maxBytes int) string {
	if s == "" {
		return ""
	}
	s = preTruncateForClean(s, maxBytes)
	s = strings.TrimSpace(stripUnsafeControl(redactSecrets(redactHomePrefix(s)), false))
	return truncateUTF8(s, maxBytes)
}

func cleanToolOutput(s string, maxBytes int) string {
	if s == "" {
		return ""
	}
	s = preTruncateForClean(s, maxBytes)
	s = strings.TrimRight(stripUnsafeControl(redactSecrets(redactHomePrefix(s)), true), " \t\n")
	return truncateUTF8(s, maxBytes)
}

func cleanThreadTitle(s string) string {
	s = strings.TrimSpace(stripUnsafeControl(s, false))
	if runes := []rune(s); len(runes) > 200 {
		return string(runes[:200]) + "…"
	}
	return s
}

func looksLikePathOrSecret(s string) bool {
	if strings.ContainsAny(s, "/\\~") {
		return true
	}
	lower := strings.ToLower(s)
	for _, kw := range []string{"secret", "token", "password", "passwd", "api_key", "apikey", "bearer", "cookie", "credential", "private_key"} {
		if strings.Contains(lower, kw) {
			return true
		}
	}
	return false
}

func isSensitiveKey(k string) bool {
	lower := strings.ToLower(k)
	for _, kw := range []string{"secret", "token", "password", "passwd", "apikey", "api_key", "authorization", "auth_header", "cookie", "credential", "private_key", "privatekey", "access_key", "session_key"} {
		if strings.Contains(lower, kw) {
			return true
		}
	}
	return false
}

func sanitizeJSONValue(v any, depth int) any {
	if depth > 6 {
		return "…"
	}
	switch x := v.(type) {
	case map[string]any:
		out := make(map[string]any, len(x))
		for k, val := range x {
			if isSensitiveKey(k) {
				out[k] = "[REDACTED]"
			} else {
				out[k] = sanitizeJSONValue(val, depth+1)
			}
		}
		return out
	case []any:
		limit := len(x)
		if limit > 20 {
			limit = 20
		}
		out := make([]any, limit)
		for i := 0; i < limit; i++ {
			out[i] = sanitizeJSONValue(x[i], depth+1)
		}
		return out
	case string:
		trimmed := strings.TrimSpace(x)
		lower := strings.ToLower(trimmed)
		if strings.HasPrefix(lower, "bearer ") || strings.HasPrefix(trimmed, "sk-") || strings.HasPrefix(trimmed, "ghp_") || strings.HasPrefix(trimmed, "gho_") {
			return "[REDACTED]"
		}
		return cleanToolDetail(x, 256)
	default:
		return v
	}
}

func formatMCPArgs(raw json.RawMessage, maxBytes int) string {
	trimmed := bytes.TrimSpace(raw)
	if len(trimmed) == 0 || bytes.Equal(trimmed, []byte("null")) || bytes.Equal(trimmed, []byte("{}")) {
		return ""
	}
	var parsed any
	if json.Unmarshal(trimmed, &parsed) != nil {
		return ""
	}
	safe := sanitizeJSONValue(parsed, 0)
	encoded, err := json.Marshal(safe)
	if err != nil || len(encoded) == 0 || string(encoded) == "{}" || string(encoded) == "null" {
		return ""
	}
	return truncateUTF8(string(encoded), maxBytes)
}

func formatMCPOutput(resRaw json.RawMessage, errMsg string, maxBytes int) string {
	if msg := strings.TrimSpace(errMsg); msg != "" {
		return cleanToolOutput("错误: "+msg, maxBytes)
	}
	trimmed := bytes.TrimSpace(resRaw)
	if len(trimmed) == 0 || bytes.Equal(trimmed, []byte("null")) {
		return ""
	}
	var res struct {
		Content []struct {
			Type string `json:"type"`
			Text string `json:"text"`
		} `json:"content"`
		StructuredContent json.RawMessage `json:"structuredContent"`
	}
	if json.Unmarshal(trimmed, &res) == nil {
		var parts []string
		for _, item := range res.Content {
			if (item.Type == "" || item.Type == "text") && strings.TrimSpace(item.Text) != "" {
				parts = append(parts, item.Text)
			}
		}
		if len(parts) > 0 {
			return cleanToolOutput(strings.Join(parts, "\n"), maxBytes)
		}
		if structured := formatMCPArgs(res.StructuredContent, maxBytes); structured != "" {
			return structured
		}
	}
	return ""
}

func safeWebURL(raw string) string {
	u, err := url.Parse(strings.TrimSpace(raw))
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" {
		return ""
	}
	s := u.Host + u.Path
	return cleanToolDetail(s, 256)
}

type wire map[string]any
type entry struct {
	ask            []asyncQuestion
	answered       []questionAnswer
	Changes        bool       `json:"changes,omitempty"`
	Images         []imageRef `json:"images,omitempty"`
	ID             string     `json:"id"`
	Role           string     `json:"role"`
	Text           string     `json:"text"`
	Status         string     `json:"status,omitempty"`
	ToolKind       string     `json:"toolKind,omitempty"`
	ToolDetail     string     `json:"toolDetail,omitempty"`
	ToolOutput     string     `json:"toolOutput,omitempty"`
	ToolExitCode   *int       `json:"toolExitCode,omitempty"`
	ToolDurationMs *int64     `json:"toolDurationMs,omitempty"`
	ToolQuery      string     `json:"toolQuery,omitempty"`
	OutputDeferred bool       `json:"outputDeferred,omitempty"`

	UnansweredQuestion bool `json:"unansweredQuestion,omitempty"`
}
type turn struct {
	ID           string  `json:"id"`
	Status       string  `json:"status"`
	StartedAt    int64   `json:"startedAt"`
	ErrorKind    string  `json:"errorKind,omitempty"`
	Items        []entry `json:"items"`
	HasMoreItems bool    `json:"hasMoreItems,omitempty"`
	ItemsCursor  string  `json:"itemsCursor,omitempty"`
}
type history struct {
	Turns         []turn `json:"turns"`
	Cursor        string `json:"cursor"`
	ItemsRevision string `json:"itemsRevision,omitempty"`
}
type rawTurnError struct {
	Message        string          `json:"message"`
	CodexErrorInfo json.RawMessage `json:"codexErrorInfo"`
}
type rawTurn struct {
	ID, Status string
	StartedAt  int64
	Items      []json.RawMessage
	Error      *rawTurnError
}

func classifyTurnError(err *rawTurnError) string {
	if err == nil {
		return ""
	}
	if raw := bytes.TrimSpace(err.CodexErrorInfo); len(raw) > 0 && !bytes.Equal(raw, []byte("null")) {
		var code string
		if json.Unmarshal(raw, &code) == nil && code != "" {
			switch code {
			case "contextWindowExceeded":
				return "context_overflow"
			case "rateLimitExceeded", "usageLimitExceeded", "serverOverloaded", "policyCapacityUnavailable",
				"sessionBudgetExceeded", "apiKeySpendLimitExceeded", "projectSpendLimitExceeded",
				"organizationSpendLimitExceeded", "gatewaySpendLimitExceeded":
				return "rate_limit"
			case "unauthorized":
				return "auth_required"
			}
		} else {
			var obj map[string]struct {
				HTTPStatusCode *int `json:"httpStatusCode"`
			}
			if json.Unmarshal(raw, &obj) == nil {
				for key, detail := range obj {
					if detail.HTTPStatusCode != nil {
						switch *detail.HTTPStatusCode {
						case 401, 403:
							return "auth_required"
						case 429:
							return "rate_limit"
						}
					}
					switch key {
					case "httpConnectionFailed", "responseStreamConnectionFailed", "responseStreamDisconnected":
						return "network"
					}
				}
			}
		}
	}
	msg := strings.ToLower(err.Message)
	switch {
	case strings.Contains(msg, "context_length_exceeded") || strings.Contains(msg, "context length") ||
		strings.Contains(msg, "context window") || strings.Contains(msg, "maximum context") ||
		strings.Contains(msg, "too many tokens") || strings.Contains(msg, "token limit") ||
		strings.Contains(msg, "prompt is too long") || strings.Contains(msg, "input is too long") ||
		strings.Contains(msg, "exceeds the context") || strings.Contains(msg, "context overflow"):
		return "context_overflow"
	case strings.Contains(msg, "rate_limit") || strings.Contains(msg, "rate limit") ||
		strings.Contains(msg, "429") || strings.Contains(msg, "too many requests") ||
		strings.Contains(msg, "quota exceeded") || strings.Contains(msg, "usage limit") ||
		strings.Contains(msg, "insufficient_quota") || strings.Contains(msg, "overloaded"):
		return "rate_limit"
	case strings.Contains(msg, "unauthorized") || strings.Contains(msg, "authentication") ||
		strings.Contains(msg, "401") || strings.Contains(msg, "invalid api key") ||
		strings.Contains(msg, "invalid_api_key") || strings.Contains(msg, "expired token") ||
		strings.Contains(msg, "login required") || strings.Contains(msg, "sign in") ||
		strings.Contains(msg, "auth required") || strings.Contains(msg, "re-authenticate") ||
		strings.Contains(msg, "forbidden"):
		return "auth_required"
	case strings.Contains(msg, "connection refused") || strings.Contains(msg, "connection reset") ||
		strings.Contains(msg, "network") || strings.Contains(msg, "timeout") ||
		strings.Contains(msg, "timed out") || strings.Contains(msg, "broken pipe") ||
		strings.Contains(msg, "no such host") || strings.Contains(msg, "unreachable") ||
		strings.Contains(msg, "stream disconnected") || strings.Contains(msg, "dial tcp") ||
		strings.Contains(msg, "eof") || strings.Contains(msg, "tls") || strings.Contains(msg, "ssl") ||
		strings.Contains(msg, "502") || strings.Contains(msg, "503") || strings.Contains(msg, "504"):
		return "network"
	default:
		return "unknown"
	}
}

func display(raw json.RawMessage, turnID string) (entry, bool) {
	return displayFor(raw, turnID, access{})
}

func displayEntryFor(raw json.RawMessage, turnID string, a access, outputDeferred bool) (entry, bool) {
	e, ok := displayFor(raw, turnID, a)
	if !ok {
		return entry{}, false
	}
	if outputDeferred && e.ToolOutput == "" {
		if (e.ToolKind == "command" && a.allowsCommandDetails()) ||
			(e.ToolKind == "mcp" && a.allowsRichTools()) {
			e.OutputDeferred = true
		}
	}
	return e, true
}

func displayFor(raw json.RawMessage, turnID string, a access) (entry, bool) {
	var it struct {
		Delivery                                                 string
		Questions                                                []asyncQuestion
		ID, Type, Text, Status, Tool, Server, Name, Query, Phase string
		Path, SavedPath, FileID                                  string
		Result                                                   json.RawMessage
		Error                                                    *struct{ Message string }
		Arguments                                                json.RawMessage
		Command, AggregatedOutput, Prompt, Model, Kind           string
		AgentPath                                                string
		ExitCode                                                 *int
		DurationMs                                               *int64
		Summary                                                  []string
		Content                                                  json.RawMessage
		Changes                                                  []json.RawMessage
		CommandActions                                           []struct {
			Type, Path, Query string
		}
		Action *struct {
			Type    string   `json:"type"`
			Query   string   `json:"query"`
			Queries []string `json:"queries"`
			URL     string   `json:"url"`
			Pattern string   `json:"pattern"`
		}
		AgentsStates map[string]struct {
			Status  string `json:"status"`
			Message string `json:"message"`
		}
	}
	if json.Unmarshal(raw, &it) != nil || it.ID == "" {
		return entry{}, false
	}
	e := entry{ID: it.ID, Role: "activity", Status: it.Status}
	switch it.Type {
	case "userMessage":
		var parts []struct {
			Type, Text, Name, URL, Path string
			ImageRef                    *imageRef
		}
		if json.Unmarshal(it.Content, &parts) != nil {
			return entry{}, false
		}
		var imagePaths []string
		for _, p := range parts {
			if p.Type == "localImage" {
				imagePaths = append(imagePaths, p.Path)
			}
		}
		var lines []string
		for index, p := range parts {
			switch p.Type {
			case "text":
				if len(lines) == 0 && len(imagePaths) != 0 {
					p.Text = desktopImageRequest(p.Text, imagePaths)
				}
				if strings.TrimSpace(p.Text) != "" {
					lines = append(lines, strings.TrimRight(p.Text, " \t\r\n"))
				}
			case "skill", "mention":
				if name := strings.TrimSpace(p.Name); name != "" {
					lines = append(lines, name)
				}
			case "localImage":
				ref := imageRef{TurnID: turnID, ItemID: it.ID, Index: index, SourceKey: "localImage"}
				if ref.valid() && validLocalImagePath(p.Path) {
					e.Images = append(e.Images, ref)
				} else {
					lines = append(lines, "[图片]")
				}
			case "image":
				if p.ImageRef != nil && p.ImageRef.ItemID == it.ID && p.ImageRef.TurnID == turnID && p.ImageRef.valid() {
					e.Images = append(e.Images, *p.ImageRef)
					continue
				}
				// Small images can remain inline even with deferImages. The
				// read endpoint indexes the original content array including text.
				if p.ImageRef == nil && len(p.URL) <= 14<<20 && (strings.HasPrefix(p.URL, "data:image/jpeg;base64,") || strings.HasPrefix(p.URL, "data:image/png;base64,")) {
					ref := imageRef{TurnID: turnID, ItemID: it.ID, Index: index}
					if ref.valid() {
						e.Images = append(e.Images, ref)
						continue
					}
				}
				lines = append(lines, "[图片]")
			case "audio", "localAudio":
				lines = append(lines, "[音频]")
			}
		}
		e.Role = "user"
		e.Text = strings.TrimRight(strings.Join(lines, "\n"), " \t\r\n")
		// A photo caption may itself contain an example of a question reply.
		if len(imagePaths) == 0 {
			e.answered = parseAnswers(e.Text)
		}
		if len(e.answered) > 0 {
			var answers []string
			for _, a := range e.answered {
				answers = append(answers, strings.TrimRight(a.Answer, " \t\r\n"))
			}
			e.Text = strings.TrimRight(strings.Join(answers, "\n"), " \t\r\n")
		}
	case "agentMessage":
		e.Role = "assistant"
		e.Text = it.Text
		if it.Delivery == "async" && len(it.Questions) > 0 {
			e.ask = it.Questions
			var lines []string
			for _, q := range it.Questions {
				if q.IsSecret {
					return entry{}, false
				}
				lines = append(lines, q.Title)
				for _, o := range q.Options {
					lines = append(lines, "- "+o)
				}
			}
			e.Text = strings.Join(lines, "\n")
		}
	case "reasoning":
		var parts []string
		for _, s := range it.Summary {
			if cleaned := strings.TrimSpace(s); cleaned != "" {
				parts = append(parts, cleaned)
			}
		}
		if len(parts) == 0 && len(it.Content) > 0 {
			var content []string
			if json.Unmarshal(it.Content, &content) == nil {
				for _, s := range content {
					if cleaned := strings.TrimSpace(s); cleaned != "" {
						parts = append(parts, cleaned)
					}
				}
			}
		}
		if len(parts) == 0 {
			return entry{}, false
		}
		e.Role = "reasoning"
		e.Text = cleanToolOutput(strings.Join(parts, "\n\n"), maxReasoningBytes)
	case "plan":
		e.Role = "plan"
		e.Text = it.Text
	case "commandExecution":
		e.Text = commandActionLabel(it.CommandActions)
		e.ToolKind = "command"
		e.ToolExitCode = it.ExitCode
		e.ToolDurationMs = it.DurationMs
		if a.allowsCommandDetails() {
			e.ToolDetail = cleanToolDetail(it.Command, maxToolDetailBytes)
			e.ToolOutput = cleanToolOutput(it.AggregatedOutput, maxToolOutputBytes)
			for _, act := range it.CommandActions {
				if e.ToolQuery == "" && act.Type == "search" && act.Query != "" {
					e.ToolQuery = cleanToolDetail(act.Query, maxToolDetailBytes)
				}
				if e.ToolDetail == "" && act.Path != "" {
					e.ToolDetail = cleanToolDetail(act.Path, maxToolDetailBytes)
				}
			}
		}
	case "imageView":
		e.Text = "查看图像"
		if it.Path != "" {
			ref := imageRef{TurnID: turnID, ItemID: it.ID, Index: 0, SourceKey: "imageView"}
			if ref.valid() {
				e.Images = []imageRef{ref}
			}
		}
	case "imageGeneration":
		e.Text = "生成图像"
		var resultStr string
		_ = json.Unmarshal(it.Result, &resultStr)
		if it.FileID != "" || resultStr != "" {
			ref := imageRef{TurnID: turnID, ItemID: it.ID, Index: 0}
			if ref.valid() {
				e.Images = []imageRef{ref}
			}
		} else if it.SavedPath != "" {
			ref := imageRef{TurnID: turnID, ItemID: it.ID, Index: 0, SourceKey: "imageGeneration"}
			if ref.valid() {
				e.Images = []imageRef{ref}
			}
		}
	case "sleep":
		e.Text = "等待"
	case "webSearch":
		e.Text = "搜索网页"
		e.ToolKind = "webSearch"
		if a.allowsRichTools() {
			q := it.Query
			if q == "" && it.Action != nil {
				q = it.Action.Query
				if q == "" && len(it.Action.Queries) > 0 {
					q = it.Action.Queries[0]
				}
			}
			e.ToolQuery = cleanToolDetail(q, maxToolDetailBytes)
			if it.Action != nil {
				switch it.Action.Type {
				case "openPage":
					e.ToolDetail = safeWebURL(it.Action.URL)
				case "findInPage":
					e.ToolDetail = cleanToolDetail(it.Action.Pattern, 256)
				}
			}
		}
	case "fileChange":
		e.Changes = len(it.Changes) > 0
		e.Text = fmt.Sprintf("%d 个文件改动", len(it.Changes))
		switch it.Status {
		case "declined":
			e.Text += " · 已拒绝"
		case "failed":
			e.Text += " · 未应用"
		case "inProgress":
			e.Text += " · 处理中"
		case "completed":
			e.Text += " · 已应用"
		}
	case "mcpToolCall":
		e.Text = it.Server + " · " + it.Tool
		e.ToolKind = "mcp"
		e.ToolDurationMs = it.DurationMs
		if a.allowsRichTools() {
			e.ToolDetail = formatMCPArgs(it.Arguments, maxToolDetailBytes)
			errMsg := ""
			if it.Error != nil {
				errMsg = it.Error.Message
			}
			e.ToolOutput = formatMCPOutput(it.Result, errMsg, maxToolOutputBytes)
		}
	case "dynamicToolCall":
		e.Text = it.Tool
		e.ToolKind = "dynamicTool"
		e.ToolDurationMs = it.DurationMs
	case "contextCompaction":
		e.Role = "compaction"
		e.Text = "压缩上下文"
	case "collabAgentToolCall":
		e.Text = "子代理任务"
		e.ToolKind = "subAgent"
		if a.allowsRichTools() {
			var detailParts []string
			if it.Tool != "" {
				detailParts = append(detailParts, cleanToolDetail(it.Tool, 64))
			}
			if it.Model != "" {
				detailParts = append(detailParts, cleanToolDetail(it.Model, 64))
			}
			if it.Prompt != "" {
				detailParts = append(detailParts, cleanToolDetail(it.Prompt, 360))
			}
			e.ToolDetail = truncateUTF8(strings.Join(detailParts, " · "), maxToolDetailBytes)
			if len(it.AgentsStates) > 0 {
				keys := make([]string, 0, len(it.AgentsStates))
				for k := range it.AgentsStates {
					keys = append(keys, k)
				}
				sort.Strings(keys)
				var lines []string
				for _, k := range keys {
					st := it.AgentsStates[k]
					line := st.Status
					if msg := cleanToolDetail(st.Message, 200); msg != "" {
						line += ": " + msg
					}
					if line != "" {
						lines = append(lines, line)
					}
				}
				e.ToolOutput = cleanToolOutput(strings.Join(lines, "\n"), maxToolOutputBytes)
			}
		}
	case "subAgentActivity":
		e.Text = "子代理任务"
		e.ToolKind = "subAgent"
		if a.allowsRichTools() {
			var detailParts []string
			if it.Kind != "" {
				detailParts = append(detailParts, cleanToolDetail(it.Kind, 64))
			}
			if it.AgentPath != "" {
				detailParts = append(detailParts, cleanToolDetail(it.AgentPath, 256))
			}
			if it.Model != "" {
				detailParts = append(detailParts, cleanToolDetail(it.Model, 64))
			}
			e.ToolDetail = truncateUTF8(strings.Join(detailParts, " · "), maxToolDetailBytes)
		}
	default:
		return entry{}, false
	}
	return e, e.Text != "" || len(e.Images) > 0
}

func commandActionLabel(actions []struct{ Type, Path, Query string }) string {
	if len(actions) == 0 {
		return "运行命令"
	}
	first := actions[0].Type
	for _, act := range actions[1:] {
		if act.Type != first {
			return "运行命令"
		}
	}
	switch first {
	case "read":
		return "读取文件"
	case "listFiles":
		return "浏览目录"
	case "search":
		return "搜索代码"
	default:
		return "运行命令"
	}
}
func (t rawTurn) view() turn {
	return t.viewFor(access{})
}

func (t rawTurn) viewFor(a access) turn {
	v := turn{ID: t.ID, Status: t.Status, StartedAt: t.StartedAt, Items: []entry{}}
	for _, it := range t.Items {
		if e, ok := displayFor(it, t.ID, a); ok {
			v.Items = append(v.Items, e)
		}
	}
	if t.Error != nil {
		v.ErrorKind = classifyTurnError(t.Error)
		v.Items = append(v.Items, entry{ID: t.ID + "-error", Role: "error", Text: "本轮执行失败，请在电脑上查看详情。"})
	}
	return v
}
func (c *rpc) history(id, cursor string) (history, error) {
	return c.historyFor(id, cursor, access{})
}

func (c *rpc) historyFor(id, cursor string, a access) (history, error) {
	if len(cursor) > 4096 {
		return history{}, errInput
	}
	p := wire{"threadId": id, "limit": 12, "itemsView": "full", "sortDirection": "desc", "deferImages": true}
	if cursor != "" {
		p["cursor"] = cursor
	}
	var page struct {
		Data       []rawTurn
		NextCursor string
	}
	if err := c.call("thread/turns/list", p, &page); err != nil {
		return history{}, err
	}
	h := history{Turns: []turn{}, Cursor: page.NextCursor}
	for i := len(page.Data) - 1; i >= 0; i-- {
		t := page.Data[i].viewFor(a)
		t.markUnanswered(id)
		h.Turns = append(h.Turns, t)
	}
	return h, nil
}
func (c *rpc) resume(tid string) error {
	_, err := c.resumeSettings(tid)
	return err
}

type action struct {
	Permission                                                  *permissionChange
	Speed                                                       *turnSpeed
	Goal                                                        *goalChange
	Mode                                                        *modeChange
	Reply                                                       *reviewReply
	Images                                                      [][]byte
	Attachments                                                 []string
	Skills                                                      []string
	Schedule                                                    *suggestion
	Kind, Thread, Turn, RequestID, Text, Model, Effort, Project string
	Entry, Version                                              string
}
type response struct {
	NeedsLogin   bool   `json:"needsLogin,omitempty"`
	Thread       string `json:"thread"`
	Turn         string `json:"turn"`
	GrantVersion string `json:"grantVersion,omitempty"`
	Outcome      string `json:"outcome,omitempty"`
}

func (a action) validate() error {
	if err := a.validatePermission(); err != nil {
		return err
	}
	if err := a.validateSpeed(); err != nil {
		return err
	}
	if a.Model != "" && !modelName(a.Model) {
		return errInput
	}
	if a.Mode != nil && (a.Kind != "start" || !validMode(a.Mode.From) || !validMode(a.Mode.To) || a.Mode.From == a.Mode.To) {
		return errInput
	}
	if len(a.RequestID) < 16 || len(a.RequestID) > 100 || len(a.Text) > 64000 || len(a.Model) > 150 || len(a.Thread) > 150 || len(a.Turn) > 150 || len(a.Project) > 150 {
		return errInput
	}
	if len(a.Attachments) > 0 {
		if len(a.Attachments) > maxAttachmentsPerMsg ||
			(a.Kind != "start" && a.Kind != "steer" && a.Kind != "standalone" && a.Kind != "create" && a.Kind != "enqueue") {
			return errInput
		}
		for _, id := range a.Attachments {
			if !attachmentIDPattern.MatchString(id) {
				return errInput
			}
		}
	}
	if a.memoryChange() {
		return a.validateMemory()
	}
	if a.scheduleChange() || a.Kind == "schedule" || a.Schedule != nil {
		return a.validateSchedule()
	}
	if a.Kind == "stopTerminal" {
		if a.Thread == "" || len(a.Entry) != 64 || len(a.Version) != 64 || a.Turn != "" || a.Text != "" || a.Effort != "" || a.Project != "" || a.Model != "" || a.Schedule != nil || a.Reply != nil || a.Goal != nil || len(a.Skills) > 0 || len(a.Images) > 0 {
			return errInput
		}
		return nil
	}
	if a.pluginChange() {
		return a.validatePlugin()
	}
	if a.Kind == "compact" {
		if a.Thread == "" || a.Turn == "" || a.Text != "" || a.Entry != "" || a.Version != "" || a.Model != "" || a.Project != "" || a.Effort != "" || a.Reply != nil || a.Goal != nil || a.Schedule != nil || len(a.Images) != 0 || len(a.Skills) != 0 {
			return errInput
		}
		return nil
	}
	if a.Kind == "reloadMCP" {
		if a.Entry != "" || a.Version != "" || a.Turn != "" || a.Text != "" || a.Model != "" || a.Project != "" || a.Effort != "" || a.Reply != nil || a.Goal != nil || a.Schedule != nil || len(a.Images) != 0 || len(a.Skills) != 0 {
			return errInput
		}
		return nil
	}
	if a.skillChange() || a.mcpChange() {
		if len(a.Entry) != 64 || len(a.Version) != 64 || a.Turn != "" || a.Text != "" || a.Model != "" || a.Project != "" || a.Effort != "" || a.Reply != nil || a.Goal != nil || a.Schedule != nil || len(a.Images) != 0 || len(a.Skills) != 0 {
			return errInput
		}
		return nil
	}
	if a.Kind == "fork" || a.Kind == "revert" {
		if a.Thread == "" || a.Turn == "" || a.Model != "" || a.Project != "" || a.Text != "" || a.Effort != "" || a.Entry != "" || a.Version != "" || a.Reply != nil || a.Schedule != nil || a.Goal != nil || len(a.Skills) > 0 || len(a.Images) > 0 {
			return errInput
		}
		return nil
	}
	if a.Kind == "goal" || a.Goal != nil {
		if a.Kind != "goal" || a.Goal == nil || a.Thread == "" || a.Turn != "" || a.Model != "" || a.Effort != "" || a.Text != "" || a.Entry != "" || a.Version != "" || a.Project != "" || len(a.Images) > 0 || len(a.Skills) > 0 || a.Reply != nil || a.Schedule != nil || !a.Goal.valid() {
			return errInput
		}
		return nil
	}
	if a.Kind == "review" || a.Reply != nil {
		if a.Kind != "review" || a.Reply == nil || len(a.Reply.ID) != 64 || len(a.Reply.Version) != 64 || a.Thread == "" || a.Turn == "" || a.Text != "" || a.Model != "" || a.Project != "" || a.Schedule != nil || len(a.Images) > 0 || len(a.Skills) > 0 || a.Entry != "" || a.Version != "" || a.Effort != "" {
			return errInput
		}
		return nil
	}
	if len(a.Images) > 0 {
		if len(a.Images) > 6 || (a.Kind != "start" && a.Kind != "steer" && a.Kind != "standalone" && a.Kind != "create" && a.Kind != "enqueue") {
			return errInput
		}
		for _, data := range a.Images {
			if !supportedImage(data, true) {
				return errInput
			}
		}
	}
	if len(a.Skills) > 0 {
		if len(a.Skills) > 8 || (a.Kind != "start" && a.Kind != "steer" && a.Kind != "enqueue") {
			return errInput
		}
		for _, key := range a.Skills {
			if len(key) != 64 {
				return errInput
			}
		}
	}
	if a.sectionAdmin() {
		if a.Thread != "" || a.Turn != "" || a.Version != "" || a.Model != "" || a.Effort != "" || a.Project != "" || a.Reply != nil || a.Goal != nil || a.Schedule != nil || len(a.Images) != 0 || len(a.Skills) != 0 {
			return errInput
		}
		switch a.Kind {
		case "createSection":
			if a.Entry != "" || !validLabelName(a.Text) {
				return errInput
			}
		case "updateSection":
			if !validEntityID(a.Entry) || a.Entry == pinnedSectionID || !validLabelName(a.Text) {
				return errInput
			}
		case "deleteSection":
			if !validEntityID(a.Entry) || a.Entry == pinnedSectionID || a.Text != "" {
				return errInput
			}
		default:
			return errInput
		}
		return nil
	}
	if a.projectAdmin() {
		if a.Thread != "" || a.Turn != "" || a.Version != "" || a.Model != "" || a.Effort != "" || !validEntityID(a.Project) || a.Reply != nil || a.Goal != nil || a.Schedule != nil || len(a.Images) != 0 || len(a.Skills) != 0 {
			return errInput
		}
		switch a.Kind {
		case "reorderProject":
			if a.Text != "" || (a.Entry != "" && (!validEntityID(a.Entry) || a.Entry == a.Project)) {
				return errInput
			}
		case "renameProject":
			if a.Entry != "" || !validLabelName(a.Text) {
				return errInput
			}
		case "deleteProject":
			if a.Entry != "" || a.Text != "" {
				return errInput
			}
		default:
			return errInput
		}
		return nil
	}
	if a.Kind == "consumeResetCredit" {
		if a.Thread != "" || a.Turn != "" || a.Text != "" || a.Entry != "" || a.Version != "" || a.Model != "" || a.Effort != "" || a.Project != "" || a.Reply != nil || a.Goal != nil || a.Schedule != nil || len(a.Images) != 0 || len(a.Skills) != 0 {
			return errInput
		}
		return nil
	}
	if a.Kind == "switchAccount" {
		if !validSwitchHandle(a.Entry) || a.Thread != "" || a.Turn != "" || a.Text != "" || a.Version != "" || a.Model != "" || a.Effort != "" || a.Project != "" || a.Reply != nil || a.Goal != nil || a.Schedule != nil || len(a.Images) != 0 || len(a.Skills) != 0 {
			return errInput
		}
		return nil
	}
	if a.organize() {
		if a.Thread == "" || a.Version != "" || a.Model != "" || a.Effort != "" || len(a.Text) > 512 {
			return errInput
		}
		switch a.Kind {
		case "pinThread":
			if !validEntityID(a.Thread) || a.Entry != "" || a.Text != "" || a.Project != "" || (a.Turn != "" && (!validEntityID(a.Turn) || a.Turn == a.Thread)) {
				return errInput
			}
			return nil
		case "unpinThread":
			if !validEntityID(a.Thread) || a.Entry != "" || a.Turn != "" || a.Text != "" || a.Project != "" {
				return errInput
			}
			return nil
		case "moveSection":
			if !validEntityID(a.Thread) || a.Text != "" || a.Project != "" {
				return errInput
			}
			if a.Entry == "" {
				if a.Turn != "" {
					return errInput
				}
				return nil
			}
			if !validEntityID(a.Entry) || (a.Turn != "" && (!validEntityID(a.Turn) || a.Turn == a.Thread)) {
				return errInput
			}
			return nil
		}
		if a.Turn != "" || a.Entry != "" {
			return errInput
		}
		if a.Kind == "moveProject" {
			if a.Text != "" {
				return errInput
			}
			return nil
		}
		if a.Project != "" || (a.Kind == "rename") != (strings.TrimSpace(a.Text) != "") {
			return errInput
		}
		return nil
	}
	if a.queueChange() {
		return a.validateQueue()
	}
	if a.Entry != "" || a.Version != "" {
		return errInput
	}
	switch a.Kind {
	case "interrupt", "steer":
		if a.Turn == "" || a.Thread == "" || a.Model != "" || a.Effort != "" {
			return errInput
		}
	case "start":
		if a.Thread == "" {
			return errInput
		}
	case "standalone":
		if a.Thread != "" || a.Turn != "" || a.Project != "" {
			return errInput
		}
	case "create":
		if a.Thread != "" || a.Turn != "" || a.Project == "" {
			return errInput
		}
	default:
		return errInput
	}
	if a.Kind != "interrupt" && len(a.Images) == 0 && len(a.Attachments) == 0 && strings.TrimSpace(a.Text) == "" {
		return errInput
	}
	if a.Effort != "" && !effortName(a.Effort) {
		return errInput
	}
	return nil
}
func (a action) check(current rawTurn) error {
	if a.Kind == "compact" && (current.ID == "" || current.Status == "inProgress" || !canCompactAfter(current.view())) {
		return errChanged
	}
	if current.ID != a.Turn {
		return errChanged
	}
	if a.Kind == "editQueued" || a.Kind == "deleteQueued" || a.queueMove() {
		return nil
	}
	live := current.Status == "inProgress"
	if live != (a.Kind == "steer" || a.Kind == "interrupt" || a.Kind == "enqueue") {
		return errChanged
	}
	return nil
}

// Do not retry a mutation after a timeout. A client-generated ID also guards
// against a second submission of the same request during connection recovery.
func (g *gateway) claim(key string) bool {
	now := time.Now()
	if g.requests == nil {
		g.requests = map[string]time.Time{}
	}
	for id, t := range g.requests {
		if now.After(t) {
			delete(g.requests, id)
		}
	}
	if _, seen := g.requests[key]; seen || len(g.requests) > 4096 {
		return false
	}
	g.requests[key] = now.Add(15 * time.Minute)
	return true
}
func (g *gateway) mutate(device string, a access, req action) (response, error) {
	return g.mutateWithLang(device, a, req, "")
}
func (g *gateway) mutateWithLang(device string, a access, req action, lang string) (response, error) {
	var reply response
	if err := req.validate(); err != nil {
		return reply, err
	}
	if g.accessFor(device, a.Account) != a || !a.permits(req.Thread) {
		return reply, errDenied
	}
	if req.Permission != nil && (a.Scope != "*" || !a.PermissionModes || (req.Permission.Mode == "full" && !a.FullAccess)) {
		return reply, errDenied
	}
	if req.Speed != nil && (a.Scope != "*" || !a.TurnSpeed) {
		return reply, errDenied
	}
	if req.pluginChange() && !req.pluginAllowed(a) {
		return reply, errDenied
	}
	if (req.mcpChange() || req.Kind == "reloadMCP") && (a.Scope != "*" || !a.MCPAdmin) {
		return reply, errDenied
	}
	if req.memoryChange() && (a.Scope != "*" || !a.MemoryAdmin) {
		return reply, errDenied
	}
	if req.scheduleChange() && (a.Scope != "*" || !a.ScheduleAdmin || !a.Schedules) {
		return reply, errDenied
	}
	if req.Kind == "stopTerminal" && (!a.TerminalStop || !a.TerminalCommands) {
		return reply, errDenied
	}
	if req.Kind == "compact" && !a.Compact {
		return reply, errDenied
	}
	if req.skillChange() && (a.Scope != "*" || !a.SkillAdmin) {
		return reply, errDenied
	}
	if (req.Kind == "fork" || req.Kind == "revert") && a.Scope != "*" {
		return reply, errDenied
	}
	if req.Kind == "goal" && !a.Goals {
		return reply, errDenied
	}
	if req.Kind == "review" && !req.Reply.async() && !a.canReply(req.Reply) {
		return reply, errDenied
	}
	if len(req.Skills) > 0 && a.Scope != "*" {
		return reply, errDenied
	}
	if req.Kind == "consumeResetCredit" && (a.Scope != "*" || !a.ResetCredit) {
		return reply, errDenied
	}
	if req.Kind == "switchAccount" && (a.Scope != "*" || !a.AccountSwitch) {
		return reply, errDenied
	}
	if (req.sectionAdmin() || req.projectAdmin()) && a.Scope != "*" {
		return reply, errDenied
	}
	if req.organize() {
		return g.organizeChat(device, a, req)
	}
	c, err := g.connected(a, req.Thread)
	if err != nil {
		return reply, err
	}
	defer c.ws.Close()
	if !g.claim("request:" + req.RequestID) {
		return reply, errChanged
	}
	if req.sectionAdmin() {
		return g.organizeSectionWithRPC(c, device, a, req)
	}
	if req.projectAdmin() {
		return g.organizeProjectWithRPC(c, device, a, req)
	}
	if req.Kind == "consumeResetCredit" {
		return g.consumeResetCreditWithRPC(c, device, a, req)
	}
	if req.Kind == "switchAccount" {
		return g.switchAccountWithRPC(c, device, a, req)
	}
	if req.pluginChange() {
		return g.updatePlugin(c, device, a, req)
	}
	if req.skillChange() {
		return g.updateSkill(c, device, a, req)
	}
	if req.Kind == "fork" {
		return g.fork(c, device, a, req)
	}
	if req.Kind == "revert" {
		return g.revert(c, device, a, req)
	}
	if req.Kind == "reloadMCP" {
		return g.reloadMCP(c, device, a, req)
	}
	if req.Kind == "stopTerminal" {
		return g.stopTerminal(c, device, a, req)
	}
	if req.Kind == "goal" {
		return g.updateObjective(c, device, a, req)
	}
	if req.Kind == "review" {
		if req.Reply.async() {
			return g.answerAsync(c, device, a, req)
		}
		return g.answer(c, device, a, req)
	}
	if req.mcpChange() {
		return g.updateMCP(c, device, a, req)
	}
	if req.memoryChange() {
		return g.updateMemory(c, device, a, req)
	}
	if req.scheduleChange() {
		return g.updateSchedule(c, device, a, req)
	}
	if req.Kind == "schedule" {
		return g.propose(c, device, a, req)
	}
	var catalog []skill
	if len(req.Skills) > 0 {
		if catalog, err = c.skills(req.Thread); err != nil {
			return reply, err
		}
	}
	if len(req.Attachments) > 0 {
		atts, attErr := resolveAttachmentRefsForDevice(req.Attachments, device, a.Scope == "*")
		if attErr != nil {
			return reply, attErr
		}
		req.Text = appendAttachmentBlockToText(req.Text, atts, lang)
	}
	input, err := req.input(catalog)
	if err != nil {
		return reply, err
	}
	return g.submit(c, device, a, req, input)
}

func (g *gateway) submit(c *rpc, device string, a access, req action, input []wire) (response, error) {
	var reply response
	var err error
	var mode wire
	var permission checkedPermission
	var changed map[string]bool
	if req.Permission != nil {
		// A new thread can emit events before thread/start tells us its ID.
		// Remember invalidations for this submission even if idle follows.
		changed = make(map[string]bool)
		c.observe = func(n notification) {
			id := n.Params.ThreadID
			if id == "" || (req.Thread != "" && id != req.Thread) {
				return
			}
			switch n.Method {
			case "thread/settings/updated", "thread/queue/changed", "turn/started", "thread/archived":
				changed[id] = true
			case "thread/status/changed":
				var status struct{ Type string }
				if json.Unmarshal(n.Params.Status, &status) != nil || status.Type != "idle" {
					changed[id] = true
				}
			}
		}
		defer func() { c.observe = nil }()
	}
	if req.Kind == "create" || req.Kind == "standalone" {
		if err = c.checkModel(req, threadSettings{}); err != nil {
			return reply, err
		}
		args, err := c.newThreadArgs(req)
		if err != nil {
			return reply, err
		}
		cwd := args["cwd"].(string)
		if req.Permission != nil {
			permission, err = c.checkPermission(a, req, permissionSettings{Cwd: cwd})
		}
		if err == nil {
			err = g.checkOwner(c, device, a)
		}
		if err == nil && req.Permission != nil {
			if !permission.target.matches(cwd) {
				err = errChanged
			} else {
				args["cwd"] = permission.target.resolved
			}
		}
		if err != nil {
			if req.Kind == "standalone" {
				// Only the empty, private directory allocated above. Never
				// remove anything once thread/start may have been received.
				_ = os.Remove(cwd)
			}
			return reply, err
		}
		var created struct {
			Thread struct {
				ID     string
				Status struct{ Type string }
				Turns  []json.RawMessage
			}
			permissionSettings
		}
		if err = c.call("thread/start", args, &created); err != nil {
			return reply, err
		}
		if created.Thread.ID == "" {
			return reply, errChanged
		}
		req.Thread = created.Thread.ID
		// Before the first message the App Server cannot list turns yet.
		// Require a fresh idle creation receipt and an empty queue.
		if req.Permission != nil {
			if len(created.ActivePermissionProfile) == 0 || len(created.ApprovalPolicy) == 0 ||
				changed[req.Thread] || !permission.target.matches(created.Cwd) || created.Thread.Status.Type != "idle" ||
				created.Thread.Turns == nil || len(created.Thread.Turns) > 0 || !permission.bindCreatedRoots(created.RuntimeWorkspaceRoots) {
				g.invalidate()
				return reply, errChanged
			}
			err = c.requireEmptyQueue(req.Thread)
		}
		if err == nil {
			err = g.checkOwner(c, device, a)
		}
		if req.Permission != nil && err == nil && !permission.target.matches(created.Cwd) {
			err = errChanged
		}
		if err != nil {
			g.invalidate()
			if err == errChanged {
				return reply, errChanged
			}
			return reply, errors.New("thread created but first message not submitted")
		}
		g.rememberThread(req.Thread, a.Account)
	} else {
		if req.Mode != nil && !c.supportsModes() {
			return reply, errChanged
		}
		settings, e := c.resumeSettings(req.Thread)
		if e != nil {
			return reply, e
		}
		if err = c.checkModel(req, settings); err != nil {
			return reply, err
		}
		if req.Mode != nil {
			mode, err = req.modeParams(settings)
			if err != nil {
				return reply, err
			}
		}
		var latest struct{ Data []rawTurn }
		query := wire{"threadId": req.Thread, "itemsView": "notLoaded", "limit": 1, "sortDirection": "desc"}
		if req.Permission != nil {
			if settings.threadStatus != "idle" {
				return reply, errChanged
			}
			if permission, err = c.checkPermission(a, req, settings.permissionSettings); err != nil {
				return reply, err
			}
		}
		if req.Kind == "compact" || req.Permission != nil {
			if err := c.requireEmptyQueue(req.Thread); err != nil {
				return reply, err
			}
		}
		if req.Kind == "compact" {
			query["itemsView"] = "full"
			query["deferImages"] = true
		}
		if err = g.checkOwner(c, device, a); err != nil {
			return reply, err
		}
		if err = c.call("thread/turns/list", query, &latest); err != nil {
			return reply, err
		}
		if req.Permission != nil && (latest.Data == nil || len(latest.Data) > 1) {
			return reply, errChanged
		}
		var current rawTurn
		if len(latest.Data) > 0 {
			current = latest.Data[0]
			if req.Permission != nil && (current.ID == "" || !settled(current.Status)) {
				return reply, errChanged
			}
		}
		if err = req.check(current); err != nil {
			return reply, err
		}
	}
	if g.accessFor(device, a.Account) != a {
		return reply, errDenied
	}
	if req.Permission != nil && (changed[req.Thread] || !permission.unchanged()) {
		g.invalidate()
		return reply, errChanged
	}
	reply.Thread = req.Thread
	defer g.invalidate()
	if req.queueChange() {
		return g.changeQueue(c, device, a, req, input)
	}
	if req.Kind == "compact" {
		// The service returns an empty receipt. Completion is a separate turn event.
		return reply, c.call("thread/compact/start", wire{"threadId": req.Thread}, nil)
	}
	if req.Kind == "interrupt" {
		reply.Turn = req.Turn
		return reply, c.call("turn/interrupt", wire{"threadId": req.Thread, "turnId": req.Turn}, nil)
	}
	params := wire{"threadId": req.Thread, "clientUserMessageId": req.RequestID, "input": input}
	if req.Kind == "steer" {
		params["expectedTurnId"] = req.Turn
		var confirmation struct{ TurnID string }
		if err = c.call("turn/steer", params, &confirmation); err != nil {
			return reply, err
		}
		if confirmation.TurnID != req.Turn {
			return reply, errChanged
		}
		reply.Turn = confirmation.TurnID
		return reply, nil
	}
	if mode != nil {
		params["collaborationMode"] = mode
	} else if req.Model != "" {
		params["model"] = req.Model
	}
	if mode == nil && req.Effort != "" {
		params["effort"] = req.Effort
	}
	if req.Speed != nil {
		params["serviceTierForTurn"] = req.Speed.Tier
	}
	// Change this conversation only with the message, never by a separate
	// settings write or by changing the desktop's global configuration.
	if req.Permission != nil {
		params["permissions"] = permission.profile
		params["approvalPolicy"] = permission.policy
	}
	var started struct{ Turn struct{ ID string } }
	if err = c.call("turn/start", params, &started); err != nil {
		return reply, err
	}
	reply.Turn = started.Turn.ID
	if reply.Turn == "" {
		return reply, errors.New("missing turn receipt")
	}
	return reply, nil
}
func (g *gateway) conversations(w http.ResponseWriter, r *http.Request, device string) {
	a, accessErr := g.resolveAccess(device)
	if accessErr != nil {
		fail(w, accessErr)
		return
	}
	// Older clients do not send a precondition. Validate all privileges
	// separately in either case. Never replay a stale draft as a new owner.
	if version := r.Header.Get("X-Modex-Grant"); version != "" && version != a.version() {
		fail(w, errChanged)
		return
	}
	if a.Scope == "" {
		fail(w, errDenied)
		return
	}
	if r.URL.Path == "/v1/action" {
		rc := http.NewResponseController(w)
		_ = rc.SetReadDeadline(time.Now().Add(45 * time.Second))
		var act action
		decoder := json.NewDecoder(http.MaxBytesReader(w, r.Body, 16<<20))
		decoder.DisallowUnknownFields()
		if decoder.Decode(&act) != nil {
			fail(w, errInput)
			return
		}
		if act.Kind == "switchAccount" {
			_ = rc.SetWriteDeadline(time.Now().Add(45 * time.Second))
		}
		g.actions.Lock()
		defer g.actions.Unlock()
		if !g.routeAllowsReq(r, device) {
			fail(w, errDenied)
			return
		}
		lang := r.Header.Get(headerModexLang)
		if strings.TrimSpace(lang) == "" {
			lang = r.Header.Get("Accept-Language")
		}
		result, err := g.mutateWithLang(device, a, act, lang)
		if err != nil {
			fail(w, err)
			return
		}
		g.stamp(device, r)
		jsonOut(w, result)
		return
	}
	query := r.URL.Query()
	id := query.Get("thread")
	if (r.URL.Path == "/v1/workspace" && !a.permitsWorkspace(id, query.Get("kind"))) ||
		(r.URL.Path == "/v1/changes" && !a.Changes) || (r.URL.Path == "/v1/files" && !a.Files) {
		fail(w, errDenied)
		return
	}
	if r.URL.Path == "/v1/library" || r.URL.Path == "/v1/threads" {
		if a.Scope != "*" {
			fail(w, errDenied)
			return
		}
		if r.URL.Path == "/v1/threads" {
			id = ""
		} else {
			switch query.Get("kind") {
			case "permissions":
				if !a.PermissionModes {
					fail(w, errDenied)
					return
				}
			case "skills", "mcp", "terminals", "scheduling":
				// These catalogs can also target a specific thread.
			default:
				id = ""
			}
		}
	} else if id == "" {
		fail(w, errInput)
		return
	}
	if r.URL.Path == "/v1/threads" {
		if _, err := validSortKey(query.Get("sort")); err != nil {
			fail(w, err)
			return
		}
	}
	archivedHistory := r.URL.Path == "/v1/history" && query.Get("archived") == "1"
	if archivedHistory && a.Scope != "*" {
		fail(w, errDenied)
		return
	}
	var c *rpc
	var err error
	if archivedHistory {
		c, err = g.connectedArchived(a, id)
	} else {
		c, err = g.connected(a, id)
	}
	if err != nil {
		fail(w, err)
		return
	}
	defer c.ws.Close()
	if g.accessFor(device, a.Account) != a || !g.routeAllowsReq(r, device) {
		fail(w, errDenied)
		return
	}
	g.stamp(device, r)
	if r.URL.Path == "/v1/events" {
		g.events(w, r, c, device, a, id)
		return
	}
	var value any
	if r.URL.Path == "/v1/library" {
		if kind := r.URL.Query().Get("kind"); kind == "permissions" {
			value, err = c.previewPermissions(a, id, query.Get("project"))
		} else if kind == "usage" {
			value, err = c.usageHistory(a)
		} else if kind == "cockpit" {
			refresh := r.URL.Query().Get("refresh") == "1"
			if refresh {
				rc := http.NewResponseController(w)
				_ = rc.SetWriteDeadline(time.Now().Add(30 * time.Second))
			}
			value, err = g.cockpitQuotasWithRefresh(r.Context(), c, a, refresh)
		} else if kind == "sessions" {
			value, err = g.savedSessions(c, a)
		} else if kind == "memory" {
			value, err = c.memoryRows(a)
		} else if kind == "terminals" {
			value, err = c.taskBoard(a, id)
		} else if kind == "plugins" || kind == "market" {
			value, err = c.pluginRows(a, kind == "market")
		} else if kind == "mcp" {
			value, _, err = c.mcpBoard(id, a)
		} else if kind == "skills" {
			value, err = c.skillList(id, a.SkillAdmin)
		} else if kind == "scheduling" {
			value, err = g.scheduleList(c, a, id)
		} else if kind == "hooks" {
			var roots []string
			ov := g.overview()
			if ov.pid == c.pid && ov.account == a.Account {
				roots = projectRoots(ov.roots)
			} else if projects, _, pErr := overviewProjects(c.call); pErr == nil {
				roots = projectRoots(projects)
			}
			value, err = c.hooksList(roots)
		} else {
			value, err = c.library(kind)
		}
	} else if r.URL.Path == "/v1/outline" {
		value, err = c.outline(id, r.URL.Query().Get("cursor"))
	} else if r.URL.Path == "/v1/threads" {
		ov := g.overview()
		if ov.pid != c.pid || ov.account != a.Account {
			fail(w, errDenied)
			return
		}
		archived := query.Get("archived") == "1"
		var page threadPage
		page, err = c.browseSorted(query.Get("search"), query.Get("cursor"), archived, query.Get("sort"), ov.roots)
		if err == nil && !archived && len(page.Chats) > 0 {
			c.enrichOverview(page.Chats)
		}
		page.Chats = visibleCards(page.Chats, a)
		if !archived && err == nil {
			g.pushMgr().addPendingQuestions(page.Chats, a)
		}
		value = page
	} else if r.URL.Path == "/v1/changes" {
		if query.Get("scope") == "conversation" {
			value, err = g.cachedAppliedChanges(c, a, id, query.Get("cursor"))
		} else if query.Has("review") {
			value, err = c.patchPreview(a, id, query.Get("turn"), query.Get("review"), query.Get("version"))
		} else {
			value, err = c.readChanges(id, query.Get("turn"), query.Get("item"))
		}
	} else if r.URL.Path == "/v1/items" {
		limit, _ := strconv.Atoi(query.Get("limit"))
		value, err = c.turnItemsPage(id, query.Get("turn"), query.Get("cursor"), query.Get("before"), limit, a)
	} else if r.URL.Path == "/v1/item" {
		value, err = c.readSingleItem(id, query.Get("turn"), query.Get("item"), a)
	} else if r.URL.Path == "/v1/workspace" {
		if query.Get("kind") == "document" {
			rc := http.NewResponseController(w)
			_ = rc.SetWriteDeadline(time.Now().Add(2 * time.Minute))
		}
		value, err = g.workspaceRead(r.Context(), c, id, query)
	} else if r.URL.Path == "/v1/files" {
		value, err = c.searchFiles(id, r.URL.Query().Get("q"))
	} else if r.URL.Path == "/v1/image" {
		value, err = c.readImage(id, r.URL.Query())
	} else if r.URL.Path == "/v1/queue" {
		value, err = c.queue(id)
	} else if r.URL.Path == "/v1/details" {
		value, err = c.details(id, a)
	} else {
		value, err = c.historyFor(id, r.URL.Query().Get("cursor"), a)
	}
	if err != nil {
		fail(w, err)
		return
	}
	if err := g.checkOwner(c, device, a); err != nil {
		fail(w, err)
		return
	}
	if archivedHistory && g.checkArchivedThreadVisible(c, a, id) != nil {
		fail(w, errDenied)
		return
	}
	// A paged traversal or local scan can span an account or thread change.
	if (r.URL.Path == "/v1/workspace" || r.URL.Path == "/v1/image" || r.URL.Path == "/v1/changes" || r.URL.Path == "/v1/outline" || r.URL.Path == "/v1/items" || r.URL.Path == "/v1/item") && g.checkThreadVisible(c, a, id) != nil {
		fail(w, errDenied)
		return
	}
	if g.accessFor(device, a.Account) != a || !g.routeAllowsReq(r, device) {
		fail(w, errDenied)
		return
	}
	if r.URL.Path == "/v1/workspace" && query.Get("kind") == "document" && query.Get("raw") == "1" {
		if doc, ok := value.(documentFile); ok {
			rawDocumentOutReq(w, r, doc)
			return
		}
	}
	jsonOutReq(w, r, value)
}

func settled(status string) bool {
	return status == "completed" || status == "interrupted" || status == "failed"
}

func canCompactAfter(t turn) bool {
	if !settled(t.Status) {
		return false
	}
	if t.Status == "completed" {
		for _, it := range t.Items {
			if it.Role == "compaction" {
				return false
			}
		}
	}
	return true
}
