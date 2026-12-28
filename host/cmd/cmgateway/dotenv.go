package main

import (
	"bufio"
	"log"
	"os"
	"path/filepath"
	"strings"
)

var blockedDotEnvExact = map[string]bool{
	"PATH":                              true,
	"HOME":                              true,
	"USER":                              true,
	"LOGNAME":                           true,
	"SHELL":                             true,
	"TMPDIR":                            true,
	"TEMP":                              true,
	"TMP":                               true,
	"SYSTEMROOT":                        true,
	"WINDIR":                            true,
	"COMSPEC":                           true,
	"PATHEXT":                           true,
	"GODEBUG":                           true,
	"GOTOOLCHAIN":                       true,
	"CODEX_CLI_PATH":                    true,
	"CODEX_APP_SERVER_WS_URL":           true,
	"CODEX_APP_SERVER_USE_LOCAL_DAEMON": true,
	"CODEX_APP_RUNTIME_CLI_PATH":        true,
	"CM_REAL_CODEX":                     true,
	"CM_RUNTIME_DIR":                    true,
	"MODEX_DESKTOP_ONCE":                true,
}

func isValidDotEnvKey(key string) bool {
	if key == "" || len(key) > 128 {
		return false
	}
	for i := 0; i < len(key); i++ {
		c := key[i]
		isLetter := (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c == '_'
		isDigit := c >= '0' && c <= '9'
		if i == 0 && !isLetter {
			return false
		}
		if !isLetter && !isDigit {
			return false
		}
	}
	return true
}

func isBlockedDotEnvKey(key string) bool {
	upper := strings.ToUpper(key)
	if blockedDotEnvExact[upper] {
		return true
	}
	return strings.HasPrefix(upper, "DYLD_") || strings.HasPrefix(upper, "LD_")
}

func parseDotEnvLine(raw string) (key, val string, ok bool) {
	line := strings.TrimSpace(strings.TrimPrefix(raw, "\uFEFF"))
	if line == "" || strings.HasPrefix(line, "#") {
		return "", "", false
	}
	if strings.HasPrefix(line, "export ") || strings.HasPrefix(line, "export\t") {
		line = strings.TrimSpace(line[len("export"):])
	}
	eq := strings.IndexByte(line, '=')
	if eq <= 0 {
		return "", "", false
	}
	key = strings.TrimSpace(line[:eq])
	if !isValidDotEnvKey(key) {
		return "", "", false
	}
	val = strings.TrimSpace(line[eq+1:])
	if len(val) >= 2 && ((val[0] == '"' && val[len(val)-1] == '"') || (val[0] == '\'' && val[len(val)-1] == '\'')) {
		val = val[1 : len(val)-1]
	} else if idx := strings.Index(val, " #"); idx >= 0 {
		val = strings.TrimSpace(val[:idx])
	} else if idx := strings.Index(val, "\t#"); idx >= 0 {
		val = strings.TrimSpace(val[:idx])
	}
	return key, val, true
}

// loadDotEnv loads key-value pairs from optional MODEX_ENV and ~/.codex-mobile/.env
// into process environment variables that are not already set, matching Multigravity's
// ~/.multigravity/.env convention so users on macOS LaunchAgent and Windows do not need
// to hand-edit plist or system environment variables.
func loadDotEnv(dir string) []string {
	var paths []string
	if custom := strings.TrimSpace(os.Getenv("MODEX_ENV")); custom != "" {
		paths = append(paths, custom)
	}
	if strings.TrimSpace(dir) != "" {
		paths = append(paths, filepath.Join(dir, ".env"))
	}
	seen := make(map[string]bool, len(paths))
	var applied []string
	for _, p := range paths {
		clean := filepath.Clean(p)
		if seen[clean] {
			continue
		}
		seen[clean] = true
		applied = append(applied, loadDotEnvFile(clean)...)
	}
	return applied
}

func loadDotEnvFile(path string) []string {
	fi, err := os.Lstat(path)
	if err != nil {
		return nil
	}
	if !fi.Mode().IsRegular() || fi.Mode()&os.ModeSymlink != 0 {
		return nil
	}
	if !verifyAndRestrictDotEnvFile(path, fi) {
		return nil
	}
	f, err := os.Open(path)
	if err != nil {
		return nil
	}
	defer f.Close()

	var loaded []string
	scanner := bufio.NewScanner(f)
	scanner.Buffer(make([]byte, 0, 8192), 64*1024)
	for scanner.Scan() {
		key, val, ok := parseDotEnvLine(scanner.Text())
		if !ok || isBlockedDotEnvKey(key) {
			continue
		}
		if os.Getenv(key) == "" {
			if os.Setenv(key, val) == nil {
				loaded = append(loaded, key)
			}
		}
	}
	if len(loaded) > 0 {
		log.Printf("env: loaded %d key(s) from %s", len(loaded), filepath.Base(path))
	}
	return loaded
}
