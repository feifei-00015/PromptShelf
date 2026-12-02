//go:build !windows

package platform

// Focus restoration is a Windows behavior; development builds on other systems
// use no-ops.
func ForegroundWindow() uintptr { return 0 }

func RestoreForeground(uintptr) {}
