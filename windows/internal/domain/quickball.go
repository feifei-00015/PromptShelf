package domain

import (
	"encoding/json"
	"strconv"
	"strings"
)

// QuickBallModifiers mirrors the macOS modifier bitmask stored in the database.
// The Windows implementation maps these bits only while reading old data; the
// actual Windows accelerator lives in the local preferences file.
type QuickBallModifiers uint

const (
	ModifierCommand QuickBallModifiers = 1 << 0
	ModifierOption  QuickBallModifiers = 1 << 1
	ModifierControl QuickBallModifiers = 1 << 2
	ModifierShift   QuickBallModifiers = 1 << 3
)

// QuickBallHotkey is the macOS global hotkey. Windows never interprets KeyCode
// as a Windows virtual-key code: it is kept so the macOS app still reads the
// same hotkey after this client edits the slot list.
type QuickBallHotkey struct {
	KeyCode   uint16             `json:"keyCode"`
	Key       string             `json:"key"`
	Modifiers QuickBallModifiers `json:"modifiers"`
}

func DefaultQuickBallHotkey() QuickBallHotkey {
	return QuickBallHotkey{KeyCode: 12, Key: "Q", Modifiers: ModifierControl | ModifierOption}
}

func (h QuickBallHotkey) IsValid() bool {
	return h.Key != "" && h.Modifiers != 0
}

// DisplayString orders modifiers the macOS way: ⌃⌥⇧⌘.
func (h QuickBallHotkey) DisplayString() string {
	var text strings.Builder
	if h.Modifiers&ModifierControl != 0 {
		text.WriteString("⌃")
	}
	if h.Modifiers&ModifierOption != 0 {
		text.WriteString("⌥")
	}
	if h.Modifiers&ModifierShift != 0 {
		text.WriteString("⇧")
	}
	if h.Modifiers&ModifierCommand != 0 {
		text.WriteString("⌘")
	}
	text.WriteString(h.Key)
	return text.String()
}

// QuickBallSettings is stored in the quick_ball table as JSON, the same shape
// the macOS app uses.
type QuickBallSettings struct {
	Enabled bool            `json:"enabled"`
	Hotkey  QuickBallHotkey `json:"hotkey"`
	Slots   []*int64        `json:"slots"`
}

const QuickBallSlotCount = 10

func NewQuickBallSettings() QuickBallSettings {
	return QuickBallSettings{
		Enabled: true,
		Hotkey:  DefaultQuickBallHotkey(),
		Slots:   normalizedSlots(nil),
	}
}

func normalizedSlots(slots []*int64) []*int64 {
	result := make([]*int64, 0, QuickBallSlotCount)
	for i := 0; i < QuickBallSlotCount; i++ {
		if i < len(slots) {
			result = append(result, slots[i])
		} else {
			result = append(result, nil)
		}
	}
	return result
}

// NormalizeSlots pads to ten slots and drops extras, so old data of any length
// can be opened safely.
func (s *QuickBallSettings) NormalizeSlots() {
	s.Slots = normalizedSlots(s.Slots)
}

func (s QuickBallSettings) PromptIDAt(index int) *int64 {
	if index < 0 || index >= len(s.Slots) {
		return nil
	}
	return s.Slots[index]
}

func (s *QuickBallSettings) SetPromptID(promptID *int64, index int) {
	if index < 0 || index >= len(s.Slots) {
		return
	}
	s.Slots[index] = promptID
}

func (s QuickBallSettings) AssignedCount() int {
	count := 0
	for _, slot := range s.Slots {
		if slot != nil {
			count++
		}
	}
	return count
}

func (s *QuickBallSettings) UnmarshalJSON(data []byte) error {
	var raw struct {
		Enabled *bool            `json:"enabled"`
		Hotkey  *QuickBallHotkey `json:"hotkey"`
		Slots   *[]*int64        `json:"slots"`
	}
	if err := json.Unmarshal(data, &raw); err != nil {
		return err
	}
	*s = QuickBallSettings{Enabled: true, Hotkey: DefaultQuickBallHotkey()}
	if raw.Enabled != nil {
		s.Enabled = *raw.Enabled
	}
	if raw.Hotkey != nil {
		s.Hotkey = *raw.Hotkey
	}
	if raw.Slots != nil {
		s.Slots = normalizedSlots(*raw.Slots)
	} else {
		s.Slots = normalizedSlots(nil)
	}
	return nil
}

// DragPayload parses `prompt:12` / `folder:3` payloads shared by the explorer,
// editor, workbench and quick ball.
var DragPayload = dragPayload{}

type dragPayload struct{}

func (dragPayload) PromptID(payload string) *int64 {
	return payloadID(payload, "prompt:")
}

func (dragPayload) FolderID(payload string) *int64 {
	return payloadID(payload, "folder:")
}

func payloadID(payload, prefix string) *int64 {
	if !strings.HasPrefix(payload, prefix) {
		return nil
	}
	value, err := strconv.ParseInt(strings.TrimPrefix(payload, prefix), 10, 64)
	if err != nil {
		return nil
	}
	return &value
}
