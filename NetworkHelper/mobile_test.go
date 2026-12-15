package main

import (
	"bytes"
	"context"
	"encoding/hex"
	"fmt"
	"io"
	"net"
	"net/http/httptest"
	"testing"
	"time"

	"tailscale.com/derp/derpserver"
	"tailscale.com/tailcfg"
	"tailscale.com/tsnet"
	"tailscale.com/tstest/integration/testcontrol"
	"tailscale.com/types/key"
	"tailscale.com/types/logger"
)

func TestPhoneToMac(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	relay := derpserver.New(key.NewNode(), logger.Discard)
	defer relay.Close()
	server := httptest.NewTLSServer(derpserver.Handler(relay))
	defer server.Close()
	nodeConfig := &tailcfg.DERPNode{Name: "test", RegionID: 1, HostName: "127.0.0.1", IPv4: "127.0.0.1",
		IPv6: "none", DERPPort: server.Listener.Addr().(*net.TCPAddr).Port, STUNPort: -1, InsecureForTests: true}
	control := &testcontrol.Server{DERPMap: &tailcfg.DERPMap{Regions: map[tailcfg.DERPRegionID]*tailcfg.DERPRegion{
		1: {RegionID: 1, RegionCode: "test", Nodes: []*tailcfg.DERPNode{nodeConfig}},
	}}}
	control.HTTPTestServer = httptest.NewServer(control)
	defer control.HTTPTestServer.Close()
	node := func(name string) *tsnet.Server {
		s := &tsnet.Server{Dir: t.TempDir(), Hostname: name, ControlURL: control.HTTPTestServer.URL, Ephemeral: true, Logf: logger.Discard, UserLogf: logger.Discard}
		t.Cleanup(func() { s.Close() })
		if _, err := s.Up(ctx); err != nil {
			t.Fatal(err)
		}
		return s
	}
	mac, phone := node("mac"), node("phone")
	ip, _ := mac.TailscaleIPs()
	target, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer target.Close()
	port := target.Addr().(*net.TCPAddr).Port
	remote, err := mac.Listen("tcp4", fmt.Sprintf(":%d", port))
	if err != nil {
		t.Fatal(err)
	}
	defer remote.Close()
	go forward(remote, fmt.Sprint(port), make(chan struct{}, 1))
	go func() {
		c, err := target.Accept()
		if err == nil {
			defer c.Close()
			io.Copy(c, c)
		}
	}()
	var status bytes.Buffer
	bridge, err := mobileBridge(ctx, phone, &status)
	if err != nil {
		t.Fatal(err)
	}
	defer bridge.Close()
	var local int
	var token string
	if _, err := fmt.Fscanf(&status, "bridge %d %s", &local, &token); err != nil {
		t.Fatal(err)
	}
	key, err := hex.DecodeString(token)
	if err != nil {
		t.Fatal(err)
	}
	packet := append(key, ip.AsSlice()...)
	packet = append(packet, byte(port>>8), byte(port))
	for _, mode := range []string{"wrong-key", "non-tailnet", "valid"} {
		c, err := net.DialTimeout("tcp", fmt.Sprintf("127.0.0.1:%d", local), time.Second)
		if err != nil {
			t.Fatal(err)
		}
		defer c.Close()
		c.SetDeadline(time.Now().Add(8 * time.Second))
		data := bytes.Clone(packet)
		if mode == "wrong-key" {
			data[0] ^= 1
		}
		if mode == "non-tailnet" {
			data[32] = 127
		}
		if _, err := c.Write(data); err != nil {
			t.Fatal(err)
		}
		ack := make([]byte, 1)
		_, err = io.ReadFull(c, ack)
		if mode != "valid" {
			if err != io.EOF {
				t.Fatalf("%s wanted EOF, got %v", mode, err)
			}
			continue
		}
		if err != nil || ack[0] != 1 {
			t.Fatalf("bridge handshake failed %v", err)
		}
		if _, err := c.Write([]byte("hello")); err != nil {
			t.Fatal(err)
		}
		buf := make([]byte, 5)
		if _, err := io.ReadFull(c, buf); err != nil || string(buf) != "hello" {
			t.Fatal("round trip failed", err)
		}
	}
}
