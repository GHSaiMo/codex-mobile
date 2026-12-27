package main

import (
	"bytes"
	"context"
	"crypto/tls"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
)

var pushErrorURLTokenRE = regexp.MustCompile(`https?://[^\s"'<>]+`)

const (
	webhookHTTPTimeout     = 10 * time.Second
	webhookMaxConcurrency  = 8
	webhookRetryBackoff    = 350 * time.Millisecond
	webhookMaxRespBodySize = 64 * 1024
	maxPushChannelBody     = 256 * 1024
)

type pushDispatcherOptions struct {
	GatewayPort         func() int
	LocalAdminPort      func() int
	ForbiddenLocalPorts func() []int
	NowFunc             func() time.Time
}

type pushDispatcher struct {
	store           *pushChannelStore
	opts            pushDispatcherOptions
	client          *http.Client
	dialer          *net.Dialer
	directTransport *http.Transport
	sem             chan struct{}

	mu          sync.RWMutex
	redact      bool
	gatewayID   string
	gatewayName string
}

func newPushDispatcher(store *pushChannelStore, opts pushDispatcherOptions) *pushDispatcher {
	if opts.NowFunc == nil {
		opts.NowFunc = time.Now
	}
	d := &pushDispatcher{
		store: store,
		opts:  opts,
		sem:   make(chan struct{}, webhookMaxConcurrency),
	}
	dialer := &net.Dialer{
		Timeout:   5 * time.Second,
		KeepAlive: 30 * time.Second,
	}
	baseTransport := &http.Transport{
		Proxy:               d.safeProxyFunc(),
		DialContext:         d.safeDialContext(dialer),
		ForceAttemptHTTP2:   true,
		MaxIdleConns:        16,
		MaxIdleConnsPerHost: 4,
		IdleConnTimeout:     60 * time.Second,
		TLSHandshakeTimeout: 5 * time.Second,
	}
	directTransport := &http.Transport{
		Proxy:               nil,
		DialContext:         d.safeDialContext(dialer),
		ForceAttemptHTTP2:   true,
		MaxIdleConns:        16,
		MaxIdleConnsPerHost: 4,
		IdleConnTimeout:     60 * time.Second,
		TLSHandshakeTimeout: 5 * time.Second,
	}
	d.dialer = dialer
	d.directTransport = directTransport
	d.client = &http.Client{
		Timeout:   webhookHTTPTimeout,
		Transport: baseTransport,
		CheckRedirect: func(req *http.Request, via []*http.Request) error {
			return fmt.Errorf("blocked redirect: external push endpoints must not redirect")
		},
	}
	if store != nil {
		store.SetURLValidator(d.ValidateURL)
	}
	return d
}

func (d *pushDispatcher) Store() *pushChannelStore {
	if d == nil {
		return nil
	}
	return d.store
}

func (d *pushDispatcher) SetRedact(enabled bool) {
	if d == nil {
		return
	}
	d.mu.Lock()
	d.redact = enabled
	d.mu.Unlock()
}

func (d *pushDispatcher) Redact() bool {
	if d == nil {
		return false
	}
	d.mu.RLock()
	defer d.mu.RUnlock()
	return d.redact
}

func (d *pushDispatcher) SetGatewayIdentity(gatewayID, gatewayName string) {
	if d == nil {
		return
	}
	d.mu.Lock()
	d.gatewayID = strings.TrimSpace(gatewayID)
	d.gatewayName = strings.TrimSpace(gatewayName)
	d.mu.Unlock()
}

func (d *pushDispatcher) ValidateURL(rawURL string) error {
	if d == nil {
		return validateWebhookURL(rawURL, nil)
	}
	return validateWebhookURL(rawURL, &d.opts)
}

func (d *pushDispatcher) now() time.Time {
	if d != nil && d.opts.NowFunc != nil {
		return d.opts.NowFunc()
	}
	return time.Now()
}

// validateWebhookURL enforces strict SSRF boundaries for external push endpoints:
//   - Only http:// and https:// schemes; URL userinfo is forbidden.
//   - Public hosts MUST use https://; loopback, RFC1918 private, and Tailscale (100.64.0.0/10, fd7a:115c:a1e0::/48) may use http://.
//   - Cloud metadata hosts and link-local/IMDS/multicast/unspecified IPs are ALWAYS blocked.
//   - Loopback/self-host targets pointing at the gateway's own LAN or admin ports are ALWAYS blocked.
func validateWebhookURL(rawURL string, opts *pushDispatcherOptions) error {
	trimmed := strings.TrimSpace(rawURL)
	if trimmed == "" {
		return fmt.Errorf("webhook URL is required")
	}
	u, err := url.Parse(trimmed)
	if err != nil {
		return fmt.Errorf("invalid webhook URL format")
	}
	scheme := strings.ToLower(u.Scheme)
	if scheme != "http" && scheme != "https" {
		return fmt.Errorf("webhook URL scheme %q is not supported (only http/https)", u.Scheme)
	}
	if u.User != nil {
		return fmt.Errorf("credentials must not be embedded in webhook URL")
	}
	host := strings.ToLower(strings.TrimSuffix(strings.TrimSpace(u.Hostname()), "."))
	if host == "" {
		return fmt.Errorf("webhook URL is missing a host")
	}

	portNum := 80
	if scheme == "https" {
		portNum = 443
	}
	if portStr := u.Port(); portStr != "" {
		pn, perr := strconv.Atoi(portStr)
		if perr != nil || pn <= 0 || pn > 65535 {
			return fmt.Errorf("invalid port %q in webhook URL", portStr)
		}
		portNum = pn
	}

	if isBlockedMetadataHost(host) {
		return fmt.Errorf("access to cloud metadata host %q is forbidden", host)
	}

	if ip, ok := parseWebhookIP(host); ok {
		if isBlockedSSRFIP(ip) {
			return fmt.Errorf("access to link-local, metadata, or reserved IP %q is forbidden", host)
		}
		if scheme == "http" && !isPrivateOrTailscaleIP(ip) {
			return fmt.Errorf("public host %q must use https://", host)
		}
		if isSelfHostIP(ip) {
			if err := checkForbiddenLocalPort(portNum, opts); err != nil {
				return err
			}
		}
		return nil
	}

	isLocalHost := host == "localhost" || strings.HasSuffix(host, ".localhost")
	if scheme == "http" && !isLocalHost {
		return fmt.Errorf("public host %q must use https://", host)
	}
	if isLocalHost {
		if err := checkForbiddenLocalPort(portNum, opts); err != nil {
			return err
		}
	}
	return nil
}

func isBlockedMetadataHost(host string) bool {
	switch host {
	case "metadata.google.internal", "metadata.goog", "metadata", "instance-data", "metadata.aws.internal", "metadata.azure.internal":
		return true
	}
	return strings.HasSuffix(host, ".metadata.google.internal")
}

func parseWebhookIP(host string) (net.IP, bool) {
	addr, err := netip.ParseAddr(host)
	if err != nil {
		return nil, false
	}
	return net.IP(addr.Unmap().AsSlice()), true
}

func normalizePushIP(ip net.IP) net.IP {
	if ip == nil {
		return nil
	}
	if ip4 := ip.To4(); ip4 != nil {
		return ip4
	}
	return ip
}

var (
	awsIMDSv2IPv6    = net.ParseIP("fd00:ec2::254")
	pushProxyFromEnv = http.ProxyFromEnvironment
	pushLookupIPAddr = func(ctx context.Context, host string) ([]net.IPAddr, error) {
		return net.DefaultResolver.LookupIPAddr(ctx, host)
	}
)

func extractEmbeddedIPv4(ip net.IP) net.IP {
	if ip == nil || ip.To4() != nil || len(ip) != net.IPv6len {
		return nil
	}
	// RFC 6052 well-known NAT64 prefix 64:ff9b::/96
	if ip[0] == 0x00 && ip[1] == 0x64 && ip[2] == 0xff && ip[3] == 0x9b &&
		ip[4] == 0 && ip[5] == 0 && ip[6] == 0 && ip[7] == 0 &&
		ip[8] == 0 && ip[9] == 0 && ip[10] == 0 && ip[11] == 0 {
		return net.IPv4(ip[12], ip[13], ip[14], ip[15])
	}
	// RFC 8215 local-use NAT64 prefix 64:ff9b:1::/48
	if ip[0] == 0x00 && ip[1] == 0x64 && ip[2] == 0xff && ip[3] == 0x9b &&
		ip[4] == 0x00 && ip[5] == 0x01 {
		return net.IPv4(ip[12], ip[13], ip[14], ip[15])
	}
	// RFC 2765 SIIT ::ffff:0:0/96
	if ip[0] == 0 && ip[1] == 0 && ip[2] == 0 && ip[3] == 0 &&
		ip[4] == 0 && ip[5] == 0 && ip[6] == 0 && ip[7] == 0 &&
		ip[8] == 0xff && ip[9] == 0xff && ip[10] == 0x00 && ip[11] == 0x00 {
		return net.IPv4(ip[12], ip[13], ip[14], ip[15])
	}
	// Deprecated IPv4-compatible ::/96 (excluding :: and ::1)
	if ip[0] == 0 && ip[1] == 0 && ip[2] == 0 && ip[3] == 0 &&
		ip[4] == 0 && ip[5] == 0 && ip[6] == 0 && ip[7] == 0 &&
		ip[8] == 0 && ip[9] == 0 && ip[10] == 0 && ip[11] == 0 &&
		(ip[12] != 0 || ip[13] != 0 || ip[14] != 0 || ip[15] > 1) {
		return net.IPv4(ip[12], ip[13], ip[14], ip[15])
	}
	return nil
}

func isLocalUseNAT64IP(ip net.IP) bool {
	return ip != nil && ip.To4() == nil && len(ip) == net.IPv6len &&
		ip[0] == 0x00 && ip[1] == 0x64 && ip[2] == 0xff && ip[3] == 0x9b &&
		ip[4] == 0x00 && ip[5] == 0x01
}

func isBlockedSSRFIP(ip net.IP) bool {
	ip = normalizePushIP(ip)
	if ip == nil {
		return true
	}
	if ip.IsUnspecified() || ip.IsLinkLocalUnicast() || ip.IsLinkLocalMulticast() || ip.IsMulticast() {
		return true
	}
	if ip4 := ip.To4(); ip4 != nil {
		if ip4[0] == 169 && ip4[1] == 254 {
			return true
		}
		if ip4[0] == 100 && ip4[1] == 100 && ip4[2] == 100 && ip4[3] == 200 {
			return true
		}
		if ip4[0] == 0 {
			return true
		}
		return false
	}
	if awsIMDSv2IPv6 != nil && ip.Equal(awsIMDSv2IPv6) {
		return true
	}
	if embedded := extractEmbeddedIPv4(ip); embedded != nil {
		return isBlockedSSRFIP(embedded)
	}
	return false
}

func isPrivateOrTailscaleIP(ip net.IP) bool {
	ip = normalizePushIP(ip)
	if ip == nil {
		return false
	}
	if ip.IsLoopback() || ip.IsPrivate() {
		return true
	}
	if ip4 := ip.To4(); ip4 != nil {
		if ip4[0] == 100 && ip4[1] >= 64 && ip4[1] <= 127 {
			return true
		}
		return false
	}
	if isLocalUseNAT64IP(ip) {
		return true
	}
	if embedded := extractEmbeddedIPv4(ip); embedded != nil && isPrivateOrTailscaleIP(embedded) {
		return true
	}
	if len(ip) == net.IPv6len &&
		ip[0] == 0xfd && ip[1] == 0x7a &&
		ip[2] == 0x11 && ip[3] == 0x5c &&
		ip[4] == 0xa1 && ip[5] == 0xe0 {
		return true
	}
	return false
}

const selfHostIPCacheTTL = 30 * time.Second

var (
	pushInterfaceAddrsFn = net.InterfaceAddrs
	selfHostIPCacheMu    sync.RWMutex
	selfHostIPsCached    []net.IP
	selfHostIPsExpiry    time.Time
)

func cachedSelfHostIPs(now time.Time) []net.IP {
	selfHostIPCacheMu.RLock()
	if !selfHostIPsExpiry.IsZero() && now.Before(selfHostIPsExpiry) {
		ips := selfHostIPsCached
		selfHostIPCacheMu.RUnlock()
		return ips
	}
	selfHostIPCacheMu.RUnlock()

	addrs, err := pushInterfaceAddrsFn()
	if err != nil {
		return nil
	}
	parsed := make([]net.IP, 0, len(addrs))
	for _, a := range addrs {
		var ifaceIP net.IP
		switch v := a.(type) {
		case *net.IPNet:
			ifaceIP = v.IP
		case *net.IPAddr:
			ifaceIP = v.IP
		}
		if ifaceIP = normalizePushIP(ifaceIP); ifaceIP != nil {
			parsed = append(parsed, ifaceIP)
		}
	}

	selfHostIPCacheMu.Lock()
	selfHostIPsCached = parsed
	selfHostIPsExpiry = now.Add(selfHostIPCacheTTL)
	selfHostIPCacheMu.Unlock()
	return parsed
}

func isSelfHostIP(ip net.IP) bool {
	ip = normalizePushIP(ip)
	if ip == nil {
		return false
	}
	if ip.IsLoopback() {
		return true
	}
	if embedded := extractEmbeddedIPv4(ip); embedded != nil && isSelfHostIP(embedded) {
		return true
	}
	for _, ifaceIP := range cachedSelfHostIPs(time.Now()) {
		if ifaceIP.Equal(ip) {
			return true
		}
	}
	return false
}

func checkForbiddenLocalPort(portNum int, opts *pushDispatcherOptions) error {
	if opts == nil || portNum <= 0 {
		return nil
	}
	if opts.GatewayPort != nil {
		if gwPort := opts.GatewayPort(); gwPort > 0 && portNum == gwPort {
			return fmt.Errorf("pointing webhook URL to gateway's own port (%d) is forbidden", gwPort)
		}
	}
	if opts.LocalAdminPort != nil {
		if adminPort := opts.LocalAdminPort(); adminPort > 0 && portNum == adminPort {
			return fmt.Errorf("pointing webhook URL to gateway admin port (%d) is forbidden", adminPort)
		}
	}
	if opts.ForbiddenLocalPorts != nil {
		for _, fp := range opts.ForbiddenLocalPorts() {
			if fp > 0 && portNum == fp {
				return fmt.Errorf("pointing webhook URL to protected local service port (%d) is forbidden", fp)
			}
		}
	}
	return nil
}

func (d *pushDispatcher) safeProxyFunc() func(*http.Request) (*url.URL, error) {
	return func(req *http.Request) (*url.URL, error) {
		if req == nil || req.URL == nil {
			return nil, nil
		}
		host := strings.ToLower(strings.TrimSuffix(strings.TrimSpace(req.URL.Hostname()), "."))
		if host == "" {
			return nil, nil
		}
		if isBlockedMetadataHost(host) {
			return nil, fmt.Errorf("blocked dial to cloud metadata host %q", host)
		}
		if host == "localhost" || strings.HasSuffix(host, ".localhost") {
			return nil, nil
		}
		if ip, ok := parseWebhookIP(host); ok {
			if isBlockedSSRFIP(ip) {
				return nil, fmt.Errorf("blocked dial to forbidden IP %q", ip.String())
			}
			if isPrivateOrTailscaleIP(ip) || isSelfHostIP(ip) {
				return nil, nil
			}
			return pushProxyFromEnv(req)
		}
		proxyURL, proxyErr := pushProxyFromEnv(req)
		if proxyErr != nil || proxyURL == nil {
			return proxyURL, proxyErr
		}
		lookupCtx := req.Context()
		if lookupCtx == nil {
			lookupCtx = context.Background()
		}
		if _, hasDeadline := lookupCtx.Deadline(); !hasDeadline {
			var cancel context.CancelFunc
			lookupCtx, cancel = context.WithTimeout(lookupCtx, 5*time.Second)
			defer cancel()
		}
		ips, err := pushLookupIPAddr(lookupCtx, host)
		if err != nil {
			return nil, fmt.Errorf("blocked proxied webhook to unresolvable host %q: %w", host, err)
		}
		if len(ips) == 0 {
			return nil, fmt.Errorf("no IP addresses resolved for %q", host)
		}
		for _, ipAddr := range ips {
			if isBlockedSSRFIP(ipAddr.IP) {
				return nil, fmt.Errorf("resolved host %q to forbidden IP %s", host, ipAddr.IP.String())
			}
		}
		for _, ipAddr := range ips {
			if isPrivateOrTailscaleIP(ipAddr.IP) || isSelfHostIP(ipAddr.IP) {
				return nil, nil
			}
		}
		return proxyURL, nil
	}
}

// doWebhookHTTP prevents DNS-rebinding TOCTOU when HTTP_PROXY/HTTPS_PROXY is set by resolving
// once, checking every IP, bypassing proxy for private/self-host IPs, and pinning the validated
// public IP while preserving Host header and TLS SNI ServerName.
func (d *pushDispatcher) doWebhookHTTP(req *http.Request) (*http.Response, error) {
	if req == nil || req.URL == nil {
		return d.client.Do(req)
	}
	origHost := strings.ToLower(strings.TrimSuffix(strings.TrimSpace(req.URL.Hostname()), "."))
	if origHost == "" || origHost == "localhost" || strings.HasSuffix(origHost, ".localhost") {
		return d.client.Do(req)
	}
	if isBlockedMetadataHost(origHost) {
		return nil, fmt.Errorf("blocked dial to cloud metadata host %q", origHost)
	}
	if _, isIP := parseWebhookIP(origHost); isIP {
		return d.client.Do(req)
	}

	proxyURL, proxyErr := pushProxyFromEnv(req)
	if proxyErr != nil {
		return nil, proxyErr
	}
	if proxyURL == nil {
		return d.client.Do(req)
	}

	lookupCtx := req.Context()
	if lookupCtx == nil {
		lookupCtx = context.Background()
	}
	if _, hasDeadline := lookupCtx.Deadline(); !hasDeadline {
		var cancel context.CancelFunc
		lookupCtx, cancel = context.WithTimeout(lookupCtx, 5*time.Second)
		defer cancel()
	}
	ips, err := pushLookupIPAddr(lookupCtx, origHost)
	if err != nil {
		return nil, fmt.Errorf("blocked proxied webhook to unresolvable host %q: %w", origHost, err)
	}
	if len(ips) == 0 {
		return nil, fmt.Errorf("no IP addresses resolved for %q", origHost)
	}
	for _, ipAddr := range ips {
		if isBlockedSSRFIP(ipAddr.IP) {
			return nil, fmt.Errorf("resolved host %q to forbidden IP %s", origHost, ipAddr.IP.String())
		}
	}
	for _, ipAddr := range ips {
		if isPrivateOrTailscaleIP(ipAddr.IP) || isSelfHostIP(ipAddr.IP) {
			directClient := &http.Client{
				Timeout:       d.client.Timeout,
				Transport:     d.directTransport,
				CheckRedirect: d.client.CheckRedirect,
			}
			return directClient.Do(req)
		}
	}

	candidateIPs := orderResolvedIPsIPv4First(ips)
	if len(candidateIPs) == 0 {
		return nil, fmt.Errorf("no valid IP addresses resolved for %q", origHost)
	}
	portStr := req.URL.Port()
	if portStr == "" {
		if strings.EqualFold(req.URL.Scheme, "https") {
			portStr = "443"
		} else {
			portStr = "80"
		}
	}

	dialer := d.dialer
	if dialer == nil {
		dialer = &net.Dialer{Timeout: 5 * time.Second, KeepAlive: 30 * time.Second}
	}

	var baseTLSCfg *tls.Config
	if baseTr, ok := d.client.Transport.(*http.Transport); ok && baseTr != nil && baseTr.TLSClientConfig != nil {
		baseTLSCfg = baseTr.TLSClientConfig.Clone()
	} else {
		baseTLSCfg = &tls.Config{}
	}
	if baseTLSCfg.MinVersion < tls.VersionTLS12 {
		baseTLSCfg.MinVersion = tls.VersionTLS12
	}

	targetTLSCfg := baseTLSCfg.Clone()
	if strings.EqualFold(req.URL.Scheme, "https") {
		targetTLSCfg.ServerName = origHost
	} else {
		targetTLSCfg.ServerName = ""
	}

	proxiedTransport := &http.Transport{
		Proxy:               http.ProxyURL(proxyURL),
		DialContext:         dialer.DialContext,
		DisableKeepAlives:   true,
		ForceAttemptHTTP2:   true,
		TLSHandshakeTimeout: 5 * time.Second,
		TLSClientConfig:     targetTLSCfg,
	}
	if strings.EqualFold(proxyURL.Scheme, "https") {
		proxyTLSCfg := baseTLSCfg.Clone()
		proxyTLSCfg.ServerName = proxyURL.Hostname()
		proxyTLSCfg.NextProtos = []string{"http/1.1"}
		proxiedTransport.DialTLSContext = func(ctx context.Context, network, addr string) (net.Conn, error) {
			rawConn, dialErr := dialer.DialContext(ctx, network, addr)
			if dialErr != nil {
				return nil, dialErr
			}
			tlsConn := tls.Client(rawConn, proxyTLSCfg.Clone())
			if hsErr := tlsConn.HandshakeContext(ctx); hsErr != nil {
				_ = rawConn.Close()
				return nil, hsErr
			}
			return tlsConn, nil
		}
	}
	defer proxiedTransport.CloseIdleConnections()
	proxiedClient := &http.Client{
		Timeout:       d.client.Timeout,
		Transport:     proxiedTransport,
		CheckRedirect: d.client.CheckRedirect,
	}

	isHTTPForwardProxy := strings.EqualFold(proxyURL.Scheme, "http") || strings.EqualFold(proxyURL.Scheme, "https")
	var lastErr error
	for idx, pinnedIP := range candidateIPs {
		cloned := req.Clone(req.Context())
		if idx > 0 {
			if req.Body != nil && req.Body != http.NoBody {
				if req.GetBody == nil {
					break
				}
				bodyCopy, bodyErr := req.GetBody()
				if bodyErr != nil {
					return nil, bodyErr
				}
				cloned.Body = bodyCopy
			}
		}
		if cloned.Host == "" {
			cloned.Host = req.URL.Host
		}
		pinnedHostPort := net.JoinHostPort(pinnedIP.String(), portStr)
		cloned.URL.Host = pinnedHostPort
		if strings.EqualFold(cloned.URL.Scheme, "http") && isHTTPForwardProxy {
			escapedPath := cloned.URL.EscapedPath()
			if escapedPath == "" {
				escapedPath = "/"
			}
			cloned.URL.Opaque = "//" + pinnedHostPort + escapedPath
		}
		resp, doErr := proxiedClient.Do(cloned)
		if doErr == nil {
			return resp, nil
		}
		lastErr = doErr
		if req.Context().Err() != nil || strings.Contains(strings.ToLower(doErr.Error()), "redirect") {
			break
		}
	}
	return nil, lastErr
}

func (d *pushDispatcher) safeDialContext(dialer *net.Dialer) func(ctx context.Context, network, addr string) (net.Conn, error) {
	return func(ctx context.Context, network, addr string) (net.Conn, error) {
		host, portStr, err := net.SplitHostPort(addr)
		if err != nil {
			return nil, fmt.Errorf("invalid dial address %q: %w", addr, err)
		}
		portNum, perr := strconv.Atoi(portStr)
		if perr != nil || portNum <= 0 || portNum > 65535 {
			return nil, fmt.Errorf("invalid dial port %q", portStr)
		}
		cleanHost := strings.ToLower(strings.TrimSuffix(strings.TrimSpace(host), "."))
		if isBlockedMetadataHost(cleanHost) {
			return nil, fmt.Errorf("blocked dial to cloud metadata host %q", cleanHost)
		}

		if ip, ok := parseWebhookIP(cleanHost); ok {
			if isBlockedSSRFIP(ip) {
				return nil, fmt.Errorf("blocked dial to forbidden IP %q", ip.String())
			}
			if isSelfHostIP(ip) {
				if err := checkForbiddenLocalPort(portNum, &d.opts); err != nil {
					return nil, err
				}
			}
			return dialer.DialContext(ctx, network, net.JoinHostPort(ip.String(), portStr))
		}

		ips, err := pushLookupIPAddr(ctx, cleanHost)
		if err != nil {
			return nil, err
		}
		if len(ips) == 0 {
			return nil, fmt.Errorf("no IP addresses resolved for %q", cleanHost)
		}
		for _, ipAddr := range ips {
			if isBlockedSSRFIP(ipAddr.IP) {
				return nil, fmt.Errorf("resolved host %q to forbidden IP %s", cleanHost, ipAddr.IP.String())
			}
			if isSelfHostIP(ipAddr.IP) {
				if err := checkForbiddenLocalPort(portNum, &d.opts); err != nil {
					return nil, err
				}
			}
		}

		orderedIPs := orderResolvedIPsIPv4First(ips)
		if len(orderedIPs) == 0 {
			return nil, fmt.Errorf("no valid IP addresses resolved for %q", cleanHost)
		}
		var lastErr error
		for idx, candidateIP := range orderedIPs {
			attemptCtx := ctx
			var cancelAttempt context.CancelFunc
			if len(orderedIPs) > 1 && idx < len(orderedIPs)-1 {
				perAttempt := 3 * time.Second
				if dialer.Timeout > 0 && dialer.Timeout < perAttempt {
					perAttempt = dialer.Timeout
				}
				attemptCtx, cancelAttempt = context.WithTimeout(ctx, perAttempt)
			}
			conn, dialErr := dialer.DialContext(attemptCtx, network, net.JoinHostPort(candidateIP.String(), portStr))
			if cancelAttempt != nil {
				cancelAttempt()
			}
			if dialErr == nil {
				return conn, nil
			}
			lastErr = dialErr
			if ctx.Err() != nil {
				break
			}
		}
		return nil, lastErr
	}
}

func orderResolvedIPsIPv4First(ips []net.IPAddr) []net.IP {
	var ipv4s, ipv6s []net.IP
	seen := make(map[string]struct{}, len(ips))
	for _, ipAddr := range ips {
		norm := normalizePushIP(ipAddr.IP)
		if norm == nil {
			continue
		}
		key := norm.String()
		if _, dup := seen[key]; dup {
			continue
		}
		seen[key] = struct{}{}
		if norm.To4() != nil {
			ipv4s = append(ipv4s, norm)
		} else {
			ipv6s = append(ipv6s, norm)
		}
	}
	return append(ipv4s, ipv6s...)
}

// Send fans out payload to all enabled matching external push channels (bounded 8-way concurrency).
func (d *pushDispatcher) Send(ctx context.Context, payload pushPayload) (int, error) {
	if d == nil || d.store == nil {
		return 0, nil
	}
	channels := d.store.ListEnabled()
	if len(channels) == 0 {
		return 0, nil
	}
	var matched []pushChannel
	for _, ch := range channels {
		if matchesChannelEvents(ch, payload) {
			matched = append(matched, ch)
		}
	}
	if len(matched) == 0 {
		return 0, nil
	}

	var (
		wg        sync.WaitGroup
		mu        sync.Mutex
		delivered int
		errs      []error
	)
	for _, ch := range matched {
		wg.Add(1)
		go func(channel pushChannel) {
			defer wg.Done()
			select {
			case d.sem <- struct{}{}:
				defer func() { <-d.sem }()
			case <-ctx.Done():
				mu.Lock()
				errs = append(errs, ctx.Err())
				mu.Unlock()
				return
			}
			if err := d.sendToChannel(ctx, channel, payload); err != nil {
				sanitized := sanitizeChannelError(err, channel)
				log.Printf("push: delivery failed channel=%s type=%s err=%s", channel.ID, channel.Type, sanitized)
				mu.Lock()
				errs = append(errs, errors.New(sanitized))
				mu.Unlock()
			} else {
				mu.Lock()
				delivered++
				mu.Unlock()
			}
		}(ch)
	}
	wg.Wait()
	if delivered == 0 && len(errs) > 0 {
		return 0, fmt.Errorf("all external push channels failed: %w", errs[0])
	}
	return delivered, nil
}

func (d *pushDispatcher) SendTest(ctx context.Context, ch pushChannel) error {
	if d == nil {
		return fmt.Errorf("push dispatcher unavailable")
	}
	d.mu.RLock()
	gid := d.gatewayID
	gname := d.gatewayName
	redacted := d.redact
	d.mu.RUnlock()
	if gname == "" && !redacted {
		gname = "Modex"
	}
	payload := buildTestPushPayload(gid, gname, redacted)
	if err := d.sendToChannel(ctx, ch, payload); err != nil {
		if errors.Is(err, errPushChannelNotFound) || errors.Is(err, errInvalidPushChannel) || errors.Is(err, errReadOnlyEnvChannel) {
			return err
		}
		return errors.New(sanitizeChannelError(err, ch))
	}
	return nil
}

func (d *pushDispatcher) SendTestByID(ctx context.Context, id string) error {
	if d == nil || d.store == nil {
		return errPushChannelNotFound
	}
	ch, ok := d.store.Get(id)
	if !ok {
		return errPushChannelNotFound
	}
	return d.SendTest(ctx, ch)
}

func (d *pushDispatcher) sendToChannel(ctx context.Context, ch pushChannel, payload pushPayload) error {
	localized, lang := d.prepareChannelPayload(ch, payload)
	switch ch.Type {
	case pushChannelTypeBark:
		return d.sendBark(ctx, ch, localized, lang)
	case pushChannelTypeFeishu:
		return d.sendFeishu(ctx, ch, localized, lang)
	case pushChannelTypeDingTalk:
		return d.sendDingTalk(ctx, ch, localized, lang)
	case pushChannelTypeTelegram:
		return d.sendTelegram(ctx, ch, localized, lang)
	case pushChannelTypeDiscord:
		return d.sendDiscord(ctx, ch, localized, lang)
	case pushChannelTypeSlack:
		return d.sendSlack(ctx, ch, localized, lang)
	case pushChannelTypeWebhook:
		return d.sendGenericWebhook(ctx, ch, localized, lang)
	default:
		return fmt.Errorf("unsupported push channel type %q", ch.Type)
	}
}

func (d *pushDispatcher) prepareChannelPayload(ch pushChannel, payload pushPayload) (pushPayload, string) {
	redacted := d.Redact()
	lang := "zh"
	if strings.TrimSpace(ch.Lang) != "" {
		lang = ch.Lang
	}
	out := payload
	if payload.Meta != nil {
		out.Meta = sanitizePushMeta(payload.Meta, redacted)
	}
	if redacted {
		out.GatewayName = ""
		out.Subtitle = ""
	}
	if !out.Silent && out.Localize != nil && (strings.TrimSpace(ch.Lang) != "" || out.Title == "" || out.Category == pushCategoryTest) {
		lt, lb := out.Localize(lang)
		if lt != "" {
			out.Title = sanitizePushText(lt)
		}
		if lb != "" {
			out.Body = sanitizePushText(lb)
		}
	}
	return out, lang
}

func matchesChannelEvents(ch pushChannel, payload pushPayload) bool {
	if payload.Silent {
		if payload.Action == "dismiss_approval" {
			if ch.Type != pushChannelTypeBark || !ch.effectiveAutoRecall() || strings.TrimSpace(payload.ThreadID) == "" {
				return false
			}
			if len(ch.Events) == 0 {
				return true
			}
			for _, ev := range ch.Events {
				if strings.EqualFold(ev, "approval") || strings.EqualFold(ev, "action") {
					return true
				}
			}
			return false
		}
		return false
	}
	if payload.Category == pushCategoryTest {
		return true
	}
	if len(ch.Events) == 0 {
		return true
	}
	group := eventGroupForCategory(payload.Category)
	for _, ev := range ch.Events {
		if strings.EqualFold(ev, group) || strings.EqualFold(ev, payload.Category) {
			return true
		}
	}
	return false
}

func eventGroupForCategory(category string) string {
	switch strings.ToLower(strings.TrimSpace(category)) {
	case pushCategoryApproval:
		return "approval"
	case pushCategoryQuestion:
		return "question"
	case pushCategoryCompleted:
		return "completed"
	case pushCategoryError:
		return "error"
	case pushCategoryTest:
		return "test"
	default:
		return strings.ToLower(strings.TrimSpace(category))
	}
}

func resolveWebURL(ch pushChannel, payload pushPayload) string {
	base := strings.TrimRight(strings.TrimSpace(ch.WebBaseURL), "/")
	if base == "" {
		return ""
	}
	if err := validateDisplayHTTPURL(base, "web_base_url"); err != nil {
		return ""
	}
	tid := strings.TrimSpace(payload.ThreadID)
	if tid != "" && payload.Category != pushCategoryTest {
		return base + "/#thread=" + url.PathEscape(tid)
	}
	return base
}

func resolveAppURL(payload pushPayload) string {
	raw := strings.TrimSpace(payload.URL)
	if strings.HasPrefix(strings.ToLower(raw), "codexmobile://") {
		return raw
	}
	tid := strings.TrimSpace(payload.ThreadID)
	if tid != "" {
		return "codexmobile://thread/" + url.PathEscape(tid)
	}
	return ""
}

func resolveClickURL(ch pushChannel, payload pushPayload) string {
	mode := ch.effectiveClickMode()
	if mode == clickModeNone {
		return ""
	}
	switch ch.Type {
	case pushChannelTypeBark:
		switch mode {
		case clickModeWeb:
			return resolveWebURL(ch, payload)
		case clickModeApp:
			return resolveAppURL(payload)
		default:
			if appURL := resolveAppURL(payload); appURL != "" {
				return appURL
			}
			return resolveWebURL(ch, payload)
		}
	case pushChannelTypeFeishu, pushChannelTypeDingTalk, pushChannelTypeTelegram, pushChannelTypeDiscord, pushChannelTypeSlack:
		return resolveWebURL(ch, payload)
	default:
		switch mode {
		case clickModeWeb:
			return resolveWebURL(ch, payload)
		case clickModeApp:
			return resolveAppURL(payload)
		default:
			if webURL := resolveWebURL(ch, payload); webURL != "" {
				return webURL
			}
			return resolveAppURL(payload)
		}
	}
}

func (d *pushDispatcher) doPostJSON(
	ctx context.Context,
	targetURL string,
	body []byte,
	headers map[string]string,
) (int, []byte, error) {
	if err := d.ValidateURL(targetURL); err != nil {
		return 0, nil, err
	}

	const maxAttempts = 2
	var lastErr error
	for attempt := 0; attempt < maxAttempts; attempt++ {
		if attempt > 0 {
			select {
			case <-ctx.Done():
				return 0, nil, ctx.Err()
			case <-time.After(webhookRetryBackoff):
			}
		}

		req, err := http.NewRequestWithContext(ctx, http.MethodPost, targetURL, bytes.NewReader(body))
		if err != nil {
			return 0, nil, err
		}
		req.Header.Set("Content-Type", "application/json; charset=utf-8")
		req.Header.Set("User-Agent", "Modex-Gateway")
		for k, v := range headers {
			req.Header.Set(k, v)
		}

		resp, err := d.doWebhookHTTP(req)
		if err != nil {
			lastErr = err
			if isNonRetryablePushErr(ctx, err) {
				return 0, nil, err
			}
			continue
		}
		respBody, readErr := io.ReadAll(io.LimitReader(resp.Body, webhookMaxRespBodySize))
		resp.Body.Close()
		if readErr != nil {
			lastErr = readErr
			continue
		}

		if resp.StatusCode >= 500 || resp.StatusCode == http.StatusTooManyRequests {
			lastErr = fmt.Errorf("HTTP %d: %s", resp.StatusCode, truncateRunes(string(respBody), 180))
			continue
		}
		return resp.StatusCode, respBody, nil
	}
	return 0, nil, lastErr
}

func isNonRetryablePushErr(ctx context.Context, err error) bool {
	if err == nil {
		return false
	}
	if errors.Is(err, context.Canceled) || errors.Is(err, context.DeadlineExceeded) || ctx.Err() != nil {
		return true
	}
	msg := strings.ToLower(err.Error())
	return strings.Contains(msg, "forbidden") ||
		strings.Contains(msg, "blocked redirect") ||
		strings.Contains(msg, "blocked dial") ||
		strings.Contains(msg, "must use https")
}

func sanitizeChannelError(err error, ch pushChannel) string {
	if err == nil {
		return ""
	}
	s := err.Error()
	for _, secret := range []string{ch.BotToken, ch.Secret, ch.EncryptionKey} {
		if secret != "" {
			s = strings.ReplaceAll(s, secret, "***")
		}
	}
	if rawURL := strings.TrimSpace(ch.URL); rawURL != "" {
		masked := maskChannelURL(ch.Type, rawURL)
		if masked == "" {
			masked = "***"
		}
		s = strings.ReplaceAll(s, rawURL, masked)
		if ch.Type == pushChannelTypeBark {
			if eps, perr := parseBarkEndpoints(rawURL, ch.Secret); perr == nil {
				for _, ep := range eps {
					if ep.EndpointURL != "" {
						s = strings.ReplaceAll(s, ep.EndpointURL, maskChannelURL(ch.Type, ep.EndpointURL))
					}
					if ep.DeviceKey != "" && len(ep.DeviceKey) >= 4 {
						s = strings.ReplaceAll(s, ep.DeviceKey, maskSecretSegment(ep.DeviceKey))
					}
				}
			}
		}
	}
	s = pushErrorURLTokenRE.ReplaceAllStringFunc(s, func(raw string) string {
		trimmed := strings.TrimRight(raw, ".,;:)]}")
		suffix := raw[len(trimmed):]
		return maskChannelURL(ch.Type, trimmed) + suffix
	})
	return sanitizePushText(s)
}

func buildTestPushPayload(gatewayID, gatewayName string, redacted bool) pushPayload {
	buildCopy := func(lang string) (string, string) {
		return pushMsgTestTitle(lang), pushMsgTestBody(lang, redacted)
	}
	title, body := buildCopy("zh")
	meta := sanitizePushMeta(&pushMeta{
		EventType:       "test",
		ThreadTitle:     "Modex Push Diagnostics",
		ActionLabel:     "command",
		CommandOrTarget: "go test ./...",
	}, redacted)
	gwName := gatewayName
	if redacted {
		gwName = ""
	}
	return pushPayload{
		Title:       title,
		Body:        body,
		Group:       "Modex",
		Level:       "active",
		Sound:       "glass",
		Category:    pushCategoryTest,
		GatewayID:   gatewayID,
		GatewayName: gwName,
		Meta:        meta,
		Localize:    buildCopy,
	}
}

// --- HTTP Handlers for /v1/push/channels* & /v1/push/test ---

func writePushStoreError(w http.ResponseWriter, err error) {
	switch {
	case errors.Is(err, errReadOnlyEnvChannel):
		writePushJSONError(w, http.StatusForbidden, err.Error())
	case errors.Is(err, errPushChannelNotFound):
		writePushJSONError(w, http.StatusNotFound, err.Error())
	case errors.Is(err, errInvalidPushChannel):
		writePushJSONError(w, http.StatusBadRequest, err.Error())
	default:
		writePushJSONError(w, http.StatusInternalServerError, "failed to save push channels")
	}
}

func (g *gateway) handlePushChannels(w http.ResponseWriter, r *http.Request, deviceID string) {
	if _, ok := g.authorizeActiveGrant(w, r, deviceID, true); !ok {
		return
	}
	pm := g.pushMgr()
	wd := pm.dispatcher

	rest := strings.TrimPrefix(r.URL.Path, "/v1/push/channels")
	switch {
	case rest == "" || rest == "/":
		switch r.Method {
		case http.MethodGet:
			channels := wd.Store().ListMasked()
			if channels == nil {
				channels = []maskedPushChannel{}
			}
			jsonOut(w, map[string]any{"channels": channels})
		case http.MethodPost:
			var input pushChannelInput
			if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, maxPushChannelBody)).Decode(&input); err != nil {
				writePushJSONError(w, http.StatusBadRequest, "invalid json")
				return
			}
			created, err := wd.Store().Create(input)
			if err != nil {
				writePushStoreError(w, err)
				return
			}
			jsonOut(w, map[string]any{"channel": created})
		default:
			w.WriteHeader(http.StatusMethodNotAllowed)
		}

	case rest == "/test":
		if r.Method != http.MethodPost {
			w.WriteHeader(http.StatusMethodNotAllowed)
			return
		}
		rc := http.NewResponseController(w)
		_ = rc.SetWriteDeadline(time.Now().Add(20 * time.Second))
		var input pushChannelInput
		if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, maxPushChannelBody)).Decode(&input); err != nil {
			writePushJSONError(w, http.StatusBadRequest, "invalid json")
			return
		}
		draft, err := wd.Store().ResolveDraft(input)
		if err != nil {
			writePushStoreError(w, err)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 15*time.Second)
		defer cancel()
		if err := wd.SendTest(ctx, draft); err != nil {
			writePushJSONError(w, http.StatusBadGateway, err.Error())
			return
		}
		jsonOut(w, map[string]string{
			"status":  "ok",
			"message": "test notification delivered",
		})

	case strings.HasPrefix(rest, "/"):
		trimmed := strings.TrimPrefix(rest, "/")
		if strings.HasSuffix(trimmed, "/test") {
			id := strings.TrimSuffix(trimmed, "/test")
			if id == "" || strings.Contains(id, "/") {
				http.NotFound(w, r)
				return
			}
			if r.Method != http.MethodPost {
				w.WriteHeader(http.StatusMethodNotAllowed)
				return
			}
			rc := http.NewResponseController(w)
			_ = rc.SetWriteDeadline(time.Now().Add(20 * time.Second))
			ctx, cancel := context.WithTimeout(r.Context(), 15*time.Second)
			defer cancel()
			if err := wd.SendTestByID(ctx, id); err != nil {
				if errors.Is(err, errPushChannelNotFound) {
					writePushJSONError(w, http.StatusNotFound, err.Error())
					return
				}
				if errors.Is(err, errInvalidPushChannel) {
					writePushJSONError(w, http.StatusBadRequest, err.Error())
					return
				}
				writePushJSONError(w, http.StatusBadGateway, err.Error())
				return
			}
			jsonOut(w, map[string]string{
				"status":  "ok",
				"message": "test notification delivered",
			})
			return
		}
		id := trimmed
		if id == "" || strings.Contains(id, "/") {
			http.NotFound(w, r)
			return
		}
		switch r.Method {
		case http.MethodPut:
			var input pushChannelInput
			if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, maxPushChannelBody)).Decode(&input); err != nil {
				writePushJSONError(w, http.StatusBadRequest, "invalid json")
				return
			}
			updated, err := wd.Store().Update(id, input)
			if err != nil {
				writePushStoreError(w, err)
				return
			}
			jsonOut(w, map[string]any{"channel": updated})
		case http.MethodDelete:
			if err := wd.Store().Delete(id); err != nil {
				writePushStoreError(w, err)
				return
			}
			jsonOut(w, map[string]string{"status": "ok", "id": id})
		default:
			w.WriteHeader(http.StatusMethodNotAllowed)
		}

	default:
		http.NotFound(w, r)
	}
}

func (g *gateway) handlePushTest(w http.ResponseWriter, r *http.Request, deviceID string) {
	if r.Method != http.MethodPost {
		w.WriteHeader(http.StatusMethodNotAllowed)
		return
	}
	if _, ok := g.authorizeActiveGrant(w, r, deviceID, true); !ok {
		return
	}
	rc := http.NewResponseController(w)
	_ = rc.SetWriteDeadline(time.Now().Add(20 * time.Second))
	pm := g.pushMgr()
	wd := pm.dispatcher

	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxPushChannelBody))
	if err != nil {
		writePushJSONError(w, http.StatusBadRequest, "invalid body")
		return
	}
	trimmed := bytes.TrimSpace(body)

	ctx, cancel := context.WithTimeout(r.Context(), 15*time.Second)
	defer cancel()

	if len(trimmed) > 0 && !bytes.Equal(trimmed, []byte("{}")) {
		var req struct {
			ChannelID string `json:"channel_id"`
			Type      string `json:"type"`
		}
		if err := json.Unmarshal(trimmed, &req); err != nil {
			writePushJSONError(w, http.StatusBadRequest, "invalid json")
			return
		}
		if cid := strings.TrimSpace(req.ChannelID); cid != "" {
			if err := wd.SendTestByID(ctx, cid); err != nil {
				if errors.Is(err, errPushChannelNotFound) || errors.Is(err, errInvalidPushChannel) || errors.Is(err, errReadOnlyEnvChannel) {
					writePushStoreError(w, err)
					return
				}
				writePushJSONError(w, http.StatusBadGateway, err.Error())
				return
			}
			jsonOut(w, map[string]any{
				"status":    "ok",
				"delivered": 1,
				"message":   "test notification delivered",
			})
			return
		}
		if strings.TrimSpace(req.Type) != "" {
			var draftIn pushChannelInput
			if err := json.Unmarshal(trimmed, &draftIn); err != nil {
				writePushJSONError(w, http.StatusBadRequest, "invalid json")
				return
			}
			draft, err := wd.Store().ResolveDraft(draftIn)
			if err != nil {
				writePushStoreError(w, err)
				return
			}
			if err := wd.SendTest(ctx, draft); err != nil {
				writePushJSONError(w, http.StatusBadGateway, err.Error())
				return
			}
			jsonOut(w, map[string]any{
				"status":    "ok",
				"delivered": 1,
				"message":   "test notification delivered",
			})
			return
		}
	}

	if !wd.Store().HasEnabledChannels() {
		writePushJSONError(w, http.StatusBadRequest, "no enabled push channels")
		return
	}
	wd.mu.RLock()
	gid, gname, redacted := wd.gatewayID, wd.gatewayName, wd.redact
	wd.mu.RUnlock()
	if gname == "" && !redacted {
		gname = "Modex"
	}
	delivered, err := wd.Send(ctx, buildTestPushPayload(gid, gname, redacted))
	if err != nil {
		writePushJSONError(w, http.StatusBadGateway, err.Error())
		return
	}
	jsonOut(w, map[string]any{
		"status":    "ok",
		"delivered": delivered,
		"message":   "test notification delivered",
	})
}
