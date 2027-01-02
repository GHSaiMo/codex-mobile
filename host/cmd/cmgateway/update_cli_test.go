package main

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func buildTestTarGz(t *testing.T, files map[string]string) []byte {
	t.Helper()
	var buf bytes.Buffer
	gz := gzip.NewWriter(&buf)
	tw := tar.NewWriter(gz)
	for name, content := range files {
		hdr := &tar.Header{
			Name:     name,
			Mode:     0755,
			Size:     int64(len(content)),
			Typeflag: tar.TypeReg,
		}
		if err := tw.WriteHeader(hdr); err != nil {
			t.Fatal(err)
		}
		if _, err := tw.Write([]byte(content)); err != nil {
			t.Fatal(err)
		}
	}
	if err := tw.Close(); err != nil {
		t.Fatal(err)
	}
	if err := gz.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func TestCompareSemverAndVersionCLI(t *testing.T) {
	if c, ok := compareSemver("0.3.3", "0.3.4"); !ok || c >= 0 {
		t.Fatalf("expected 0.3.3 < 0.3.4, got %d %v", c, ok)
	}
	if c, ok := compareSemver("v0.3.3", "0.3.3"); !ok || c != 0 {
		t.Fatalf("expected v0.3.3 == 0.3.3, got %d %v", c, ok)
	}
	if c, ok := compareSemver("0.4.0", "0.3.9"); !ok || c <= 0 {
		t.Fatalf("expected 0.4.0 > 0.3.9, got %d %v", c, ok)
	}

	var out bytes.Buffer
	if err := runModexVersion(nil, &out); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(out.String(), "Modex v"+gatewayVersion) {
		t.Fatalf("unexpected version output: %q", out.String())
	}

	out.Reset()
	if err := runModexVersion([]string{"--json"}, &out); err != nil {
		t.Fatal(err)
	}
	var payload map[string]string
	if err := json.Unmarshal(out.Bytes(), &payload); err != nil {
		t.Fatal(err)
	}
	if payload["version"] != gatewayVersion || payload["tag"] != "v"+gatewayVersion {
		t.Fatalf("unexpected json version payload: %+v", payload)
	}
}

func TestExecuteModexUpdateCheckAndInstallWithChecksum(t *testing.T) {
	assetName := "modex-darwin-arm64.tar.gz"
	archive := buildTestTarGz(t, map[string]string{
		"install.sh": "#!/bin/bash\nprebuilt=true\n",
		"cmgateway":  "fake-binary",
	})
	sum := sha256.Sum256(archive)
	sumHex := hex.EncodeToString(sum[:])

	var srv *httptest.Server
	badChecksum := false
	srv = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/repos/GHSaiMo/codex-mobile/releases/latest":
			_ = json.NewEncoder(w).Encode(githubRelease{
				TagName: "v0.3.4",
				HTMLURL: srv.URL + "/releases/tag/v0.3.4",
				Assets: []releaseAsset{
					{Name: assetName, BrowserDownloadURL: srv.URL + "/dl/" + assetName},
					{Name: "checksums.txt", BrowserDownloadURL: srv.URL + "/dl/checksums.txt"},
				},
			})
		case "/dl/checksums.txt":
			h := sumHex
			if badChecksum {
				h = strings.Repeat("0", 64)
			}
			_, _ = w.Write([]byte(h + "  " + assetName + "\n"))
		case "/dl/" + assetName:
			_, _ = w.Write(archive)
		default:
			http.NotFound(w, r)
		}
	}))
	defer srv.Close()

	installed := false
	var installedStageFiles []string
	cfg := updateConfig{
		currentVersion: "0.3.3",
		goos:           "darwin",
		goarch:         "arm64",
		repo:           defaultUpdateRepo,
		apiBase:        srv.URL,
		httpClient:     srv.Client(),
		installFn: func(_, stageDir string, _, _ io.Writer) error {
			installed = true
			entries, err := os.ReadDir(stageDir)
			if err != nil {
				return err
			}
			for _, e := range entries {
				installedStageFiles = append(installedStageFiles, e.Name())
			}
			return nil
		},
	}

	// 1. Check-only mode reports newer version without installing.
	var out, errBuf bytes.Buffer
	if err := executeModexUpdate(context.Background(), t.TempDir(), []string{"--check", "--json"}, cfg, &out, &errBuf); err != nil {
		t.Fatal(err)
	}
	if installed {
		t.Fatal("--check must not install")
	}
	var checkRes updateResult
	if err := json.Unmarshal(out.Bytes(), &checkRes); err != nil {
		t.Fatal(err)
	}
	if checkRes.UpToDate || checkRes.LatestVersion != "0.3.4" || checkRes.Updated {
		t.Fatalf("unexpected check result: %+v", checkRes)
	}

	// 2. Bad checksum fails closed without calling installer.
	badChecksum = true
	out.Reset()
	if err := executeModexUpdate(context.Background(), t.TempDir(), nil, cfg, &out, &errBuf); err == nil || !strings.Contains(err.Error(), "SHA-256") {
		t.Fatalf("expected SHA-256 verification error, got %v", err)
	}
	if installed {
		t.Fatal("checksum mismatch must not invoke installer")
	}

	// 3. Valid checksum extracts safely and invokes installer.
	badChecksum = false
	out.Reset()
	if err := executeModexUpdate(context.Background(), t.TempDir(), []string{"--json"}, cfg, &out, &errBuf); err != nil {
		t.Fatal(err)
	}
	if !installed {
		t.Fatal("expected installer to run after SHA-256 match")
	}
	var instRes updateResult
	if err := json.Unmarshal(out.Bytes(), &instRes); err != nil {
		t.Fatal(err)
	}
	if !instRes.Updated || !instRes.ChecksumVerified {
		t.Fatalf("unexpected install result: %+v", instRes)
	}
	if len(installedStageFiles) != 2 {
		t.Fatalf("expected 2 staged files, got %v", installedStageFiles)
	}

	// 4. Already up-to-date skips download unless --force is passed.
	installed = false
	cfg.currentVersion = "0.3.4"
	out.Reset()
	if err := executeModexUpdate(context.Background(), t.TempDir(), nil, cfg, &out, &errBuf); err != nil {
		t.Fatal(err)
	}
	if installed || !strings.Contains(out.String(), "已是最新版本") {
		t.Fatalf("expected up-to-date skip, installed=%v out=%q", installed, out.String())
	}
}

func TestExtractTarGzRejectsPathTraversal(t *testing.T) {
	badArchive := buildTestTarGz(t, map[string]string{
		"../escape.txt": "pwn",
	})
	dir := t.TempDir()
	path := filepath.Join(dir, "bad.tar.gz")
	if err := os.WriteFile(path, badArchive, 0600); err != nil {
		t.Fatal(err)
	}
	if err := extractTarGzSafe(path, filepath.Join(dir, "out")); err == nil {
		t.Fatal("expected path traversal rejection")
	}
}

func TestUpdateAuthScopingRedirectsAndSafeExtract(t *testing.T) {
	t.Setenv("GITHUB_TOKEN", "ghp_secret_test_token_123456")

	// Auth header must be attached only to trusted GitHub/configured HTTPS hosts, never third-party asset hosts or HTTP.
	reqGH, err := newUpdateRequest(context.Background(), http.MethodGet, "https://api.github.com/repos/GHSaiMo/codex-mobile/releases/latest", defaultGitHubAPIBase)
	if err != nil {
		t.Fatal(err)
	}
	if reqGH.Header.Get("Authorization") != "Bearer ghp_secret_test_token_123456" {
		t.Fatalf("expected Authorization on api.github.com, got %q", reqGH.Header.Get("Authorization"))
	}

	reqThirdParty, err := newUpdateRequest(context.Background(), http.MethodGet, "https://attacker.example/dl/modex.tar.gz", defaultGitHubAPIBase)
	if err != nil {
		t.Fatal(err)
	}
	if auth := reqThirdParty.Header.Get("Authorization"); auth != "" {
		t.Fatalf("must not leak GITHUB_TOKEN to third-party host, got %q", auth)
	}

	reqLocal, err := newUpdateRequest(context.Background(), http.MethodGet, "http://127.0.0.1:9999/dl/modex.tar.gz", "http://127.0.0.1:9999")
	if err != nil {
		t.Fatal(err)
	}
	if auth := reqLocal.Header.Get("Authorization"); auth != "" {
		t.Fatalf("must not send GITHUB_TOKEN over plaintext HTTP, got %q", auth)
	}

	if allowedUpdateURL("https://user:pass@github.com/a") {
		t.Fatal("allowedUpdateURL must reject userinfo")
	}

	// CheckRedirect must block HTTPS->HTTP downgrade, non-loopback HTTP, and strip Authorization across hosts.
	check := updateCheckRedirect(defaultGitHubAPIBase)
	origHTTPS, _ := http.NewRequest(http.MethodGet, "https://github.com/GHSaiMo/codex-mobile/releases/download/v1/a.tar.gz", nil)
	origHTTPS.Header.Set("Authorization", "Bearer ghp_secret_test_token_123456")

	downgrade, _ := http.NewRequest(http.MethodGet, "http://127.0.0.1:8080/payload", nil)
	if err := check(downgrade, []*http.Request{origHTTPS}); err == nil {
		t.Fatal("expected HTTPS->HTTP downgrade redirect to be rejected")
	}

	plainRemote, _ := http.NewRequest(http.MethodGet, "http://evil.example/payload", nil)
	if err := check(plainRemote, []*http.Request{origHTTPS}); err == nil {
		t.Fatal("expected remote HTTP redirect to be rejected")
	}

	s3Redirect, _ := http.NewRequest(http.MethodGet, "https://objects.githubusercontent.com/blob/123", nil)
	s3Redirect.Header.Set("Authorization", "Bearer ghp_secret_test_token_123456")
	if err := check(s3Redirect, []*http.Request{origHTTPS}); err != nil {
		t.Fatalf("expected HTTPS CDN redirect to succeed, got %v", err)
	}
	if auth := s3Redirect.Header.Get("Authorization"); auth != "" {
		t.Fatalf("expected Authorization stripped on cross-host redirect, got %q", auth)
	}

	// Reject Windows drive-relative and colon paths in archive extraction.
	root := t.TempDir()
	for _, bad := range []string{"C:evil.exe", `C:\evil.exe`, "../escape", `a\..\../escape`} {
		if _, err := safeExtractTarget(root, bad); err == nil {
			t.Fatalf("safeExtractTarget must reject %q", bad)
		}
	}
}
