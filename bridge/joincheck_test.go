package main

import (
	"testing"
	"time"
)

func base() joinCheck {
	return joinCheck{key: 7, me: 1, build: "b", myBuild: "b", accepting: true, count: 0, capacity: 4}
}

func TestJoinReason(t *testing.T) {
	for name, c := range map[string]struct {
		edit func(*joinCheck)
		want string
	}{
		"open":                {func(c *joinCheck) {}, ""},
		"no pid":              {func(c *joinCheck) { c.key = 0 }, "refused"},
		"host's own pid":      {func(c *joinCheck) { c.key = c.me }, "duplicate_id"},
		"other build":         {func(c *joinCheck) { c.build = "x" }, "game_build"},
		"unknown build":       {func(c *joinCheck) { c.build = BuildUnknown }, "game_build"},
		"no build":            {func(c *joinCheck) { c.build = "" }, "game_build"},
		"host unknown":        {func(c *joinCheck) { c.myBuild = BuildUnknown; c.build = BuildUnknown }, "game_build"},
		"pid in use":          {func(c *joinCheck) { c.known, c.live = true, true }, "duplicate_id"},
		"pid back":            {func(c *joinCheck) { c.known, c.live = true, false; c.count = 3 }, ""},
		"closed":              {func(c *joinCheck) { c.accepting = false }, "closed"},
		"private no code":     {func(c *joinCheck) { c.private = true }, "bad_code"},
		"private with code":   {func(c *joinCheck) { c.private, c.withCode = true, true }, ""},
		"wrong password":      {func(c *joinCheck) { c.locked, c.pass, c.lobbyPass = true, "a", "b" }, "password"},
		"right password":      {func(c *joinCheck) { c.locked, c.pass, c.lobbyPass = true, "a", "a" }, ""},
		"other build, in use": {func(c *joinCheck) { c.build = "x"; c.known, c.live = true, true }, "game_build"},
	} {
		in := base()
		c.edit(&in)
		if got := joinReason(in); got != c.want {
			t.Errorf("%s: %q, want %q", name, got, c.want)
		}
	}
}

// Capacity from the host's side: with capacity N, the host and N-1 players fit and the next one is
// refused, for the default, a custom size above it and the smallest size.
func TestHostCapacity(t *testing.T) {
	for _, capacity := range []int{2, 4, 6, 8} {
		for players := 0; players <= capacity; players++ {
			c := base()
			c.capacity, c.count = capacity, players
			want := ""
			if players >= capacity-1 {
				want = "full"
			}
			if got := joinReason(c); got != want {
				t.Errorf("capacity %d with %d players besides the host: %q, want %q", capacity, players, got, want)
			}
		}
	}
	// What is allowed follows the lowest limit: asking for 8 on a relay that allows 6.
	eff, _ := effectiveCapacity(8, 6)
	c := base()
	c.capacity, c.count = eff, 5
	if joinReason(c) != "full" {
		t.Error("a request above the relay's ceiling was honoured")
	}
	// Lowering below the current count refuses new joins, removes no one, and a returning member still gets back.
	c = base()
	c.capacity, c.count = 2, 3
	if joinReason(c) != "full" {
		t.Error("a lowered capacity let a new player in")
	}
	c.known = true
	if joinReason(c) != "" {
		t.Error("a member that was already in could not come back after the capacity was lowered")
	}
}

// Simultaneous joins: every join_ask is decided before any of the players has a link, so none is a
// hub peer or member yet. The seats promised by the earlier answers must count, or all of them
// pass the capacity check. (Regression: found in the M1 review.)
func TestSimultaneousJoinsNeverExceedCapacity(t *testing.T) {
	for _, capacity := range []int{2, 4, 6, 8} {
		adm := newAdmission()
		members := map[uint64]bool{}
		now := time.Now()
		isMember := func(k uint64) bool { return members[k] }
		accepted := 0
		for k := uint64(10); k < 30; k += 2 { // 10 near-simultaneous asks
			c := base()
			c.key, c.capacity = k, capacity
			c.count = len(members) + adm.held(isMember, k, now)
			if joinReason(c) == "" {
				adm.reserve(k, now)
				accepted++
			}
		}
		if accepted != capacity-1 {
			t.Errorf("capacity %d: %d of 10 simultaneous joins accepted, want %d", capacity, accepted, capacity-1)
		}
	}
}

func TestSeatsFollowTheJoinThrough(t *testing.T) {
	adm := newAdmission()
	now := time.Now()
	members := map[uint64]bool{}
	isMember := func(k uint64) bool { return members[k] }
	adm.reserve(7, now)
	if adm.held(isMember, 0, now) != 1 || adm.held(isMember, 7, now) != 0 {
		t.Fatal("a reservation is counted for others, not for its owner")
	}
	adm.add(7, 3, "tok", "x", now) // the relay's introduction: still one seat, not two
	if adm.held(isMember, 0, now) != 1 {
		t.Fatalf("reservation and introduction counted twice: %d", adm.held(isMember, 0, now))
	}
	adm.take(7, "tok", 3, now) // the open: the player becomes a member
	members[7] = true
	if adm.held(isMember, 0, now) != 0 {
		t.Fatal("a member's seat counted twice")
	}
	adm.reserve(8, now)
	adm.release(8)
	if adm.held(isMember, 0, now) != 0 {
		t.Fatal("a released seat is still held")
	}
	adm.reserve(9, now)
	if adm.held(isMember, 0, now.Add(askLife+time.Second)) != 0 {
		t.Fatal("a seat for a join that never came was held forever")
	}
}
