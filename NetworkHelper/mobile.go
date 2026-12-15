package main

import (
	"context"
	"crypto/rand"
	"crypto/subtle"
	"encoding/binary"
	"fmt"
	"io"
	"net"
	"net/netip"
	"time"

	"tailscale.com/tsnet"
)

// Loopback is shared by all Android apps. Only the parent receives this
// per-process random capability via its private stdout pipe.
func mobileBridge(ctx context.Context, s *tsnet.Server, output io.Writer) (net.Listener, error) {
	var key [32]byte
	rand.Read(key[:])
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return nil, err
	}
	fmt.Fprintf(output, "bridge %d %x\n", ln.Addr().(*net.TCPAddr).Port, key)
	limit := make(chan struct{}, 8)
	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			select {
			case limit <- struct{}{}:
				go func() {
					defer func() { <-limit }()
					defer c.Close()
					c.SetDeadline(time.Now().Add(5 * time.Second))
					var request [38]byte
					if _, err := io.ReadFull(c, request[:]); err != nil || subtle.ConstantTimeCompare(request[:32], key[:]) != 1 {
						return
					}
					ip := netip.AddrFrom4([4]byte(request[32:36]))
					port := binary.BigEndian.Uint16(request[36:])
					if !netip.MustParsePrefix("100.64.0.0/10").Contains(ip) || port < 1024 {
						return
					}
					dial, cancel := context.WithTimeout(ctx, 6*time.Second)
					peer, err := s.Dial(dial, "tcp", netip.AddrPortFrom(ip, port).String())
					cancel()
					if err != nil {
						return
					}
					defer peer.Close()
					c.SetDeadline(time.Time{})
					if _, err = c.Write([]byte{1}); err != nil {
						return
					}
					go func() { io.Copy(peer, c); peer.Close() }()
					io.Copy(c, peer)
				}()
			default:
				c.Close()
			}
		}
	}()
	return ln, nil
}
