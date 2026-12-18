// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"context"
	"encoding/json"
	"errors"
	"net"
	"net/netip"
	"os"
	"os/exec"
	"strings"
	"time"
)

var tailRange = netip.MustParsePrefix("100.64.0.0/10")
var offline = errors.New("Tailscale or selected iPhone unavailable")

type nodeStatus struct {
	ID, OS                                    string
	Online, Expired, ShareeNode, InNetworkMap bool
	TailscaleIPs                              []netip.Addr
}
type tailStatus struct {
	BackendState string
	Self         nodeStatus
	Peer         map[string]nodeStatus
}
type linkState struct {
	mac, phone      netip.Addr
	selfID, phoneID string
	index           int
}

func (n nodeStatus) owns(ip netip.Addr) bool {
	if !tailRange.Contains(ip) || n.ID == "" || !n.Online || n.Expired || n.ShareeNode {
		return false
	}
	for _, a := range n.TailscaleIPs {
		if a == ip {
			return true
		}
	}
	return false
}
func (s tailStatus) selectPhone(mac, phone netip.Addr) (linkState, error) {
	if s.BackendState == "Running" && mac != phone && s.Self.owns(mac) {
		for _, n := range s.Peer {
			if n.InNetworkMap && strings.EqualFold(n.OS, "iOS") && n.owns(phone) {
				return linkState{mac: mac, phone: phone, selfID: s.Self.ID, phoneID: n.ID}, nil
			}
		}
	}
	return linkState{}, offline
}
func status(mac, phone netip.Addr) (linkState, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, "/Applications/Tailscale.app/Contents/MacOS/Tailscale", "status", "--json")
	cmd.Env = append(os.Environ(), "TAILSCALE_BE_CLI=1")
	data, err := cmd.Output()
	var s tailStatus
	if err != nil || json.Unmarshal(data, &s) != nil {
		return linkState{}, offline
	}
	link, err := s.selectPhone(mac, phone)
	if err != nil {
		return linkState{}, err
	}
	interfaces, err := net.Interfaces()
	if err != nil {
		return linkState{}, err
	}
	for _, i := range interfaces {
		if !strings.HasPrefix(i.Name, "utun") || i.Flags&net.FlagUp == 0 {
			continue
		}
		addrs, _ := i.Addrs()
		for _, a := range addrs {
			p, e := netip.ParsePrefix(a.String())
			if e == nil && p.Addr() == mac {
				link.index = i.Index
				return link, nil
			}
		}
	}
	return linkState{}, offline
}

// Reject other devices before the TLS handshake, even if they have the QR.
type phoneListener struct {
	net.Listener
	phone netip.Addr
}

func (l phoneListener) Accept() (net.Conn, error) {
	for {
		c, e := l.Listener.Accept()
		if e != nil {
			return nil, e
		}
		if a, ok := c.RemoteAddr().(*net.TCPAddr); ok && a.AddrPort().Addr().Unmap() == l.phone {
			return c, nil
		}
		c.Close()
	}
}
func (l linkState) watch(check func(netip.Addr, netip.Addr) (linkState, error), ticks <-chan time.Time) error {
	for range ticks {
		if next, err := check(l.mac, l.phone); err != nil || next != l {
			return offline
		}
	}
	return nil
}
