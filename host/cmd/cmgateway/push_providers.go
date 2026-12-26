package main

import (
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"html"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"time"
)

const defaultTelegramAPIBase = "https://api.telegram.org"

var markdownBoldRE = regexp.MustCompile(`\*\*([^\r\n]+?)\*\*`)

// =========================================================================
// Feishu / Lark Interactive Card v2 + Official Webhook Signature
// =========================================================================

// computeFeishuSign implements Feishu's custom bot HMAC-SHA256 signature:
// Base64(HMAC-SHA256(key = "<timestamp>\n<secret>", message = "")).
func computeFeishuSign(secret string, timestampSec int64) string {
	stringToSign := fmt.Sprintf("%d\n%s", timestampSec, secret)
	mac := hmac.New(sha256.New, []byte(stringToSign))
	_, _ = mac.Write(nil)
	return base64.StdEncoding.EncodeToString(mac.Sum(nil))
}

func feishuCardTemplate(payload pushPayload) string {
	switch strings.ToLower(strings.TrimSpace(payload.Category)) {
	case pushCategoryError:
		return "red"
	case pushCategoryApproval, pushCategoryQuestion:
		if isHighRiskPushPayload(payload) {
			return "red"
		}
		return "orange"
	case pushCategoryCompleted:
		return "green"
	default:
		return "blue"
	}
}

func buildCardMarkdownFields(payload pushPayload, lang string, redacted bool) string {
	meta := payload.Meta
	var lines []string
	if !redacted {
		if gw := strings.TrimSpace(payload.GatewayName); gw != "" {
			lines = append(lines, fmt.Sprintf("**%s**: %s", pushMsgFieldHost(lang), gw))
		}
		if meta != nil && strings.TrimSpace(meta.ThreadTitle) != "" && meta.ThreadTitle != pushUntitledThreadMsg {
			lines = append(lines, fmt.Sprintf("**%s**: %s", pushMsgFieldSession(lang), meta.ThreadTitle))
		}
	}
	if isHighRiskPushPayload(payload) {
		riskLine := fmt.Sprintf("**%s**: %s", pushMsgFieldRisk(lang), pushMsgHighRisk(lang))
		if !redacted && meta != nil && len(meta.RiskReasons) > 0 {
			riskLine += " (" + strings.Join(meta.RiskReasons, ", ") + ")"
		}
		lines = append(lines, riskLine)
	}
	cleanBody := strings.TrimSpace(payload.Body)
	if cleanBody != "" {
		lines = append(lines, cleanBody)
	}
	if !redacted && meta != nil && strings.TrimSpace(meta.CommandOrTarget) != "" {
		if isCodePillTarget(meta) {
			lines = append(lines, formatBarkInlineCode(truncateRunes(meta.CommandOrTarget, 240)))
		} else if !strings.Contains(cleanBody, meta.CommandOrTarget) {
			lines = append(lines, truncateRunes(meta.CommandOrTarget, 240))
		}
	}
	return strings.Join(lines, "\n")
}

func (d *pushDispatcher) sendFeishu(ctx context.Context, ch pushChannel, payload pushPayload, lang string) error {
	redacted := d.Redact()
	webURL := resolveClickURL(ch, payload)

	header := map[string]any{
		"template": feishuCardTemplate(payload),
		"title": map[string]string{
			"tag":     "plain_text",
			"content": truncateRunes(payload.Title, 100),
		},
	}
	if sub := buildBarkSubtitle(payload, redacted); sub != "" {
		header["subtitle"] = map[string]string{
			"tag":     "plain_text",
			"content": sub,
		}
	}

	elements := []any{
		map[string]any{
			"tag":     "markdown",
			"content": buildCardMarkdownFields(payload, lang, redacted),
		},
	}
	if webURL != "" {
		elements = append(elements, map[string]any{
			"tag":  "button",
			"type": "primary",
			"text": map[string]string{
				"tag":     "plain_text",
				"content": pushMsgOpenButton(lang),
			},
			"behaviors": []map[string]any{
				{
					"type":        "open_url",
					"default_url": webURL,
				},
			},
		})
	}

	bodyMap := map[string]any{
		"msg_type": "interactive",
		"card": map[string]any{
			"schema": "2.0",
			"config": map[string]any{
				"wide_screen_mode": true,
				"update_multi":     true,
			},
			"header": header,
			"body": map[string]any{
				"elements": elements,
			},
		},
	}

	if secret := strings.TrimSpace(ch.Secret); secret != "" {
		ts := d.now().Unix()
		bodyMap["timestamp"] = strconv.FormatInt(ts, 10)
		bodyMap["sign"] = computeFeishuSign(secret, ts)
	}

	raw, err := json.Marshal(bodyMap)
	if err != nil {
		return err
	}
	status, respBody, err := d.doPostJSON(ctx, ch.URL, raw, nil)
	if err != nil {
		return err
	}
	if status < 200 || status >= 300 {
		return fmt.Errorf("feishu HTTP %d: %s", status, truncateRunes(string(respBody), 180))
	}
	var parsed struct {
		Code       int    `json:"code"`
		Msg        string `json:"msg"`
		StatusCode int    `json:"StatusCode"`
		StatusMsg  string `json:"StatusMessage"`
	}
	if len(respBody) > 0 && json.Unmarshal(respBody, &parsed) == nil {
		if parsed.Code != 0 {
			return fmt.Errorf("feishu error %d: %s", parsed.Code, parsed.Msg)
		}
		if parsed.StatusCode != 0 {
			return fmt.Errorf("feishu status %d: %s", parsed.StatusCode, parsed.StatusMsg)
		}
	}
	return nil
}

// =========================================================================
// DingTalk ActionCard / Markdown + Official HMAC-SHA256 Signing
// =========================================================================

// computeDingTalkSign implements DingTalk's webhook signing spec:
// Base64(HMAC-SHA256(key = secret, message = "<timestamp_ms>\n<secret>")).
func computeDingTalkSign(secret string, timestampMs int64) string {
	stringToSign := fmt.Sprintf("%d\n%s", timestampMs, secret)
	mac := hmac.New(sha256.New, []byte(secret))
	_, _ = mac.Write([]byte(stringToSign))
	return base64.StdEncoding.EncodeToString(mac.Sum(nil))
}

func appendDingTalkSignature(rawURL, secret string, timestampMs int64) (string, error) {
	u, err := url.Parse(strings.TrimSpace(rawURL))
	if err != nil {
		return "", err
	}
	sign := computeDingTalkSign(secret, timestampMs)
	tsStr := strconv.FormatInt(timestampMs, 10)
	pair := "timestamp=" + tsStr + "&sign=" + url.QueryEscape(sign)
	if u.RawQuery == "" {
		u.RawQuery = pair
	} else {
		u.RawQuery += "&" + pair
	}
	return u.String(), nil
}

func (d *pushDispatcher) sendDingTalk(ctx context.Context, ch pushChannel, payload pushPayload, lang string) error {
	redacted := d.Redact()
	webURL := resolveClickURL(ch, payload)

	targetURL := ch.URL
	if secret := strings.TrimSpace(ch.Secret); secret != "" {
		signedURL, err := appendDingTalkSignature(ch.URL, secret, d.now().UnixMilli())
		if err != nil {
			return err
		}
		targetURL = signedURL
	}

	mdText := fmt.Sprintf("### %s\n\n%s", truncateRunes(payload.Title, 100), buildCardMarkdownFields(payload, lang, redacted))
	var bodyMap map[string]any
	if webURL != "" {
		bodyMap = map[string]any{
			"msgtype": "actionCard",
			"actionCard": map[string]any{
				"title":       truncateRunes(payload.Title, 100),
				"text":        mdText,
				"singleTitle": pushMsgOpenButton(lang),
				"singleURL":   webURL,
			},
		}
	} else {
		bodyMap = map[string]any{
			"msgtype": "markdown",
			"markdown": map[string]any{
				"title": truncateRunes(payload.Title, 100),
				"text":  mdText,
			},
		}
	}

	raw, err := json.Marshal(bodyMap)
	if err != nil {
		return err
	}
	status, respBody, err := d.doPostJSON(ctx, targetURL, raw, nil)
	if err != nil {
		return err
	}
	if status < 200 || status >= 300 {
		return fmt.Errorf("dingtalk HTTP %d: %s", status, truncateRunes(string(respBody), 180))
	}
	var parsed struct {
		ErrCode int    `json:"errcode"`
		ErrMsg  string `json:"errmsg"`
	}
	if len(respBody) > 0 && json.Unmarshal(respBody, &parsed) == nil && parsed.ErrCode != 0 {
		return fmt.Errorf("dingtalk error %d: %s", parsed.ErrCode, parsed.ErrMsg)
	}
	return nil
}

// =========================================================================
// Telegram Bot API (HTML + Optional Inline Keyboard)
// =========================================================================

func buildTelegramHTML(payload pushPayload, lang string, redacted bool) string {
	var parts []string
	parts = append(parts, "<b>"+html.EscapeString(truncateRunes(payload.Title, 120))+"</b>")
	if sub := buildBarkSubtitle(payload, redacted); sub != "" {
		parts = append(parts, "<i>"+html.EscapeString(sub)+"</i>")
	}

	meta := payload.Meta
	var bullets []string
	if isHighRiskPushPayload(payload) {
		line := "• <b>" + html.EscapeString(pushMsgHighRisk(lang)) + "</b>"
		if !redacted && meta != nil && len(meta.RiskReasons) > 0 {
			line += " · " + html.EscapeString(strings.Join(meta.RiskReasons, ", "))
		}
		bullets = append(bullets, line)
	}
	cleanBody := strings.TrimSpace(payload.Body)
	if cleanBody != "" {
		bullets = append(bullets, "• "+html.EscapeString(cleanBody))
	}
	if !redacted && meta != nil && strings.TrimSpace(meta.CommandOrTarget) != "" {
		if isCodePillTarget(meta) {
			bullets = append(bullets, "• <code>"+html.EscapeString(truncateRunes(meta.CommandOrTarget, 240))+"</code>")
		} else if !strings.Contains(cleanBody, meta.CommandOrTarget) {
			bullets = append(bullets, "• "+html.EscapeString(truncateRunes(meta.CommandOrTarget, 240)))
		}
	}
	if len(bullets) > 0 {
		parts = append(parts, "", strings.Join(bullets, "\n"))
	}
	return strings.Join(parts, "\n")
}

func (d *pushDispatcher) sendTelegram(ctx context.Context, ch pushChannel, payload pushPayload, lang string) error {
	redacted := d.Redact()
	apiBase := strings.TrimRight(strings.TrimSpace(ch.URL), "/")
	if apiBase == "" {
		apiBase = defaultTelegramAPIBase
	}
	if err := validateTelegramAPIBaseURL(apiBase, d.ValidateURL); err != nil {
		return err
	}
	endpoint := fmt.Sprintf("%s/bot%s/sendMessage", apiBase, ch.BotToken)
	webURL := resolveClickURL(ch, payload)

	bodyMap := map[string]any{
		"chat_id":                  ch.ChatID,
		"text":                     buildTelegramHTML(payload, lang, redacted),
		"parse_mode":               "HTML",
		"disable_web_page_preview": true,
		"disable_notification":     strings.EqualFold(strings.TrimSpace(payload.Level), "passive"),
	}
	if webURL != "" {
		bodyMap["reply_markup"] = map[string]any{
			"inline_keyboard": [][]map[string]string{
				{
					{
						"text": pushMsgOpenButton(lang),
						"url":  webURL,
					},
				},
			},
		}
	}

	raw, err := json.Marshal(bodyMap)
	if err != nil {
		return err
	}
	status, respBody, err := d.doPostJSON(ctx, endpoint, raw, nil)
	if err != nil {
		return fmt.Errorf("%s", sanitizeChannelError(err, ch))
	}
	if status < 200 || status >= 300 {
		return fmt.Errorf("telegram HTTP %d: %s", status, sanitizeChannelError(fmt.Errorf("%s", truncateRunes(string(respBody), 180)), ch))
	}
	var parsed struct {
		OK          bool   `json:"ok"`
		Description string `json:"description"`
	}
	if len(respBody) > 0 && json.Unmarshal(respBody, &parsed) == nil && !parsed.OK {
		return fmt.Errorf("telegram API error: %s", sanitizeChannelError(fmt.Errorf("%s", parsed.Description), ch))
	}
	return nil
}

// =========================================================================
// Discord Webhook (Rich Embed)
// =========================================================================

func discordEmbedColor(payload pushPayload) int {
	switch feishuCardTemplate(payload) {
	case "red":
		return 0xEF4444
	case "orange":
		return 0xF59E0B
	case "green":
		return 0x22C55E
	default:
		return 0x4F46E5 // Indigo
	}
}

func (d *pushDispatcher) sendDiscord(ctx context.Context, ch pushChannel, payload pushPayload, lang string) error {
	redacted := d.Redact()
	webURL := resolveClickURL(ch, payload)

	footerText := "Modex"
	if sub := buildBarkSubtitle(payload, redacted); sub != "" {
		footerText = truncateRunes(sub, 2048)
	}

	embed := map[string]any{
		"title":       truncateRunes(payload.Title, 256),
		"description": truncateRunes(buildCardMarkdownFields(payload, lang, redacted), 4096),
		"color":       discordEmbedColor(payload),
		"timestamp":   d.now().UTC().Format(time.RFC3339),
		"footer": map[string]string{
			"text": footerText,
		},
	}
	if webURL != "" {
		embed["url"] = webURL
	}

	bodyMap := map[string]any{
		"embeds": []map[string]any{embed},
	}

	raw, err := json.Marshal(bodyMap)
	if err != nil {
		return err
	}
	status, respBody, err := d.doPostJSON(ctx, ch.URL, raw, nil)
	if err != nil {
		return err
	}
	if status < 200 || status >= 300 {
		return fmt.Errorf("discord HTTP %d: %s", status, truncateRunes(string(respBody), 180))
	}
	return nil
}

// =========================================================================
// Slack Incoming Webhook (Attachment + mrkdwn)
// =========================================================================

func slackAttachmentColor(payload pushPayload) string {
	switch feishuCardTemplate(payload) {
	case "red":
		return "#EF4444"
	case "orange":
		return "#F59E0B"
	case "green":
		return "#22C55E"
	default:
		return "#4F46E5"
	}
}

func escapeSlackMrkdwn(s string) string {
	return strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;").Replace(s)
}

func convertMarkdownToSlackMrkdwn(md string) string {
	escaped := escapeSlackMrkdwn(md)
	if !strings.Contains(escaped, "**") {
		return escaped
	}
	var b strings.Builder
	b.Grow(len(escaped))
	rest := escaped
	for len(rest) > 0 {
		idx := strings.IndexByte(rest, '`')
		if idx < 0 {
			b.WriteString(markdownBoldRE.ReplaceAllString(rest, "*$1*"))
			break
		}
		if idx > 0 {
			b.WriteString(markdownBoldRE.ReplaceAllString(rest[:idx], "*$1*"))
		}
		tickEnd := idx
		for tickEnd < len(rest) && rest[tickEnd] == '`' {
			tickEnd++
		}
		delim := rest[idx:tickEnd]
		afterOpen := rest[tickEnd:]
		closeIdx := strings.Index(afterOpen, delim)
		if closeIdx < 0 {
			b.WriteString(delim)
			rest = afterOpen
			continue
		}
		codeEnd := tickEnd + closeIdx + len(delim)
		b.WriteString(rest[idx:codeEnd])
		rest = rest[codeEnd:]
	}
	return b.String()
}

func buildSlackFallbackText(payload pushPayload) string {
	title := truncateRunes(payload.Title, 180)
	cleanBody := strings.ReplaceAll(strings.ReplaceAll(strings.TrimSpace(payload.Body), "\r\n", " "), "\n", " ")
	cleanBody = truncateRunes(cleanBody, 240)
	switch {
	case title != "" && cleanBody != "":
		return title + " — " + cleanBody
	case title != "":
		return title
	default:
		return cleanBody
	}
}

func (d *pushDispatcher) sendSlack(ctx context.Context, ch pushChannel, payload pushPayload, lang string) error {
	redacted := d.Redact()
	webURL := resolveClickURL(ch, payload)

	fallbackText := buildSlackFallbackText(payload)
	mrkdwnBody := truncateRunes(convertMarkdownToSlackMrkdwn(buildCardMarkdownFields(payload, lang, redacted)), 2800)
	if webURL != "" {
		safeURL := strings.NewReplacer("<", "%3C", ">", "%3E", "|", "%7C").Replace(webURL)
		linkLabel := escapeSlackMrkdwn(pushMsgOpenButton(lang))
		linkLine := fmt.Sprintf("<%s|%s>", safeURL, linkLabel)
		if mrkdwnBody != "" {
			mrkdwnBody += "\n" + linkLine
		} else {
			mrkdwnBody = linkLine
		}
	}

	footerText := "Modex"
	if sub := buildBarkSubtitle(payload, redacted); sub != "" {
		footerText = truncateRunes(sub, 300)
	}

	attachment := map[string]any{
		"color":     slackAttachmentColor(payload),
		"fallback":  fallbackText,
		"title":     truncateRunes(payload.Title, 180),
		"text":      mrkdwnBody,
		"mrkdwn_in": []string{"text"},
		"footer":    footerText,
		"ts":        d.now().Unix(),
	}
	if webURL != "" {
		attachment["title_link"] = webURL
	}

	bodyMap := map[string]any{
		"text":        escapeSlackMrkdwn(fallbackText),
		"attachments": []map[string]any{attachment},
	}

	raw, err := json.Marshal(bodyMap)
	if err != nil {
		return err
	}
	status, respBody, err := d.doPostJSON(ctx, ch.URL, raw, nil)
	if err != nil {
		return err
	}
	if status < 200 || status >= 300 {
		return fmt.Errorf("slack HTTP %d: %s", status, truncateRunes(string(respBody), 180))
	}
	return nil
}

// =========================================================================
// Generic JSON Webhook (+ Optional X-Modex-Signature-256)
// =========================================================================

type genericWebhookEnvelope struct {
	Event       string    `json:"event"`
	Category    string    `json:"category"`
	Level       string    `json:"level"`
	Title       string    `json:"title"`
	Body        string    `json:"body"`
	URL         string    `json:"url,omitempty"`
	GatewayID   string    `json:"gateway_id,omitempty"`
	GatewayName string    `json:"gateway_name,omitempty"`
	ThreadID    string    `json:"thread_id,omitempty"`
	Meta        *pushMeta `json:"meta,omitempty"`
	Timestamp   string    `json:"timestamp"`
}

func computeWebhookHMAC256(secret string, body []byte) string {
	mac := hmac.New(sha256.New, []byte(secret))
	_, _ = mac.Write(body)
	return "sha256=" + hex.EncodeToString(mac.Sum(nil))
}

func (d *pushDispatcher) sendGenericWebhook(ctx context.Context, ch pushChannel, payload pushPayload, _ string) error {
	redacted := d.Redact()
	eventName := eventGroupForCategory(payload.Category)
	if payload.Meta != nil && strings.TrimSpace(payload.Meta.EventType) != "" {
		eventName = payload.Meta.EventType
	}
	gwName := payload.GatewayName
	if redacted {
		gwName = ""
	}
	env := genericWebhookEnvelope{
		Event:       eventName,
		Category:    payload.Category,
		Level:       payload.Level,
		Title:       payload.Title,
		Body:        payload.Body,
		URL:         resolveClickURL(ch, payload),
		GatewayID:   payload.GatewayID,
		GatewayName: gwName,
		ThreadID:    payload.ThreadID,
		Meta:        sanitizePushMeta(payload.Meta, redacted),
		Timestamp:   d.now().UTC().Format(time.RFC3339),
	}
	raw, err := json.Marshal(env)
	if err != nil {
		return err
	}
	var headers map[string]string
	if secret := strings.TrimSpace(ch.Secret); secret != "" {
		headers = map[string]string{
			"X-Modex-Signature-256": computeWebhookHMAC256(secret, raw),
		}
	}
	status, respBody, err := d.doPostJSON(ctx, ch.URL, raw, headers)
	if err != nil {
		return err
	}
	if status < 200 || status >= 300 {
		return fmt.Errorf("webhook HTTP %d: %s", status, truncateRunes(string(respBody), 180))
	}
	return nil
}

// =========================================================================
// Localized Labels for External Push Cards
// =========================================================================

func normalizePushLangBucket(lang string) string {
	l := strings.ToLower(strings.TrimSpace(strings.ReplaceAll(lang, "_", "-")))
	switch {
	case l == "zh-hant" || l == "zh-tw" || l == "zh-hk" || l == "zh-mo":
		return "zh-Hant"
	case l == "" || strings.HasPrefix(l, "zh"):
		return "zh"
	case strings.HasPrefix(l, "ja"):
		return "ja"
	default:
		return "en"
	}
}

func pushMsgHighRisk(lang string) string {
	switch normalizePushLangBucket(lang) {
	case "zh-Hant":
		return "高風險操作"
	case "ja":
		return "高リスク操作"
	case "en":
		return "High Risk"
	default:
		return "高风险操作"
	}
}

func pushMsgOpenButton(lang string) string {
	switch normalizePushLangBucket(lang) {
	case "zh-Hant":
		return "開啟對話"
	case "ja":
		return "スレッドを開く"
	case "en":
		return "Open Thread"
	default:
		return "打开对话"
	}
}

func pushMsgFieldHost(lang string) string {
	switch normalizePushLangBucket(lang) {
	case "zh-Hant":
		return "主機"
	case "ja":
		return "ホスト"
	case "en":
		return "Host"
	default:
		return "主机"
	}
}

func pushMsgFieldSession(lang string) string {
	switch normalizePushLangBucket(lang) {
	case "zh-Hant":
		return "對話"
	case "ja":
		return "スレッド"
	case "en":
		return "Thread"
	default:
		return "对话"
	}
}

func pushMsgFieldRisk(lang string) string {
	switch normalizePushLangBucket(lang) {
	case "zh-Hant":
		return "風險"
	case "ja":
		return "リスク"
	case "en":
		return "Risk"
	default:
		return "风险"
	}
}

func pushMsgTestTitle(lang string) string {
	switch normalizePushLangBucket(lang) {
	case "zh-Hant":
		return "Modex 推送渠道測試"
	case "ja":
		return "Modex プッシュ通知テスト"
	case "en":
		return "Modex Push Channel Test"
	default:
		return "Modex 推送渠道测试"
	}
}

func pushMsgTestBody(lang string, redacted bool) string {
	if redacted {
		switch normalizePushLangBucket(lang) {
		case "zh-Hant":
			return "外部推送連通性測試成功（已啟用隱私脫敏）。"
		case "ja":
			return "外部プッシュ接続テストに成功しました（秘匿モード有効）。"
		case "en":
			return "Push connectivity test succeeded (redacted mode)."
		default:
			return "外部推送连通性测试成功（已启用隐私脱敏）。"
		}
	}
	switch normalizePushLangBucket(lang) {
	case "zh-Hant":
		return "外部推送渠道已驗證，Codex 審批與任務完成提醒將即時送達。"
	case "ja":
		return "外部プッシュチャネルが検証されました。Codex の承認や完了通知が配信されます。"
	case "en":
		return "External push channel verified. Codex approval and completion alerts will be delivered here."
	default:
		return "外部推送渠道已验证，Codex 审批与任务完成提醒将实时送达。"
	}
}
