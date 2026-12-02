//go:build !windows

package platform

import (
	"os/exec"
	"runtime"
)

// RevealDirectory opens the folder in the platform file manager. It only
// exists so the Windows client can be developed and smoke-tested on macOS;
// production builds use reveal_windows.go.
func RevealDirectory(path string) error {
	opener := "xdg-open"
	if runtime.GOOS == "darwin" {
		opener = "open"
	}
	return exec.Command(opener, path).Start()
}
