package main

// hub is the session the host runs inside its own bridge: ids, join/leave, forwarding and the
// remembered state of the shared world, with the host's own game as player #1 and the other
// players reached through their links (Steam or the relay).
//
// Joining (plan step 4): a new player's hello gets a welcome and nothing else. While it loads the
// host's save (savegame.lua) it ignores the world's events. When it has loaded, it sends "ready":
// the hub then replays the latest state of everything shared ({"t":"replay"}, the lines,
// {"t":"replay_end"}) and only then tells everyone that the player joined. The link is in order
// and the hub runs on one goroutine, so every event before the replay is covered by it and every
// event after it arrives after it: nothing done during the transfer is lost.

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
	id    int
	name  string
	last  time.Time
	ready bool // loaded the host's world and announced to the others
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
	h.toLocal(mustLine(map[string]any{"t": "welcome", "id": hubLocalID, "peers": []any{}, "host": true}))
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
		if p == nil {
			h.nextID++
			p = &hubPeer{id: h.nextID}
			h.peers[addr] = p
		}
		p.name, p.last = name, now
		peers := []map[string]any{{"id": hubLocalID, "name": h.name}}
		for a, o := range h.peers {
			if a != addr && o.ready {
				peers = append(peers, map[string]any{"id": o.id, "name": o.name})
			}
		}
		h.sendTo(addr, mustLine(map[string]any{"t": "welcome", "id": p.id, "peers": peers, "host_id": hubLocalID}))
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
	if t == "ready" {
		h.replay(addr, p)
		if !p.ready {
			p.ready = true
			h.broadcast(addr, mustLine(map[string]any{"t": "join", "id": p.id, "name": p.name}), true)
		}
		return
	}
	m["from"] = p.id
	out := mustLine(m)
	h.store(m, p.id, out)
	h.broadcast(addr, out, true)
}

// replay sends a player the latest state of the shared world (its own owned state left out).
func (h *hub) replay(addr uint64, p *hubPeer) {
	st := make([]*keyed, 0, len(h.state))
	for _, k := range h.state {
		if k.owner != p.id {
			st = append(st, k)
		}
	}
	sort.Slice(st, func(i, j int) bool { return st[i].seq < st[j].seq })
	h.sendTo(addr, mustLine(map[string]any{"t": "replay", "n": len(st)}))
	for _, k := range st {
		h.sendTo(addr, k.line)
	}
	h.sendTo(addr, []byte(`{"t":"replay_end"}`))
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
	if p.ready { // the others never heard of a player who left while joining
		h.broadcast(addr, mustLine(map[string]any{"t": "leave", "id": p.id, "name": p.name}), true)
	}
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
