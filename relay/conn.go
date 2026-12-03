package main

// Helpers shared by the connection handlers.

import (
	"bufio"
	"encoding/json"
	"net"
	"time"
)

func mustJSON(v any) []byte {
	b, _ := json.Marshal(v)
	return append(b, '\n')
}

// startWriter drains out to conn until out is closed; the returned channel closes when it stops.
func startWriter(conn net.Conn, out chan []byte) chan struct{} {
	done := make(chan struct{})
	go func() {
		defer close(done)
		w := bufio.NewWriter(conn)
		for line := range out {
			conn.SetWriteDeadline(time.Now().Add(10 * time.Second))
			if _, err := w.Write(line); err != nil {
				drain(out)
				return
			}
			if len(out) == 0 {
				if err := w.Flush(); err != nil {
					drain(out)
					return
				}
			}
		}
	}()
	return done
}

// drain keeps a dead connection's senders from blocking on a full channel.
func drain(out chan []byte) {
	go func() {
		for range out {
		}
	}()
}
