//go:build !windows

package main

import "errors"

// Steam needs the game's Windows steam_api64.dll; elsewhere (tests) the relay is used.
func runSteam(r *run, cfg config, sendCh chan []byte) error {
	return errors.New("Steam mode is Windows-only")
}

func openSteam(cfg config) (steamNet, error) {
	return nil, errors.New("Steam mode is Windows-only")
}
