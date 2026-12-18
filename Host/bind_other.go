// SPDX-License-Identifier: GPL-3.0-only
//go:build !darwin

package main

import "net"

func listenTunnel(string, int) (net.Listener, error) { return nil, offline }
