//go:build darwin && cgo

package platform

/*
#cgo LDFLAGS: -framework CoreGraphics -framework CoreFoundation
#include <ApplicationServices/ApplicationServices.h>

static CGPoint promptShelfCursorPosition(void) {
    CGEventRef event = CGEventCreate(NULL);
    if (!event) return CGPointZero;
    CGPoint point = CGEventGetLocation(event);
    CFRelease(event);
    return point;
}
*/
import "C"

// CursorPosition returns the pointer in macOS screen points, with a top-left origin.
func CursorPosition() (int, int) {
	point := C.promptShelfCursorPosition()
	return int(point.x), int(point.y)
}
