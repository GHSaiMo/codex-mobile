package main

import (
	"errors"
	"net"
	"net/http"
	"net/netip"
	"strings"
	"sync"
	"time"

	"codex-mobile/host/internal/e2ee"
)

// Tailscale shares RFC 6598 space with other networks. An address only
// qualifies as a potential route, never as proof of a device's identity.
var sharedIPv4 = netip.MustParsePrefix("100.64.0.0/10")

// https://tailscale.com/docs/reference/reserved-ip-addresses
var reservedTailIPs = [...]netip.Prefix{
	netip.MustParsePrefix("100.100.0.0/24"),
	netip.MustParsePrefix("100.100.100.0/24"),
	netip.MustParsePrefix("100.115.92.0/23"),
}

func tailIP(ip netip.Addr) bool {
	if !sharedIPv4.Contains(ip) {
		return false
	}
	for _, prefix := range reservedTailIPs {
		if prefix.Contains(ip) {
			return false
		}
	}
	return true
}

// A route belongs to an existing pairing. Saving it must never re-submit
// the (potentially stale) account or conversation grants on the panel.
func (g *gateway) setTailscaleIP(id, raw string) error {
	ip := strings.TrimSpace(raw)
	if ip != "" {
		addr, err := netip.ParseAddr(ip)
		if err != nil || !tailIP(addr) {
			return errors.New("请填写这台 iPhone 在 Tailscale 中的 IPv4 地址")
		}
	}
	// Serialize changes with submitted actions. Queued writes check the route
	// after acquiring the same lock, before they reach the desktop.
	g.actions.Lock()
	defer g.actions.Unlock()
	g.mu.Lock()
	defer g.mu.Unlock()
	index := -1
	for i, p := range g.peers {
		if p.ID == id {
			index = i
		} else if ip != "" && p.TailscaleIP == ip {
			return errors.New("这个地址已绑定到另一台设备")
		}
	}
	if index < 0 {
		return errors.New("配对已失效，请刷新页面")
	}
	next := append([]device(nil), g.peers...)
	next[index].TailscaleIP = ip
	return g.persist(next)
}

func (g *gateway) tailscalePeer(src netip.Addr) string {
	if !tailIP(src) {
		return ""
	}
	ip := src.String()
	g.mu.Lock()
	defer g.mu.Unlock()
	for _, p := range g.peers {
		if p.TailscaleIP == ip {
			return p.ID
		}
	}
	return ""
}

// Use the TCP peer, never a client-supplied forwarding header.
func sourceIP(r *http.Request) netip.Addr {
	addr, _ := netip.ParseAddrPort(r.RemoteAddr)
	return addr.Addr().Unmap()
}

func localSource(src netip.Addr) bool {
	return src.Is4() && (src.IsPrivate() || src.IsLoopback())
}

func (g *gateway) routeAllows(src netip.Addr, id string) bool {
	return localSource(src) || (id != "" && g.tailscalePeer(src) == id)
}

func (g *gateway) routeAllowsReq(r *http.Request, id string) bool {
	if id != "" && e2ee.DecryptedDeviceID(r.Context()) == id {
		return true
	}
	return g.routeAllows(sourceIP(r), id)
}

const lanNetworksCacheTTL = 5 * time.Second

var (
	lanNetworksMu      sync.RWMutex
	lanNetworksCached  []netip.Prefix
	lanNetworksExpires time.Time
	lanNetworksScanFn  = scanLANNetworks
)

// Use the same set of physical interfaces for pairing and admission.
func scanLANNetworks() []netip.Prefix {
	var networks []netip.Prefix
	interfaces, _ := net.Interfaces()
	for _, it := range interfaces {
		if it.Flags&net.FlagUp == 0 || !lanInterface(it) {
			continue
		}
		addrs, _ := it.Addrs()
		for _, a := range addrs {
			p, e := netip.ParsePrefix(a.String())
			if e == nil && p.Addr().Is4() && p.Addr().IsPrivate() {
				networks = append(networks, p)
			}
		}
	}
	return networks
}

func lanNetworks() []netip.Prefix {
	now := time.Now()
	lanNetworksMu.RLock()
	if !lanNetworksExpires.IsZero() && now.Before(lanNetworksExpires) {
		cached := lanNetworksCached
		lanNetworksMu.RUnlock()
		return cached
	}
	scanFn := lanNetworksScanFn
	lanNetworksMu.RUnlock()

	networks := scanFn()
	lanNetworksMu.Lock()
	lanNetworksCached = networks
	lanNetworksExpires = now.Add(lanNetworksCacheTTL)
	lanNetworksMu.Unlock()
	return networks
}

type localNets struct {
	net.Listener
	g *gateway
}

func (g *gateway) acceptSource(src, dst netip.Addr, networks func() []netip.Prefix) bool {
	if src.IsLoopback() && dst.IsLoopback() {
		return true
	}
	if !dst.IsPrivate() || (!src.IsPrivate() && g.tailscalePeer(src) == "") {
		return false
	}
	for _, lan := range networks() {
		if lan.Addr() == dst && (lan.Contains(src) || tailIP(src)) {
			return true
		}
	}
	return false
}

func (l localNets) Accept() (net.Conn, error) {
	for {
		c, err := l.Listener.Accept()
		if err != nil {
			return nil, err
		}
		src := c.RemoteAddr().(*net.TCPAddr).AddrPort().Addr().Unmap()
		dst := c.LocalAddr().(*net.TCPAddr).AddrPort().Addr().Unmap()
		if l.g.acceptSource(src, dst, lanNetworks) {
			return c, nil
		}
		c.Close()
	}
}
