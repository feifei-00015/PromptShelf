//go:build windows

package platform

import (
	"unsafe"

	"golang.org/x/sys/windows"
)

type point struct {
	X int32
	Y int32
}

var procGetCursorPos = windows.NewLazySystemDLL("user32.dll").NewProc("GetCursorPos")

// CursorPosition returns the mouse position in physical screen pixels. The
// quick ball is positioned around this point so it appears under the cursor
// regardless of which monitor is active.
func CursorPosition() (int, int) {
	var position point
	result, _, _ := procGetCursorPos.Call(uintptr(unsafe.Pointer(&position)))
	if result == 0 {
		return 0, 0
	}
	return int(position.X), int(position.Y)
}
