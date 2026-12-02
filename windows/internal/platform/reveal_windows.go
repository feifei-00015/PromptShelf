//go:build windows

package platform

import "os/exec"

// RevealDirectory opens the folder in File Explorer. Start (not Run) is
// intentional: explorer.exe often reports a non-zero exit code even when it
// successfully opens the window, and waiting would block the UI thread.
func RevealDirectory(path string) error {
	return exec.Command("explorer.exe", path).Start()
}
