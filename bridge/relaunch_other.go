//go:build !windows

package main

func relaunch(appID string) int { return 1 } // Windows-only (Steam relaunch)
