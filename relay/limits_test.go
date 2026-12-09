package main

import (
	"encoding/json"
	"os"
	"testing"
)

func TestLimitsMatchSharedFile(t *testing.T) {
	b, err := os.ReadFile("../limits.json")
	if err != nil {
		t.Fatal(err)
	}
	var l struct {
		S int `json:"safety_ceiling"`
		D int `json:"default_players"`
	}
	if err := json.Unmarshal(b, &l); err != nil {
		t.Fatal(err)
	}
	if l.S != SafetyCeiling || l.D != DefaultPlayers {
		t.Fatalf("limits.json (%d, %d) differs from limits.go (%d, %d)", l.S, l.D, SafetyCeiling, DefaultPlayers)
	}
}

func TestRelayCeiling(t *testing.T) {
	for in, want := range map[int]int{-5: 2, 0: 2, 1: 2, 2: 2, 6: 6, SafetyCeiling: SafetyCeiling, SafetyCeiling + 1: SafetyCeiling, 1000: SafetyCeiling} {
		if got := relayCeiling(in); got != want {
			t.Errorf("relayCeiling(%d) = %d, want %d", in, got, want)
		}
	}
}

func TestGameBuildMismatchRefused(t *testing.T) {
	_, addr := testServer(t, nil)
	hh := hello("Host", "0.7.0")
	hh["build"] = "AAAA"
	host := dialHello(t, addr, hh)
	host.expect("welcome")
	id := openLobby(t, host, "L", 4)
	ch := hello("Cli", "0.7.0")
	ch["build"] = "BBBB"
	c := dialHello(t, addr, ch)
	c.expect("welcome")
	c.send(map[string]any{"t": "join_req", "lobby": id})
	if m := c.expect("join_result"); m["ok"] != false || m["reason"] != "game_build" {
		t.Fatalf("different builds joined: %v", m)
	}
	ok := hello("Same", "0.7.0")
	ok["build"] = "AAAA"
	s := dialHello(t, addr, ok)
	s.expect("welcome")
	s.send(map[string]any{"t": "join_req", "lobby": id})
	host.expect("join_ask")
}

func TestCapacityAndLiveChange(t *testing.T) {
	_, addr := testServer(t, func(c *config) { c.MaxPlayers = 6 })
	host := connect(t, addr, "Host")
	id := openLobby(t, host, "L", 3) // host + 2 clients
	join := func(name string, asked bool) map[string]any {
		c := connect(t, addr, name)
		c.send(map[string]any{"t": "join_req", "lobby": id})
		if asked {
			ask := host.expect("join_ask")
			host.send(map[string]any{"t": "join_ans", "req": ask["req"], "ok": true})
			host.expect("join_peer")
		}
		return c.expect("join_result")
	}
	for i := 0; i < 2; i++ {
		if m := join("c", true); m["ok"] != true {
			t.Fatalf("client %d refused: %v", i+1, m)
		}
		host.send(map[string]any{"t": "lobby_update", "players": i + 2})
	}
	if m := join("c3", false); m["ok"] != false || m["reason"] != "full" {
		t.Fatalf("a participant over the limit joined: %v", m)
	}
	host.send(map[string]any{"t": "lobby_update", "max": 99}) // clamped to the relay's 6
	if m := join("c4", true); m["ok"] != true {
		t.Fatalf("raising the limit live did not reopen the lobby: %v", m)
	}
}

func TestUnknownBuildRefused(t *testing.T) {
	_, addr := testServer(t, nil)
	host := connect(t, addr, "Host") // build "100"
	id := openLobby(t, host, "L", 4)
	for _, b := range []string{"", "unknown"} {
		h := hello("Cli", "0.7.0")
		h["build"] = b
		c := dialHello(t, addr, h)
		c.expect("welcome")
		c.send(map[string]any{"t": "join_req", "lobby": id})
		if m := c.expect("join_result"); m["ok"] != false || m["reason"] != "game_build" {
			t.Fatalf("build %q joined: %v", b, m)
		}
	}
	// A host whose build is unknown is listed as incompatible, never joinable.
	uh := hello("UHost", "0.7.0")
	uh["build"] = "unknown"
	u := dialHello(t, addr, uh)
	u.expect("welcome")
	uid := openLobby(t, u, "U", 4)
	c := connect(t, addr, "Other")
	c.send(map[string]any{"t": "join_req", "lobby": uid})
	if m := c.expect("join_result"); m["ok"] != false || m["reason"] != "game_build" {
		t.Fatalf("joined a host with an unknown build: %v", m)
	}
}

func TestHostRefusalReasonsReachThePlayer(t *testing.T) {
	_, addr := testServer(t, nil)
	host := connect(t, addr, "Host")
	id := openLobby(t, host, "L", 4)
	for _, why := range []string{"duplicate_id", "game_build"} {
		c := connect(t, addr, "C"+why)
		c.send(map[string]any{"t": "join_req", "lobby": id})
		ask := host.expect("join_ask")
		host.send(map[string]any{"t": "join_ans", "req": ask["req"], "ok": false, "reason": why})
		if m := c.expect("join_result"); m["reason"] != why {
			t.Fatalf("the host's %q reached the player as %v", why, m["reason"])
		}
	}
}
