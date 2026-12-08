//go:build darwin

package platform

import (
	"os"
	"os/exec"
	"strings"
)

// SystemLanguage reads the macOS preferred language, which may differ from LANG.
func SystemLanguage() string {
	if output, err := exec.Command("defaults", "read", "-g", "AppleLanguages").Output(); err == nil {
		for _, line := range strings.Split(string(output), "\n") {
			language := strings.Trim(line, " \t,()\"'")
			if language != "" {
				return supportedLanguage(language)
			}
		}
	}
	value := os.Getenv("LC_ALL")
	if value == "" {
		value = os.Getenv("LANG")
	}
	return supportedLanguage(value)
}

func supportedLanguage(value string) string {
	switch {
	case strings.HasPrefix(strings.ToLower(value), "zh"):
		return "zh-Hans"
	case strings.HasPrefix(strings.ToLower(value), "ja"):
		return "ja"
	case strings.HasPrefix(strings.ToLower(value), "ko"):
		return "ko"
	default:
		return "en"
	}
}
