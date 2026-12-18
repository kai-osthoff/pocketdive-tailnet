// SPDX-License-Identifier: GPL-3.0-only

package main

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"image"
	"image/color"
	"image/jpeg"
	"log"
	"math/big"
	"net"
	"net/http"
	"net/netip"
	"os"
	"runtime"
	"strings"
	"sync"
	"sync/atomic"
	"time"
	"unicode/utf8"

	"github.com/gorilla/websocket"

	"github.com/zalando/go-keyring"
)

type Identity struct {
	Cert, Key []byte
	Token     string
}
type Event struct {
	Op   string
	X, Y float64
	Text string
}
type Host struct {
	token     string
	demo      bool
	busy      atomic.Bool
	approvals <-chan string
	viewOnly  bool
}

var panel bool

func emit(event string, value any) {
	if panel {
		fmt.Printf("%s %v\n", event, value)
	}
}

var b64 = base64.RawURLEncoding

func check(err error) {
	if err != nil {
		log.Fatal(err)
	}
}
func identity(demo, reset bool) Identity {
	const service = "local.pocketdive.tailnet.host"
	var id Identity
	if !demo && !reset {
		s, e := keyring.Get(service, "identity")
		if e == nil {
			check(json.Unmarshal([]byte(s), &id))
			return id
		}
		if !errors.Is(e, keyring.ErrNotFound) {
			check(e)
		}
	}
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	check(err)
	cert := &x509.Certificate{SerialNumber: big.NewInt(1), Subject: pkix.Name{CommonName: "Pocketdive"}, NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().AddDate(5, 0, 0), KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth}}
	id.Cert, err = x509.CreateCertificate(rand.Reader, cert, cert, key.Public(), key)
	check(err)
	id.Key, err = x509.MarshalECPrivateKey(key)
	check(err)
	secret := make([]byte, 32)
	_, err = rand.Read(secret)
	check(err)
	id.Token = b64.EncodeToString(secret)
	if !demo {
		s, e := json.Marshal(id)
		check(e)
		check(keyring.Set(service, "identity", string(s)))
	}
	return id
}
func main() {
	address := flag.String("ip", "", "Private IPv4 address of this computer")
	phone := flag.String("phone", "", "Approved Tailscale iPhone IPv4")
	reset := flag.Bool("reset", false, "Replace identity and revoke all phones")
	demo := flag.Bool("demo", false, "Loopback simulator with synthetic frames and no desktop permissions")
	flag.BoolVar(&panel, "panel", false, "Private menu bar pipe")
	webVoice := flag.Bool("web-voice", false, "A single approved browser audio session on loopback")
	viewOnly := flag.Bool("no-voice", false, "Allow screens and camera only")
	flag.Parse()
	if *webVoice {
		if !*demo || !panel {
			log.Fatal("Browser mode disabled")
		}
		check(runWebVoice(true))
		return
	}
	var approvals chan string
	if panel {
		approvals = make(chan string)
		ctx, cancel, _ := watchPanel(os.Stdin, &pocketVoice{}, approvals)
		defer cancel()
		go func() { <-ctx.Done(); os.Exit(0) }()
	}
	var raw net.Listener
	var err error
	if *demo {
		*address = "127.0.0.1"
		raw, err = net.Listen("tcp4", "127.0.0.1:49721")
	} else {
		if !panel {
			log.Fatal("Start sharing from the Mac app")
		}
		mac, e := netip.ParseAddr(*address)
		check(e)
		peer, e := netip.ParseAddr(*phone)
		check(e)
		link, e := status(mac, peer)
		check(e)
		raw, err = listenTunnel(net.JoinHostPort(mac.String(), "49721"), link.index)
		check(err)
		raw = phoneListener{raw, peer}
		// Terminate the entire helper, including any hijacked WebSocket.
		go func() { check(link.watch(status, time.NewTicker(2*time.Second).C)) }()
	}
	check(err)
	id := identity(*demo, *reset)
	key, e := x509.ParseECPrivateKey(id.Key)
	check(e)
	ln := tls.NewListener(raw, &tls.Config{MinVersion: tls.VersionTLS13, Certificates: []tls.Certificate{{Certificate: [][]byte{id.Cert}, PrivateKey: key}}})
	name, _ := os.Hostname()
	name = strings.TrimSuffix(name, ".local")
	if *demo {
		name = "Test Mac"
	}
	sum := sha256.Sum256(id.Cert)
	version := "TN1"
	if *demo {
		version = "R1"
	}
	invite := strings.Join([]string{version, *address, runtime.GOOS, b64.EncodeToString([]byte(name)), b64.EncodeToString(sum[:]), id.Token}, ":")
	if panel {
		emit("ready", invite)
	} else {
		fmt.Println(invite)
	}
	if *demo {
		approvals = nil
	}
	srv := http.Server{Handler: &Host{token: id.Token, demo: *demo, approvals: approvals, viewOnly: *viewOnly}, ReadHeaderTimeout: 5 * time.Second, IdleTimeout: 10 * time.Second, MaxHeaderBytes: 8192}
	check(srv.Serve(ln))
}
func (h *Host) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path != "/session" || r.Header.Get("Origin") != "" || len(h.token) != 43 || subtle.ConstantTimeCompare([]byte(r.Header.Get("Authorization")), []byte("Bearer "+h.token)) != 1 {
		http.Error(w, "Unauthorized", 401)
		return
	}
	if !h.busy.CompareAndSwap(false, true) {
		http.Error(w, "Already in use", 409)
		return
	}
	defer h.busy.Store(false)
	up := websocket.Upgrader{}
	c, e := up.Upgrade(w, r, nil)
	if e != nil {
		return
	}
	defer c.Close()
	if !h.demo || h.approvals != nil {
		if h.approvals == nil {
			return
		}
		c.SetWriteDeadline(time.Now().Add(3 * time.Second))
		sendCode := func(s string) error { return c.WriteMessage(websocket.TextMessage, []byte(s)) }
		if verifyPhone(context.Background(), sendCode, h.approvals, nil, nil) != nil {
			emit("denied", "phone")
			return
		}
		c.SetWriteDeadline(time.Now().Add(3 * time.Second))
		if sendCode("approved") != nil {
			return
		}
	}
	if panel {
		addr, _, _ := net.SplitHostPort(r.RemoteAddr)
		emit("session", addr)
		defer emit("session", "-")
		c.SetPongHandler(func(v string) error {
			if len(v) == 8 {
				ms := time.Since(time.Unix(0, int64(binary.BigEndian.Uint64([]byte(v))))).Milliseconds()
				if ms >= 0 && ms < 30000 {
					emit("delay", ms)
				}
			}
			return nil
		})
	}
	log.Print("Session opened")
	defer log.Print("Session closed")
	if !h.demo {
		defer stopAudio()
	}
	c.SetReadLimit(500 * 1024)
	var writes sync.Mutex
	send := func(t int, data []byte) error {
		writes.Lock()
		defer writes.Unlock()
		c.SetWriteDeadline(time.Now().Add(3 * time.Second))
		return c.WriteMessage(t, data)
	}
	fail := func(s string) { send(websocket.TextMessage, []byte(s)) }
	// Keep screen capture off the microphone path.
	frames := make(chan struct{}, 1)
	done := make(chan struct{})
	joined := make(chan struct{})
	defer func() { close(done); c.Close(); <-joined }()
	go func() {
		defer close(joined)
		var next, ping time.Time
		for {
			select {
			case <-done:
				return
			case <-frames:
				if d := time.Until(next); d > 0 {
					time.Sleep(d)
				}
				select {
				case <-done:
					return
				default:
				}
				next = time.Now().Add(time.Second / 15)
				if panel && time.Now().After(ping) {
					ping = time.Now().Add(2 * time.Second)
					stamp := binary.BigEndian.AppendUint64(nil, uint64(time.Now().UnixNano()))
					if c.WriteControl(websocket.PingMessage, stamp, time.Now().Add(time.Second)) != nil {
						c.Close()
						return
					}
				}
				var b []byte
				if h.demo {
					b = fake(0.5, 0.5)
				} else {
					b = capture()
				}
				if len(b) == 0 {
					emit("error", "screen")
					fail("Screen unavailable. Check screen recording access and restart the host.")
					c.Close()
					return
				}
				if send(websocket.BinaryMessage, b) != nil {
					c.Close()
					return
				}
			}
		}
	}()
	speaking := false
	var meter time.Time
	for {
		c.SetReadDeadline(time.Now().Add(8 * time.Second))
		k, data, e := c.ReadMessage()
		if e != nil {
			return
		}
		if k == websocket.BinaryMessage {
			if len(data) > 8192 {
				return
			}
			if !speaking {
				continue
			}
			if len(data) < 2 || len(data)%2 != 0 {
				return
			}
			if !h.demo && !play(data) {
				stopAudio()
				speaking = false
				emit("voice", 0)
				emit("error", "audio")
				fail("Audio unavailable. Check your virtual cable.")
			} else if panel && time.Since(meter) > 75*time.Millisecond {
				meter = time.Now()
				emit("peak", audioPeak(data))
			}
			continue
		}
		if k == websocket.TextMessage && bytes.HasPrefix(data, []byte("camera:")) {
			photo, ok := cameraMessage(string(data[7:]))
			if !ok {
				return
			}
			emit("photo", photo)
			continue
		}
		if len(data) > 8192 {
			return
		}
		var v Event
		if json.Unmarshal(data, &v) != nil || !valid(v) {
			return
		}
		// Apply the menu host’s view/voice allowlist to every entry point.
		// Ignore well-formed legacy input without interrupting old viewers.
		if v.Op != "frame" && v.Op != "mic" && v.Op != "mute" {
			continue
		}
		if h.demo && v.Op != "frame" {
			log.Printf("simulated %s", v.Op)
		}
		switch v.Op {
		case "frame":
			select {
			case frames <- struct{}{}:
			default:
			}
		case "mic":
			if h.viewOnly {
				fail("Audio disabled on Mac")
				continue
			}
			speaking = true
			emit("voice", 1)
		case "mute":
			emit("voice", 0)
			speaking = false
			if !h.demo {
				stopAudio()
			}
		}
	}
}
func valid(v Event) bool {
	switch v.Op {
	case "move", "click":
		return v.X >= 0 && v.X <= 1 && v.Y >= 0 && v.Y <= 1
	case "type":
		return len(v.Text) > 0 && len(v.Text) <= 1024 && utf8.ValidString(v.Text) && !strings.ContainsRune(v.Text, 0)
	case "frame", "mic", "mute", "back", "enter":
		return true
	case "open", "voice":
		return runtime.GOOS == "darwin"
	}
	return false
}
func fake(x, y float64) []byte {
	im := image.NewRGBA(image.Rect(0, 0, 800, 500))
	for j := 0; j < 500; j++ {
		for i := 0; i < 800; i++ {
			im.SetRGBA(i, j, color.RGBA{15, uint8(55 + j/4), uint8(80 + i/6), 255})
		}
	}
	for j := 0; j < 12; j++ {
		for i := 0; i < 12; i++ {
			im.Set(int(x*799)+i, int(y*499)+j, color.White)
		}
	}
	var b bytes.Buffer
	jpeg.Encode(&b, im, nil)
	return b.Bytes()
}

// Camera messages are separate from binary PCM and the input allowlist.
func cameraMessage(encoded string) (string, bool) {
	if encoded == "-" {
		return "-", true
	}
	b, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil || len(b) > 360*1024 {
		return "", false
	}
	cfg, err := jpeg.DecodeConfig(bytes.NewReader(b))
	if err != nil || cfg.Width > 1280 || cfg.Height > 1280 || cfg.Width*cfg.Height > 1280*720 {
		return "", false
	}
	if _, err = jpeg.Decode(bytes.NewReader(b)); err != nil {
		return "", false
	}
	return base64.StdEncoding.EncodeToString(b), true
}
