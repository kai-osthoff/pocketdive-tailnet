// SPDX-License-Identifier: GPL-3.0-only
//go:build appvpn

package main

/*
#include <stdint.h>
extern void pdEvent(int64_t id, int kind, void *bytes, int count);
*/
import "C"
import (
	"context"
	"time"
	"unsafe"
)

// Calls from Swift are serialized on the provider queue. Each socket has
// at most one outstanding read and one write. Callbacks copy bytes immediately.
//
//export pdStart
func pdStart(raw unsafe.Pointer, size C.int) C.int {
	if size <= 0 || size > 32768 {
		return 1
	}
	p, e := parse(C.GoStringN((*C.char)(raw), size))
	if e != nil {
		return 1
	}
	vpn.stop()
	ctx, cancel := context.WithTimeout(context.Background(), 9*time.Second)
	defer cancel()
	t, e := start(ctx, p)
	if e != nil {
		return 2
	}
	vpn.Lock()
	vpn.active = t
	vpn.Unlock()
	return 0
}

//export pdStop
func pdStop() { vpn.stop() }

//export pdClose
func pdClose(id C.int64_t) { vpn.drop(int64(id)) }

//export pdDial
func pdDial(id C.int64_t, host *C.char, port, udp C.int) {
	network := "tcp"
	if udp != 0 {
		network = "udp"
	}
	vpn.open(int64(id), network, C.GoString(host), int(port), func(ok bool) {
		if ok {
			C.pdEvent(id, 1, nil, 0)
		} else {
			C.pdEvent(id, -1, nil, 0)
		}
	})
}

//export pdRead
func pdRead(id C.int64_t) {
	c := vpn.connection(int64(id))
	if c == nil {
		return
	}
	go func() {
		b := make([]byte, 65536)
		n, e := c.Read(b)
		if e != nil && n == 0 {
			C.pdEvent(id, -1, nil, 0)
			return
		}
		C.pdEvent(id, 2, unsafe.Pointer(&b[0]), C.int(n))
	}()
}

//export pdWrite
func pdWrite(id C.int64_t, b unsafe.Pointer, size C.int) {
	c := vpn.connection(int64(id))
	if c == nil {
		return
	}
	data := C.GoBytes(b, size)
	go func() {
		c.SetWriteDeadline(time.Now().Add(20 * time.Second))
		n, e := c.Write(data)
		if e != nil || n != len(data) {
			C.pdEvent(id, -1, nil, 0)
			return
		}
		C.pdEvent(id, 3, nil, 0)
	}()
}
