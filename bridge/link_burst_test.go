package main

import (
	"fmt"
	"testing"
	"time"
)

// A player carrying a stack of books streams a line per book at pose rate, for minutes. The
// relay route forwards through a bounded queue and drops what does not fit (relay/coord.go
// peer.send), and Steam's reliable sends are limited by its bandwidth too. One lost line must
// cost a short resend of what is missing, not a resend of everything waiting, again and again:
// that turned a steady stream into a flood that kept the route saturated and the other games
// busy (0.3.48, "the others get slower and slower while I hold several books").

type burstRoute struct {
	now      time.Time
	cap      int           // lines the route carries per step (each direction)
	queueMax int           // lines waiting beyond that are dropped (the relay's send buffer)
	delay    time.Duration // one-way
	queue    [2][]chaosLine
	wire     [2]int // lines put on the route, per direction
	dropped  int
	dropNext int // drop this many of the next data lines towards the host (a lost packet)
}

func (b *burstRoute) put(dir int, line []byte) {
	b.wire[dir]++
	if dir == 0 && b.dropNext > 0 && len(line) > 6 && string(line[:7]) == `{"t":"f` {
		b.dropNext--
		b.dropped++
		return
	}
	if len(b.queue[dir]) >= b.queueMax {
		b.dropped++
		return
	}
	b.queue[dir] = append(b.queue[dir], chaosLine{at: b.now.Add(b.delay), raw: append([]byte(nil), line...)})
}

type burstRun struct {
	r       *burstRoute
	a, b    *link // a: the player who carries the books, b: the host
	got     int
	gotBad  bool
	perSec  []int // lines put on the wire towards the host, each second
	maxWait int   // most lines the player had waiting for an acknowledgement
}

func newBurst(cap, queueMax int) *burstRun {
	r := &burstRoute{now: time.Unix(7000, 0), cap: cap, queueMax: queueMax, delay: 60 * time.Millisecond}
	run := &burstRun{r: r}
	mk := func(name string, dir int) *link {
		l := newLink(9, name, r.now)
		l.usable = func(rt routeID) bool { return rt == routeRelay }
		l.send = func(_ routeID, line []byte) { r.put(dir, line) }
		l.closed = func(routeID) {}
		return l
	}
	run.a, run.b = mk("player", 0), mk("host", 1)
	run.a.initiator, run.a.tok = true, "tok"
	run.a.deliver = func([]byte) {}
	run.b.deliver = func(line []byte) {
		run.got++
		if string(line) != fmt.Sprintf(`{"n":%d}`, run.got) {
			run.gotBad = true
		}
	}
	return run
}

// step: 50 ms of network, then both links tick.
func (run *burstRun) step() {
	r := run.r
	for dir := 0; dir < 2; dir++ {
		n := 0
		var keep []chaosLine
		for _, w := range r.queue[dir] {
			if n < r.cap && !w.at.After(r.now) {
				n++
				if dir == 0 {
					run.b.receive(routeRelay, w.raw, r.now)
				} else {
					run.a.receive(routeRelay, w.raw, r.now)
				}
				continue
			}
			keep = append(keep, w)
		}
		r.queue[dir] = keep
	}
	run.a.tick(r.now)
	run.b.tick(r.now)
	if len(run.a.unacked) > run.maxWait {
		run.maxWait = len(run.a.unacked)
	}
	r.now = r.now.Add(50 * time.Millisecond)
}

func TestLinkBurstOfCarriedBooksStaysFlat(t *testing.T) {
	// 8 books at 15 Hz = 120 lines/s = 6 per 50 ms step; the route carries 10 per step and
	// queues 64 more (a slow uplink, so a resend of everything waiting cannot fit).
	run := newBurst(10, 64)
	for i := 0; i < 40 && !run.a.opened(); i++ {
		run.step()
	}
	if !run.a.opened() {
		t.Fatal("the link did not open")
	}
	sent, books := 0, 8
	wire0 := run.r.wire[0]
	for s := 0; s < 90; s++ { // 90 s of carrying
		for i := 0; i < 20; i++ {
			if (s*20+i)%10 == 0 && s < 80 { // a lost packet (two lines) every half second
				run.r.dropNext = 2
			}
			// 15 Hz: 3 pose ticks per 4 steps, a line per carried book each time
			if (s*20+i)%4 != 3 {
				for k := 0; k < books; k++ {
					sent++
					run.a.sendLine([]byte(fmt.Sprintf(`{"n":%d}`, sent)), run.r.now)
				}
			}
			run.step()
		}
		run.perSec = append(run.perSec, run.r.wire[0]-wire0)
		wire0 = run.r.wire[0]
	}
	for i := 0; i < 200; i++ { // the stream stops: everything must arrive
		run.step()
	}
	t.Logf("per second on the wire: %v; dropped %d; most waiting %d", run.perSec, run.r.dropped, run.maxWait)
	if run.a.broken != "" || run.b.broken != "" {
		t.Fatalf("link broke: player %q, host %q", run.a.broken, run.b.broken)
	}
	if run.gotBad || run.got != sent {
		t.Fatalf("host got %d of %d lines (out of order: %v)", run.got, sent, run.gotBad)
	}
	offered := 120 // lines per second
	first, last := 0, 0
	for i, n := range run.perSec[:80] {
		if n > offered*2 {
			t.Errorf("second %d: %d lines on the wire for %d offered: resends are flooding the route", i, n, offered)
		}
		if i < 10 {
			first += n
		}
		if i >= 70 {
			last += n
		}
	}
	if last > first*3/2 {
		t.Errorf("traffic grows while carrying: %d lines in the first 10 s, %d in the last 10 s", first, last)
	}
	if run.maxWait > 600 {
		t.Errorf("up to %d lines waiting for an acknowledgement (should stay near a second's worth)", run.maxWait)
	}
}
