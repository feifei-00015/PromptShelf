//go:build windows

package platform

import "golang.org/x/sys/windows"

var (
	procGetForegroundWindow = windows.NewLazySystemDLL("user32.dll").NewProc("GetForegroundWindow")
	procSetForegroundWindow = windows.NewLazySystemDLL("user32.dll").NewProc("SetForegroundWindow")
)

// ForegroundWindow returns the active top-level window. The quick ball saves it
// before stealing focus so a mouse pick can hand focus back to the app the user
// came from.
func ForegroundWindow() uintptr {
	handle, _, _ := procGetForegroundWindow.Call()
	return handle
}

// RestoreForeground asks Windows to activate a previously active window.
// Windows can refuse this under its foreground-lock rules; the call is
// best-effort and must not be replaced by simulated input.
func RestoreForeground(handle uintptr) {
	if handle == 0 {
		return
	}
	_, _, _ = procSetForegroundWindow.Call(handle)
}
