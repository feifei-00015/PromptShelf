//go:build !windows

package platform

import (
	"os"
	"strings"
)

// SystemLanguage uses the POSIX locale environment on non-Windows hosts. This
// is only used for development builds and tests.
func SystemLanguage() string {
	value := os.Getenv("LC_ALL")
	if value == "" {
		value = os.Getenv("LANG")
	}
	value = strings.ToLower(value)
	switch {
	case strings.HasPrefix(value, "zh"):
		return "zh-Hans"
	case strings.HasPrefix(value, "ja"):
		return "ja"
	case strings.HasPrefix(value, "ko"):
		return "ko"
	default:
		return "en"
	}
}
