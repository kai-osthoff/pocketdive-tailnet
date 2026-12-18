// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"context"
	"crypto/ecdh"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"fmt"
	"io"
	"net"
	"net/netip"
	"strings"
	"testing"
	"time"

	"golang.org/x/net/dns/dnsmessage"
	"golang.zx2c4.com/wireguard/conn"
	"golang.zx2c4.com/wireguard/device"
	"golang.zx2c4.com/wireguard/tun/netstack"
)

func key(t *testing.T) *ecdh.PrivateKey {
	k, e := ecdh.X25519().GenerateKey(rand.Reader)
	if e != nil {
		t.Fatal(e)
	}
	return k
}
func conf(a, b *ecdh.PrivateKey) string {
	return fmt.Sprintf("[Interface]\nAddress=10.4.0.2/32\nDNS=10.4.0.1\nPrivateKey=%s\n[Peer]\nPublicKey=%s\nAllowedIPs=0.0.0.0/0\nEndpoint=192.0.2.1:51820\n", base64.StdEncoding.EncodeToString(a.Bytes()), base64.StdEncoding.EncodeToString(b.PublicKey().Bytes()))
}
func TestProfile(t *testing.T) {
	raw := conf(key(t), key(t))
	if _, e := parse(raw); e != nil {
		t.Fatal(e)
	}
	for _, bad := range []string{raw + "[Peer]\n", raw + "PostUp = test\n", raw + "DNS=x\n", strings.Replace(raw, "192.0.2.1", "127.0.0.1", 1), strings.Replace(raw, "0.0.0.0/0", "10.0.0.0/8", 1), strings.Replace(raw, "PrivateKey=", "PrivateKey=x", 1), strings.Repeat("x", 32769)} {
		if _, e := parse(bad); e == nil {
			t.Fatal("invalid configuration accepted")
		}
	}
	for _, ip := range []string{"127.0.0.1", "::1", "10.1.2.3", "100.64.1.2", "::ffff:100.64.1.2", "fd7a:115c:a1e0::1", "fe80::1"} {
		if publicIP(netip.MustParseAddr(ip)) {
			t.Fatal(ip)
		}
	}
}

func TestLocalWireGuard(t *testing.T) {
	// Only the two WireGuard UDP sockets use the OS. Documentation addresses
	// below are assigned exclusively inside the two memory-backed stacks.
	client, server := key(t), key(t)
	p, e := parse(conf(client, server))
	if e != nil {
		t.Fatal(e)
	}
	dst := netip.MustParseAddr("192.0.2.10")
	nic, stack, e := netstack.CreateNetTUN([]netip.Addr{dst, p.dns[0]}, nil, 1280)
	if e != nil {
		t.Fatal(e)
	}
	d := device.NewDevice(nic, conn.NewDefaultBind(), device.NewLogger(device.LogLevelSilent, ""))
	defer d.Close()
	if e = d.IpcSet("private_key=" + hex.EncodeToString(server.Bytes()) + "\npublic_key=" + hex.EncodeToString(client.PublicKey().Bytes()) + "\nallowed_ip=10.4.0.2/32\n"); e != nil {
		t.Fatal("peer setup")
	}
	if e = d.Up(); e != nil {
		t.Fatal(e)
	}
	state, _ := d.IpcGet()
	port, _, _ := strings.Cut(strings.Split(state, "listen_port=")[1], "\n")
	p.ipc = strings.Replace(p.ipc, "192.0.2.1:51820", "127.0.0.1:"+port, 1)
	ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
	defer cancel()
	tun, e := start(ctx, p)
	if e != nil {
		t.Fatal(e)
	}
	v := engine{active: tun, streams: map[int64]*stream{}}
	defer v.stop()
	resolver, e := stack.ListenUDPAddrPort(netip.AddrPortFrom(p.dns[0], 53))
	if e != nil {
		t.Fatal(e)
	}
	defer resolver.Close()
	go func() {
		buf := make([]byte, 1500)
		for {
			size, addr, err := resolver.ReadFrom(buf)
			if err != nil {
				return
			}
			var query dnsmessage.Message
			if query.Unpack(buf[:size]) != nil || len(query.Questions) != 1 {
				return
			}
			q := query.Questions[0]
			query.Response = true
			query.RecursionAvailable = true
			if q.Type == dnsmessage.TypeA {
				query.Answers = []dnsmessage.Resource{{Header: dnsmessage.ResourceHeader{Name: q.Name, Type: q.Type, Class: q.Class, TTL: 10}, Body: &dnsmessage.AResource{A: dst.As4()}}}
			}
			response, err := query.Pack()
			if err != nil {
				return
			}
			resolver.WriteTo(response, addr)
		}
	}()
	remote := netip.AddrPortFrom(dst, 8443)
	tcp, e := stack.ListenTCPAddrPort(remote)
	if e != nil {
		t.Fatal(e)
	}
	defer tcp.Close()
	udp, e := stack.ListenUDPAddrPort(remote)
	if e != nil {
		t.Fatal(e)
	}
	defer udp.Close()
	go func() {
		c, e := tcp.Accept()
		if e == nil {
			defer c.Close()
			io.Copy(c, c)
		}
	}()
	go func() {
		b := make([]byte, 128)
		n, addr, e := udp.ReadFrom(b)
		if e == nil {
			udp.WriteTo(b[:n], addr)
		}
	}()
	for _, proto := range []string{"tcp", "udp"} {
		ready := make(chan bool, 1)
		v.open(1, proto, "echo.test", 8443, func(ok bool) { ready <- ok })
		select {
		case ok := <-ready:
			if !ok {
				t.Fatal(proto, "dial")
			}
		case <-ctx.Done():
			t.Fatal("timeout")
		}
		c := v.connection(1)
		c.SetDeadline(time.Now().Add(3 * time.Second))
		if _, e = io.WriteString(c, "test"); e != nil {
			t.Fatal(e)
		}
		b := make([]byte, 4)
		if _, e = io.ReadFull(c, b); e != nil || string(b) != "test" {
			t.Fatal(proto, e)
		}
		if proto == "udp" {
			v.stop()
		} else {
			v.drop(1)
		}
		if v.connection(1) != nil {
			t.Fatal("connection survived stop")
		}
	}
	v.open(2, "tcp", dst.String(), 8443, func(ok bool) {
		if ok {
			t.Fatal("unexpected fallback")
		}
	})
}

func TestNoHandshake(t *testing.T) {
	p, _ := parse(conf(key(t), key(t)))
	sink, e := net.ListenPacket("udp4", "127.0.0.1:0")
	if e != nil {
		t.Fatal(e)
	}
	defer sink.Close()
	p.ipc = strings.Replace(p.ipc, "192.0.2.1:51820", sink.LocalAddr().String(), 1)
	ctx, cancel := context.WithTimeout(context.Background(), 350*time.Millisecond)
	defer cancel()
	if tunnel, e := start(ctx, p); e == nil {
		tunnel.close()
		t.Fatal("reported success without peer")
	}
}
