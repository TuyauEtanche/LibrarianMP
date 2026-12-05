package main

import (
	"testing"
	"time"
)

func TestAdmissionTokenIsOneTimeAndTiedToTheSender(t *testing.T) {
	now := time.Unix(1000, 0)
	a := newAdmission()
	a.add(42, 7, "secret", "Ann", now)

	if _, why := a.take(43, "secret", 7, now); why != "unknown" {
		t.Fatalf("another player got in: %q", why)
	}
	if _, why := a.take(42, "wrong", 7, now); why != "token" {
		t.Fatalf("a wrong token got in: %q", why)
	}
	if _, why := a.take(42, "secret", 8, now); why != "token" {
		t.Fatalf("the token worked through another relay id: %q", why)
	}
	pj, why := a.take(42, "secret", 7, now)
	if why != "" || pj.name != "Ann" {
		t.Fatalf("the real player was refused: %q", why)
	}
	if _, why := a.take(42, "secret", 7, now); why != "unknown" {
		t.Fatal("the token worked twice")
	}
}

func TestAdmissionTokenExpires(t *testing.T) {
	now := time.Unix(1000, 0)
	a := newAdmission()
	a.add(42, 7, "secret", "Ann", now)
	if _, why := a.take(42, "secret", 7, now.Add(admitTokenLife+time.Second)); why != "token" {
		t.Fatal("an old token worked")
	}
	a.add(1, 1, "x", "B", now)
	a.expire(now.Add(time.Hour))
	if len(a.pend) != 0 {
		t.Fatal("expired tokens were kept")
	}
}
