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

func TestEffectiveCapacity(t *testing.T) {
	for _, c := range []struct {
		req, relay, want int
		why              string
	}{
		{4, 0, 4, ""}, {0, 0, 4, ""}, {1, 8, 4, ""}, {2, 8, 2, ""}, {6, 8, 6, ""},
		{8, 6, 6, "relay"}, {12, 0, 8, "safety"}, {12, 6, 6, "relay"}, {5, 4, 4, "relay"}, {3, 1, 3, ""},
	} {
		if got, why := effectiveCapacity(c.req, c.relay); got != c.want || why != c.why {
			t.Errorf("effectiveCapacity(%d, %d) = %d, %q; want %d, %q", c.req, c.relay, got, why, c.want, c.why)
		}
	}
}
