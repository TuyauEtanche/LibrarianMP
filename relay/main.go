// LibrarianMP relay: a tiny room-based message relay for the Librarian multiplayer mod.
//
// Protocol: newline-delimited JSON over TCP (optionally TLS, or behind Tailscale Funnel's
// TLS-terminated TCP). The first line a client sends must be a hello:
//
//	{"t":"hello","room":"lib","pass":"...","name":"Ann","ver":"0.1.0"}
//
// The relay answers {"t":"welcome","id":N,"peers":[...]} or {"t":"error","msg":"..."} and
// then forwards every further line to the other members of the room, adding "from":id.
// A message carrying "key" is remembered (latest value per key) and replayed to anyone who
// joins later, so a late joiner sees where books are now. Keys owned by a client
// ("own":true) are dropped when that client leaves (e.g. its avatar pose).
package main

import (
	"bufio"
	"crypto/subtle"
	"crypto/tls"
	"encoding/json"
	"flag"
	"fmt"
	"log"
	"net"
	"os"
	"sort"
	"sync"
	"time"
)

const (
	Version    = "0.1.0"
	maxLine    = 64 * 1024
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

type server struct {
	pass   string
	mu     sync.Mutex
	rooms  map[string]*room
	nextID int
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

func (s *server) handle(conn net.Conn) {
	defer conn.Close()
	remote := conn.RemoteAddr().String()
	rd := bufio.NewReaderSize(conn, maxLine)
	sc := bufio.NewScanner(rd)
	sc.Buffer(make([]byte, 4096), maxLine)

	conn.SetReadDeadline(time.Now().Add(15 * time.Second))
	if !sc.Scan() {
		return
	}
	var hello struct {
		T, Room, Pass, Name, Ver string
	}
	if err := json.Unmarshal(sc.Bytes(), &hello); err != nil || hello.T != "hello" {
		conn.Write(mustJSON(map[string]any{"t": "error", "msg": "expected hello"}))
		return
	}
	if s.pass != "" && subtle.ConstantTimeCompare([]byte(hello.Pass), []byte(s.pass)) != 1 {
		log.Printf("%s: bad password", remote)
		time.Sleep(time.Second)
		conn.Write(mustJSON(map[string]any{"t": "error", "msg": "wrong password"}))
		return
	}
	if hello.Room == "" {
		hello.Room = "default"
	}
	if len(hello.Name) > 32 {
		hello.Name = hello.Name[:32]
	}
	if hello.Name == "" {
		hello.Name = "Librarian"
	}

	r, id := s.getRoom(hello.Room)
	c := &client{id: id, name: hello.Name, room: r, out: make(chan []byte, 2048), conn: conn}

	// Writer goroutine.
	done := make(chan struct{})
	go func() {
		defer close(done)
		w := bufio.NewWriter(conn)
		for line := range c.out {
			conn.SetWriteDeadline(time.Now().Add(10 * time.Second))
			if _, err := w.Write(line); err != nil {
				return
			}
			if len(c.out) == 0 {
				if err := w.Flush(); err != nil {
					return
				}
			}
		}
	}()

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
	log.Printf("%s: #%d %q joined room %q (ver %s)", remote, id, c.name, r.name, hello.Ver)

	for {
		conn.SetReadDeadline(time.Now().Add(60 * time.Second))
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
	log.Printf("%s: #%d %q left room %q", remote, id, c.name, r.name)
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

func env(k, def string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return def
}

func main() {
	addr := flag.String("addr", env("LMP_ADDR", ":7777"), "listen address")
	pass := flag.String("pass", env("LMP_PASSWORD", ""), "room password (empty = none)")
	cert := flag.String("cert", env("LMP_TLS_CERT", ""), "TLS certificate (optional)")
	key := flag.String("key", env("LMP_TLS_KEY", ""), "TLS key (optional)")
	ver := flag.Bool("version", false, "print version")
	flag.Parse()
	if *ver {
		fmt.Println(Version)
		return
	}
	var ln net.Listener
	var err error
	if *cert != "" {
		pair, e := tls.LoadX509KeyPair(*cert, *key)
		if e != nil {
			log.Fatal(e)
		}
		ln, err = tls.Listen("tcp", *addr, &tls.Config{Certificates: []tls.Certificate{pair}})
	} else {
		ln, err = net.Listen("tcp", *addr)
	}
	if err != nil {
		log.Fatal(err)
	}
	if *pass == "" {
		log.Printf("WARNING: no password set (LMP_PASSWORD); anyone who can reach the port can join")
	}
	log.Printf("LibrarianMP relay %s listening on %s (tls=%v)", Version, *addr, *cert != "")
	s := &server{pass: *pass, rooms: map[string]*room{}}
	for {
		conn, err := ln.Accept()
		if err != nil {
			log.Print(err)
			time.Sleep(100 * time.Millisecond)
			continue
		}
		if tc, ok := conn.(*net.TCPConn); ok {
			tc.SetNoDelay(true)
			tc.SetKeepAlive(true)
		}
		go s.handle(conn)
	}
}
