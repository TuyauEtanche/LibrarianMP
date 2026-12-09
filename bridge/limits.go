package main

// Player capacity (plan 9.1). The numbers repeat /limits.json; limits_test.go fails when they differ.
const (
	DefaultPlayers = 4 // a host's default session size, host included
	SafetyCeiling  = 8 // implementation ceiling (placeholder until M1 measuring settles it)
)

// requestedPlayers is the host's max_players made valid: an integer of 2 or more, else the default.
func requestedPlayers(n int) int {
	if n < 2 {
		return DefaultPlayers
	}
	return n
}

// effectiveCapacity is the lowest of the host's request, the relay's ceiling (0: no relay ceiling
// known) and the safety ceiling. why says what lowered it: "", "relay" or "safety".
func effectiveCapacity(requested, relayCeiling int) (eff int, why string) {
	eff = requestedPlayers(requested)
	if eff > SafetyCeiling {
		eff, why = SafetyCeiling, "safety"
	}
	if relayCeiling >= 2 && eff > relayCeiling {
		eff, why = relayCeiling, "relay"
	}
	return eff, why
}
