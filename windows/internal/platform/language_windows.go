//go:build windows

package platform

import "golang.org/x/sys/windows"

var procGetUserDefaultUILanguage = windows.NewLazySystemDLL("kernel32.dll").NewProc("GetUserDefaultUILanguage")

// SystemLanguage returns the interface language the Windows user chose. Only
// the four languages the app ships are mapped; everything else falls back to
// English, and the app's default for an unknown Chinese variant is Simplified
// Chinese.
func SystemLanguage() string {
	result, _, _ := procGetUserDefaultUILanguage.Call()
	if result == 0 {
		return "en"
	}
	primary := uint16(result) & 0x3FF
	switch primary {
	case 0x04: // Chinese
		return "zh-Hans"
	case 0x11: // Japanese
		return "ja"
	case 0x12: // Korean
		return "ko"
	default:
		return "en"
	}
}
