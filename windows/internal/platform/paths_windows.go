//go:build windows

package platform

import (
	"os"
	"path/filepath"

	"golang.org/x/sys/windows"
)

// DownloadsDirectory asks Windows for the user's real Downloads known folder,
// so a redirected (OneDrive) Downloads folder is honored.
func DownloadsDirectory() string {
	if path, err := windows.KnownFolderPath(windows.FOLDERID_Downloads, 0); err == nil && path != "" {
		return path
	}
	if home, err := os.UserHomeDir(); err == nil {
		return filepath.Join(home, "Downloads")
	}
	return "."
}
