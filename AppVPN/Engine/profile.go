// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"encoding/base64"
	"encoding/hex"
	"errors"
	"net/netip"
	"strings"
)

var invalid = errors.New("unsupported WireGuard profile")

type profile struct {
	addresses, dns []netip.Addr
	ipc            string
}

// Parse only data fields. Never execute wg-quick hooks or apply system routes.
func parse(raw string) (profile, error) {
	var p profile
	if len(raw) > 32768 {
		return p, invalid
	}
	fields := map[string]string{}
	section := ""
	for _, line := range strings.Split(raw, "\n") {
		line, _, _ = strings.Cut(line, "#")
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		if line == "[Interface]" && section == "" {
			section = "Interface"
			continue
		}
		if line == "[Peer]" && section == "Interface" {
			section = "Peer"
			continue
		}
		name, value, ok := strings.Cut(line, "=")
		key := section + "." + strings.TrimSpace(name)
		value = strings.TrimSpace(value)
		if !ok || value == "" || fields[key] != "" {
			return p, invalid
		}
		switch key {
		case "Interface.PrivateKey", "Interface.Address", "Interface.DNS", "Peer.PublicKey", "Peer.AllowedIPs", "Peer.Endpoint", "Peer.PresharedKey", "Peer.PersistentKeepalive", "Interface.MTU":
			fields[key] = value
		default:
			return p, invalid
		}
	}
	for _, part := range strings.Split(fields["Interface.Address"], ",") {
		prefix, e := netip.ParsePrefix(strings.TrimSpace(part))
		if e != nil || !prefix.Addr().IsGlobalUnicast() {
			return p, invalid
		}
		p.addresses = append(p.addresses, prefix.Addr())
	}
	for _, part := range strings.Split(fields["Interface.DNS"], ",") {
		ip, e := netip.ParseAddr(strings.TrimSpace(part))
		if e != nil || !ip.IsGlobalUnicast() || ip.Zone() != "" {
			return p, invalid
		}
		p.dns = append(p.dns, ip)
	}
	endpoint, e := netip.ParseAddrPort(fields["Peer.Endpoint"])
	if e != nil || endpoint.Port() == 0 || !publicIP(endpoint.Addr()) {
		return p, invalid
	}
	for _, item := range []struct{ key, field string }{{"Interface.PrivateKey", "private_key"}, {"Peer.PublicKey", "public_key"}, {"Peer.PresharedKey", "preshared_key"}} {
		val := fields[item.key]
		if val == "" && item.field == "preshared_key" {
			continue
		}
		decoded, e := base64.StdEncoding.Strict().DecodeString(val)
		if e != nil || len(decoded) != 32 || string(decoded) == string(make([]byte, 32)) {
			return profile{}, invalid
		}
		p.ipc += item.field + "=" + hex.EncodeToString(decoded) + "\n"
	}
	p.ipc += "endpoint=" + endpoint.String() + "\npersistent_keepalive_interval=25\n"
	families := map[bool]bool{}
	for _, part := range strings.Split(fields["Peer.AllowedIPs"], ",") {
		part = strings.TrimSpace(part)
		if part != "0.0.0.0/0" && part != "::/0" {
			return profile{}, invalid
		}
		families[part == "::/0"] = true
		p.ipc += "allowed_ip=" + part + "\n"
	}
	for _, ip := range p.addresses {
		if !families[ip.Is6()] {
			return profile{}, invalid
		}
	}
	return p, nil
}

var carrier = netip.MustParsePrefix("100.64.0.0/10")

func publicIP(ip netip.Addr) bool {
	ip = ip.Unmap()
	return ip.Zone() == "" && ip.IsGlobalUnicast() && !ip.IsPrivate() && !carrier.Contains(ip)
}
