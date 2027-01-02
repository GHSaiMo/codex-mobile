package main

import (
	"archive/zip"
	"encoding/xml"
	"html"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"testing"
	"time"
)

const testHost = "install.example.ts.net"
const phone4 = "100.64.0.2"
const phone6 = "fd7a:115c:a1e0::2"

var fixture = appInfo{Name: "Cloud & <Test>", ID: "org.example.mobile", Version: "1.2.3", Build: "17"}

func serve(t *testing.T, until time.Time) (http.Handler, string) {
	t.Helper()
	h, link, err := handler(fixture, []byte("signed package"), testHost, phone4+","+phone6, until)
	if err != nil {
		t.Fatal(err)
	}
	return h, link
}

func visit(h http.Handler, method, link, source string, change func(*http.Request)) *httptest.ResponseRecorder {
	req := httptest.NewRequest(method, link, nil)
	req.Header.Set("X-Forwarded-Host", testHost)
	req.Header.Set("X-Forwarded-Proto", "https")
	req.Header.Set("X-Forwarded-For", source)
	if change != nil {
		change(req)
	}
	w := httptest.NewRecorder()
	h.ServeHTTP(w, req)
	return w
}

func TestInstall(t *testing.T) {
	h, link := serve(t, time.Now().Add(time.Minute))
	view := visit(h, "GET", link, phone4, nil)
	if view.Code != 200 || !strings.Contains(view.Body.String(), "Cloud &amp; &lt;Test&gt;") || view.Header().Get("Referrer-Policy") != "no-referrer" {
		t.Fatal(view)
	}
	match := regexp.MustCompile(`href="([^"]+)"`).FindStringSubmatch(view.Body.String())
	if len(match) != 2 {
		t.Fatal("missing install link")
	}
	u, err := url.Parse(html.UnescapeString(match[1]))
	if err != nil || u.Scheme != "itms-services" || u.Query().Get("action") != "download-manifest" || u.Query().Get("url") != link+"/manifest.plist" {
		t.Fatal("invalid install URL", u, err)
	}
	m := visit(h, "GET", u.Query().Get("url"), phone6, nil)
	if m.Code != 200 || m.Header().Get("Content-Type") != "text/xml" {
		t.Fatal(m)
	}
	var doc struct {
		XMLName xml.Name `xml:"plist"`
		Assets  []string `xml:"dict>array>dict>array>dict>string"`
		Meta    []string `xml:"dict>array>dict>dict>string"`
	}
	if err := xml.Unmarshal(m.Body.Bytes(), &doc); err != nil {
		t.Fatal(err)
	}
	if strings.Join(doc.Assets, " ") != "software-package "+link+"/app.ipa" || strings.Join(doc.Meta, " ") != fixture.ID+" 17 software "+fixture.Name {
		t.Fatal(doc)
	}
	pkg := doc.Assets[1]
	check := visit(h, "HEAD", pkg, phone4, nil)
	if check.Code != 200 || check.Body.Len() != 0 || check.Header().Get("Content-Length") != "14" {
		t.Fatal(check)
	}
	r := visit(h, "GET", pkg, phone6, func(r *http.Request) { r.Header.Set("Range", "bytes=7-") })
	if r.Code != 206 || r.Header().Get("Content-Type") != "application/octet-stream" || r.Body.String() != "package" {
		t.Fatal(r)
	}
}

func TestRefuseAccess(t *testing.T) {
	h, link := serve(t, time.Now().Add(time.Minute))
	expired, old := serve(t, time.Now().Add(-time.Second))
	for _, suffix := range []string{"", "/manifest.plist", "/app.ipa"} {
		p := link + suffix
		for _, w := range []*httptest.ResponseRecorder{
			visit(h, "GET", p, "100.64.0.3", nil),
			visit(h, "GET", p, "", nil),
			visit(h, "GET", p, phone4+", 100.64.0.3", nil),
			visit(h, "GET", p, phone4, func(r *http.Request) { r.Header.Add("X-Forwarded-For", phone4) }),
			visit(h, "GET", p, phone4, func(r *http.Request) { r.Header.Add("X-Forwarded-Host", testHost) }),
			visit(h, "GET", p, phone4, func(r *http.Request) { r.Header.Add("X-Forwarded-Proto", "https") }),
			visit(h, "GET", p, phone4, func(r *http.Request) { r.Header.Set("X-Forwarded-Host", "other.example.ts.net") }),
			visit(h, "GET", p, phone4, func(r *http.Request) { r.Header.Set("X-Forwarded-Proto", "http") }),
			visit(h, "GET", "https://"+testHost+"/wrong"+suffix, phone4, nil),
			visit(h, "POST", p, phone4, nil),
			visit(h, "GET", old+suffix, phone4, nil),
			visit(expired, "GET", old+suffix, phone4, nil),
		} {
			if w.Code != 404 || !strings.Contains(w.Header().Get("Cache-Control"), "no-store") {
				t.Fatal(w.Code, suffix)
			}
		}
	}
	for _, ip := range []string{"", "127.0.0.1", "192.168.0.1", "0.0.0.0/0", "::1", phone4 + ",100.64.0.3"} {
		if _, err := allowedIPs(ip); err == nil {
			t.Errorf("accepted %s", ip)
		}
	}
}

func TestIPA(t *testing.T) {
	write := func(names ...string) string {
		t.Helper()
		filename := filepath.Join(t.TempDir(), "test.ipa")
		f, err := os.Create(filename)
		if err != nil {
			t.Fatal(err)
		}
		z := zip.NewWriter(f)
		for _, name := range names {
			w, err := z.Create(name)
			if err != nil {
				t.Fatal(err)
			}
			if _, err := io.WriteString(w, `<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>org.example.app</string>
<key>CFBundleVersion</key><string>23</string>
<key>CFBundleName</key><string>Example</string>
<key>CFBundleShortVersionString</key><string>1.2.3</string>
</dict></plist>`); err != nil {
				t.Fatal(err)
			}
		}
		if err := z.Close(); err != nil {
			t.Fatal(err)
		}
		if err := f.Close(); err != nil {
			t.Fatal(err)
		}
		return filename
	}
	const main = "Payload/A.app/Info.plist"
	const nested = "Payload/A.app/PlugIns/X.appex/Info.plist"
	for _, file := range []string{write(nested), write(main, "Payload/B.app/Info.plist")} {
		if _, _, err := readPackage(file); err == nil {
			t.Error("accepted ambiguous or missing app")
		}
	}
	if runtime.GOOS == "darwin" {
		info, data, err := readPackage(write(nested, main))
		if err != nil || info.Name != "Example" || info.Build != "23" || len(data) == 0 {
			t.Fatal(info, err)
		}
	}
}
