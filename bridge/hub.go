package main

// hub is the room the Steam host runs inside its own bridge: the same job the relay server
// does (ids, join/leave, forwarding, remembered state for late joiners), but with the host's
// own game as player #1 and the other players reached through Steam networking.

import (
	"encoding/json"
	"sort"
	"time"
)

const (
	hubPingEvery = 5 * time.Second
	hubTimeout   = 20 * time.Second
	hubMaxKeys   = 20000
)

type hubPeer struct {
	id   int
	name string
	last time.Time
}

type hub struct {
	name     string
	nextID   int
	peers    map[uint64]*hubPeer
	state    map[string]*keyed
	seq      uint64
	lastPing time.Time

	sendTo     func(addr uint64, line []byte)  // to a remote player
	toLocal    func(line []byte)               // to this machine's game
	timeoutFor func(addr uint64) time.Duration // how long a silent player is kept (nil: hubTimeout)
	onRemove   func(addr uint64)               // a player was dropped (left or went silent)
}

type keyed struct {
	seq   uint64
	owner int // 0 = shared state, survives the sender leaving
	line  []byte
}

const hubLocalID = 1

func mustLine(v any) []byte {
	b, _ := json.Marshal(v)
	return b
}

func newHub(name string, sendTo func(uint64, []byte), toLocal func([]byte)) *hub {
	h := &hub{name: name, nextID: hubLocalID, peers: map[uint64]*hubPeer{}, state: map[string]*keyed{},
		sendTo: sendTo, toLocal: toLocal}
	h.toLocal(mustLine(map[string]any{"t": "welcome", "id": hubLocalID, "peers": []any{}, "relay": "steam-host"}))
	return h
}

func (h *hub) store(m map[string]any, owner int, line []byte) {
	k, ok := m["key"].(string)
	if !ok || k == "" {
		return
	}
	if m["clear"] == true {
		delete(h.state, k)
		return
	}
	if _, exists := h.state[k]; !exists && len(h.state) >= hubMaxKeys {
		return
	}
	h.seq++
	o := 0
	if m["own"] == true {
		o = owner
	}
	h.state[k] = &keyed{seq: h.seq, owner: o, line: line}
}

func (h *hub) broadcast(except uint64, line []byte, toLocal bool) {
	for addr := range h.peers {
		if addr != except {
			h.sendTo(addr, line)
		}
	}
	if toLocal {
		h.toLocal(line)
	}
}

// fromLocal handles a line from this machine's game.
func (h *hub) fromLocal(line []byte) {
	var m map[string]any
	if json.Unmarshal(line, &m) != nil {
		return
	}
	if t, _ := m["t"].(string); t == "ping" || t == "hb" {
		return
	}
	m["from"] = hubLocalID
	out := mustLine(m)
	h.store(m, hubLocalID, out)
	h.broadcast(0, out, false)
}

// fromRemote handles a line from another player's bridge.
func (h *hub) fromRemote(addr uint64, line []byte, now time.Time) {
	var m map[string]any
	if json.Unmarshal(line, &m) != nil {
		return
	}
	t, _ := m["t"].(string)
	p := h.peers[addr]
	if t == "hello" {
		name, _ := m["name"].(string)
		if len(name) > 32 {
			name = name[:32]
		}
		if name == "" {
			name = "Librarian"
		}
		fresh := p == nil
		if fresh {
			h.nextID++
			p = &hubPeer{id: h.nextID}
			h.peers[addr] = p
		}
		p.name, p.last = name, now
		peers := []map[string]any{{"id": hubLocalID, "name": h.name}}
		for a, o := range h.peers {
			if a != addr {
				peers = append(peers, map[string]any{"id": o.id, "name": o.name})
			}
		}
		h.sendTo(addr, mustLine(map[string]any{"t": "welcome", "id": p.id, "peers": peers, "relay": "steam-host"}))
		st := make([]*keyed, 0, len(h.state))
		for _, k := range h.state {
			if k.owner != p.id {
				st = append(st, k)
			}
		}
		sort.Slice(st, func(i, j int) bool { return st[i].seq < st[j].seq })
		for _, k := range st {
			h.sendTo(addr, k.line)
		}
		if fresh {
			h.broadcast(addr, mustLine(map[string]any{"t": "join", "id": p.id, "name": p.name}), true)
		}
		return
	}
	if p == nil {
		h.sendTo(addr, mustLine(map[string]any{"t": "needhello"}))
		return
	}
	p.last = now
	if t == "ping" || t == "hb" {
		return
	}
	m["from"] = p.id
	out := mustLine(m)
	h.store(m, p.id, out)
	h.broadcast(addr, out, true)
}

// touch notes that a player's bridge was heard from (any frame counts, not only game lines).
func (h *hub) touch(addr uint64, now time.Time) {
	if p := h.peers[addr]; p != nil {
		p.last = now
	}
}

// remove drops a player and tells everyone else.
func (h *hub) remove(addr uint64) {
	p := h.peers[addr]
	if p == nil {
		return
	}
	delete(h.peers, addr)
	if h.onRemove != nil {
		h.onRemove(addr)
	}
	for k, v := range h.state {
		if v.owner == p.id {
			delete(h.state, k)
		}
	}
	h.broadcast(addr, mustLine(map[string]any{"t": "leave", "id": p.id, "name": p.name}), true)
}

// tick pings players and drops the silent ones; call it often.
func (h *hub) tick(now time.Time) {
	if now.Sub(h.lastPing) >= hubPingEvery {
		h.lastPing = now
		for addr := range h.peers {
			h.sendTo(addr, []byte(`{"t":"ping"}`))
		}
	}
	for addr, p := range h.peers {
		limit := hubTimeout
		if h.timeoutFor != nil {
			limit = h.timeoutFor(addr)
		}
		if now.Sub(p.last) > limit {
			h.remove(addr)
		}
	}
}

func (h *hub) count() int { return len(h.peers) }
