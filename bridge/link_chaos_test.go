package main

import (
	"fmt"
	"math/rand"
	"testing"
	"time"
)

// A rougher network than pair: each route and direction has its own delay (so lines on two
// routes overtake each other), routes fail in one direction only, Steam and the relay go down and
// up, and the player keeps changing its route setting, while both sides send all the time.
// Whatever happens, each side must see the other's lines in order, once each, and once the
// network is healthy again the link must recover and deliver everything.

type chaosLine struct {
	at  time.Time
	toB bool
	r   routeID
	raw []byte
}

type chaos struct {
	rnd      *rand.Rand
	a, b     *link // a: the player (initiator), b: the host
	now      time.Time
	delay    [nRoutes][2]time.Duration // [route][0: a->b, 1: b->a]
	dead     [nRoutes][2]bool
	inflight []chaosLine
	gotA     []string
	gotB     []string
	sentA    int
	sentB    int
	switches int
}

func newChaos(seed int64) *chaos {
	c := &chaos{rnd: rand.New(rand.NewSource(seed)), now: time.Unix(5000, 0)}
	mk := func(name string, dir int, got *[]string) *link {
		l := newLink(9, name, c.now)
		l.usable = func(routeID) bool { return true }
		l.send = func(r routeID, line []byte) {
			if c.dead[r][dir] {
				return
			}
			c.inflight = append(c.inflight, chaosLine{at: c.now.Add(c.delay[r][dir]), toB: dir == 0, r: r, raw: append([]byte(nil), line...)})
		}
		l.deliver = func(line []byte) { *got = append(*got, string(line)) }
		l.closed = func(routeID) {}
		return l
	}
	c.a = mk("player", 0, &c.gotA)
	c.b = mk("host", 1, &c.gotB)
	c.a.initiator, c.a.tok = true, "tok"
	c.a.closed = func(routeID) { c.switches++ }
	for r := range c.delay {
		for d := range c.delay[r] {
			c.delay[r][d] = time.Duration(c.rnd.Intn(300)) * time.Millisecond
		}
	}
	return c
}

func (c *chaos) step() {
	// lines on one route keep their order (Steam reliable messages, a TCP connection)
	var keep []chaosLine
	in := c.inflight
	c.inflight = nil
	for _, w := range in {
		if w.at.After(c.now) {
			keep = append(keep, w)
			continue
		}
		dir := 1
		if w.toB {
			dir = 0
		}
		if c.dead[w.r][dir] {
			continue
		}
		if w.toB {
			c.b.receive(w.r, w.raw, c.now)
		} else {
			c.a.receive(w.r, w.raw, c.now)
		}
	}
	c.inflight = append(keep, c.inflight...)
	c.a.tick(c.now)
	c.b.tick(c.now)
	c.now = c.now.Add(50 * time.Millisecond)
}

func (c *chaos) check(t *testing.T, got []string, who string) {
	t.Helper()
	for i, g := range got {
		if w := fmt.Sprintf(`{"n":%d}`, i+1); g != w {
			t.Fatalf("%s: line %d = %s, want %s (a duplicate, a gap or out of order)", who, i, g, w)
		}
	}
}

func TestLinkChaos(t *testing.T) {
	prefs := []string{prefAuto, prefSteam, prefRelay}
	for seed := int64(1); seed <= 300; seed++ {
		c := newChaos(seed)
		for i := 0; i < 1200; i++ { // 60 s of trouble
			if c.rnd.Intn(4) == 0 {
				c.sentA++
				c.a.sendLine([]byte(fmt.Sprintf(`{"n":%d}`, c.sentA)), c.now)
			}
			if c.rnd.Intn(4) == 0 {
				c.sentB++
				c.b.sendLine([]byte(fmt.Sprintf(`{"n":%d}`, c.sentB)), c.now)
			}
			switch c.rnd.Intn(60) {
			case 0: // a route breaks in one direction, or heals
				r, d := c.rnd.Intn(int(nRoutes)), c.rnd.Intn(2)
				c.dead[r][d] = !c.dead[r][d]
			case 1:
				c.a.setPref(prefs[c.rnd.Intn(len(prefs))], c.now)
			case 2:
				r, d := c.rnd.Intn(int(nRoutes)), c.rnd.Intn(2)
				c.delay[r][d] = time.Duration(c.rnd.Intn(1500)) * time.Millisecond
			}
			c.step()
			if c.a.broken != "" || c.b.broken != "" {
				t.Fatalf("seed %d: link broken (player %q, host %q)", seed, c.a.broken, c.b.broken)
			}
			c.check(t, c.gotA, fmt.Sprintf("seed %d player", seed))
			c.check(t, c.gotB, fmt.Sprintf("seed %d host", seed))
		}
		// the network heals: everything must arrive
		c.dead = [nRoutes][2]bool{}
		for i := 0; i < 1200 && (len(c.gotA) < c.sentB || len(c.gotB) < c.sentA); i++ {
			c.step()
		}
		c.check(t, c.gotA, fmt.Sprintf("seed %d player", seed))
		c.check(t, c.gotB, fmt.Sprintf("seed %d host", seed))
		if len(c.gotA) != c.sentB || len(c.gotB) != c.sentA {
			t.Fatalf("seed %d: after healing the player has %d of %d lines and the host %d of %d (player on %v/%v, host on %v/%v, pref %s)",
				seed, len(c.gotA), c.sentB, len(c.gotB), c.sentA, c.a.active, c.a.hasActive, c.b.active, c.b.hasActive, c.a.pref)
		}
	}
}

// A route that keeps failing in one direction only must not trap the link: the side that hears
// nothing moves both of them to the other route.
func TestLinkOneWayRouteFailure(t *testing.T) {
	for _, pref := range []string{prefAuto, prefSteam} {
		for dir := 0; dir < 2; dir++ {
			c := newChaos(1)
			c.delay = [nRoutes][2]time.Duration{}
			c.a.setPref(pref, c.now)
			for i := 0; i < 100; i++ { // open on Steam
				c.step()
			}
			c.dead[routeSteam][dir] = true // Steam now fails one way, for good
			for i := 0; i < 2400; i++ {
				if i%3 == 0 {
					c.sentA++
					c.a.sendLine([]byte(fmt.Sprintf(`{"n":%d}`, c.sentA)), c.now)
					c.sentB++
					c.b.sendLine([]byte(fmt.Sprintf(`{"n":%d}`, c.sentB)), c.now)
				}
				c.step()
			}
			for i := 0; i < 200; i++ {
				c.step()
			}
			c.check(t, c.gotA, "player")
			c.check(t, c.gotB, "host")
			// at most the last 30 s may still be on the way (the time to notice and move)
			if len(c.gotA) < c.sentB-200 || len(c.gotB) < c.sentA-200 {
				t.Fatalf("pref %s, Steam dead %d: player has %d of %d, host %d of %d (player on %v, host on %v)",
					pref, dir, len(c.gotA), c.sentB, len(c.gotB), c.sentA, c.a.active, c.b.active)
			}
			if len(c.gotA) != c.sentB || len(c.gotB) != c.sentA {
				t.Fatalf("pref %s, Steam dead %d: not everything arrived: player %d of %d, host %d of %d (player on %v, host on %v)",
					pref, dir, len(c.gotA), c.sentB, len(c.gotB), c.sentA, c.a.active, c.b.active)
			}
		}
	}
}

// "Prefer Steam" with a Steam that works for 20 s, then fails for 10 s, again and again: it is
// never stable for 30 s, so the link must stay on the relay and not bounce. When Steam then
// holds, it goes back, once.
func TestLinkNoFlapping(t *testing.T) {
	c := newChaos(2)
	c.delay = [nRoutes][2]time.Duration{}
	c.a.setPref(prefSteam, c.now)
	c.dead[routeSteam] = [2]bool{true, true} // the first open goes over the relay
	start := c.now
	toSteam := 0
	for i := 0; i < 24000; i++ { // 20 minutes
		if i%5 == 0 {
			c.sentA++
			c.a.sendLine([]byte(fmt.Sprintf(`{"n":%d}`, c.sentA)), c.now)
		}
		el := c.now.Sub(start)
		flaky := el < 10*time.Minute
		down := flaky && el%(30*time.Second) >= 20*time.Second
		if el > 2*time.Second {
			c.dead[routeSteam] = [2]bool{down, down}
		}
		wasSteam := c.a.hasActive && c.a.active == routeSteam
		c.step()
		if c.a.hasActive && c.a.active == routeSteam && !wasSteam && el > 5*time.Second {
			toSteam++
			if flaky {
				t.Fatalf("went back to Steam at %v although it never held for 30 s", el)
			}
		}
	}
	for i := 0; i < 400; i++ {
		c.step()
	}
	c.check(t, c.gotB, "host")
	if len(c.gotB) != c.sentA {
		t.Fatalf("host has %d of %d lines", len(c.gotB), c.sentA)
	}
	if toSteam != 1 {
		t.Fatalf("went back to Steam %d times, want once after it became stable", toSteam)
	}
}
