package main

import (
	"encoding/json"
	"fmt"
	"testing"
	"time"
)

// pair joins two links through two fake routes. A route can be cut (lines vanish) or delayed.
type pair struct {
	t        *testing.T
	a, b     *link
	now      time.Time
	cut      [nRoutes]bool
	inflight []wire // lines sent but not yet arrived
	gotA     []string
	gotB     []string
	closedA  []routeID
}

type wire struct {
	toB bool
	r   routeID
	raw []byte
}

func newPair(t *testing.T) *pair {
	p := &pair{t: t, now: time.Unix(1000, 0)}
	mk := func(name string, toB bool, got *[]string) *link {
		l := newLink(7, name, p.now)
		l.usable = func(routeID) bool { return true }
		l.send = func(r routeID, line []byte) {
			if p.cut[r] {
				return
			}
			p.inflight = append(p.inflight, wire{toB: toB, r: r, raw: append([]byte(nil), line...)})
		}
		l.deliver = func(line []byte) { *got = append(*got, string(line)) }
		return l
	}
	p.a = mk("A", true, &p.gotA) // A's lines go to B
	p.b = mk("B", false, &p.gotB)
	p.a.initiator = true
	p.a.tok = "tok"
	p.a.closed = func(r routeID) { p.closedA = append(p.closedA, r) }
	return p
}

// step delivers what is in flight and runs both ticks, then advances the clock.
func (p *pair) step(d time.Duration) {
	for i := 0; i < 5 && len(p.inflight) > 0; i++ { // answers to answers arrive in the same step
		in := p.inflight
		p.inflight = nil
		for _, w := range in {
			if p.cut[w.r] {
				continue
			}
			if w.toB {
				p.b.receive(w.r, w.raw, p.now)
			} else {
				p.a.receive(w.r, w.raw, p.now)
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

func TestLinkOpensOnSteamFirst(t *testing.T) {
	p := newPair(t)
	p.run(time.Second)
	if !p.a.hasActive || p.a.active != routeSteam || !p.b.hasActive || p.b.active != routeSteam {
		t.Fatalf("active a=%v/%v b=%v/%v", p.a.hasActive, p.a.active, p.b.hasActive, p.b.active)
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

func TestLinkFallsBackToRelayWhenSteamIsDown(t *testing.T) {
	p := newPair(t)
	p.cut[routeSteam] = true
	p.run(3 * time.Second)
	if p.a.hasActive {
		t.Fatal("opened before the 5 s wait")
	}
	send(p.a, p.now, 1, 2) // queued until a route opens
	p.run(5 * time.Second)
	if p.a.active != routeRelay || p.b.active != routeRelay {
		t.Fatalf("a=%v b=%v, want relay", p.a.active, p.b.active)
	}
	p.want(p.gotB, 1, 2)
}

func TestLinkRelayOnlyNeverUsesSteam(t *testing.T) {
	p := newPair(t)
	p.a.pref = prefRelay
	p.run(2 * time.Second)
	if !p.a.hasActive || p.a.active != routeRelay {
		t.Fatalf("active %v/%v", p.a.hasActive, p.a.active)
	}
}

// Route failure with lines in flight: nothing is lost, nothing arrives twice, in both directions.
func TestLinkSwitchKeepsEveryLine(t *testing.T) {
	p := newPair(t)
	p.run(time.Second)
	send(p.a, p.now, 1, 5)
	send(p.b, p.now, 1, 5)
	p.step(100 * time.Millisecond)
	p.cut[routeSteam] = true // everything sent from now on vanishes, and so does what is in flight
	send(p.a, p.now, 6, 12)
	send(p.b, p.now, 6, 12)
	p.run(12 * time.Second)
	if p.a.active != routeRelay || p.b.active != routeRelay {
		t.Fatalf("a=%v b=%v, want relay", p.a.active, p.b.active)
	}
	send(p.a, p.now, 13, 15)
	p.run(time.Second)
	p.want(p.gotB, 1, 15)
	p.want(p.gotA, 1, 12)
	if len(p.closedA) == 0 || p.closedA[0] != routeSteam {
		t.Fatalf("the Steam route was not let go: %v", p.closedA)
	}
}

func TestLinkSwitchBackFromRelayWhenSteamPreferred(t *testing.T) {
	p := newPair(t)
	p.a.pref = prefSteam
	p.cut[routeSteam] = true
	p.run(7 * time.Second)
	if p.a.active != routeRelay {
		t.Fatalf("a=%v, want relay", p.a.active)
	}
	p.cut[routeSteam] = false
	send(p.a, p.now, 1, 3)
	p.run(linkStableFor - 5*time.Second)
	if p.a.active != routeRelay {
		t.Fatalf("a=%v: went back to Steam before it had been stable for %v", p.a.active, linkStableFor)
	}
	p.run(linkStableFor)
	if p.a.active != routeSteam || p.b.active != routeSteam {
		t.Fatalf("a=%v b=%v, want steam again", p.a.active, p.b.active)
	}
	send(p.a, p.now, 4, 5)
	p.run(time.Second)
	p.want(p.gotB, 1, 5)
}

// "Automatic" stays on the relay once there.
func TestLinkAutoStaysOnRelay(t *testing.T) {
	p := newPair(t)
	p.cut[routeSteam] = true
	p.run(7 * time.Second)
	p.cut[routeSteam] = false
	p.run(linkStableFor * 3)
	if p.a.active != routeRelay {
		t.Fatalf("a=%v, want relay", p.a.active)
	}
}

// The player changes the route setting mid-session: at once, no loss.
func TestLinkSettingChangeSwitchesAtOnce(t *testing.T) {
	p := newPair(t)
	p.run(time.Second)
	send(p.a, p.now, 1, 4)
	p.a.pref = prefRelay
	send(p.a, p.now, 5, 6)
	p.run(2 * time.Second)
	if p.a.active != routeRelay || p.b.active != routeRelay {
		t.Fatalf("a=%v b=%v", p.a.active, p.b.active)
	}
	p.want(p.gotB, 1, 6)
}

func TestLinkHostRefusesARouteItHasTurnedOff(t *testing.T) {
	p := newPair(t)
	p.b.usable = func(r routeID) bool { return r != routeRelay } // allow_relay off
	p.cut[routeSteam] = true
	p.run(8 * time.Second)
	if p.a.hasActive || p.b.hasActive {
		t.Fatal("opened over a route the host turned off")
	}
	if p.a.refused[routeRelay].IsZero() {
		t.Fatal("the refusal was not noted")
	}
}

func TestLinkGapWhenTheBufferOverflowed(t *testing.T) {
	p := newPair(t)
	p.run(time.Second)
	p.cut[routeSteam] = true
	for i := 0; i < linkMaxFrames+10; i++ {
		p.a.sendLine([]byte(fmt.Sprintf(`{"n":%d}`, i+1)), p.now)
	}
	p.run(15 * time.Second)
	if p.b.broken != "gap" && p.a.broken != "gap" {
		t.Fatalf("no gap reported: a=%q b=%q", p.a.broken, p.b.broken)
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

// The buffer overflowed while no other route was there to move to: once the route works again
// the link must say it cannot go on, not ask for the dropped lines forever.
func TestLinkGapWithoutASwitch(t *testing.T) {
	p := newPair(t)
	steamOnly := func(r routeID) bool { return r == routeSteam }
	p.a.usable, p.b.usable = steamOnly, steamOnly
	p.run(time.Second)
	p.cut[routeSteam] = true
	for i := 0; i < linkMaxFrames+10; i++ {
		p.a.sendLine([]byte(fmt.Sprintf(`{"n":%d}`, i+1)), p.now)
	}
	p.run(3 * time.Second)
	p.cut[routeSteam] = false
	p.run(5 * time.Second)
	if p.b.broken != "gap" && p.a.broken != "gap" {
		t.Fatalf("no gap reported: a=%q b=%q (b has %d lines)", p.a.broken, p.b.broken, len(p.gotB))
	}
}

// The relay restarted and the player holds a new token: with the relay carrying the traffic, the
// next open over it brings the token and the lines in flight arrive.
func TestLinkRelayTokenReachesTheHostOnTheRelay(t *testing.T) {
	p := newPair(t)
	p.cut[routeSteam] = true
	p.run(7 * time.Second)
	if p.a.active != routeRelay {
		t.Fatalf("a=%v, want relay", p.a.active)
	}
	var sawTok string
	send0 := p.a.send
	p.a.send = func(r routeID, line []byte) {
		var f frame
		if json.Unmarshal(line, &f) == nil && f.T == "lo" && f.Tok != "" {
			sawTok = f.Tok
		}
		send0(r, line)
	}
	p.a.relayTok = "t2"
	send(p.a, p.now, 1, 3)
	p.run(5 * time.Second)
	if sawTok != "t2" || p.a.relayTok != "" {
		t.Fatalf("token sent %q, still held %q", sawTok, p.a.relayTok)
	}
	p.want(p.gotB, 1, 3)
}

// With Steam carrying the traffic, the new relay token is registered and nothing moves.
func TestLinkRelayTokenIsRegisteredWithoutMoving(t *testing.T) {
	p := newPair(t)
	p.run(time.Second)
	var regs int
	send0 := p.a.send
	p.a.send = func(r routeID, line []byte) {
		var f frame
		if json.Unmarshal(line, &f) == nil && f.T == "lo" && f.Reg && f.Tok == "t2" {
			regs++
		}
		send0(r, line)
	}
	p.a.relayTok = "t2"
	send(p.a, p.now, 1, 3)
	p.run(5 * time.Second)
	if regs == 0 || p.a.relayTok != "" {
		t.Fatalf("registered %d times, token still held %q", regs, p.a.relayTok)
	}
	if p.a.active != routeSteam || p.b.active != routeSteam {
		t.Fatalf("a=%v b=%v: registering moved the link", p.a.active, p.b.active)
	}
	p.want(p.gotB, 1, 3)
}
