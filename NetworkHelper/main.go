// The parent owns all routes. Only the existing Omux TLS listener handles
// pairing keys, device approval and terminal traffic.
package main

import (
	"bufio"
	"context"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"time"

	"tailscale.com/tsnet"
)

func main() {
	mobile := runtime.GOOS == "android"
	base, err := os.UserConfigDir()
	if err != nil {
		return
	}
	dir := filepath.Join(base, "Omux", "network")
	if os.MkdirAll(dir, 0700) != nil || os.Chmod(dir, 0700) != nil {
		return
	}
	quiet := func(string, ...any) {}
	s := &tsnet.Server{Dir: dir, Hostname: "omux-mac", Logf: quiet, UserLogf: quiet}
	if runtime.GOOS == "linux" {
		s.Hostname = "omux-linux"
	}
	if runtime.GOOS == "windows" {
		s.Hostname = "omux-windows"
	}
	if mobile {
		s.Hostname = "omux-phone"
	}
	// EOF must also stop a pending interactive sign-in.
	commands := make(chan string, 64)
	ctx, cancel := context.WithCancel(context.Background())
	go func() {
		defer cancel()
		scanner := bufio.NewScanner(os.Stdin)
		for scanner.Scan() {
			select {
			case commands <- scanner.Text():
			default:
				return
			}
		}
	}()
	lc, err := s.LocalClient()
	if err != nil {
		return
	}
	defer s.Close()
	tick := time.NewTicker(time.Second)
	defer tick.Stop()
	var address, login, state string
	started := time.Now()
	routes := map[string]net.Listener{}
	limit := make(chan struct{}, 32)
	defer func() {
		for _, ln := range routes {
			ln.Close()
		}
	}()
	for {
		select {
		case <-ctx.Done():
			return
		case <-tick.C:
			check, done := context.WithTimeout(ctx, 3*time.Second)
			st, err := lc.StatusWithoutPeers(check)
			done()
			if err != nil {
				return
			}
			if address == "" && time.Since(started) > 5*time.Minute {
				return
			}
			if state != st.BackendState {
				state = st.BackendState
				if state == "NeedsMachineAuth" {
					fmt.Println("approval required")
				}
			}
			ip := ""
			if st.BackendState == "Running" {
				for _, v := range st.TailscaleIPs {
					if v.Is4() {
						ip = v.String()
						break
					}
				}
			}
			if address != "" && ip != address {
				return
			}
			if ip != "" && address == "" {
				address = ip
				tick.Reset(5 * time.Second)
				if mobile {
					ln, err := mobileBridge(ctx, s, os.Stdout)
					if err != nil {
						return
					}
					defer ln.Close()
				} else {
					fmt.Println("address", ip)
				}
			}
			if ip == "" && st.AuthURL != "" && login != st.AuthURL {
				login = st.AuthURL
				fmt.Println("login", login)
			}
		case cmd := <-commands:
			if mobile {
				return
			}
			port, ok := parsePort(cmd)
			if !ok || address == "" {
				return
			}
			if cmd[0] == '-' {
				if ln := routes[port]; ln != nil {
					ln.Close()
					delete(routes, port)
				}
				continue
			}
			if routes[port] != nil || len(routes) >= 17 {
				return
			}
			ln, err := s.Listen("tcp4", ":"+port)
			if err != nil {
				fmt.Println("error", port)
				continue
			}
			routes[port] = ln
			go forward(ln, port, limit)
			fmt.Println("ready", port)
		}
	}
}

func parsePort(cmd string) (string, bool) {
	if len(cmd) < 5 || len(cmd) > 6 || (cmd[0] != '+' && cmd[0] != '-') {
		return "", false
	}
	n, err := strconv.ParseUint(cmd[1:], 10, 16)
	return cmd[1:], err == nil && n >= 1024 && cmd[1] != '0'
}

func forward(ln net.Listener, port string, limit chan struct{}) {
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
				local, err := net.DialTimeout("tcp4", "127.0.0.1:"+port, 2*time.Second)
				if err != nil {
					return
				}
				defer local.Close()
				go func() { io.Copy(local, c); local.Close() }()
				io.Copy(c, local)
			}()
		default:
			c.Close()
		}
	}
}
