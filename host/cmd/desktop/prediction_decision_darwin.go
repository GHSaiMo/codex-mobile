package main

import (
	"bufio"
	"bytes"
	"context"
	"errors"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"syscall"
	"time"
)

const decisionUUID = "[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}"
const decisionMarker = " info [cumberbatch] cumberbatch_safety_decision "

const (
	decisionPollFast        = 350 * time.Millisecond
	decisionPollSettled     = 1500 * time.Millisecond
	decisionSettleGrace     = 5 * time.Second
	maxDecisionScanPerTick  = 16 << 20
	maxDecisionAnchorSearch = 64
)

var decisionUUIDRe = regexp.MustCompile("^" + decisionUUID + "$")
var errDecisionLog = errors.New("cannot verify desktop prediction decision")

func trustedDecisionPath(info os.FileInfo) bool {
	stat, ok := info.Sys().(*syscall.Stat_t)
	return ok && stat.Uid == uint32(os.Geteuid()) && info.Mode().Perm()&0022 == 0
}

func decisionTime(line []byte) (time.Time, bool) {
	prefix, _, ok := bytes.Cut(line, []byte(" "))
	if !ok || len(prefix) < 20 || len(prefix) > 30 || prefix[len(prefix)-1] != 'Z' || len(prefix) > 20 && prefix[19] != '.' {
		return time.Time{}, false
	}
	when, err := time.Parse(time.RFC3339Nano, string(prefix))
	return when, err == nil
}

// Start near EOF in long-lived desktop logs. Only skip a prefix when a full
// timestamped record before this request is available as an anchor.
func decisionStart(f *os.File, size int64, since time.Time, r *bufio.Reader) int64 {
	const tail = 512 << 10
	if size <= tail {
		return 0
	}
	r.Reset(io.NewSectionReader(f, size-tail, tail))
	fragment, err := r.ReadSlice('\n')
	if err != nil {
		return 0
	}
	offset := size - tail + int64(len(fragment))
	for range maxDecisionAnchorSearch {
		line, err := r.ReadSlice('\n')
		if err != nil {
			return 0
		}
		offset += int64(len(line))
		when, ok := decisionTime(line)
		if !ok {
			continue
		}
		if when.Before(since) {
			return offset
		}
		return 0
	}
	return 0
}

type decisionOffset struct {
	complete, size int64
	modified       time.Time
}

type decisionDay struct {
	info  os.FileInfo
	names []string
}

// Appending to a file doesn't change the directory mtime. Enumerate names
// again on creation or rotation, but poll the known files on every tick.
func (d *decisionDay) refresh(root *os.Root, date string, files *regexp.Regexp) error {
	info, err := root.Lstat(date)
	if errors.Is(err, os.ErrNotExist) && d.info == nil {
		return nil
	}
	if err != nil || !info.IsDir() || !trustedDecisionPath(info) {
		return errDecisionLog
	}
	if d.info != nil && os.SameFile(d.info, info) && d.info.ModTime().Equal(info.ModTime()) {
		return nil
	}
	dir, err := root.OpenFile(date, os.O_RDONLY|syscall.O_DIRECTORY|syscall.O_NOFOLLOW, 0)
	if err != nil {
		return errDecisionLog
	}
	defer dir.Close()
	entries, err := dir.ReadDir(1025)
	if err != nil && err != io.EOF || len(entries) > 1024 {
		return errDecisionLog
	}
	d.info, d.names = info, d.names[:0]
	for _, entry := range entries {
		if entry.Type().IsRegular() && files.MatchString(entry.Name()) {
			if len(d.names) >= 64 {
				return errDecisionLog
			}
			d.names = append(d.names, filepath.Join(date, entry.Name()))
		}
	}
	return nil
}

type decisionWatch struct {
	since  time.Time
	thread string
	turn   string
	target []byte
	record func(bool)

	// Fields below are owned exclusively by the single watcher goroutine.
	published       bool
	publishedAt     time.Time
	caughtUp        bool
	batchDecisions  int
	batchSuppressed bool
}

func newDecisionWatch(since time.Time, thread, turn string, record func(bool)) *decisionWatch {
	if since.IsZero() || !decisionUUIDRe.MatchString(thread) || !decisionUUIDRe.MatchString(turn) || record == nil {
		return nil
	}
	return &decisionWatch{
		since:  since,
		thread: thread,
		turn:   turn,
		target: []byte(decisionMarker + "sourceThreadId=" + thread + " sourceTurnId=" + turn + " suppressed=false\n"),
		record: record,
	}
}

func (w *decisionWatch) observeLine(line []byte) {
	if !bytes.Contains(line, []byte(w.thread)) || !bytes.Contains(line, []byte(w.turn)) {
		return
	}
	when, ok := decisionTime(line)
	if ok && when.Before(w.since) {
		return
	}
	w.batchDecisions++
	if !ok || when.After(time.Now()) || !bytes.Equal(line[bytes.IndexByte(line, ' '):], w.target) {
		w.batchSuppressed = true
	}
}

// Watch the official GUI's decision for one sample. The callback receives
// suppression, not a rendering receipt. Never expose other diagnostic content.
func watchDecisions(ctx context.Context, logRoot string, guiPID int, since time.Time, thread, turn string, record func(bool)) error {
	w := newDecisionWatch(since, thread, turn, record)
	if w == nil {
		return errDecisionLog
	}
	list := []*decisionWatch{w}
	return watchDecisionSet(ctx, logRoot, guiPID, func() []*decisionWatch { return list }, nil)
}

// Share one root handle, one 256 KiB reader and one inode offset table across
// all active prediction samples for a single desktop PID.
func watchDecisionSet(
	ctx context.Context,
	logRoot string,
	guiPID int,
	snapshot func() []*decisionWatch,
	wake <-chan struct{},
) error {
	if guiPID <= 1 || snapshot == nil {
		return errDecisionLog
	}
	info, err := os.Lstat(logRoot)
	if err != nil || !info.IsDir() || !trustedDecisionPath(info) {
		return errDecisionLog
	}
	root, err := os.OpenRoot(logRoot)
	if err != nil {
		return errDecisionLog
	}
	defer root.Close()
	files := regexp.MustCompile("^codex-desktop-" + decisionUUID + "-" + strconv.Itoa(guiPID) + "-t[0-9]+-i[0-9]+-[a-zA-Z0-9._-]+-[0-9]+[.]log$")
	offsets := make(map[[2]uint64]decisionOffset)
	days := make(map[string]*decisionDay)
	// One shared buffer across all active threads. Startup diagnostics can contain 190 KiB records.
	r := bufio.NewReaderSize(nil, 256<<10)
	var prevToday string

	catchupFile := func(f *os.File, size int64, info os.FileInfo, upTo int64, newcomers []*decisionWatch, budget *int64) error {
		for _, w := range newcomers {
			if info.ModTime().Before(w.since) {
				continue
			}
			start := decisionStart(f, upTo, w.since, r)
			n := upTo - start
			if n <= 0 {
				continue
			}
			if n > *budget {
				return errDecisionLog
			}
			*budget -= n
			r.Reset(io.NewSectionReader(f, start, n))
			for ctx.Err() == nil {
				line, err := r.ReadSlice('\n')
				if err == io.EOF {
					if len(line) != 0 {
						return errDecisionLog
					}
					break
				}
				if err != nil {
					return errDecisionLog
				}
				if !bytes.Contains(line, []byte("cumberbatch_safety_decision")) {
					continue
				}
				w.observeLine(line)
			}
		}
		return ctx.Err()
	}

	readFile := func(name string, active, newcomers []*decisionWatch, earliest time.Time, budget *int64) error {
		f, err := root.OpenFile(name, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
		if err != nil {
			return errDecisionLog
		}
		defer f.Close()
		info, err := f.Stat()
		if err != nil || !info.Mode().IsRegular() || !trustedDecisionPath(info) {
			return errDecisionLog
		}
		st := info.Sys().(*syscall.Stat_t)
		if st.Nlink != 1 {
			return errDecisionLog
		}
		// Follow an inode across rotation and fail closed on truncation.
		key := [2]uint64{uint64(st.Dev), st.Ino}
		pos, seen := offsets[key]
		size := info.Size()
		if seen && len(newcomers) > 0 && pos.complete > 0 {
			if err := catchupFile(f, size, info, pos.complete, newcomers, budget); err != nil {
				return err
			}
		}
		if !seen {
			if info.ModTime().Before(earliest) {
				return nil
			}
			if len(offsets) >= 64 {
				return errDecisionLog
			}
			pos.complete = decisionStart(f, size, earliest, r)
		}
		if size == pos.size {
			if seen && !pos.modified.Equal(info.ModTime()) {
				return errDecisionLog
			}
			return nil
		}
		n := size - pos.complete
		if size < pos.size || n > *budget {
			return errDecisionLog
		}
		*budget -= n
		r.Reset(io.NewSectionReader(f, pos.complete, n))
		for ctx.Err() == nil {
			line, err := r.ReadSlice('\n')
			if err == io.EOF {
				if pos.complete+int64(len(line)) != size {
					return errDecisionLog
				}
				// Re-read a split line only after more data arrives.
				offsets[key] = decisionOffset{pos.complete, size, info.ModTime()}
				return nil
			}
			if err != nil {
				return errDecisionLog
			}
			pos.complete += int64(len(line))
			if !bytes.Contains(line, []byte("cumberbatch_safety_decision")) {
				continue
			}
			for _, w := range active {
				w.observeLine(line)
			}
		}
		return ctx.Err()
	}

	timer := time.NewTimer(decisionPollFast)
	defer timer.Stop()
	for ctx.Err() == nil {
		active := snapshot()
		if len(active) == 0 {
			return nil
		}
		now := time.Now()
		earliest := active[0].since
		var newcomers []*decisionWatch
		dateOrder := make([]string, 0, len(active)+2)
		neededDates := make(map[string]struct{}, len(active)+2)
		addDate := func(d string) {
			if _, ok := neededDates[d]; !ok {
				neededDates[d] = struct{}{}
				dateOrder = append(dateOrder, d)
			}
		}
		for _, w := range active {
			w.batchDecisions, w.batchSuppressed = 0, false
			if w.since.Before(earliest) {
				earliest = w.since
			}
			if !w.caughtUp {
				newcomers = append(newcomers, w)
			}
			addDate(w.since.UTC().Format("2006/01/02"))
		}
		today := now.UTC().Format("2006/01/02")
		if prevToday != "" && prevToday != today {
			addDate(prevToday)
		}
		addDate(today)
		prevToday = today
		for date := range days {
			if _, keep := neededDates[date]; !keep {
				delete(days, date)
			}
		}

		// Bound per-tick scan volume rather than lifetime cumulative log traffic,
		// so long-lived confirmed suggestions survive routine desktop logging.
		budget := int64(maxDecisionScanPerTick)
		for _, date := range dateOrder {
			day := days[date]
			if day == nil {
				day = &decisionDay{}
				days[date] = day
			}
			if err := day.refresh(root, date, files); err != nil {
				return err
			}
			for _, name := range day.names {
				if err := readFile(name, active, newcomers, earliest, &budget); err != nil {
					return err
				}
			}
		}
		for _, w := range newcomers {
			w.caughtUp = true
		}

		// No partial tail may conceal a conflicting decision in this batch.
		// A second decision, including another allow, revokes the first.
		anyDecision := false
		for _, w := range active {
			if w.batchDecisions > 0 {
				anyDecision = true
				break
			}
		}
		if anyDecision && ctx.Err() == nil {
			for _, pos := range offsets {
				if pos.complete != pos.size {
					return errDecisionLog
				}
			}
			doneAt := time.Now()
			for _, w := range active {
				if w.batchDecisions == 0 {
					continue
				}
				suppress := w.published || w.batchDecisions != 1 || w.batchSuppressed
				w.published = true
				if w.publishedAt.IsZero() {
					w.publishedAt = doneAt
				}
				w.record(suppress)
			}
		}

		// Poll at 350ms while any sample awaits confirmation or is freshly
		// published, then back off to 1.5s once all active offers settle.
		interval := decisionPollSettled
		pollNow := time.Now()
		for _, w := range active {
			if !w.published || pollNow.Sub(w.publishedAt) < decisionSettleGrace {
				interval = decisionPollFast
				break
			}
		}
		if !timer.Stop() {
			select {
			case <-timer.C:
			default:
			}
		}
		timer.Reset(interval)
		select {
		case <-ctx.Done():
		case <-wake:
		case <-timer.C:
		}
	}
	return ctx.Err()
}
