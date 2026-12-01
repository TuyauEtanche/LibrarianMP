package main

import (
	"encoding/json"
	"strings"
	"testing"
	"time"
)

type sink struct {
	local []string
	sent  map[uint64][]string
}

func (s *sink) types(lines []string) string {
	var t []string
	for _, l := range lines {
		var m map[string]any
		json.Unmarshal([]byte(l), &m)
		t = append(t, m["t"].(string))
	}
	return strings.Join(t, ",")
}

func TestHub(t *testing.T) {
	s := &sink{sent: map[uint64][]string{}}
	now := time.Unix(1000, 0)
	h := newHub("Host", func(a uint64, l []byte) { s.sent[a] = append(s.sent[a], string(l)) },
		func(l []byte) { s.local = append(s.local, string(l)) })
	if s.types(s.local) != "welcome" || !strings.Contains(s.local[0], `"id":1`) {
		t.Fatalf("host welcome: %v", s.local)
	}

	// Host shelves a book and moves (pose is owned).
	h.fromLocal([]byte(`{"t":"book","key":"book:1|0","st":"shelved","idx":3}`))
	h.fromLocal([]byte(`{"t":"pose","key":"pose:1","own":true,"x":5}`))

	// Client A joins: welcome lists the host, then the remembered state.
	h.fromRemote(100, []byte(`{"t":"hello","name":"Ann"}`), now)
	if got := s.types(s.sent[100]); got != "welcome,book,pose" {
		t.Fatalf("A got %s", got)
	}
	if !strings.Contains(s.sent[100][0], `"id":2`) || !strings.Contains(s.sent[100][0], `"Host"`) {
		t.Fatalf("A welcome: %s", s.sent[100][0])
	}
	if !strings.Contains(s.local[len(s.local)-1], `"join"`) {
		t.Fatalf("host not told of join")
	}

	// A's messages reach the host's game with from=2, and are not echoed to A.
	h.fromRemote(100, []byte(`{"t":"pose","key":"pose:2","own":true,"x":7}`), now)
	last := s.local[len(s.local)-1]
	if !strings.Contains(last, `"from":2`) {
		t.Fatalf("from missing: %s", last)
	}
	before := len(s.sent[100])

	// B joins and sees host + A, and all three states.
	h.fromRemote(200, []byte(`{"t":"hello","name":"Bob"}`), now)
	if got := s.types(s.sent[200]); got != "welcome,book,pose,pose" {
		t.Fatalf("B got %s", got)
	}
	if !strings.Contains(s.sent[200][0], `"Ann"`) {
		t.Fatalf("B peers: %s", s.sent[200][0])
	}
	if s.types(s.sent[100][before:]) != "join" {
		t.Fatalf("A not told of B: %v", s.sent[100][before:])
	}

	// Unknown sender is asked to say hello.
	h.fromRemote(300, []byte(`{"t":"pose"}`), now)
	if s.types(s.sent[300]) != "needhello" {
		t.Fatalf("needhello: %v", s.sent[300])
	}

	// A goes silent: dropped after the timeout, its pose forgotten, others told.
	h.fromRemote(200, []byte(`{"t":"ping"}`), now.Add(15*time.Second))
	h.tick(now.Add(25 * time.Second))
	if h.count() != 1 {
		t.Fatalf("count %d", h.count())
	}
	if _, ok := h.state["pose:2"]; ok {
		t.Fatalf("A's pose kept")
	}
	if _, ok := h.state["book:1|0"]; !ok {
		t.Fatalf("shared book state lost")
	}
	if !strings.Contains(s.local[len(s.local)-1], `"leave"`) {
		t.Fatalf("host not told of leave")
	}

	// A comes back (hello again) as a new player and gets the book state but not its old pose.
	h.fromRemote(100, []byte(`{"t":"hello","name":"Ann"}`), now.Add(30*time.Second))
	w := s.sent[100][len(s.sent[100])-3:]
	if s.types(w) != "welcome,book,pose" {
		t.Fatalf("A rejoin got %s", s.types(w))
	}
}
