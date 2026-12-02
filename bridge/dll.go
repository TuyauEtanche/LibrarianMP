//go:build dll

package main

// The bridge as a Lua C module: LibrarianMP-Net-<NetVersion>.dll, loaded by the mod with
// package.loadlib(path, "luaopen_lmpnet"). Built with cgo and the vendored Lua 5.4.7 (lmpnet.c);
// see scripts/build.sh. The same bridge code runs as goroutines inside the game process.

/*
#cgo CFLAGS: -I${SRCDIR}/../third_party/lua-5.4.7 -O2
*/
import "C"

import "log"

// lmpStart begins a run (stopping any earlier one). Returns 0, or 1 when config.json is unusable.
//
//export lmpStart
func lmpStart(dir, sess, cfg *C.char) C.int {
	inProcess = true
	if _, err := start(C.GoString(dir), C.GoString(sess), C.GoString(cfg)); err != nil {
		log.Printf("start: %v", err)
		return 1
	}
	return 0
}

// lmpStop ends the current run; the DLL stays loaded and can start again.
//
//export lmpStop
func lmpStop() {
	inProcess = true
	stopRun("the mod stopped the network")
}
