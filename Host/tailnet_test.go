// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"encoding/base64"
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func TestTailnetPolicy(t *testing.T) {
	mac := netip.MustParseAddr("100.64.0.1")
	phone := netip.MustParseAddr("100.127.255.254")
	var s tailStatus
	err := json.Unmarshal([]byte(`{"BackendState":"Running","Self":{"ID":"mac","Online":true,"TailscaleIPs":["100.64.0.1"]},"Peer":{"key":{"ID":"phone","OS":"iOS","InNetworkMap":true,"Online":true,"TailscaleIPs":["100.127.255.254","fd7a:115c:a1e0::1234"]}}}`), &s)
	if err != nil {
		t.Fatal(err)
	}
	link, err := s.selectPhone(mac, phone)
	if err != nil || link.phoneID != "phone" {
		t.Fatal(link, err)
	}
	for _, ip := range []string{"100.63.255.255", "100.128.0.0", "192.168.1.1", "127.0.0.1", "::1", "100.64.0.2"} {
		if _, e := s.selectPhone(mac, netip.MustParseAddr(ip)); e == nil {
			t.Fatal(ip)
		}
	}
	peer := s.Peer["key"]
	for _, change := range []func(*nodeStatus){
		func(p *nodeStatus) { p.OS = "macOS" },
		func(p *nodeStatus) { p.Expired = true },
		func(p *nodeStatus) { p.ShareeNode = true },
		func(p *nodeStatus) { p.Online = false },
		func(p *nodeStatus) { p.ID = "" },
		func(p *nodeStatus) { p.InNetworkMap = false },
	} {
		n := peer
		change(&n)
		s.Peer["key"] = n
		if _, e := s.selectPhone(mac, phone); e == nil {
			t.Fatal("invalid peer accepted", n)
		}
	}
	s.Peer["key"] = peer
	s.BackendState = "Stopped"
	if _, e := s.selectPhone(mac, phone); e == nil {
		t.Fatal("stopped")
	}
	for _, change := range []func(*linkState){
		func(p *linkState) { p.index++ },
		func(p *linkState) { p.phoneID = "replacement" },
		func(p *linkState) { p.selfID = "changed" }, nil} {
		ticks := make(chan time.Time, 2)
		ticks <- time.Now()
		ticks <- time.Now()
		close(ticks)
		calls := 0
		err := link.watch(func(a, b netip.Addr) (linkState, error) {
			calls++
			if calls == 1 {
				return link, nil
			}
			if change == nil {
				return link, offline
			}
			next := link
			change(&next)
			return next, nil
		}, ticks)
		if err != offline || calls != 2 {
			t.Fatal("did not stop on change")
		}
	}
}

func TestPhoneListener(t *testing.T) {
	raw, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer raw.Close()
	l := phoneListener{raw, netip.MustParseAddr("100.64.0.2")}
	done := make(chan error, 1)
	go func() {
		c, e := l.Accept()
		if c != nil {
			c.Close()
		}
		done <- e
	}()
	c, err := net.Dial("tcp4", raw.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	c.SetReadDeadline(time.Now().Add(2 * time.Second))
	if _, e := c.Read(make([]byte, 1)); e == nil || strings.Contains(e.Error(), "timeout") {
		t.Fatal(e)
	}
	raw.Close()
	if <-done == nil {
		t.Fatal("other source accepted")
	}
}

func TestCamera(t *testing.T) {
	jpeg := fake(0.5, 0.5)
	encode := base64.StdEncoding.EncodeToString
	for _, valid := range []string{"-", encode(jpeg)} {
		if got, ok := cameraMessage(valid); !ok || got != valid {
			t.Fatal("valid camera message rejected")
		}
	}
	for _, bad := range []string{"", "!", "AAAA", encode(jpeg[:len(jpeg)/2]), encode(make([]byte, 360*1024+1))} {
		if _, ok := cameraMessage(bad); ok {
			t.Fatal("bad camera message accepted")
		}
	}
}

func TestNativeApproval(t *testing.T) {
	for _, correct := range []bool{false, true} {
		approvals := make(chan string, 1)
		token := strings.Repeat("a", 43)
		h := &Host{demo: true, token: token, approvals: approvals}
		s := httptest.NewTLSServer(h)
		d := websocket.Dialer{TLSClientConfig: s.Client().Transport.(*http.Transport).TLSClientConfig}
		c, _, e := d.Dial("wss"+s.URL[5:]+"/session", http.Header{"Authorization": {"Bearer " + token}})
		if e != nil {
			t.Fatal(e)
		}
		c.SetReadDeadline(time.Now().Add(2 * time.Second))
		var prompt map[string]string
		if e := c.ReadJSON(&prompt); e != nil || prompt["type"] != "verify" || len(prompt["code"]) != 6 {
			t.Fatal("expected challenge", e)
		}
		if correct {
			approvals <- prompt["code"]
		} else {
			approvals <- "wrong"
		}
		_, msg, e := c.ReadMessage()
		if correct && (e != nil || string(msg) != "approved") {
			t.Fatal("approval failed", e)
		}
		if !correct && e == nil {
			t.Fatal("wrong code accepted")
		}
		c.Close()
		s.Close()
	}
}
