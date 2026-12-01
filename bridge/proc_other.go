//go:build !windows

package main

import "os"

// gameRunning: off Windows (tests) the bridge stays up until LMP_TEST_STOP exists.
func gameRunning() bool {
	_, err := os.Stat(os.Getenv("LMP_TEST_STOP"))
	return os.Getenv("LMP_TEST_STOP") == "" || err != nil
}
