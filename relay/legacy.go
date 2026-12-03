package main

// The original room protocol, kept so the mod's current bridge (which speaks it) keeps working
// until plan steps 3 and 4 move the bridge onto lobbies. It is chosen by a hello without "proto".
// Once nothing speaks it any more this file is deleted (plan, Cleanup: "Relay rooms and keyed
// state replay").
//
//	{"t":"hello","room":"lib","pass":"...","name":"Ann","ver":"0.7.0"}
//
// The relay answers {"t":"welcome","id":N,"peers":[...]} or {"t":"error","msg":"..."} and then
// forwards every further line to the other members of the room, adding "from":id. A message
// carrying "key" is remembered (latest value per key) and replayed to anyone who joins later.
// Keys owned by a client ("own":true) are dropped when that client leaves.

import (
	"bufio"
	"encoding/json"
	"net"
	"os"
	"sort"
	"sync"
	"time"
)

const (
	maxPerRoom = 16
	maxKeys    = 20000
)

type client struct {
	id   int
	name string
	room *room
	out  chan []byte
	conn net.Conn
}

type keyed struct {
	seq   uint64
	owner int // 0 = shared state, survives the sender leaving
	line  []byte
}

type room struct {
	name    string
	mu      sync.Mutex
	clients map[int]*client
	state   map[string]*keyed
	seq     uint64
}

func (s *server) getRoom(name string) (*room, int) {
	s.mu.Lock()
	defer s.mu.Unlock()
	r := s.rooms[name]
	if r == nil {
		r = &room{name: name, clients: map[int]*client{}, state: map[string]*keyed{}}
		s.rooms[name] = r
	}
	s.nextID++
	return r, s.nextID
}

func send(c *client, line []byte) {
	select {
	case c.out <- line:
	default:
		// Slow consumer: drop the message rather than stall the room. Poses are refreshed
		// constantly and book state is replayed on reconnect, so a drop is recoverable.
	}
}

func mustJSON(v any) []byte {
	b, _ := json.Marshal(v)
	return append(b, '\n')
}

func (r *room) broadcast(from int, line []byte) {
	for id, c := range r.clients {
		if id != from {
			send(c, line)
		}
	}
}

// handleLegacy serves one room-protocol connection whose hello has been accepted.
func (s *server) handleLegacy(conn net.Conn, sc *bufio.Scanner, hello helloMsg, remote string) {
	if hello.Room == "" {
		hello.Room = "default"
	}
	r, id := s.getRoom(hello.Room)
	c := &client{id: id, name: hello.Name, room: r, out: make(chan []byte, s.cfg.SendBuffer), conn: conn}
	done := startWriter(conn, c.out)

	r.mu.Lock()
	if len(r.clients) >= maxPerRoom {
		r.mu.Unlock()
		c.out <- mustJSON(map[string]any{"t": "error", "msg": "room is full"})
		close(c.out)
		<-done
		return
	}
	peers := []map[string]any{}
	for _, p := range r.clients {
		peers = append(peers, map[string]any{"id": p.id, "name": p.name})
	}
	r.clients[id] = c
	c.out <- mustJSON(map[string]any{"t": "welcome", "id": id, "peers": peers, "relay": Version})
	// Replay remembered state in the order it was set.
	st := make([]*keyed, 0, len(r.state))
	for _, k := range r.state {
		st = append(st, k)
	}
	sort.Slice(st, func(i, j int) bool { return st[i].seq < st[j].seq })
	for _, k := range st {
		c.out <- k.line
	}
	r.broadcast(id, mustJSON(map[string]any{"t": "join", "id": id, "name": c.name}))
	r.mu.Unlock()
	s.logf("%s: #%d %q joined room %q (ver %s)", remote, id, c.name, r.name, hello.Ver)

	for {
		conn.SetReadDeadline(time.Now().Add(s.cfg.IdleTimeout))
		if !sc.Scan() {
			break
		}
		var m map[string]any
		if err := json.Unmarshal(sc.Bytes(), &m); err != nil {
			continue
		}
		if m["t"] == "ping" {
			send(c, mustJSON(map[string]any{"t": "pong"}))
			continue
		}
		m["from"] = id
		line := mustJSON(m)
		r.mu.Lock()
		if k, ok := m["key"].(string); ok && k != "" {
			if m["clear"] == true {
				delete(r.state, k)
			} else if _, exists := r.state[k]; exists || len(r.state) < maxKeys {
				r.seq++
				owner := 0
				if m["own"] == true {
					owner = id
				}
				r.state[k] = &keyed{seq: r.seq, owner: owner, line: line}
			}
		}
		r.broadcast(id, line)
		r.mu.Unlock()
	}

	r.mu.Lock()
	delete(r.clients, id)
	for k, v := range r.state {
		if v.owner == id {
			delete(r.state, k)
		}
	}
	r.broadcast(id, mustJSON(map[string]any{"t": "leave", "id": id, "name": c.name}))
	empty := len(r.clients) == 0
	r.mu.Unlock()
	close(c.out)
	<-done
	s.logf("%s: #%d %q left room %q", remote, id, c.name, r.name)
	if empty && os.Getenv("LMP_KEEP_EMPTY_ROOMS") != "1" {
		// Keep shared book state for a while so a host can rejoin after a crash.
		go func(rm *room) {
			time.Sleep(6 * time.Hour)
			s.mu.Lock()
			rm.mu.Lock()
			if len(rm.clients) == 0 && s.rooms[rm.name] == rm {
				delete(s.rooms, rm.name)
			}
			rm.mu.Unlock()
			s.mu.Unlock()
		}(r)
	}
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
