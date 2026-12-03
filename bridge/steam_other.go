//go:build !windows

package main

import "errors"

// Steam needs the game's Windows steam_api64.dll; elsewhere (tests) the relay is used.
func openSteam(cfg config) (steamNet, error) {
	return nil, errors.New("Steam mode is Windows-only")
}
