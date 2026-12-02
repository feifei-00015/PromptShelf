//go:build !windows

package platform

import (
	"os"
	"path/filepath"
)

func DownloadsDirectory() string {
	if home, err := os.UserHomeDir(); err == nil {
		return filepath.Join(home, "Downloads")
	}
	return "."
}
