//go:build darwin && !cgo

package platform

// The experimental CGO-free build cannot query CoreGraphics here.
func CursorPosition() (int, int) { return 0, 0 }
