//go:build dll

package main

// The bridge as a Lua C module: LibrarianMP-Net-<NetVersion>.dll, loaded by the mod with
// package.loadlib(path, "luaopen_lmpnet"). Built with cgo and the vendored Lua 5.4.7 (lmpnet.c);
// see scripts/build.sh. The same bridge code runs as goroutines inside the game process.

/*
#cgo CFLAGS: -I${SRCDIR}/../third_party/lua-5.4.7 -O2
*/
import "C"

import (
	"log"
	"strconv"
	"time"
)

// lmpCall is every call the mod makes: lmp(op, a, b, c) with string arguments ("" when absent).
// It returns 0 on success; 2 means bad arguments, 3 busy, 1 another failure.
//
//	start ipc_dir session config_path   begin a network run (stopping any earlier one)
//	stop                                end the current run; the DLL stays loaded
//	update_check mod_dir version [url]  look for a newer release (update/state.json)
//	update_apply                        download and install the release found
//	relaunch [app_id]                   start the game again through Steam once it has closed
//	report zip_path manifest_json       write a bug report zip in the background (report.go)
//	now                                 milliseconds on a wall clock (wraps every ~12 days); tests
//	sleep ms                            block the caller for ms milliseconds (at most 1 s); tests
//
//export lmpCall
func lmpCall(op, a, b, c *C.char) C.int {
	A, B, Cc := C.GoString(a), C.GoString(b), C.GoString(c)
	switch C.GoString(op) {
	case "start":
		if A == "" || B == "" || Cc == "" {
			return 2
		}
		if _, err := start(A, B, Cc); err != nil {
			log.Printf("start: %v", err)
			return 1
		}
		return 0
	case "stop":
		stopRun("the mod stopped the network")
		return 0
	case "update_check":
		if A == "" || B == "" {
			return 2
		}
		return C.int(updateCheck(A, B, Cc))
	case "update_apply":
		return C.int(updateApply())
	case "relaunch":
		return C.int(relaunch(A))
	case "report":
		return C.int(startReport(A, B))
	case "now": // the test harness paces its frames on real time (os.clock counts CPU time)
		return C.int(time.Now().UnixMilli() % 1_000_000_000)
	case "sleep":
		ms, err := strconv.Atoi(A)
		if err != nil || ms < 0 || ms > 1000 {
			return 2
		}
		time.Sleep(time.Duration(ms) * time.Millisecond)
		return 0
	}
	return 2
}
