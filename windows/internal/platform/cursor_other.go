//go:build !windows

package platform

// CursorPosition is only meaningful on Windows. Other platforms fall back to
// the primary screen origin so development builds still compile and run.
func CursorPosition() (int, int) { return 0, 0 }
