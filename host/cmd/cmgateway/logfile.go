package main

import (
	"bytes"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"sync"
)

const (
	maxGatewayLogBytes = 2 << 20 // 2 MiB active file (+1 rotated .1 backup = 4 MiB hard cap)
	defaultLogTailLines = 80
	maxLogTailLines     = 2000
)

func gatewayLogPath(dir string) string {
	return filepath.Join(stateDir(dir), "gateway.log")
}

type rotatingLogWriter struct {
	mu       sync.Mutex
	path     string
	maxBytes int64
	file     *os.File
	size     int64
	closed   bool
}

func openRotatingLog(path string, maxBytes int64) (*rotatingLogWriter, error) {
	if maxBytes <= 0 {
		maxBytes = maxGatewayLogBytes
	}
	if fi, err := os.Lstat(path); err == nil {
		if fi.IsDir() || fi.Mode()&os.ModeSymlink != 0 {
			return nil, errors.New("refusing non-regular gateway log path")
		}
	}
	f, err := os.OpenFile(path, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0600)
	if err != nil {
		return nil, err
	}
	if runtime.GOOS != "windows" {
		_ = os.Chmod(path, 0600)
	}
	var size int64
	if st, err := f.Stat(); err == nil {
		size = st.Size()
	}
	return &rotatingLogWriter{
		path:     path,
		maxBytes: maxBytes,
		file:     f,
		size:     size,
	}, nil
}

func (w *rotatingLogWriter) Write(p []byte) (int, error) {
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.closed {
		return 0, os.ErrClosed
	}
	if w.file == nil {
		if err := w.reopenLocked(); err != nil {
			return 0, err
		}
	}
	if w.size > 0 && w.size+int64(len(p)) > w.maxBytes {
		if err := w.rotateLocked(); err != nil && w.file == nil {
			return 0, err
		}
	}
	n, err := w.file.Write(p)
	w.size += int64(n)
	return n, err
}

func (w *rotatingLogWriter) reopenLocked() error {
	if fi, err := os.Lstat(w.path); err == nil {
		if fi.IsDir() || fi.Mode()&os.ModeSymlink != 0 {
			return errors.New("refusing non-regular gateway log path")
		}
	}
	f, err := os.OpenFile(w.path, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0600)
	if err != nil {
		return err
	}
	if runtime.GOOS != "windows" {
		_ = os.Chmod(w.path, 0600)
	}
	var size int64
	if st, err := f.Stat(); err == nil {
		size = st.Size()
	}
	w.file = f
	w.size = size
	return nil
}

func (w *rotatingLogWriter) rotateLocked() error {
	backup := w.path + ".1"
	if fi, err := os.Lstat(backup); err == nil && (fi.IsDir() || fi.Mode()&os.ModeSymlink != 0) {
		return errors.New("refusing non-regular backup log path")
	}
	if w.file != nil {
		_ = w.file.Close()
		w.file = nil
	}
	_ = os.Remove(backup)
	_ = os.Rename(w.path, backup)
	f, err := os.OpenFile(w.path, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0600)
	if err != nil {
		return err
	}
	if runtime.GOOS != "windows" {
		_ = os.Chmod(w.path, 0600)
	}
	w.file = f
	w.size = 0
	return nil
}

func (w *rotatingLogWriter) Close() error {
	w.mu.Lock()
	defer w.mu.Unlock()
	w.closed = true
	if w.file == nil {
		return nil
	}
	err := w.file.Close()
	w.file = nil
	return err
}

// setupGatewayLog tees standard Go logs to stderr and a private, size-bounded
// rotating file under the gateway state directory so background LaunchAgent and
// Windows modex-agent instances preserve disconnect and slow-probe diagnostics.
func setupGatewayLog(dir string) io.Closer {
	if err := prepareState(dir); err != nil {
		return nil
	}
	rw, err := openRotatingLog(gatewayLogPath(dir), maxGatewayLogBytes)
	if err != nil {
		return nil
	}
	log.SetOutput(io.MultiWriter(os.Stderr, rw))
	return rw
}

func readFileTailBytes(path string, maxBytes int64) ([]byte, error) {
	fi, err := os.Lstat(path)
	if err != nil {
		return nil, err
	}
	if !fi.Mode().IsRegular() || fi.Mode()&os.ModeSymlink != 0 {
		return nil, errors.New("refusing non-regular log file")
	}
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	size := fi.Size()
	if size <= maxBytes {
		return io.ReadAll(io.LimitReader(f, maxBytes))
	}
	if _, err := f.Seek(size-maxBytes, io.SeekStart); err != nil {
		return nil, err
	}
	data, err := io.ReadAll(io.LimitReader(f, maxBytes))
	if err != nil {
		return nil, err
	}
	// Drop partial first line when seeking mid-file.
	if nl := bytes.IndexByte(data, '\n'); nl >= 0 && nl+1 < len(data) {
		data = data[nl+1:]
	}
	return data, nil
}

func readGatewayLogTail(dir string, lines int) (string, error) {
	if lines <= 0 {
		lines = defaultLogTailLines
	}
	if lines > maxLogTailLines {
		lines = maxLogTailLines
	}
	const maxReadBytes = 512 << 10
	path := gatewayLogPath(dir)
	raw, err := readFileTailBytes(path, maxReadBytes)
	if err != nil {
		if os.IsNotExist(err) {
			return "", nil
		}
		return "", err
	}
	text := strings.TrimRight(string(raw), "\r\n")
	if text == "" {
		return "", nil
	}
	all := strings.Split(text, "\n")
	if len(all) > lines {
		all = all[len(all)-lines:]
	}
	return strings.Join(all, "\n") + "\n", nil
}

func runModexLogs(dir string, args []string, stdout io.Writer) error {
	const usage = "用法: modex logs [-n 行数] [--path]\n查看最近的 Modex 网关诊断日志（默认 80 行）。"
	fs := flag.NewFlagSet("logs", flag.ContinueOnError)
	fs.SetOutput(io.Discard)
	lines := fs.Int("n", defaultLogTailLines, "number of lines")
	linesLong := fs.Int("lines", defaultLogTailLines, "number of lines")
	showPath := fs.Bool("path", false, "print log path")
	helpShort := fs.Bool("h", false, "help")
	helpLong := fs.Bool("help", false, "help")
	if err := fs.Parse(args); err != nil {
		return fmt.Errorf("%v\n%s", err, usage)
	}
	if *helpShort || *helpLong {
		_, _ = fmt.Fprintln(stdout, usage)
		return nil
	}
	count := *lines
	if *linesLong != defaultLogTailLines {
		count = *linesLong
	}
	for _, raw := range fs.Args() {
		arg := strings.TrimSpace(raw)
		if arg == "help" {
			_, _ = fmt.Fprintln(stdout, usage)
			return nil
		}
		n, err := strconv.Atoi(arg)
		if err != nil || n <= 0 {
			return fmt.Errorf("无效的参数 %q\n%s", arg, usage)
		}
		count = n
	}
	path := gatewayLogPath(dir)
	if *showPath {
		_, _ = fmt.Fprintln(stdout, path)
		return nil
	}
	out, err := readGatewayLogTail(dir, count)
	if err != nil {
		return err
	}
	if out == "" {
		_, _ = fmt.Fprintf(stdout, "暂无日志（日志路径：%s）。重启网关后将自动记录慢查询与断线诊断信息。\n", path)
		return nil
	}
	_, _ = io.WriteString(stdout, out)
	return nil
}
