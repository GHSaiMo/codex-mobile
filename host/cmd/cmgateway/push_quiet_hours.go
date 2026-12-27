package main

import (
	"fmt"
	"strconv"
	"strings"
	"sync"
	"time"
	_ "time/tzdata"
)

var quietHoursLocCache sync.Map // clean IANA tz name -> *time.Location

const (
	defaultQuietHoursStart   = "23:00"
	defaultQuietHoursEnd     = "08:00"
	quietHoursAllowHighRisk  = "high_risk_only"
	quietHoursAllowApprovals = "approvals"
	quietHoursAllowNone      = "none"
)

// parseQuietHoursClock parses an "HH:MM" 24-hour clock string (00:00..23:59)
// into minutes since midnight and canonical zero-padded "HH:MM".
func parseQuietHoursClock(raw string) (int, string, bool) {
	raw = strings.TrimSpace(raw)
	parts := strings.Split(raw, ":")
	if len(parts) != 2 {
		return 0, "", false
	}
	h, errH := strconv.Atoi(strings.TrimSpace(parts[0]))
	m, errM := strconv.Atoi(strings.TrimSpace(parts[1]))
	if errH != nil || errM != nil || h < 0 || h > 23 || m < 0 || m > 59 {
		return 0, "", false
	}
	return h*60 + m, fmt.Sprintf("%02d:%02d", h, m), true
}

// normalizeQuietHoursAllow canonicalizes quiet-hours bypass policy values.
func normalizeQuietHoursAllow(raw string) string {
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case quietHoursAllowApprovals:
		return quietHoursAllowApprovals
	case quietHoursAllowNone, "all", "mute_all":
		return quietHoursAllowNone
	default:
		return quietHoursAllowHighRisk
	}
}

func loadQuietHoursLocation(raw string) (string, *time.Location) {
	clean := strings.TrimSpace(raw)
	if clean == "" || strings.EqualFold(clean, "local") {
		return "", nil
	}
	if len(clean) > 64 || strings.Contains(clean, "..") || strings.HasPrefix(clean, "/") || strings.ContainsRune(clean, 0) {
		return "", nil
	}
	if cached, ok := quietHoursLocCache.Load(clean); ok {
		if loc, ok := cached.(*time.Location); ok && loc != nil {
			return clean, loc
		}
	}
	loc, err := time.LoadLocation(clean)
	if err != nil || loc == nil {
		return "", nil
	}
	quietHoursLocCache.Store(clean, loc)
	return clean, loc
}

// sanitizeQuietHoursTZ validates an optional IANA timezone name (empty = gateway host time.Local).
func sanitizeQuietHoursTZ(raw string) string {
	clean, _ := loadQuietHoursLocation(raw)
	return clean
}

// resolveQuietHoursLocation returns the time.Location used to evaluate Quiet Hours.
func resolveQuietHoursLocation(tz string) *time.Location {
	if _, loc := loadQuietHoursLocation(tz); loc != nil {
		return loc
	}
	return time.Local
}

// isWithinQuietHours reports whether now falls inside the configured [start, end) quiet window
// in the configured IANA timezone (supporting both overnight cross-midnight and same-day windows).
func isWithinQuietHours(prefs pushSettings, now time.Time) bool {
	if !prefs.QuietHoursEnabled {
		return false
	}
	startMin, _, okS := parseQuietHoursClock(prefs.QuietHoursStart)
	if !okS {
		startMin, _, _ = parseQuietHoursClock(defaultQuietHoursStart)
	}
	endMin, _, okE := parseQuietHoursClock(prefs.QuietHoursEnd)
	if !okE {
		endMin, _, _ = parseQuietHoursClock(defaultQuietHoursEnd)
	}
	if startMin == endMin {
		// Equal start and end defines an empty/ambiguous window; fail-open rather than muting 24/7.
		return false
	}
	if now.IsZero() {
		now = time.Now()
	}
	localNow := now.In(resolveQuietHoursLocation(prefs.QuietHoursTZ))
	curMin := localNow.Hour()*60 + localNow.Minute()
	if startMin < endMin {
		return curMin >= startMin && curMin < endMin
	}
	return curMin >= startMin || curMin < endMin
}

func isHighRiskPushPayload(payload pushPayload) bool {
	if strings.EqualFold(strings.TrimSpace(payload.Level), "critical") {
		return true
	}
	if payload.Meta != nil && strings.EqualFold(strings.TrimSpace(payload.Meta.RiskLevel), "high") {
		return true
	}
	return false
}

func isApprovalOrQuestionCategory(category string) bool {
	switch strings.ToLower(strings.TrimSpace(category)) {
	case pushCategoryApproval, pushCategoryQuestion:
		return true
	default:
		return false
	}
}

// shouldSuppressForQuietHours evaluates whether a push notification should be silenced
// during active Quiet Hours. Silent control pushes (e.g. approval dismissals) are never suppressed.
func shouldSuppressForQuietHours(prefs pushSettings, payload pushPayload, now time.Time) (bool, string) {
	if payload.Silent {
		return false, ""
	}
	if !isWithinQuietHours(prefs, now) {
		return false, ""
	}
	switch normalizeQuietHoursAllow(prefs.QuietHoursAllow) {
	case quietHoursAllowNone:
		return true, "quiet_hours_all"
	case quietHoursAllowApprovals:
		if isApprovalOrQuestionCategory(payload.Category) {
			return false, ""
		}
		return true, "quiet_hours_non_approval"
	default: // quietHoursAllowHighRisk
		if isHighRiskPushPayload(payload) {
			return false, ""
		}
		return true, "quiet_hours_non_high_risk"
	}
}
