package main

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestPredictionDecisionScope(t *testing.T) {
	root := t.TempDir()
	now := time.Now().UTC().Add(-time.Second)
	day := filepath.Join(root, now.Format("2006/01/02"))
	if err := os.MkdirAll(day, 0700); err != nil {
		t.Fatal(err)
	}
	const thread = "01234567-89ab-4cde-9000-000000000001"
	const turn = "01234567-89ab-4cde-9000-000000000002"
	name := filepath.Join(day, "codex-desktop-"+thread+"-4231-t2-i14-local-0.log")
	fields := decisionMarker + "sourceThreadId=" + thread + " sourceTurnId=" + turn + " suppressed=false"
	allow := now.Format(time.RFC3339Nano) + fields + "\n"
	write := func(path, text string) {
		t.Helper()
		if err := os.WriteFile(path, []byte(text), 0600); err != nil {
			t.Fatal(err)
		}
	}
	other := strings.Replace(name, "-4231-", "-42310-", 1)
	write(other, allow)
	if err := os.Symlink(other, strings.Replace(name, "-0.log", "-2.log", 1)); err != nil {
		t.Fatal(err)
	}
	write(name, strings.Repeat("x", 200<<10)+"\n"+now.Add(-time.Minute).Format(time.RFC3339Nano)+fields+"\n"+
		strings.Replace(allow, turn, thread, 1)+strings.Replace(allow, thread, turn, 1)+allow)
	ctx, cancel := context.WithTimeout(t.Context(), 4*time.Second)
	defer cancel()
	n := 0
	err := watchDecisions(ctx, root, 4231, now, thread, turn, func(suppressed bool) {
		n++
		switch n {
		case 1:
			if suppressed {
				t.Fatal("valid decision rejected")
			}
			if err := os.Rename(name, strings.Replace(name, "-0.log", "-1.log", 1)); err != nil {
				t.Fatal(err)
			}
			write(name, strings.Replace(allow, "false", "true", 1))
		case 2:
			if !suppressed {
				t.Fatal("suppression ignored after rotation")
			}
			cancel()
		default:
			t.Fatal("duplicate decision")
		}
	})
	if n != 2 || !errors.Is(err, context.Canceled) {
		t.Fatal("missing decisions", n, err)
	}
	write(strings.Replace(name, "-4231-", "-8123-", 1), strings.Repeat("x", 256<<10)+allow)
	ctx, cancel = context.WithTimeout(t.Context(), time.Second)
	defer cancel()
	err = watchDecisions(ctx, root, 8123, now, thread, turn, func(bool) {
		t.Fatal("oversized record treated as a new decision")
	})
	if !errors.Is(err, errDecisionLog) {
		t.Fatal("invalid record did not fail closed")
	}
}

func TestPredictionDecisionBatch(t *testing.T) {
	const thread = "01234567-89ab-4cde-9000-000000000001"
	const turn = "01234567-89ab-4cde-9000-000000000002"
	now := time.Now().UTC()
	// Scan the two days in a known order, independent of directory ordering.
	since := now.Add(-24 * time.Hour)
	allow := now.Format(time.RFC3339Nano) + decisionMarker + "sourceThreadId=" + thread + " sourceTurnId=" + turn + " suppressed=false\n"
	for _, tc := range []struct {
		name, first, second string
		wantErr             bool
	}{
		{"duplicate across files", allow, allow, false},
		{"later suppression", allow, strings.Replace(allow, "false", "true", 1), false},
		{"same file suppression", allow + strings.Replace(allow, "false", "true", 1), "", false},
		{"malformed", strings.Replace(allow, "false", "false extra=1", 1), "", false},
		{"embedded diagnostic", "unrelated event " + allow, "", false},
		{"malformed duplicate", allow, "invalid " + allow, false},
		{"partial duplicate", allow, strings.TrimSuffix(allow, "\n"), true},
		{"future timestamp", strings.Replace(allow, now.Format(time.RFC3339Nano), now.Add(time.Hour).Format(time.RFC3339Nano), 1), "", false},
		{"later read failure", allow, strings.Repeat("x", 256<<10), true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			root := t.TempDir()
			for day, body := range map[time.Time]string{since: tc.first, now: tc.second} {
				dir := filepath.Join(root, day.Format("2006/01/02"))
				if err := os.MkdirAll(dir, 0700); err != nil {
					t.Fatal(err)
				}
				if err := os.WriteFile(filepath.Join(dir, "codex-desktop-"+thread+"-4231-t2-i14-local-0.log"), []byte(body), 0600); err != nil {
					t.Fatal(err)
				}
			}
			ctx, cancel := context.WithTimeout(t.Context(), 2*time.Second)
			defer cancel()
			calls := 0
			err := watchDecisions(ctx, root, 4231, since, thread, turn, func(suppressed bool) {
				calls++
				if !suppressed || tc.wantErr {
					t.Fatal("published an unsafe or incomplete scan")
				}
				cancel()
			})
			if tc.wantErr {
				if !errors.Is(err, errDecisionLog) || calls != 0 {
					t.Fatal("expected a failed scan without a callback")
				}
			} else if !errors.Is(err, context.Canceled) || calls != 1 {
				t.Fatal("expected one suppression for this scan")
			}
		})
	}
}

func TestPredictionDecisionTail(t *testing.T) {
	root := t.TempDir()
	const thread = "01234567-89ab-4cde-9000-000000000003"
	const turn = "01234567-89ab-4cde-9000-000000000004"
	now := time.Now().UTC().Add(-time.Second)
	day := filepath.Join(root, now.Format("2006/01/02"))
	if err := os.MkdirAll(day, 0700); err != nil {
		t.Fatal(err)
	}
	name := filepath.Join(day, "codex-desktop-"+thread+"-4231-t0-i0-local-0.log")
	f, err := os.OpenFile(name, os.O_CREATE|os.O_WRONLY, 0600)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	// Simulate an existing log larger than the per-watch read budget.
	if _, err := f.Seek(32<<20, 0); err != nil {
		t.Fatal(err)
	}
	old := now.Add(-time.Minute).Format(time.RFC3339Nano) + " info [fixture] other\n"
	allow := now.Format(time.RFC3339Nano) + decisionMarker + "sourceThreadId=" + thread + " sourceTurnId=" + turn + " suppressed=false\n"
	if _, err := f.WriteString(strings.Repeat(old, (512<<10)/len(old)+3) + allow); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(t.Context(), 2*time.Second)
	defer cancel()
	calls := 0
	err = watchDecisions(ctx, root, 4231, now, thread, turn, func(suppressed bool) {
		calls++
		if calls == 1 {
			if suppressed {
				t.Fatal("decision in log tail was rejected")
			}
			if _, err := f.WriteString(allow); err != nil {
				t.Fatal(err)
			}
			return
		}
		if !suppressed {
			t.Fatal("duplicate in a later poll was accepted")
		}
		cancel()
	})
	if !errors.Is(err, context.Canceled) || calls != 2 {
		t.Fatal("expected an allow followed by a withdrawal", err)
	}
	// An untrusted file can never grant a decision.
	if err := f.Chmod(0666); err != nil {
		t.Fatal(err)
	}
	ctx, cancel = context.WithTimeout(t.Context(), time.Second)
	defer cancel()
	err = watchDecisions(ctx, root, 4231, now, thread, turn, func(bool) {
		t.Fatal("accepted an untrusted log")
	})
	if !errors.Is(err, errDecisionLog) {
		t.Fatal("expected untrusted log to fail closed")
	}
}

func TestPredictionDecisionSustainedTraffic(t *testing.T) {
	root := t.TempDir()
	const thread = "01234567-89ab-4cde-9000-000000000005"
	const turn = "01234567-89ab-4cde-9000-000000000006"
	now := time.Now().UTC().Add(-time.Second)
	day := filepath.Join(root, now.Format("2006/01/02"))
	if err := os.MkdirAll(day, 0700); err != nil {
		t.Fatal(err)
	}
	name := filepath.Join(day, "codex-desktop-"+thread+"-4231-t0-i0-local-0.log")
	f, err := os.OpenFile(name, os.O_CREATE|os.O_WRONLY, 0600)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	allow := now.Format(time.RFC3339Nano) + decisionMarker + "sourceThreadId=" + thread + " sourceTurnId=" + turn + " suppressed=false\n"
	deny := now.Format(time.RFC3339Nano) + decisionMarker + "sourceThreadId=" + thread + " sourceTurnId=" + turn + " suppressed=true\n"
	if _, err := f.WriteString(allow); err != nil {
		t.Fatal(err)
	}
	// Write >16 MiB cumulatively across separate polls after confirmation so a
	// per-tick budget stays healthy while routine desktop logs grow.
	chunk := strings.Repeat(now.Format(time.RFC3339Nano)+" info [other] "+strings.Repeat("a", 1000)+"\n", 4500) // ~4.6 MiB per write
	ctx, cancel := context.WithTimeout(t.Context(), 8*time.Second)
	defer cancel()
	calls := 0
	doneWriting := make(chan struct{})
	err = watchDecisions(ctx, root, 4231, now, thread, turn, func(suppressed bool) {
		calls++
		switch calls {
		case 1:
			if suppressed {
				t.Fatal("initial allow rejected")
			}
			go func() {
				defer close(doneWriting)
				for range 4 {
					if _, err := f.WriteString(chunk); err != nil {
						return
					}
					time.Sleep(450 * time.Millisecond)
				}
				_, _ = f.WriteString(deny)
			}()
		case 2:
			if !suppressed {
				t.Fatal("late suppression ignored after >16 MiB cumulative log growth")
			}
			cancel()
		default:
			t.Fatal("unexpected callback")
		}
	})
	<-doneWriting
	if !errors.Is(err, context.Canceled) || calls != 2 {
		t.Fatalf("expected confirmed offer to survive >16 MiB cumulative logs then revoke cleanly: calls=%d err=%v", calls, err)
	}
}

func TestPredictionDecisionMultilineAnchor(t *testing.T) {
	root := t.TempDir()
	const thread = "01234567-89ab-4cde-9000-000000000007"
	const turn = "01234567-89ab-4cde-9000-000000000008"
	now := time.Now().UTC().Add(-time.Second)
	day := filepath.Join(root, now.Format("2006/01/02"))
	if err := os.MkdirAll(day, 0700); err != nil {
		t.Fatal(err)
	}
	name := filepath.Join(day, "codex-desktop-"+thread+"-4231-t0-i0-local-0.log")
	f, err := os.OpenFile(name, os.O_CREATE|os.O_WRONLY, 0600)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if _, err := f.Seek(32<<20, 0); err != nil {
		t.Fatal(err)
	}
	// Place untimestamped stack-trace lines across the 512 KiB tail boundary before a valid old anchor.
	stackLines := strings.Repeat("    at worker.js:42:13\n", 15)
	old := now.Add(-time.Minute).Format(time.RFC3339Nano) + " info [fixture] other\n"
	allow := now.Format(time.RFC3339Nano) + decisionMarker + "sourceThreadId=" + thread + " sourceTurnId=" + turn + " suppressed=false\n"
	// Keep post-stack bytes slightly under 512 KiB so size-512KiB lands right inside stackLines.
	if _, err := f.WriteString(stackLines + strings.Repeat(old, (511<<10)/len(old)) + allow); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(t.Context(), 2*time.Second)
	defer cancel()
	allowed := false
	err = watchDecisions(ctx, root, 4231, now, thread, turn, func(suppressed bool) {
		if suppressed {
			t.Fatal("decision after stack-trace tail anchor rejected")
		}
		allowed = true
		cancel()
	})
	if !allowed || !errors.Is(err, context.Canceled) {
		t.Fatalf("expected decision to anchor past stack trace lines: allowed=%v err=%v", allowed, err)
	}
}
