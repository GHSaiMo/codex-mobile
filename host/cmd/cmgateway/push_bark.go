package main

import (
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/url"
	"strings"
)

const (
	defaultBarkAPIBase         = "https://api.day.app"
	barkMaxPlainJSONBytes      = 3200
	barkMaxEncryptedOuterBytes = 3400
	barkNonceAlphabet          = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
)

type barkEndpoint struct {
	EndpointURL string
	DeviceKey   string
	IsPushPath  bool
}

type barkPushRequest struct {
	DeviceKey string `json:"device_key,omitempty"`
	Title     string `json:"title,omitempty"`
	Subtitle  string `json:"subtitle,omitempty"`
	Body      string `json:"body,omitempty"`
	Markdown  string `json:"markdown,omitempty"`
	Level     string `json:"level,omitempty"`
	Sound     string `json:"sound,omitempty"`
	Group     string `json:"group,omitempty"`
	Icon      string `json:"icon,omitempty"`
	URL       string `json:"url,omitempty"`
	IsArchive string `json:"isArchive,omitempty"`
	ID        string `json:"id,omitempty"`
	Delete    string `json:"delete,omitempty"`
}

type barkEncryptedRequest struct {
	DeviceKey  string `json:"device_key,omitempty"`
	Ciphertext string `json:"ciphertext"`
	IV         string `json:"iv"`
	ID         string `json:"id,omitempty"`
}

// parseBarkEndpoints resolves Bark URL / bare device key / comma-separated multi-device specs
// into concrete POST target endpoints.
func parseBarkEndpoints(rawURL, fallbackKey string) ([]barkEndpoint, error) {
	rawURL = strings.TrimSpace(rawURL)
	if rawURL == "" {
		return nil, fmt.Errorf("bark url or device key is required")
	}

	if !strings.Contains(rawURL, "://") {
		keys := splitCommaNonEmpty(rawURL)
		if len(keys) == 0 {
			return nil, fmt.Errorf("bark device key is empty")
		}
		out := make([]barkEndpoint, 0, len(keys))
		for _, k := range keys {
			if strings.ContainsAny(k, " \t\r\n/?#") {
				return nil, fmt.Errorf("invalid bark device key %q", maskSecretSegment(k))
			}
			out = append(out, barkEndpoint{
				EndpointURL: defaultBarkAPIBase + "/" + url.PathEscape(k),
				DeviceKey:   k,
			})
		}
		return out, nil
	}

	if strings.Contains(rawURL, ",") {
		parts := splitCommaNonEmpty(rawURL)
		if len(parts) > 1 && strings.Contains(parts[1], "://") {
			var out []barkEndpoint
			for _, part := range parts {
				eps, err := parseSingleBarkURL(part, fallbackKey)
				if err != nil {
					return nil, err
				}
				out = append(out, eps...)
			}
			return out, nil
		}
	}

	return parseSingleBarkURL(rawURL, fallbackKey)
}

func parseSingleBarkURL(rawURL, fallbackKey string) ([]barkEndpoint, error) {
	u, err := url.Parse(strings.TrimSpace(rawURL))
	if err != nil || u.Host == "" {
		return nil, fmt.Errorf("invalid bark URL")
	}
	cleanPath := strings.TrimRight(u.Path, "/")
	if cleanPath == "/push" || strings.HasSuffix(cleanPath, "/push") {
		q := u.Query()
		keyRaw := strings.TrimSpace(q.Get("device_key"))
		if keyRaw == "" {
			keyRaw = strings.TrimSpace(q.Get("key"))
		}
		if keyRaw == "" {
			keyRaw = strings.TrimSpace(fallbackKey)
		}
		uClean := *u
		uClean.RawQuery = ""
		uClean.Path = cleanPath
		endpointURL := uClean.String()
		keys := splitCommaNonEmpty(keyRaw)
		if len(keys) == 0 {
			return []barkEndpoint{{
				EndpointURL: endpointURL,
				IsPushPath:  true,
			}}, nil
		}
		out := make([]barkEndpoint, 0, len(keys))
		for _, k := range keys {
			out = append(out, barkEndpoint{
				EndpointURL: endpointURL,
				DeviceKey:   k,
				IsPushPath:  true,
			})
		}
		return out, nil
	}

	if cleanPath != "" {
		segs := strings.Split(cleanPath, "/")
		last := segs[len(segs)-1]
		if strings.Contains(last, ",") {
			keys := splitCommaNonEmpty(last)
			if len(keys) == 0 {
				return nil, fmt.Errorf("invalid bark device keys")
			}
			prefix := strings.Join(segs[:len(segs)-1], "/")
			out := make([]barkEndpoint, 0, len(keys))
			for _, k := range keys {
				uCopy := *u
				uCopy.Path = prefix + "/" + k
				out = append(out, barkEndpoint{
					EndpointURL: uCopy.String(),
					DeviceKey:   k,
				})
			}
			return out, nil
		}
		uCopy := *u
		uCopy.Path = cleanPath
		return []barkEndpoint{{
			EndpointURL: uCopy.String(),
			DeviceKey:   last,
		}}, nil
	}

	return []barkEndpoint{{
		EndpointURL: u.String(),
	}}, nil
}

// barkRecallID derives a deterministic, privacy-safe Bark notification ID (<= 64 chars)
// for approval notifications so they can be recalled via delete=1 once resolved.
func barkRecallID(threadID string) string {
	sum := sha256.Sum256([]byte(strings.TrimSpace(threadID)))
	return "modex-act-" + hex.EncodeToString(sum[:10])
}

func resolveBarkLevelAndSound(payload pushPayload) (level, sound string) {
	if strings.EqualFold(strings.TrimSpace(payload.Level), "passive") {
		return "passive", "silence"
	}
	switch strings.ToLower(strings.TrimSpace(payload.Category)) {
	case pushCategoryError:
		return "timeSensitive", "suspense"
	case pushCategoryApproval, pushCategoryQuestion:
		if isHighRiskPushPayload(payload) {
			return "timeSensitive", "suspense"
		}
		return "timeSensitive", "alarm"
	default:
		return "active", "glass"
	}
}

func buildBarkSubtitle(payload pushPayload, redacted bool) string {
	if redacted {
		return ""
	}
	var parts []string
	if gw := strings.TrimSpace(payload.GatewayName); gw != "" {
		parts = append(parts, truncateRunes(gw, 24))
	}
	if sub := strings.TrimSpace(payload.Subtitle); sub != "" {
		parts = append(parts, truncateRunes(sanitizePushText(sub), 64))
		return strings.Join(parts, " · ")
	}
	if payload.Meta != nil {
		if title := strings.TrimSpace(payload.Meta.ThreadTitle); title != "" && title != pushUntitledThreadMsg {
			parts = append(parts, truncateRunes(title, 42))
		}
	}
	return strings.Join(parts, " · ")
}

func formatBarkInlineCode(raw string) string {
	s := strings.ReplaceAll(raw, "\r\n", " ")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\t", " ")
	s = strings.TrimSpace(s)
	if s == "" {
		return ""
	}
	if strings.Contains(s, "`") {
		s = strings.ReplaceAll(s, "``", "` `")
		return "`` " + s + " ``"
	}
	return "`" + s + "`"
}

func isCodePillTarget(meta *pushMeta) bool {
	if meta == nil || strings.TrimSpace(meta.CommandOrTarget) == "" {
		return false
	}
	switch strings.ToLower(strings.TrimSpace(meta.ActionLabel)) {
	case "command", "run_command", "patch", "file_permission", "write_file":
		return true
	}
	return strings.EqualFold(strings.TrimSpace(meta.EventType), "approval")
}

func buildBarkMarkdown(payload pushPayload, lang string, redacted bool) string {
	meta := payload.Meta
	cleanBody := strings.TrimSpace(payload.Body)
	cleanBody = strings.ReplaceAll(cleanBody, "\r\n", "\n")
	cleanBody = strings.ReplaceAll(cleanBody, "\n", " ")

	var lines []string
	cat := strings.ToLower(strings.TrimSpace(payload.Category))
	switch cat {
	case pushCategoryApproval, pushCategoryQuestion:
		if isHighRiskPushPayload(payload) {
			badge := "**" + pushMsgHighRisk(lang) + "**"
			if !redacted && meta != nil && len(meta.RiskReasons) > 0 {
				badge += " · " + strings.Join(meta.RiskReasons, " / ")
			}
			lines = append(lines, "- "+badge)
		}
		if !redacted && meta != nil && strings.TrimSpace(meta.CommandOrTarget) != "" {
			if isCodePillTarget(meta) {
				lines = append(lines, "- "+formatBarkInlineCode(truncateRunes(meta.CommandOrTarget, 220)))
			} else {
				lines = append(lines, "- "+truncateRunes(meta.CommandOrTarget, 220))
			}
		} else if cleanBody != "" {
			lines = append(lines, "- "+cleanBody)
		}
	case pushCategoryTest:
		if cleanBody != "" {
			lines = append(lines, "- "+cleanBody)
		}
		if !redacted && meta != nil && meta.CommandOrTarget != "" {
			lines = append(lines, "- "+formatBarkInlineCode(meta.CommandOrTarget))
		}
	default:
		if cleanBody != "" {
			lines = append(lines, "- "+cleanBody)
		}
	}
	if len(lines) == 0 && payload.Body != "" {
		lines = append(lines, "- "+strings.TrimSpace(payload.Body))
	}
	return strings.Join(lines, "\n")
}

func generateBarkGCMNonce() (string, error) {
	const (
		nonceLen  = 12
		maxAccept = 248 // 62 * 4 for unbiased rejection sampling
	)
	out := make([]byte, nonceLen)
	var buf [32]byte
	pos := 0
	for pos < nonceLen {
		if _, err := rand.Read(buf[:]); err != nil {
			return "", fmt.Errorf("generate bark iv: %w", err)
		}
		for _, b := range buf {
			if int(b) >= maxAccept {
				continue
			}
			out[pos] = barkNonceAlphabet[int(b)%len(barkNonceAlphabet)]
			pos++
			if pos == nonceLen {
				break
			}
		}
	}
	return string(out), nil
}

func encryptBarkAES256GCM(innerJSON []byte, key string) (ciphertextB64 string, iv string, err error) {
	if len(key) != 32 {
		return "", "", fmt.Errorf("bark encryption_key must be exactly 32 ASCII bytes")
	}
	block, err := aes.NewCipher([]byte(key))
	if err != nil {
		return "", "", err
	}
	aead, err := cipher.NewGCM(block)
	if err != nil {
		return "", "", err
	}
	iv, err = generateBarkGCMNonce()
	if err != nil {
		return "", "", err
	}
	sealed := aead.Seal(nil, []byte(iv), innerJSON, nil)
	return base64.StdEncoding.EncodeToString(sealed), iv, nil
}

func decryptBarkAES256GCM(ciphertextB64, iv, key string) ([]byte, error) {
	if len(key) != 32 {
		return nil, fmt.Errorf("bark encryption_key must be 32 bytes")
	}
	if len(iv) != 12 {
		return nil, fmt.Errorf("bark iv must be 12 bytes")
	}
	raw, err := base64.StdEncoding.DecodeString(ciphertextB64)
	if err != nil {
		return nil, err
	}
	block, err := aes.NewCipher([]byte(key))
	if err != nil {
		return nil, err
	}
	aead, err := cipher.NewGCM(block)
	if err != nil {
		return nil, err
	}
	return aead.Open(nil, []byte(iv), raw, nil)
}

func marshalBarkWireBody(req barkPushRequest, ep barkEndpoint, encKey string) ([]byte, error) {
	encrypt := strings.TrimSpace(encKey) != ""
	budget := barkMaxPlainJSONBytes
	if encrypt {
		budget = barkMaxEncryptedOuterBytes
	}

	buildOnce := func(r barkPushRequest) ([]byte, error) {
		if encrypt {
			if strings.TrimSpace(r.Delete) == "1" {
				recallID := strings.TrimSpace(r.ID)
				if recallID == "" {
					return nil, fmt.Errorf("bark encrypted recall requires non-empty id")
				}
				if strings.TrimSpace(r.Title) != "" || strings.TrimSpace(r.Subtitle) != "" ||
					strings.TrimSpace(r.Body) != "" || strings.TrimSpace(r.Markdown) != "" ||
					strings.TrimSpace(r.URL) != "" || strings.TrimSpace(r.Group) != "" ||
					strings.TrimSpace(r.Icon) != "" {
					return nil, fmt.Errorf("bark encrypted recall must not carry plaintext content fields")
				}
				recall := barkPushRequest{
					ID:     recallID,
					Delete: "1",
				}
				if ep.IsPushPath && ep.DeviceKey != "" {
					recall.DeviceKey = ep.DeviceKey
				}
				return json.Marshal(recall)
			}
			trimmedID := strings.TrimSpace(r.ID)
			inner := r
			inner.DeviceKey = ""
			inner.ID = trimmedID
			innerBytes, err := json.Marshal(inner)
			if err != nil {
				return nil, err
			}
			ct, iv, err := encryptBarkAES256GCM(innerBytes, encKey)
			if err != nil {
				return nil, err
			}
			outer := barkEncryptedRequest{
				Ciphertext: ct,
				IV:         iv,
				ID:         trimmedID,
			}
			if ep.IsPushPath && ep.DeviceKey != "" {
				outer.DeviceKey = ep.DeviceKey
			}
			return json.Marshal(outer)
		}
		if ep.IsPushPath && ep.DeviceKey != "" {
			r.DeviceKey = ep.DeviceKey
		}
		return json.Marshal(r)
	}

	cur := req
	for round := 0; round < 10; round++ {
		wire, err := buildOnce(cur)
		if err != nil {
			return nil, err
		}
		if len(wire) <= budget {
			return wire, nil
		}
		mdRunes := []rune(cur.Markdown)
		bodyRunes := []rune(cur.Body)
		if len(mdRunes) > 80 {
			nextLen := len(mdRunes) * 2 / 3
			if nextLen < 60 {
				nextLen = 60
			}
			cur.Markdown = string(mdRunes[:nextLen]) + "..."
			continue
		}
		if len(bodyRunes) > 60 {
			nextLen := len(bodyRunes) * 2 / 3
			if nextLen < 48 {
				nextLen = 48
			}
			cur.Body = string(bodyRunes[:nextLen]) + "..."
			continue
		}
		if cur.Markdown != "" {
			cur.Markdown = ""
			continue
		}
		return wire, nil
	}
	return buildOnce(cur)
}

func (d *pushDispatcher) sendBark(ctx context.Context, ch pushChannel, payload pushPayload, lang string) error {
	endpoints, err := parseBarkEndpoints(ch.URL, ch.Secret)
	if err != nil {
		return err
	}

	var req barkPushRequest
	if payload.Silent && payload.Action == "dismiss_approval" {
		if !ch.effectiveAutoRecall() || strings.TrimSpace(payload.ThreadID) == "" {
			return nil
		}
		req = barkPushRequest{
			ID:     barkRecallID(payload.ThreadID),
			Delete: "1",
		}
	} else {
		redacted := d.Redact()
		level, sound := resolveBarkLevelAndSound(payload)
		group := strings.TrimSpace(ch.Group)
		if group == "" {
			group = strings.TrimSpace(payload.Group)
		}
		if group == "" {
			group = "Modex"
		}
		req = barkPushRequest{
			Title:     truncateRunes(payload.Title, 96),
			Subtitle:  buildBarkSubtitle(payload, redacted),
			Body:      truncateRunes(payload.Body, 400),
			Markdown:  buildBarkMarkdown(payload, lang, redacted),
			Level:     level,
			Sound:     sound,
			Group:     group,
			Icon:      strings.TrimSpace(ch.IconURL),
			URL:       resolveClickURL(ch, payload),
			IsArchive: "1",
		}
		if ch.effectiveAutoRecall() && strings.TrimSpace(payload.ThreadID) != "" && payload.Category == pushCategoryApproval {
			req.ID = barkRecallID(payload.ThreadID)
		}
	}

	var firstErr error
	delivered := 0
	for _, ep := range endpoints {
		wireBody, err := marshalBarkWireBody(req, ep, ch.EncryptionKey)
		if err != nil {
			if firstErr == nil {
				firstErr = err
			}
			continue
		}
		status, respBody, err := d.doPostJSON(ctx, ep.EndpointURL, wireBody, nil)
		if err != nil {
			if firstErr == nil {
				firstErr = err
			}
			continue
		}
		if status < 200 || status >= 300 {
			if firstErr == nil {
				firstErr = fmt.Errorf("bark HTTP %d: %s", status, truncateRunes(string(respBody), 180))
			}
			continue
		}
		var barkResp struct {
			Code    int    `json:"code"`
			Message string `json:"message"`
		}
		if len(respBody) > 0 && json.Unmarshal(respBody, &barkResp) == nil && barkResp.Code != 0 && barkResp.Code != 200 {
			if firstErr == nil {
				firstErr = fmt.Errorf("bark code %d: %s", barkResp.Code, strings.TrimSpace(barkResp.Message))
			}
			continue
		}
		delivered++
	}
	if delivered == 0 && firstErr != nil {
		return firstErr
	}
	return nil
}
