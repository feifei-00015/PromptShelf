package app

import (
	"encoding/json"
	"os"
	"path/filepath"

	"promptshelf/internal/domain"
	"promptshelf/internal/platform"
)

// LayoutPreferences are the panel sizes the user dragged. They are device
// local, like language, theme and the Windows hotkey; none of them go into the
// prompt database.
type LayoutPreferences struct {
	SidebarWidth           float64 `json:"sidebarWidth"`
	HistoryWidth           float64 `json:"historyWidth"`
	WorkbenchPanelWidth    float64 `json:"workbenchPanelWidth"`
	TagPanelHeight         float64 `json:"tagPanelHeight"`
	FunctionPanelCollapsed bool    `json:"functionPanelCollapsed"`
}

// Preferences are the Windows client's local preferences. They live in
// %LOCALAPPDATA%\PromptShelf\preferences.json, separate from the SQLite data.
type Preferences struct {
	Language           string   `json:"language"`
	Theme              string   `json:"theme"`
	AccentHex          string   `json:"accentHex"`
	PlaceholderPalette []string `json:"placeholderPalette"`
	StorageFolder      string   `json:"storageFolder"`
	// WindowsHotkey is a Wails accelerator such as "Ctrl+Alt+Q". It is never
	// written into quick_ball.data; the macOS hotkey fields there stay intact.
	WindowsHotkey        string            `json:"windowsHotkey"`
	Layout               LayoutPreferences `json:"layout"`
	PreferredWindowPages []string          `json:"preferredWindowPages"`
	PendingStorageSource string            `json:"pendingStorageSource"`
}

const defaultAccentHex = "#E8A23A"

func defaultPreferences() Preferences {
	return Preferences{
		Language:           platform.SystemLanguage(),
		Theme:              "system",
		AccentHex:          defaultAccentHex,
		PlaceholderPalette: append([]string(nil), domain.PlaceholderPaletteDefaults...),
		WindowsHotkey:      "Ctrl+Alt+Q",
		Layout: LayoutPreferences{
			SidebarWidth: 240, HistoryWidth: 320, WorkbenchPanelWidth: 320,
			TagPanelHeight: 150, FunctionPanelCollapsed: false,
		},
		PreferredWindowPages: []string{},
	}
}

// AppDataDir is %LOCALAPPDATA%\PromptShelf on Windows. The fallback keeps the
// service testable on other operating systems.
func AppDataDir() string {
	if local := os.Getenv("LOCALAPPDATA"); local != "" {
		return filepath.Join(local, "PromptShelf")
	}
	if dir, err := os.UserConfigDir(); err == nil {
		return filepath.Join(dir, "PromptShelf")
	}
	return filepath.Join(".", "PromptShelf")
}

func defaultStorageDirectory() string { return AppDataDir() }

func DefaultDatabasePath() string { return filepath.Join(defaultStorageDirectory(), "prompts.sqlite") }

func preferencesPath() string { return filepath.Join(AppDataDir(), "preferences.json") }

func loadPreferences() Preferences {
	prefs := defaultPreferences()
	data, err := os.ReadFile(preferencesPath())
	if err != nil {
		return prefs
	}
	var stored Preferences
	if err := json.Unmarshal(data, &stored); err != nil {
		return prefs
	}
	if stored.Language != "" {
		prefs.Language = stored.Language
	}
	if stored.Theme != "" {
		prefs.Theme = stored.Theme
	}
	if normalized := NormalizeHex(stored.AccentHex); normalized != "" {
		prefs.AccentHex = normalized
	}
	if len(stored.PlaceholderPalette) > 0 {
		prefs.PlaceholderPalette = normalizePalette(stored.PlaceholderPalette)
	}
	if stored.StorageFolder != "" {
		prefs.StorageFolder = stored.StorageFolder
	}
	if stored.WindowsHotkey != "" {
		prefs.WindowsHotkey = stored.WindowsHotkey
	}
	if stored.Layout.SidebarWidth > 0 {
		prefs.Layout = stored.Layout
	}
	if stored.PreferredWindowPages != nil {
		prefs.PreferredWindowPages = stored.PreferredWindowPages
	}
	prefs.PendingStorageSource = stored.PendingStorageSource
	return prefs
}

func savePreferences(prefs Preferences) error {
	dir := AppDataDir()
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	data, err := json.MarshalIndent(prefs, "", "  ")
	if err != nil {
		return err
	}
	temporary := preferencesPath() + ".tmp-" + domain.NewUUID()
	if err := os.WriteFile(temporary, data, 0o644); err != nil {
		return err
	}
	if err := os.Rename(temporary, preferencesPath()); err != nil {
		_ = os.Remove(temporary)
		return err
	}
	return nil
}

func normalizePalette(values []string) []string {
	out := []string{}
	for _, value := range values {
		normalized := NormalizeHex(value)
		if normalized == "" {
			continue
		}
		out = append(out, normalized)
		if len(out) >= domain.PlaceholderPaletteMaximum {
			break
		}
	}
	if len(out) == 0 {
		return append([]string(nil), domain.PlaceholderPaletteDefaults...)
	}
	return out
}

// NormalizeHex accepts "e8a23a" or "#E8A23A" and returns the canonical
// uppercase form, or "" when the value is not a six-digit hex colour.
func NormalizeHex(value string) string {
	if value == "" {
		return ""
	}
	if value[0] == '#' {
		value = value[1:]
	}
	if len(value) != 6 {
		return ""
	}
	digits := make([]byte, 6)
	for index, char := range value {
		switch {
		case char >= '0' && char <= '9':
			digits[index] = byte(char)
		case char >= 'a' && char <= 'f':
			digits[index] = byte(char - 'a' + 'A')
		case char >= 'A' && char <= 'F':
			digits[index] = byte(char)
		default:
			return ""
		}
	}
	return "#" + string(digits)
}
