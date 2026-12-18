// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"context"
	"net"
	"syscall"

	"golang.org/x/sys/unix"
)

func listenTunnel(addr string, index int) (net.Listener, error) {
	if index <= 0 {
		return nil, offline
	}
	cfg := net.ListenConfig{Control: func(_, _ string, raw syscall.RawConn) error {
		var err error
		if e := raw.Control(func(fd uintptr) {
			err = unix.SetsockoptInt(int(fd), unix.IPPROTO_IP, unix.IP_BOUND_IF, index)
		}); e != nil {
			return e
		}
		return err
	}}
	return cfg.Listen(context.Background(), "tcp4", addr)
}
