package main

// The connection from this bridge to the relay server (see relay/coord.go for the protocol):
// it dials the servers in config.json in order, says hello, keeps the connection alive and
// connects again when it drops. Lines from the relay arrive on in; a lost connection arrives as
// {"t":"_down","msg":...}.

import (
	"bufio"
	"bytes"
	"fmt"
	"log"
	"net"
	"strings"
	"sync"
	"time"
)

type relayLink struct {
	in  chan []byte
	out chan []byte
}

func startRelayLink(r *run, cfg config, hello []byte) *relayLink {
	l := &relayLink{in: make(chan []byte, 8192), out: make(chan []byte, 4096)}
	var mu sync.Mutex
	var conn net.Conn
	push := func(line []byte) {
		select {
		case l.in <- line:
		default:
		}
	}
	go func() { // writer
		ping := time.NewTicker(20 * time.Second)
		defer ping.Stop()
		for {
			var line []byte
			select {
			case <-r.stop:
				mu.Lock()
				if conn != nil {
					conn.Close()
				}
				mu.Unlock()
				return
			case <-ping.C:
				line = []byte(`{"t":"ping"}`)
			case line = <-l.out:
			}
			mu.Lock()
			c := conn
			mu.Unlock()
			if c == nil {
				continue
			}
			c.SetWriteDeadline(time.Now().Add(5 * time.Second))
			if _, err := c.Write(append(line, '\n')); err != nil {
				c.Close()
			}
		}
	}()
	go func() { // connect, read, reconnect
		backoff := time.Second
		for !r.stopped() {
			var c net.Conn
			var errs []string
			for _, ep := range cfg.Servers {
				cc, err := dial(ep)
				if err == nil {
					c = cc
					log.Printf("relay: connected to %s (tls=%v)", ep.Server, ep.TLS)
					break
				}
				errs = append(errs, ep.Server+": "+err.Error())
			}
			if c == nil {
				msg := strings.Join(errs, " | ")
				log.Printf("relay: %s", msg)
				push(mustLine(map[string]any{"t": "_down", "msg": msg}))
				r.sleep(backoff)
				if backoff < 30*time.Second {
					backoff *= 2
				}
				continue
			}
			if tc, ok := c.(*net.TCPConn); ok {
				tc.SetNoDelay(true)
			}
			c.Write(append(append([]byte(nil), hello...), '\n'))
			mu.Lock()
			conn = c
			mu.Unlock()
			if r.stopped() {
				c.Close()
			}
			sc := bufio.NewScanner(c)
			sc.Buffer(make([]byte, 4096), 256*1024)
			for {
				c.SetReadDeadline(time.Now().Add(70 * time.Second))
				if !sc.Scan() {
					break
				}
				line := sc.Bytes()
				if bytes.Contains(line, []byte(`"t":"pong"`)) {
					continue
				}
				if bytes.Contains(line, []byte(`"t":"welcome"`)) {
					backoff = time.Second
				}
				l.in <- append([]byte(nil), line...) // never drop game traffic
			}
			mu.Lock()
			conn = nil
			mu.Unlock()
			c.Close()
			if r.stopped() {
				return
			}
			msg := "relay connection lost"
			if err := sc.Err(); err != nil {
				msg = err.Error()
			}
			log.Printf("relay: %s", msg)
			push(mustLine(map[string]any{"t": "_down", "msg": msg}))
			r.sleep(backoff)
			if backoff < 30*time.Second {
				backoff *= 2
			}
		}
	}()
	return l
}

func (l *relayLink) send(line []byte) {
	select {
	case l.out <- line:
	default:
	}
}

func (l *relayLink) sendJSON(v any) { l.send(mustLine(v)) }

// tunnel sends a line through the relay to the other end of a lobby (the relay forwards it
// between a lobby's host and its players).
func (l *relayLink) tunnel(to int, line []byte) {
	l.send([]byte(fmt.Sprintf(`{"t":"tun","to":%d,"d":%s}`, to, line)))
}
