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
	line, err := r.ReadSlice('\n')
	if when, ok := decisionTime(line); err != nil || !ok || !when.Before(since) {
		return 0
	}
	return size - tail + int64(len(fragment)+len(line))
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

// Watch the official GUI's decision for one sample. The callback receives
// suppression, not a rendering receipt. Never expose other diagnostic content.
func watchDecisions(ctx context.Context, logRoot string, guiPID int, since time.Time, thread, turn string, record func(bool)) error {
	id := regexp.MustCompile("^" + decisionUUID + "$")
	if guiPID <= 1 || since.IsZero() || !id.MatchString(thread) || !id.MatchString(turn) || record == nil {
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
	target := []byte(decisionMarker + "sourceThreadId=" + thread + " sourceTurnId=" + turn + " suppressed=false\n")
	offsets := make(map[[2]uint64]decisionOffset)
	budget := int64(16 << 20)
	// One buffer per watch. Startup diagnostics can contain 190 KiB records.
	r := bufio.NewReaderSize(nil, 256<<10)
	var decisions int
	var suppressed bool
	read := func(name string) error {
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
		if !seen {
			if info.ModTime().Before(since) {
				return nil
			}
			if len(offsets) >= 64 {
				return errDecisionLog
			}
			pos.complete = decisionStart(f, size, since, r)
		}
		if size == pos.size {
			if seen && !pos.modified.Equal(info.ModTime()) {
				return errDecisionLog
			}
			return nil
		}
		n := size - pos.complete
		if size < pos.size || n > budget {
			return errDecisionLog
		}
		budget -= n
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
			if !bytes.Contains(line, []byte("cumberbatch_safety_decision")) || !bytes.Contains(line, []byte(thread)) || !bytes.Contains(line, []byte(turn)) {
				continue
			}
			when, ok := decisionTime(line)
			if ok && when.Before(since) {
				continue
			}
			decisions++
			suppressed = !ok || when.After(time.Now()) || !bytes.Equal(line[bytes.IndexByte(line, ' '):], target)
		}
		return ctx.Err()
	}
	var published bool
	var days [2]decisionDay
	first := since.UTC().Format("2006/01/02")
	ticker := time.NewTicker(350 * time.Millisecond)
	defer ticker.Stop()
	for ctx.Err() == nil {
		decisions, suppressed = 0, false
		for i, date := range [2]string{first, time.Now().UTC().Format("2006/01/02")} {
			if i == 1 && first == date {
				break
			}
			if err := days[i].refresh(root, date, files); err != nil {
				return err
			}
			for _, name := range days[i].names {
				if err := read(name); err != nil {
					return err
				}
			}
		}
		// No partial tail may conceal a conflicting decision in this batch.
		// A second decision, including another allow, revokes the first.
		if decisions > 0 && ctx.Err() == nil {
			for _, pos := range offsets {
				if pos.complete != pos.size {
					return errDecisionLog
				}
			}
			record(published || decisions != 1 || suppressed)
			published = true
		}
		select {
		case <-ctx.Done():
		case <-ticker.C:
		}
	}
	return ctx.Err()
}
