package main

import (
	"io"
	"net"
	"testing"
	"time"
)

func TestCommands(t *testing.T) {
	for _, cmd := range []string{"", "1234", "+0080", "+1023", "-65536", "+1234:22", "+abcde"} {
		if _, ok := parsePort(cmd); ok {
			t.Fatal(cmd)
		}
	}
	for _, cmd := range []string{"+1024", "-65535"} {
		if _, ok := parsePort(cmd); !ok {
			t.Fatal(cmd)
		}
	}
}
func TestRelay(t *testing.T) {
	listen := func() net.Listener {
		l, err := net.Listen("tcp4", "127.0.0.1:0")
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { l.Close() })
		return l
	}
	target, front := listen(), listen()
	_, port, _ := net.SplitHostPort(target.Addr().String())
	go forward(front, port, make(chan struct{}, 1))
	go func() {
		c, err := target.Accept()
		if err == nil {
			defer c.Close()
			io.Copy(c, c)
		}
	}()
	c, err := net.DialTimeout("tcp", front.Addr().String(), time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	c.SetDeadline(time.Now().Add(2 * time.Second))
	for _, message := range []string{"hello", "pairing response"} {
		if _, err = c.Write([]byte(message)); err != nil {
			t.Fatal(err)
		}
		buf := make([]byte, len(message))
		if _, err = io.ReadFull(c, buf); err != nil || string(buf) != message {
			t.Fatal(err)
		}
		front.Close()
	}
	if other, err := net.DialTimeout("tcp", front.Addr().String(), time.Second); err == nil {
		other.Close()
		t.Fatal("route remained open")
	}
}
