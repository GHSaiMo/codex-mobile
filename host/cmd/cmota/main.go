// Command cmota serves one signed iOS archive to one iPhone through a
// dedicated Tailscale Serve proxy. It has no Gateway or Codex credentials.
package main

import (
	"bytes"
	"crypto/rand"
	_ "embed"
	"errors"
	"flag"
	"fmt"
	"html/template"
	"log"
	"net"
	"net/http"
	"net/netip"
	"regexp"
	"strings"
	text "text/template"
	"time"
)

//go:embed install.html
var htmlSource string

//go:embed manifest.plist
var manifestSource string

type installation struct {
	appInfo
	Package, Manifest, Until string
}

var pageTemplate = template.Must(template.New("page").Parse(htmlSource))
var manifestTemplate = text.Must(text.New("plist").Parse(manifestSource))

func allowedIPs(s string) (map[netip.Addr]bool, error) {
	v4 := netip.MustParsePrefix("100.64.0.0/10")
	v6 := netip.MustParsePrefix("fd7a:115c:a1e0::/48")
	out := map[netip.Addr]bool{}
	families := map[int]bool{}
	for _, item := range strings.Split(s, ",") {
		ip, err := netip.ParseAddr(item)
		if err != nil || ip.Zone() != "" || (!v4.Contains(ip) && !v6.Contains(ip)) || families[ip.BitLen()] {
			return nil, errors.New("expected the Tailscale addresses of one phone")
		}
		families[ip.BitLen()] = true
		out[ip] = true
	}
	return out, nil
}

func handler(info appInfo, ipa []byte, host, peers string, expires time.Time) (http.Handler, string, error) {
	if !regexp.MustCompile(`^[a-z0-9-]+\.[a-z0-9-]+\.ts\.net$`).MatchString(host) {
		return nil, "", errors.New("expected a Tailscale DNS name")
	}
	allowed, err := allowedIPs(peers)
	if err != nil {
		return nil, "", err
	}
	start := "/" + rand.Text()
	base := "https://" + host + start
	data := installation{info, base + "/app.ipa", base + "/manifest.plist", expires.Format("15:04 MST")}
	var view, manifest bytes.Buffer
	if err := pageTemplate.Execute(&view, data); err != nil {
		return nil, "", err
	}
	if err := manifestTemplate.Execute(&manifest, data); err != nil {
		return nil, "", err
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "private, no-store")
		w.Header().Set("Referrer-Policy", "no-referrer")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'")
		// Serve overwrites these headers. The backend listens only on loopback.
		// The random path is required even for a process on the same Mac.
		ip, err := netip.ParseAddr(r.Header.Get("X-Forwarded-For"))
		dst := r.Header.Get("X-Forwarded-Host")
		if err != nil || len(r.Header.Values("X-Forwarded-For")) != 1 ||
			len(r.Header.Values("X-Forwarded-Host")) != 1 || len(r.Header.Values("X-Forwarded-Proto")) != 1 ||
			!allowed[ip] || (dst != host && dst != host+":443") || r.Header.Get("X-Forwarded-Proto") != "https" ||
			!time.Now().Before(expires) || (r.Method != "GET" && r.Method != "HEAD") {
			http.NotFound(w, r)
			return
		}
		var body []byte
		var label, mime string
		switch r.URL.Path {
		case start, start + "/":
			label, mime, body = "page", "text/html; charset=utf-8", view.Bytes()
		case start + "/manifest.plist":
			label, mime, body = "manifest", "text/xml", manifest.Bytes()
		case start + "/app.ipa":
			label, mime, body = "package", "application/octet-stream", ipa
		default:
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", mime)
		http.ServeContent(w, r, label, time.Time{}, bytes.NewReader(body))
		log.Printf("%s %s (range=%t)", r.Method, label, r.Header.Get("Range") != "")
	}), base, nil
}

func run() error {
	port := flag.Uint("port", 0, "loopback port for Tailscale Serve (0 selects a free port)")
	file := flag.String("ipa", "", "signed iOS archive")
	host := flag.String("host", "", "dedicated Serve hostname without trailing dot")
	peer := flag.String("phone", "", "comma-separated Tailscale IPs of the target phone")
	ttl := flag.Duration("ttl", 30*time.Minute, "installation window (max 1h)")
	flag.Parse()
	if *ttl <= 0 || *ttl > time.Hour {
		return errors.New("invalid lifetime")
	}
	info, ipa, err := readPackage(*file)
	if err != nil {
		return err
	}
	expires := time.Now().Add(*ttl)
	h, link, err := handler(info, ipa, *host, *peer, expires)
	if err != nil {
		return err
	}
	l, err := net.Listen("tcp4", fmt.Sprintf("127.0.0.1:%d", *port))
	if err != nil {
		return err
	}
	defer l.Close()
	s := &http.Server{Handler: h, ReadHeaderTimeout: 5 * time.Second, IdleTimeout: 30 * time.Second, WriteTimeout: 3 * time.Minute, MaxHeaderBytes: 16 << 10}
	timer := time.AfterFunc(time.Until(expires), func() { s.Close() })
	defer timer.Stop()
	fmt.Println(link)
	fmt.Printf("http://%s\n", l.Addr())
	if err := s.Serve(l); !errors.Is(err, http.ErrServerClosed) {
		return err
	}
	return nil
}

func main() {
	if err := run(); err != nil {
		log.Fatal(err)
	}
}
