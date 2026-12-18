// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"context"
	"net"
	"net/netip"
	"strconv"
	"strings"
	"sync"
	"time"

	"golang.zx2c4.com/wireguard/conn"
	"golang.zx2c4.com/wireguard/device"
	"golang.zx2c4.com/wireguard/tun/netstack"
)

type tunnel struct {
	dev    *device.Device
	stack  *netstack.Net
	ctx    context.Context
	cancel context.CancelFunc
}

func (t *tunnel) close() { t.cancel(); t.dev.Close() }
func start(ctx context.Context, p profile) (*tunnel, error) {
	nic, n, e := netstack.CreateNetTUN(p.addresses, p.dns, 1280)
	if e != nil {
		return nil, e
	}
	d := device.NewDevice(nic, conn.NewDefaultBind(), device.NewLogger(device.LogLevelSilent, ""))
	if e = d.IpcSet(p.ipc); e == nil {
		e = d.Up()
	}
	if e != nil {
		d.Close()
		return nil, invalid
	}
	// A keepalive initiates the handshake. Never report a parsed profile as connected.
	timer := time.NewTicker(200 * time.Millisecond)
	defer timer.Stop()
	for {
		select {
		case <-ctx.Done():
			d.Close()
			return nil, ctx.Err()
		case <-timer.C:
			state, err := d.IpcGet()
			if err != nil {
				d.Close()
				return nil, invalid
			}
			for _, line := range strings.Split(state, "\n") {
				if v, ok := strings.CutPrefix(line, "last_handshake_time_sec="); ok && v != "0" && v != "" {
					life, cancel := context.WithCancel(context.Background())
					return &tunnel{d, n, life, cancel}, nil
				}
			}
		}
	}
}

// No OS dialer, no proxy environment variables and no direct retry.
func (t *tunnel) dial(ctx context.Context, network, host string, port int) (net.Conn, error) {
	if port < 1 || port > 65535 || host == "" || len(host) > 253 || strings.ContainsAny(host, "\x00%") {
		return nil, invalid
	}
	if network != "tcp" && network != "udp" {
		return nil, invalid
	}
	ips, err := t.stack.LookupContextHost(ctx, host)
	if err != nil {
		return nil, err
	}
	for _, s := range ips {
		ip, e := netip.ParseAddr(s)
		if e != nil || !publicIP(ip) {
			continue
		}
		c, e := t.stack.DialContext(ctx, network, net.JoinHostPort(ip.Unmap().String(), strconv.Itoa(port)))
		if e == nil {
			return c, nil
		}
	}
	return nil, invalid
}

type stream struct {
	cancel context.CancelFunc
	conn   net.Conn
}
type engine struct {
	sync.Mutex
	active  *tunnel
	streams map[int64]*stream
}

var vpn = engine{streams: map[int64]*stream{}}

func (v *engine) drop(id int64) {
	v.Lock()
	s := v.streams[id]
	delete(v.streams, id)
	v.Unlock()
	if s != nil {
		s.cancel()
		if s.conn != nil {
			s.conn.Close()
		}
	}
}
func (v *engine) stop() {
	v.Lock()
	t := v.active
	v.active = nil
	old := v.streams
	v.streams = map[int64]*stream{}
	v.Unlock()
	for _, s := range old {
		s.cancel()
		if s.conn != nil {
			s.conn.Close()
		}
	}
	if t != nil {
		t.close()
	}
}
func (v *engine) open(id int64, network, host string, port int, notify func(bool)) {
	v.Lock()
	t := v.active
	if t == nil || len(v.streams) >= 512 || v.streams[id] != nil {
		v.Unlock()
		notify(false)
		return
	}
	ctx, cancel := context.WithCancel(t.ctx)
	s := &stream{cancel: cancel}
	v.streams[id] = s
	v.Unlock()
	go func() {
		timeout, done := context.WithTimeout(ctx, 12*time.Second)
		defer done()
		c, err := t.dial(timeout, network, host, port)
		v.Lock()
		if v.streams[id] != s {
			v.Unlock()
			if c != nil {
				c.Close()
			}
			return
		}
		s.conn = c
		v.Unlock()
		notify(err == nil)
	}()
}
func (v *engine) connection(id int64) net.Conn {
	v.Lock()
	defer v.Unlock()
	if s := v.streams[id]; s != nil {
		return s.conn
	}
	return nil
}
func main() {}
