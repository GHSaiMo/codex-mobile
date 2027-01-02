package main

import (
	"archive/tar"
	"archive/zip"
	"compress/gzip"
	"context"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"time"
)

const (
	defaultUpdateRepo    = "GHSaiMo/codex-mobile"
	defaultGitHubAPIBase = "https://api.github.com"
	maxUpdateArchiveSize = 200 << 20
	maxUpdateExtractSize = 256 << 20
)

type releaseAsset struct {
	Name               string `json:"name"`
	BrowserDownloadURL string `json:"browser_download_url"`
	Size               int64  `json:"size"`
}

type githubRelease struct {
	TagName    string         `json:"tag_name"`
	HTMLURL    string         `json:"html_url"`
	Draft      bool           `json:"draft"`
	Prerelease bool           `json:"prerelease"`
	Assets     []releaseAsset `json:"assets"`
}

type updateResult struct {
	CurrentVersion   string `json:"currentVersion"`
	LatestVersion    string `json:"latestVersion"`
	Tag              string `json:"tag"`
	UpToDate         bool   `json:"upToDate"`
	CheckOnly        bool   `json:"checkOnly"`
	Updated          bool   `json:"updated"`
	Asset            string `json:"asset,omitempty"`
	ChecksumVerified bool   `json:"checksumVerified"`
	ReleaseURL       string `json:"releaseUrl,omitempty"`
}

type updateConfig struct {
	currentVersion string
	goos           string
	goarch         string
	repo           string
	apiBase        string
	httpClient     *http.Client
	installFn      func(dir, stageDir string, stdout, stderr io.Writer) error
}

func defaultUpdateConfig() updateConfig {
	repo := strings.TrimSpace(os.Getenv("MODEX_UPDATE_REPO"))
	if !validGitHubRepo(repo) {
		repo = defaultUpdateRepo
	}
	apiBase := strings.TrimRight(strings.TrimSpace(os.Getenv("MODEX_UPDATE_API_BASE")), "/")
	if apiBase == "" || !allowedUpdateURL(apiBase) {
		apiBase = defaultGitHubAPIBase
	}
	return updateConfig{
		currentVersion: gatewayVersion,
		goos:           runtime.GOOS,
		goarch:         runtime.GOARCH,
		repo:           repo,
		apiBase:        apiBase,
		httpClient: &http.Client{
			Timeout:       5 * time.Minute,
			CheckRedirect: updateCheckRedirect(apiBase),
			Transport: &http.Transport{
				Proxy:                 http.ProxyFromEnvironment,
				TLSHandshakeTimeout:   15 * time.Second,
				ResponseHeaderTimeout: 30 * time.Second,
			},
		},
		installFn: installStagedGateway,
	}
}

func validGitHubRepo(repo string) bool {
	parts := strings.Split(repo, "/")
	if len(parts) != 2 || parts[0] == "" || parts[1] == "" {
		return false
	}
	for _, p := range parts {
		for i := 0; i < len(p); i++ {
			c := p[i]
			ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.'
			if !ok {
				return false
			}
		}
	}
	return true
}

func allowedUpdateURL(raw string) bool {
	u, err := url.Parse(raw)
	if err != nil || u.Host == "" || u.User != nil {
		return false
	}
	if u.Scheme == "https" {
		return true
	}
	if u.Scheme == "http" {
		h := u.Hostname()
		return h == "127.0.0.1" || h == "localhost" || h == "::1"
	}
	return false
}

func shouldAttachGitHubAuth(targetURL, apiBase string) bool {
	u, err := url.Parse(targetURL)
	if err != nil || u.Host == "" || u.User != nil {
		return false
	}
	if u.Scheme != "https" {
		return false
	}
	host := strings.ToLower(u.Hostname())
	if host == "api.github.com" || host == "github.com" {
		return true
	}
	if base, err := url.Parse(apiBase); err == nil && base.Scheme == "https" && base.Host != "" && strings.EqualFold(u.Host, base.Host) {
		return true
	}
	return false
}

func updateCheckRedirect(apiBase string) func(req *http.Request, via []*http.Request) error {
	return func(req *http.Request, via []*http.Request) error {
		if len(via) >= 10 {
			return errors.New("stopped after 10 redirects")
		}
		if req == nil || req.URL == nil || !allowedUpdateURL(req.URL.String()) {
			return errors.New("重定向目标协议不受信任，已中止更新")
		}
		for _, prev := range via {
			if prev != nil && prev.URL != nil && strings.EqualFold(prev.URL.Scheme, "https") && !strings.EqualFold(req.URL.Scheme, "https") {
				return errors.New("拒绝从 HTTPS 降级重定向到明文 HTTP")
			}
		}
		if len(via) > 0 && via[0] != nil && via[0].URL != nil {
			if !strings.EqualFold(req.URL.Host, via[0].URL.Host) || !shouldAttachGitHubAuth(req.URL.String(), apiBase) {
				req.Header.Del("Authorization")
			}
		}
		return nil
	}
}

func updateHTTPClient(cfg updateConfig) *http.Client {
	if cfg.httpClient == nil {
		return &http.Client{
			Timeout:       5 * time.Minute,
			CheckRedirect: updateCheckRedirect(cfg.apiBase),
		}
	}
	if cfg.httpClient.CheckRedirect != nil {
		return cfg.httpClient
	}
	cp := *cfg.httpClient
	cp.CheckRedirect = updateCheckRedirect(cfg.apiBase)
	return &cp
}

func platformGatewayAsset(goos, goarch string) (string, error) {
	switch goos + "/" + goarch {
	case "darwin/arm64":
		return "modex-darwin-arm64.tar.gz", nil
	case "darwin/amd64":
		return "modex-darwin-amd64.tar.gz", nil
	case "windows/amd64":
		return "modex-windows-amd64.zip", nil
	default:
		return "", fmt.Errorf("暂不支持在 %s/%s 上自动更新，请从 GitHub Releases 手动下载或源码编译", goos, goarch)
	}
}

func normalizeSemver(raw string) (string, [3]int, bool) {
	s := strings.TrimSpace(raw)
	s = strings.TrimPrefix(s, "v")
	s = strings.TrimPrefix(s, "V")
	if idx := strings.IndexAny(s, "-+"); idx >= 0 {
		s = s[:idx]
	}
	parts := strings.Split(s, ".")
	if len(parts) != 3 {
		return "", [3]int{}, false
	}
	var nums [3]int
	for i := 0; i < 3; i++ {
		n, err := strconv.Atoi(parts[i])
		if err != nil || n < 0 {
			return "", [3]int{}, false
		}
		nums[i] = n
	}
	return fmt.Sprintf("%d.%d.%d", nums[0], nums[1], nums[2]), nums, true
}

// compareSemver returns -1 if a < b, 0 if a == b, 1 if a > b.
func compareSemver(a, b string) (int, bool) {
	_, na, oka := normalizeSemver(a)
	_, nb, okb := normalizeSemver(b)
	if !oka || !okb {
		return 0, false
	}
	for i := 0; i < 3; i++ {
		if na[i] < nb[i] {
			return -1, true
		}
		if na[i] > nb[i] {
			return 1, true
		}
	}
	return 0, true
}

func runModexVersion(args []string, stdout io.Writer) error {
	jsonMode := false
	for _, a := range args {
		switch strings.TrimSpace(a) {
		case "--json":
			jsonMode = true
		case "-h", "--help", "help":
			_, _ = fmt.Fprintln(stdout, "modex version [--json]  显示当前 Modex 网关版本")
			return nil
		default:
			return fmt.Errorf("未知参数: %s（用法: modex version [--json]）", a)
		}
	}
	ver := strings.TrimPrefix(strings.TrimSpace(gatewayVersion), "v")
	if jsonMode {
		return json.NewEncoder(stdout).Encode(map[string]string{
			"version": ver,
			"tag":     "v" + ver,
			"os":      runtime.GOOS,
			"arch":    runtime.GOARCH,
		})
	}
	_, _ = fmt.Fprintf(stdout, "Modex v%s (%s/%s)\n", ver, runtime.GOOS, runtime.GOARCH)
	return nil
}

func runModexUpdate(dir string, args []string, stdout, stderr io.Writer) error {
	return executeModexUpdate(context.Background(), dir, args, defaultUpdateConfig(), stdout, stderr)
}

func executeModexUpdate(ctx context.Context, dir string, args []string, cfg updateConfig, stdout, stderr io.Writer) error {
	const updateUsage = `用法:
  modex update [选项] [check | vX.Y.Z]
  modex upgrade [选项] [check | vX.Y.Z]

选项:
  --check            仅检查是否有新版本，不下载或安装
  --force            即使已是最新版本也强制重新下载安装
  --version vX.Y.Z   安装或回滚到指定版本标签
  --json             以 JSON 格式输出检查或更新结果`

	fs := flag.NewFlagSet("update", flag.ContinueOnError)
	fs.SetOutput(io.Discard)
	checkOnly := fs.Bool("check", false, "check only")
	force := fs.Bool("force", false, "force reinstall")
	targetVersion := fs.String("version", "", "target version tag")
	jsonMode := fs.Bool("json", false, "json output")
	showHelp := fs.Bool("help", false, "help")
	showHelpShort := fs.Bool("h", false, "help")

	if err := fs.Parse(args); err != nil {
		return fmt.Errorf("%v\n\n%s", err, updateUsage)
	}
	if *showHelp || *showHelpShort {
		_, _ = fmt.Fprintln(stdout, updateUsage)
		return nil
	}
	for _, raw := range fs.Args() {
		arg := strings.TrimSpace(raw)
		if arg == "" {
			continue
		}
		switch strings.ToLower(arg) {
		case "help":
			_, _ = fmt.Fprintln(stdout, updateUsage)
			return nil
		case "check":
			*checkOnly = true
		default:
			if *targetVersion == "" {
				*targetVersion = arg
			} else {
				return fmt.Errorf("多余的参数: %s\n\n%s", arg, updateUsage)
			}
		}
	}

	assetName, err := platformGatewayAsset(cfg.goos, cfg.goarch)
	if err != nil {
		return err
	}

	if *targetVersion != "" {
		norm, _, ok := normalizeSemver(*targetVersion)
		if !ok {
			return fmt.Errorf("无效的版本号 %q（期望格式如 v0.3.3 或 0.3.3）", *targetVersion)
		}
		*targetVersion = "v" + norm
	}

	if !*jsonMode {
		_, _ = fmt.Fprintf(stdout, "正在检查 Modex 更新（当前版本 v%s）...\n", strings.TrimPrefix(cfg.currentVersion, "v"))
	}

	rel, err := fetchRelease(ctx, cfg, *targetVersion)
	if err != nil {
		return err
	}
	latestVer, _, ok := normalizeSemver(rel.TagName)
	if !ok {
		return fmt.Errorf("无法解析发布版本号: %s", rel.TagName)
	}
	cmp, cmpOK := compareSemver(cfg.currentVersion, latestVer)
	upToDate := cmpOK && cmp >= 0 && *targetVersion == ""
	if *targetVersion != "" && cmpOK && cmp == 0 {
		upToDate = true
	}

	res := updateResult{
		CurrentVersion: strings.TrimPrefix(cfg.currentVersion, "v"),
		LatestVersion:  latestVer,
		Tag:            rel.TagName,
		UpToDate:       upToDate,
		CheckOnly:      *checkOnly,
		Asset:          assetName,
		ReleaseURL:     rel.HTMLURL,
	}

	if *checkOnly || (upToDate && !*force) {
		if *jsonMode {
			return json.NewEncoder(stdout).Encode(res)
		}
		if upToDate {
			_, _ = fmt.Fprintf(stdout, "当前已是最新版本 v%s。\n", res.CurrentVersion)
		} else {
			_, _ = fmt.Fprintf(stdout, "发现新版本 %s（当前 v%s）。\n运行 `modex update` 立即更新，发布页：%s\n", rel.TagName, res.CurrentVersion, rel.HTMLURL)
		}
		return nil
	}

	var archiveAsset, checksumAsset *releaseAsset
	for i := range rel.Assets {
		switch rel.Assets[i].Name {
		case assetName:
			archiveAsset = &rel.Assets[i]
		case "checksums.txt":
			checksumAsset = &rel.Assets[i]
		}
	}
	if archiveAsset == nil {
		return fmt.Errorf("发布版本 %s 中未找到当前平台的安装包 %s", rel.TagName, assetName)
	}
	if checksumAsset == nil {
		return fmt.Errorf("发布版本 %s 缺少 checksums.txt，已中止更新以保证完整性", rel.TagName)
	}
	if !allowedUpdateURL(archiveAsset.BrowserDownloadURL) || !allowedUpdateURL(checksumAsset.BrowserDownloadURL) {
		return errors.New("下载地址协议不受信任，已中止更新")
	}

	if !*jsonMode {
		_, _ = fmt.Fprintf(stdout, "正在下载 %s (%s)...\n", archiveAsset.Name, rel.TagName)
	}

	expectedSHA, err := fetchExpectedChecksum(ctx, cfg, checksumAsset.BrowserDownloadURL, assetName)
	if err != nil {
		return err
	}

	tmpDir, err := os.MkdirTemp("", "modex-update-*")
	if err != nil {
		return fmt.Errorf("创建临时目录失败: %w", err)
	}
	defer os.RemoveAll(tmpDir)
	_ = os.Chmod(tmpDir, 0700)

	archivePath := filepath.Join(tmpDir, assetName)
	actualSHA, err := downloadFileWithSHA256(ctx, cfg, archiveAsset.BrowserDownloadURL, archivePath, maxUpdateArchiveSize)
	if err != nil {
		return fmt.Errorf("下载安装包失败: %w", err)
	}
	if subtle.ConstantTimeCompare([]byte(actualSHA), []byte(expectedSHA)) != 1 {
		return fmt.Errorf("SHA-256 校验失败（期望 %s，实际 %s），已中止安装", expectedSHA, actualSHA)
	}
	res.ChecksumVerified = true
	if !*jsonMode {
		_, _ = fmt.Fprintf(stdout, "SHA-256 校验通过（%s...），正在解压并安装...\n", actualSHA[:16])
	}

	stageDir := filepath.Join(tmpDir, "stage")
	if err := os.MkdirAll(stageDir, 0700); err != nil {
		return err
	}
	if strings.HasSuffix(assetName, ".zip") {
		if err := extractZipSafe(archivePath, stageDir); err != nil {
			return fmt.Errorf("解压安装包失败: %w", err)
		}
	} else {
		if err := extractTarGzSafe(archivePath, stageDir); err != nil {
			return fmt.Errorf("解压安装包失败: %w", err)
		}
	}

	installOut := stdout
	installErr := stderr
	if *jsonMode {
		installOut = io.Discard
		installErr = io.Discard
	}
	if err := cfg.installFn(dir, stageDir, installOut, installErr); err != nil {
		return err
	}
	res.Updated = true
	if *jsonMode {
		return json.NewEncoder(stdout).Encode(res)
	}
	_, _ = fmt.Fprintf(stdout, "Modex 网关已更新至 %s。\n", rel.TagName)
	return nil
}

func newUpdateRequest(ctx context.Context, method, targetURL, apiBase string) (*http.Request, error) {
	if !allowedUpdateURL(targetURL) {
		return nil, errors.New("下载地址协议不受信任，已中止更新")
	}
	req, err := http.NewRequestWithContext(ctx, method, targetURL, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", "Modex/"+strings.TrimPrefix(gatewayVersion, "v"))
	if shouldAttachGitHubAuth(targetURL, apiBase) {
		if tok := strings.TrimSpace(os.Getenv("GITHUB_TOKEN")); tok != "" {
			req.Header.Set("Authorization", "Bearer "+tok)
		} else if tok := strings.TrimSpace(os.Getenv("GH_TOKEN")); tok != "" {
			req.Header.Set("Authorization", "Bearer "+tok)
		}
	}
	return req, nil
}

func fetchRelease(ctx context.Context, cfg updateConfig, targetTag string) (githubRelease, error) {
	var endpoint string
	if targetTag != "" {
		endpoint = fmt.Sprintf("%s/repos/%s/releases/tags/%s", cfg.apiBase, cfg.repo, url.PathEscape(targetTag))
	} else {
		endpoint = fmt.Sprintf("%s/repos/%s/releases/latest", cfg.apiBase, cfg.repo)
	}
	req, err := newUpdateRequest(ctx, http.MethodGet, endpoint, cfg.apiBase)
	if err != nil {
		return githubRelease{}, err
	}
	req.Header.Set("Accept", "application/vnd.github+json")
	resp, err := updateHTTPClient(cfg).Do(req)
	if err != nil {
		return githubRelease{}, fmt.Errorf("请求 GitHub Releases 失败: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusNotFound {
		if targetTag != "" {
			return githubRelease{}, fmt.Errorf("未找到指定版本 %s", targetTag)
		}
		return githubRelease{}, errors.New("未找到已发布的 Modex 版本")
	}
	if resp.StatusCode != http.StatusOK {
		return githubRelease{}, fmt.Errorf("检查更新失败（HTTP %d）", resp.StatusCode)
	}
	var rel githubRelease
	if err := json.NewDecoder(io.LimitReader(resp.Body, 2<<20)).Decode(&rel); err != nil {
		return githubRelease{}, fmt.Errorf("解析版本信息失败: %w", err)
	}
	if strings.TrimSpace(rel.TagName) == "" {
		return githubRelease{}, errors.New("发布信息缺少版本号")
	}
	return rel, nil
}

func parseChecksumForAsset(body, assetName string) (string, error) {
	for _, line := range strings.Split(body, "\n") {
		fields := strings.Fields(strings.TrimSpace(line))
		if len(fields) < 2 {
			continue
		}
		hash := strings.ToLower(fields[0])
		name := strings.TrimPrefix(fields[1], "*")
		if name != assetName {
			continue
		}
		if len(hash) != 64 {
			return "", fmt.Errorf("checksums.txt 中 %s 的摘要长度异常", assetName)
		}
		if _, err := hex.DecodeString(hash); err != nil {
			return "", fmt.Errorf("checksums.txt 中 %s 的摘要格式无效", assetName)
		}
		return hash, nil
	}
	return "", fmt.Errorf("checksums.txt 中未找到 %s 的校验值", assetName)
}

func fetchExpectedChecksum(ctx context.Context, cfg updateConfig, rawURL, assetName string) (string, error) {
	req, err := newUpdateRequest(ctx, http.MethodGet, rawURL, cfg.apiBase)
	if err != nil {
		return "", err
	}
	resp, err := updateHTTPClient(cfg).Do(req)
	if err != nil {
		return "", fmt.Errorf("下载 checksums.txt 失败: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("下载 checksums.txt 失败（HTTP %d）", resp.StatusCode)
	}
	data, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return "", err
	}
	return parseChecksumForAsset(string(data), assetName)
}

func downloadFileWithSHA256(ctx context.Context, cfg updateConfig, rawURL, dest string, maxBytes int64) (string, error) {
	req, err := newUpdateRequest(ctx, http.MethodGet, rawURL, cfg.apiBase)
	if err != nil {
		return "", err
	}
	resp, err := updateHTTPClient(cfg).Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("HTTP %d", resp.StatusCode)
	}
	f, err := os.OpenFile(dest, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0600)
	if err != nil {
		return "", err
	}
	defer f.Close()
	hasher := sha256.New()
	n, err := io.Copy(io.MultiWriter(f, hasher), io.LimitReader(resp.Body, maxBytes+1))
	if err != nil {
		return "", err
	}
	if n > maxBytes {
		return "", errors.New("安装包体积超过安全上限")
	}
	if err := f.Sync(); err != nil {
		return "", err
	}
	return hex.EncodeToString(hasher.Sum(nil)), nil
}

func safeExtractTarget(root, entry string) (string, error) {
	norm := strings.ReplaceAll(entry, "\\", "/")
	clean := filepath.Clean(norm)
	if clean == "." || clean == "" || filepath.IsAbs(clean) || !filepath.IsLocal(clean) ||
		strings.Contains(norm, ":") || strings.HasPrefix(clean, "..") ||
		strings.Contains(clean, string(filepath.Separator)+".."+string(filepath.Separator)) {
		return "", fmt.Errorf("非法归档路径: %q", entry)
	}
	dest := filepath.Join(root, clean)
	rel, err := filepath.Rel(root, dest)
	if err != nil || rel == "." || strings.HasPrefix(rel, "..") || filepath.IsAbs(rel) || !filepath.IsLocal(rel) {
		return "", fmt.Errorf("路径越界: %q", entry)
	}
	return dest, nil
}

func extractTarGzSafe(archivePath, destDir string) error {
	f, err := os.Open(archivePath)
	if err != nil {
		return err
	}
	defer f.Close()
	gz, err := gzip.NewReader(f)
	if err != nil {
		return err
	}
	defer gz.Close()

	tr := tar.NewReader(gz)
	var total int64
	for {
		hdr, err := tr.Next()
		if errors.Is(err, io.EOF) {
			return nil
		}
		if err != nil {
			return err
		}
		if hdr.Typeflag == tar.TypeDir {
			target, err := safeExtractTarget(destDir, hdr.Name)
			if err != nil {
				return err
			}
			if err := os.MkdirAll(target, 0700); err != nil {
				return err
			}
			continue
		}
		if hdr.Typeflag != tar.TypeReg {
			return fmt.Errorf("归档包含不受支持的条目类型: %s", hdr.Name)
		}
		target, err := safeExtractTarget(destDir, hdr.Name)
		if err != nil {
			return err
		}
		if err := os.MkdirAll(filepath.Dir(target), 0700); err != nil {
			return err
		}
		mode := os.FileMode(0600)
		if hdr.Mode&0111 != 0 {
			mode = 0700
		}
		out, err := os.OpenFile(target, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, mode)
		if err != nil {
			return err
		}
		n, copyErr := io.Copy(out, io.LimitReader(tr, maxUpdateExtractSize-total+1))
		closeErr := out.Close()
		if copyErr != nil {
			return copyErr
		}
		if closeErr != nil {
			return closeErr
		}
		total += n
		if total > maxUpdateExtractSize {
			return errors.New("解压体积超过安全上限")
		}
	}
}

func extractZipSafe(archivePath, destDir string) error {
	zr, err := zip.OpenReader(archivePath)
	if err != nil {
		return err
	}
	defer zr.Close()

	var total int64
	for _, f := range zr.File {
		if f.Mode()&os.ModeSymlink != 0 {
			return fmt.Errorf("归档包含符号链接: %s", f.Name)
		}
		if f.FileInfo().IsDir() {
			target, err := safeExtractTarget(destDir, f.Name)
			if err != nil {
				return err
			}
			if err := os.MkdirAll(target, 0700); err != nil {
				return err
			}
			continue
		}
		target, err := safeExtractTarget(destDir, f.Name)
		if err != nil {
			return err
		}
		if err := os.MkdirAll(filepath.Dir(target), 0700); err != nil {
			return err
		}
		rc, err := f.Open()
		if err != nil {
			return err
		}
		out, err := os.OpenFile(target, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0600)
		if err != nil {
			_ = rc.Close()
			return err
		}
		n, copyErr := io.Copy(out, io.LimitReader(rc, maxUpdateExtractSize-total+1))
		closeOut := out.Close()
		closeIn := rc.Close()
		if copyErr != nil {
			return copyErr
		}
		if closeOut != nil {
			return closeOut
		}
		if closeIn != nil {
			return closeIn
		}
		total += n
		if total > maxUpdateExtractSize {
			return errors.New("解压体积超过安全上限")
		}
	}
	return nil
}
