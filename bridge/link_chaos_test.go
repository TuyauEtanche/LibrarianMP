package main

import (
	"fmt"
	"math/rand"
	"testing"
	"time"
)

// A rougher network than pair: each direction has its own delay, which changes during the run,
// and the relay fails in one direction or both and comes back, while both sides send all the
// time. Whatever happens, each side must see the other's lines in order, once each, and once the
// network is healthy again the link must recover and deliver everything.

type chaosLine struct {
	at  time.Time
	toB bool
	raw []byte
}

type chaos struct {
	rnd      *rand.Rand
	a, b     *link // a: the player (initiator), b: the host
	now      time.Time
	delay    [2]time.Duration // [0: a->b, 1: b->a]
	dead     [2]bool
	inflight []chaosLine
	gotA     []string
	gotB     []string
	sentA    int
	sentB    int
}

func newChaos(seed int64) *chaos {
	c := &chaos{rnd: rand.New(rand.NewSource(seed)), now: time.Unix(5000, 0)}
	mk := func(name string, dir int, got *[]string) *link {
		l := newLink(9, name, c.now)
		l.usable = func() bool { return true }
		l.send = func(line []byte) {
			if c.dead[dir] {
				return
			}
			c.inflight = append(c.inflight, chaosLine{at: c.now.Add(c.delay[dir]), toB: dir == 0, raw: append([]byte(nil), line...)})
		}
		l.deliver = func(line []byte) { *got = append(*got, string(line)) }
		return l
	}
	c.a = mk("player", 0, &c.gotA)
	c.b = mk("host", 1, &c.gotB)
	c.a.initiator, c.a.tok = true, "tok"
	for d := range c.delay {
		c.delay[d] = time.Duration(c.rnd.Intn(300)) * time.Millisecond
	}
	return c
}

func (c *chaos) step() {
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
		if c.dead[dir] {
			continue
		}
		if w.toB {
			c.b.receive(w.raw, c.now)
		} else {
			c.a.receive(w.raw, c.now)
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
			case 0: // the relay breaks in one direction, or heals
				d := c.rnd.Intn(2)
				c.dead[d] = !c.dead[d]
			case 1:
				d := c.rnd.Intn(2)
				c.delay[d] = time.Duration(c.rnd.Intn(1500)) * time.Millisecond
			}
			c.step()
			if c.a.broken != "" || c.b.broken != "" {
				t.Fatalf("seed %d: link broken (player %q, host %q)", seed, c.a.broken, c.b.broken)
			}
			c.check(t, c.gotA, fmt.Sprintf("seed %d player", seed))
			c.check(t, c.gotB, fmt.Sprintf("seed %d host", seed))
		}
		// the network heals: everything must arrive
		c.dead = [2]bool{}
		for i := 0; i < 1200 && (len(c.gotA) < c.sentB || len(c.gotB) < c.sentA); i++ {
			c.step()
		}
		c.check(t, c.gotA, fmt.Sprintf("seed %d player", seed))
		c.check(t, c.gotB, fmt.Sprintf("seed %d host", seed))
		if len(c.gotA) != c.sentB || len(c.gotB) != c.sentA {
			t.Fatalf("seed %d: after healing the player has %d of %d lines and the host %d of %d (player open %v, host open %v)",
				seed, len(c.gotA), c.sentB, len(c.gotB), c.sentA, c.a.open, c.b.open)
		}
	}
}
