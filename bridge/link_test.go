package main

import (
	"encoding/json"
	"fmt"
	"testing"
	"time"
)

// pair joins two links through a fake relay. It can be cut (lines vanish).
type pair struct {
	t        *testing.T
	a, b     *link
	now      time.Time
	cut      bool
	inflight []wire // lines sent but not yet arrived
	gotA     []string
	gotB     []string
}

type wire struct {
	toB bool
	raw []byte
}

func newPair(t *testing.T) *pair {
	p := &pair{t: t, now: time.Unix(1000, 0)}
	mk := func(name string, toB bool, got *[]string) *link {
		l := newLink(7, name, p.now)
		l.usable = func() bool { return true }
		l.send = func(line []byte) {
			if p.cut {
				return
			}
			p.inflight = append(p.inflight, wire{toB: toB, raw: append([]byte(nil), line...)})
		}
		l.deliver = func(line []byte) { *got = append(*got, string(line)) }
		return l
	}
	p.a = mk("A", true, &p.gotA) // A's lines go to B
	p.b = mk("B", false, &p.gotB)
	p.a.initiator = true
	p.a.tok = "tok"
	return p
}

// step delivers what is in flight and runs both ticks, then advances the clock.
func (p *pair) step(d time.Duration) {
	for i := 0; i < 5 && len(p.inflight) > 0; i++ { // answers to answers arrive in the same step
		in := p.inflight
		p.inflight = nil
		for _, w := range in {
			if p.cut {
				continue
			}
			if w.toB {
				p.b.receive(w.raw, p.now)
			} else {
				p.a.receive(w.raw, p.now)
			}
		}
	}
	p.a.tick(p.now)
	p.b.tick(p.now)
	p.now = p.now.Add(d)
}

func (p *pair) run(d time.Duration) {
	for end := p.now.Add(d); p.now.Before(end); {
		p.step(100 * time.Millisecond)
	}
}

func (p *pair) want(got []string, from, to int) {
	p.t.Helper()
	if len(got) != to-from+1 {
		p.t.Fatalf("got %d lines, want %d: %v", len(got), to-from+1, got)
	}
	for i, g := range got {
		if w := fmt.Sprintf(`{"n":%d}`, from+i); g != w {
			p.t.Fatalf("line %d = %s, want %s", i, g, w)
		}
	}
}

func send(l *link, now time.Time, from, to int) {
	for i := from; i <= to; i++ {
		l.sendLine([]byte(fmt.Sprintf(`{"n":%d}`, i)), now)
	}
}

func TestLinkOpensAndDelivers(t *testing.T) {
	p := newPair(t)
	p.run(time.Second)
	if !p.a.open || !p.b.open {
		t.Fatalf("open a=%v b=%v", p.a.open, p.b.open)
	}
	send(p.a, p.now, 1, 3)
	send(p.b, p.now, 1, 2)
	p.run(time.Second)
	p.want(p.gotB, 1, 3)
	p.want(p.gotA, 1, 2)
	if len(p.a.unacked) != 0 || len(p.b.unacked) != 0 {
		t.Fatalf("not acknowledged: %d %d", len(p.a.unacked), len(p.b.unacked))
	}
}

// Lines sent before the link opens wait and arrive once it does.
func TestLinkQueuesUntilOpen(t *testing.T) {
	p := newPair(t)
	p.cut = true
	send(p.a, p.now, 1, 2)
	p.run(3 * time.Second)
	if p.a.open {
		t.Fatal("opened while the relay was cut")
	}
	p.cut = false
	p.run(2 * time.Second)
	p.want(p.gotB, 1, 2)
}

// A cut with lines in flight: nothing is lost, nothing arrives twice, in both directions.
func TestLinkCutKeepsEveryLine(t *testing.T) {
	p := newPair(t)
	p.run(time.Second)
	send(p.a, p.now, 1, 5)
	send(p.b, p.now, 1, 5)
	p.step(100 * time.Millisecond)
	p.cut = true // everything sent from now on vanishes, and so does what is in flight
	send(p.a, p.now, 6, 12)
	send(p.b, p.now, 6, 12)
	p.run(5 * time.Second)
	p.cut = false
	p.run(15 * time.Second)
	send(p.a, p.now, 13, 15)
	p.run(time.Second)
	p.want(p.gotB, 1, 15)
	p.want(p.gotA, 1, 12)
}

func TestLinkHostRefusesWhenTheRelayCannotCarryIt(t *testing.T) {
	p := newPair(t)
	p.b.usable = func() bool { return false } // e.g. the host's lobby is not open on the relay
	p.run(3 * time.Second)
	if p.a.open || p.b.open {
		t.Fatal("opened although the host refused")
	}
	if p.a.refused.IsZero() {
		t.Fatal("the refusal was not noted")
	}
}

func TestLinkGapWhenTheBufferOverflowed(t *testing.T) {
	p := newPair(t)
	p.run(time.Second)
	p.cut = true
	for i := 0; i < linkMaxFrames+10; i++ {
		p.a.sendLine([]byte(fmt.Sprintf(`{"n":%d}`, i+1)), p.now)
	}
	p.run(3 * time.Second)
	p.cut = false
	p.run(5 * time.Second)
	if p.b.broken != "gap" && p.a.broken != "gap" {
		t.Fatalf("no gap reported: a=%q b=%q (b has %d lines)", p.a.broken, p.b.broken, len(p.gotB))
	}
}

func TestLinkPingIsOnlyAKeepAlive(t *testing.T) {
	p := newPair(t)
	p.run(time.Second)
	n := p.a.nextSeq
	p.a.sendLine([]byte(`{"t":"ping"}`), p.now)
	if p.a.nextSeq != n || len(p.a.unacked) != 0 {
		t.Fatal("a ping was sequenced")
	}
}

// The relay restarted and the player holds a new token: the next open brings it and the lines in
// flight arrive.
func TestLinkRelayTokenReachesTheHost(t *testing.T) {
	p := newPair(t)
	p.run(time.Second)
	var sawTok string
	var sawRes bool
	send0 := p.a.send
	p.a.send = func(line []byte) {
		var f frame
		if json.Unmarshal(line, &f) == nil && f.T == "lo" && f.Tok != "" {
			sawTok, sawRes = f.Tok, f.Res
		}
		send0(line)
	}
	p.a.relayTok = "t2"
	send(p.a, p.now, 1, 3)
	p.run(5 * time.Second)
	if sawTok != "t2" || !sawRes || p.a.relayTok != "" {
		t.Fatalf("token sent %q (resume %v), still held %q", sawTok, sawRes, p.a.relayTok)
	}
	p.want(p.gotB, 1, 3)
}
