//go:build windows

package main

import (
	"strings"
	"syscall"
	"unsafe"
)

const gameExe = "librarian-win64-shipping.exe"

// gameRunning reports whether the game process still exists.
func gameRunning() bool {
	snap, err := syscall.CreateToolhelp32Snapshot(syscall.TH32CS_SNAPPROCESS, 0)
	if err != nil {
		return true // can't tell: keep running
	}
	defer syscall.CloseHandle(snap)
	var pe syscall.ProcessEntry32
	pe.Size = uint32(unsafe.Sizeof(pe))
	if err := syscall.Process32First(snap, &pe); err != nil {
		return true
	}
	for {
		if strings.EqualFold(syscall.UTF16ToString(pe.ExeFile[:]), gameExe) {
			return true
		}
		if err := syscall.Process32Next(snap, &pe); err != nil {
			return false
		}
	}
}
