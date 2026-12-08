//go:build !windows && !darwin

package platform

// Other platforms fall back to the primary screen origin.
func CursorPosition() (int, int) { return 0, 0 }
