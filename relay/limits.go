package main

// Player capacity (plan 9.1). The numbers repeat /limits.json; limits_test.go fails when they differ.
const (
	DefaultPlayers = 4
	SafetyCeiling  = 8
)

// relayCeiling makes the operator's LMP_MAX_PLAYERS usable: at least 2, at most the safety ceiling.
func relayCeiling(n int) int {
	if n < 2 {
		return 2
	}
	if n > SafetyCeiling {
		return SafetyCeiling
	}
	return n
}
