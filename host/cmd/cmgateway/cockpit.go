package main

import (
	"context"
	"regexp"
	"strings"
	"sync"
	"time"
	"unicode"
	"unicode/utf8"
)

const maxCockpitAccounts = 32

type cockpitAccount struct{ ID, Email, Plan string }
type cockpitWindow struct {
	RemainingPercent *int
	ResetAt          int64
	WindowMinutes    int
}
type cockpitQuota struct {
	Status    string
	UpdatedAt int64
	Data      struct {
		Hourly, Weekly        *cockpitWindow
		ResetCreditsAvailable *int
	}
}
type cockpitReader interface {
	accounts(context.Context) ([]cockpitAccount, error)
	quota(context.Context, string) (cockpitQuota, error)
}
type backupAccount struct {
	Number int    `json:"number"`
	Label  string `json:"label,omitempty"`
	Status string `json:"status"`
	quotaSummary
}
type cockpitReport struct {
	Status       string          `json:"status"`
	CurrentLabel string          `json:"currentLabel,omitempty"`
	Backups      []backupAccount `json:"backups"`
	Partial      bool            `json:"partial,omitempty"`
}

var cockpitID = regexp.MustCompile(`^[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}$`)

func validCockpitID(id string) bool { return cockpitID.MatchString(id) }
func maskEmail(email string) string {
	name, host, ok := strings.Cut(strings.TrimSpace(email), "@")
	if !ok || len(name) == 0 || len(host) == 0 || strings.Contains(host, "@") {
		return ""
	}
	letter := func(s string) string {
		r, n := utf8.DecodeRuneInString(s)
		if n < len(s) && (unicode.IsLetter(r) || unicode.IsDigit(r)) {
			return string(r)
		}
		return ""
	}
	return letter(name) + "•••@" + letter(host) + "•••"
}
func (w *cockpitWindow) summary() *window {
	if w == nil || w.RemainingPercent == nil || *w.RemainingPercent < 0 || *w.RemainingPercent > 100 {
		return nil
	}
	// Cockpit uses "hourly" as a slot name even for week- and month-long plans.
	return quotaWindow(100-*w.RemainingPercent, w.WindowMinutes, w.ResetAt)
}

func savedQuota(q cockpitQuota, plan string) (quotaSummary, string) {
	value := quotaSummary{Plan: planName(plan)}
	switch q.Status {
	case "available", "stale":
		value.Primary = q.Data.Hourly.summary()
		value.Secondary = q.Data.Weekly.summary()
		value.Resets = validResetCount(q.Data.ResetCreditsAvailable)
		if q.UpdatedAt > 0 && q.UpdatedAt <= 253402300799 {
			value.Updated = q.UpdatedAt
		}
		if value.Primary == nil && value.Secondary == nil && value.Resets == nil {
			return value, "unavailable"
		}
		return value, q.Status
	case "failed":
		return value, "failed"
	default:
		return value, "unavailable"
	}
}

func readCockpit(ctx context.Context, reader cockpitReader, email string) (cockpitReport, error) {
	out := cockpitReport{Status: "unavailable", Backups: []backupAccount{}}
	rows, err := reader.accounts(ctx)
	if err != nil {
		return out, err
	}
	out.Status = "available"
	email = strings.TrimSpace(email)
	out.CurrentLabel = maskEmail(email)
	var ids []string
	seen := make(map[string]bool)
	for _, row := range rows {
		if strings.EqualFold(strings.TrimSpace(row.Email), email) && email != "" {
			// Account IDs from the two applications are unrelated. When a
			// mailbox has several workspaces don't mislabel one as a backup.
			continue
		}
		if !validCockpitID(row.ID) || seen[row.ID] {
			out.Partial = true
			continue
		}
		if len(ids) >= maxCockpitAccounts {
			out.Partial = true
			break
		}
		seen[row.ID] = true
		ids = append(ids, row.ID)
		out.Backups = append(out.Backups, backupAccount{Number: len(ids), Label: maskEmail(row.Email), Status: "unavailable", quotaSummary: quotaSummary{Plan: planName(row.Plan)}})
	}
	// Two local readers at most. No background polling and no --refresh.
	var wg sync.WaitGroup
	var partial [2]bool
	for worker := 0; worker < 2; worker++ {
		wg.Add(1)
		go func(worker int) {
			defer wg.Done()
			for i := worker; i < len(ids); i += 2 {
				if ctx.Err() != nil {
					partial[worker] = true
					break
				}
				q, err := reader.quota(ctx, ids[i])
				if err != nil {
					out.Backups[i].Status = "failed"
					partial[worker] = true
					continue
				}
				item := &out.Backups[i]
				item.quotaSummary, item.Status = savedQuota(q, item.Plan)
			}
		}(worker)
	}
	wg.Wait()
	out.Partial = out.Partial || partial[0] || partial[1]
	return out, nil
}

// The cache stores only the filtered report, never CLI output or account IDs.
// Collapse simultaneous reads so one paired client cannot spawn many CLIs.
type cockpitCache struct {
	mu      sync.Mutex
	account string
	report  cockpitReport
	expires time.Time
	pending chan struct{}
}

func (cache *cockpitCache) get(ctx context.Context, key string, load func() cockpitReport) (cockpitReport, error) {
	for {
		cache.mu.Lock()
		if cache.account == key && time.Now().Before(cache.expires) {
			value := cache.report
			cache.mu.Unlock()
			return value, nil
		}
		if ready := cache.pending; ready != nil {
			cache.mu.Unlock()
			select {
			case <-ready:
				continue
			case <-ctx.Done():
				return cockpitReport{}, ctx.Err()
			}
		}
		cache.pending = make(chan struct{})
		cache.mu.Unlock()
		value := load()
		cache.mu.Lock()
		if ctx.Err() == nil {
			ttl := 60 * time.Second
			if value.Status != "available" || value.Partial {
				ttl = 10 * time.Second
			}
			cache.account, cache.report, cache.expires = key, value, time.Now().Add(ttl)
		}
		close(cache.pending)
		cache.pending = nil
		cache.mu.Unlock()
		return value, ctx.Err()
	}
}

func (g *gateway) cockpitQuotas(ctx context.Context, c *rpc, a access) (cockpitReport, error) {
	if a.Scope != "*" || a.Account == "" || !a.CockpitQuotas {
		return cockpitReport{}, errDenied
	}
	return g.cockpit.get(ctx, a.Account, func() cockpitReport {
		out := cockpitReport{Status: "missing", Backups: []backupAccount{}}
		bin := cockpitExecutable()
		if bin == "" {
			return out
		}
		auth := c.identity()
		if auth.key() != a.Account {
			out.Status = "unavailable"
			return out
		}
		ctx, cancel := context.WithTimeout(ctx, 6*time.Second)
		defer cancel()
		out, _ = readCockpit(ctx, cockpitCLI(bin), auth.Email)
		return out
	})
}
