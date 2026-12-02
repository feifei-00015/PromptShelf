package domain

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"sort"
)

// WorkbenchModule is one card in the workbench. Its content is always a copy of
// a prompt: editing a card never writes back to the source prompt.
type WorkbenchModule struct {
	ID        string             `json:"id"`
	Name      string             `json:"name"`
	Color     string             `json:"color"`
	Body      string             `json:"body"`
	Styles    []PlaceholderStyle `json:"styles"`
	SourceID  *int64             `json:"sourceID"`
	Collapsed bool               `json:"collapsed"`
	GroupID   *string            `json:"groupID"`
}

// WorkbenchColors is the palette cycled through when cards are created.
var WorkbenchColors = []string{"#5DADE2", "#66BB88", "#BF85D5", "#E8A23A", "#E87686"}

func NewWorkbenchModule() WorkbenchModule {
	return WorkbenchModule{ID: NewUUID(), Name: "空模块", Color: "#5DADE2", Styles: []PlaceholderStyle{}}
}

// UnmarshalJSON keeps old cards readable. The macOS data has grown fields over
// time; missing fields fall back to the same defaults as the Swift decoder.
func (m *WorkbenchModule) UnmarshalJSON(data []byte) error {
	var raw struct {
		ID        *string             `json:"id"`
		Name      *string             `json:"name"`
		Color     *string             `json:"color"`
		Body      *string             `json:"body"`
		Styles    *[]PlaceholderStyle `json:"styles"`
		SourceID  *int64              `json:"sourceID"`
		Collapsed *bool               `json:"collapsed"`
		GroupID   *string             `json:"groupID"`
	}
	if err := json.Unmarshal(data, &raw); err != nil {
		return err
	}
	*m = WorkbenchModule{
		ID:        NewUUID(),
		Name:      "空模块",
		Color:     "#5DADE2",
		Styles:    []PlaceholderStyle{},
		Collapsed: false,
	}
	if raw.ID != nil && *raw.ID != "" {
		m.ID = *raw.ID
	}
	if raw.Name != nil {
		m.Name = *raw.Name
	}
	if raw.Color != nil {
		m.Color = *raw.Color
	}
	if raw.Body != nil {
		m.Body = *raw.Body
	}
	if raw.Styles != nil {
		m.Styles = *raw.Styles
	}
	if m.Styles == nil {
		m.Styles = []PlaceholderStyle{}
	}
	m.SourceID = raw.SourceID
	if raw.Collapsed != nil {
		m.Collapsed = *raw.Collapsed
	}
	if raw.GroupID != nil && *raw.GroupID != "" {
		m.GroupID = raw.GroupID
	}
	return nil
}

// WorkbenchState is the whole workbench. Cards are a flat array in visual
// order; cards of one group share GroupID and must stay contiguous.
type WorkbenchState struct {
	Cards []WorkbenchModule `json:"cards"`
}

func NewWorkbenchState() WorkbenchState {
	return WorkbenchState{Cards: []WorkbenchModule{}}
}

type legacyWorkbenchEntry struct {
	Grouped *bool             `json:"grouped"`
	Modules []WorkbenchModule `json:"modules"`
}

func (s *WorkbenchState) UnmarshalJSON(data []byte) error {
	var raw struct {
		Cards   *[]WorkbenchModule      `json:"cards"`
		Entries *[]legacyWorkbenchEntry `json:"entries"`
	}
	if err := json.Unmarshal(data, &raw); err != nil {
		return err
	}
	switch {
	case raw.Cards != nil:
		s.Cards = *raw.Cards
	case raw.Entries != nil:
		migrated := make([]WorkbenchModule, 0)
		for _, entry := range *raw.Entries {
			var groupID *string
			if entry.Grouped != nil && *entry.Grouped && len(entry.Modules) > 1 {
				id := NewUUID()
				groupID = &id
			}
			for _, module := range entry.Modules {
				module.GroupID = groupID
				migrated = append(migrated, module)
			}
		}
		s.Cards = migrated
	default:
		s.Cards = []WorkbenchModule{}
	}
	if s.Cards == nil {
		s.Cards = []WorkbenchModule{}
	}
	s.Normalize()
	return nil
}

func (s WorkbenchState) MarshalJSON() ([]byte, error) {
	type alias WorkbenchState
	if s.Cards == nil {
		s.Cards = []WorkbenchModule{}
	}
	return json.Marshal(alias(s))
}

func (s WorkbenchState) IndexOf(id string) int {
	for i, card := range s.Cards {
		if card.ID == id {
			return i
		}
	}
	return -1
}

func (s WorkbenchState) Card(id string) (WorkbenchModule, bool) {
	index := s.IndexOf(id)
	if index < 0 {
		return WorkbenchModule{}, false
	}
	return s.Cards[index], true
}

func (s WorkbenchState) GroupIDs() []string {
	seen := map[string]bool{}
	out := []string{}
	for _, card := range s.Cards {
		if card.GroupID == nil || seen[*card.GroupID] {
			continue
		}
		seen[*card.GroupID] = true
		out = append(out, *card.GroupID)
	}
	return out
}

func (s WorkbenchState) Members(groupID string) []WorkbenchModule {
	out := []WorkbenchModule{}
	for _, card := range s.Cards {
		if card.GroupID != nil && *card.GroupID == groupID {
			out = append(out, card)
		}
	}
	return out
}

// Add appends an empty card and returns its id.
func (s *WorkbenchState) Add(defaultName string) string {
	if defaultName == "" {
		defaultName = "空模块"
	}
	module := WorkbenchModule{
		ID:     NewUUID(),
		Name:   defaultName,
		Color:  WorkbenchColors[len(s.Cards)%len(WorkbenchColors)],
		Styles: []PlaceholderStyle{},
	}
	s.Cards = append(s.Cards, module)
	return module.ID
}

// AddFromPrompt copies a prompt into a new card. A nil index appends.
func (s *WorkbenchState) AddFromPrompt(prompt Prompt, index *int) string {
	module := WorkbenchModule{
		ID:       NewUUID(),
		Name:     prompt.Title,
		Color:    WorkbenchColors[len(s.Cards)%len(WorkbenchColors)],
		Body:     prompt.Body,
		Styles:   append([]PlaceholderStyle(nil), prompt.PlaceholderStyles...),
		SourceID: &prompt.ID,
	}
	if module.Styles == nil {
		module.Styles = []PlaceholderStyle{}
	}
	if index == nil {
		s.Insert(module, len(s.Cards))
	} else {
		s.Insert(module, *index)
	}
	return module.ID
}

// Fill turns an empty card into a prompt copy. Cards with content are refused.
func (s *WorkbenchState) Fill(id string, prompt Prompt) bool {
	index := s.IndexOf(id)
	if index < 0 {
		return false
	}
	if s.Cards[index].Body != "" || s.Cards[index].SourceID != nil {
		return false
	}
	s.Cards[index].Name = prompt.Title
	s.Cards[index].Body = prompt.Body
	s.Cards[index].Styles = append([]PlaceholderStyle(nil), prompt.PlaceholderStyles...)
	s.Cards[index].SourceID = &prompt.ID
	return true
}

func (s *WorkbenchState) Edit(id, body string, styles []PlaceholderStyle) {
	index := s.IndexOf(id)
	if index < 0 {
		return
	}
	s.Cards[index].Body = body
	if styles == nil {
		styles = []PlaceholderStyle{}
	}
	s.Cards[index].Styles = append([]PlaceholderStyle(nil), styles...)
}

func (s *WorkbenchState) Duplicate(id, suffix string) (string, bool) {
	index := s.IndexOf(id)
	if index < 0 {
		return "", false
	}
	if suffix == "" {
		suffix = " 副本"
	}
	copyCard := s.Cards[index]
	copyCard.ID = NewUUID()
	copyCard.Name += suffix
	copyCard.Collapsed = false
	s.Insert(copyCard, index+1)
	return copyCard.ID, true
}

func (s *WorkbenchState) ToggleCollapse(id string) {
	index := s.IndexOf(id)
	if index < 0 {
		return
	}
	s.Cards[index].Collapsed = !s.Cards[index].Collapsed
}

func (s *WorkbenchState) SetCollapsed(collapsed bool) {
	for i := range s.Cards {
		s.Cards[i].Collapsed = collapsed
	}
}

func (s *WorkbenchState) Delete(id string) {
	cards := s.Cards[:0]
	for _, card := range s.Cards {
		if card.ID != id {
			cards = append(cards, card)
		}
	}
	s.Cards = cards
	s.Normalize()
}

func (s *WorkbenchState) DeleteGroup(groupID string) {
	cards := s.Cards[:0]
	for _, card := range s.Cards {
		if card.GroupID == nil || *card.GroupID != groupID {
			cards = append(cards, card)
		}
	}
	s.Cards = cards
	s.Normalize()
}

func (s *WorkbenchState) Ungroup(groupID string) {
	for i := range s.Cards {
		if s.Cards[i].GroupID != nil && *s.Cards[i].GroupID == groupID {
			s.Cards[i].GroupID = nil
		}
	}
	s.Normalize()
}

func (s *WorkbenchState) UngroupCard(id string) {
	index := s.IndexOf(id)
	if index < 0 {
		return
	}
	s.Cards[index].GroupID = nil
	s.Normalize()
}

// GroupCards puts the selected cards into one new group, anchored at the first
// selected card's visual position.
func (s *WorkbenchState) GroupCards(ids []string) (string, bool) {
	selected := map[string]bool{}
	for _, id := range ids {
		selected[id] = true
	}
	ordered := make([]WorkbenchModule, 0)
	for _, card := range s.Cards {
		if selected[card.ID] {
			ordered = append(ordered, card)
		}
	}
	if len(ordered) < 2 {
		return "", false
	}
	anchor := ordered[0]
	groupID := NewUUID()
	result := make([]WorkbenchModule, 0, len(s.Cards))
	placed := false
	for _, card := range s.Cards {
		if selected[card.ID] {
			if !placed && card.ID == anchor.ID {
				for _, member := range ordered {
					gid := groupID
					member.GroupID = &gid
					result = append(result, member)
				}
				placed = true
			}
			continue
		}
		result = append(result, card)
	}
	s.Cards = result
	s.Normalize()
	return groupID, true
}

// Group joins one card into the group of another card, creating a two-card
// group when the target is not grouped.
func (s *WorkbenchState) Group(id, targetID string, after bool) bool {
	if id == targetID {
		return false
	}
	sourceIndex := s.IndexOf(id)
	if sourceIndex < 0 || s.IndexOf(targetID) < 0 {
		return false
	}
	moving := s.Cards[sourceIndex]
	s.Cards = append(s.Cards[:sourceIndex], s.Cards[sourceIndex+1:]...)
	targetIndex := s.IndexOf(targetID)
	if targetIndex < 0 {
		insertAt := sourceIndex
		if insertAt > len(s.Cards) {
			insertAt = len(s.Cards)
		}
		s.Cards = append(s.Cards, WorkbenchModule{})
		copy(s.Cards[insertAt+1:], s.Cards[insertAt:])
		s.Cards[insertAt] = moving
		return false
	}
	var groupID string
	if s.Cards[targetIndex].GroupID != nil {
		groupID = *s.Cards[targetIndex].GroupID
	} else {
		groupID = NewUUID()
		s.Cards[targetIndex].GroupID = &groupID
	}
	moving.GroupID = &groupID
	insertIndex := targetIndex
	if after {
		insertIndex++
	}
	if insertIndex > len(s.Cards) {
		insertIndex = len(s.Cards)
	}
	s.Cards = append(s.Cards, WorkbenchModule{})
	copy(s.Cards[insertIndex+1:], s.Cards[insertIndex:])
	s.Cards[insertIndex] = moving
	s.Normalize()
	return true
}

// Move reorders one card before/after another. Dropping between two cards of a
// group joins that group; leavingGroup forces the card out.
func (s *WorkbenchState) Move(id, targetID string, after, leavingGroup bool) bool {
	if id == targetID {
		return false
	}
	sourceIndex := s.IndexOf(id)
	if sourceIndex < 0 || s.IndexOf(targetID) < 0 {
		return false
	}
	moving := s.Cards[sourceIndex]
	s.Cards = append(s.Cards[:sourceIndex], s.Cards[sourceIndex+1:]...)
	targetIndex := s.IndexOf(targetID)
	if targetIndex < 0 {
		insertAt := sourceIndex
		if insertAt > len(s.Cards) {
			insertAt = len(s.Cards)
		}
		s.Cards = append(s.Cards, WorkbenchModule{})
		copy(s.Cards[insertAt+1:], s.Cards[insertAt:])
		s.Cards[insertAt] = moving
		return false
	}
	insertIndex := targetIndex
	if after {
		insertIndex++
	}
	var prevGroup *string
	if insertIndex > 0 && insertIndex-1 < len(s.Cards) {
		prevGroup = s.Cards[insertIndex-1].GroupID
	}
	var nextGroup *string
	if insertIndex < len(s.Cards) {
		nextGroup = s.Cards[insertIndex].GroupID
	}
	switch {
	case prevGroup != nil && nextGroup != nil && *prevGroup == *nextGroup:
		moving.GroupID = prevGroup
	case leavingGroup:
		moving.GroupID = nil
	case moving.GroupID != nil && ((prevGroup != nil && *moving.GroupID == *prevGroup) ||
		(nextGroup != nil && *moving.GroupID == *nextGroup)):
		// Moving within the card's own group: keep it.
	default:
		moving.GroupID = nil
	}
	if insertIndex > len(s.Cards) {
		insertIndex = len(s.Cards)
	}
	s.Cards = append(s.Cards, WorkbenchModule{})
	copy(s.Cards[insertIndex+1:], s.Cards[insertIndex:])
	s.Cards[insertIndex] = moving
	s.Normalize()
	return true
}

// MoveGroup moves a whole group as one large card.
func (s *WorkbenchState) MoveGroup(groupID, targetID string, after bool) bool {
	members := make([]WorkbenchModule, 0)
	for _, card := range s.Cards {
		if card.GroupID != nil && *card.GroupID == groupID {
			members = append(members, card)
		}
	}
	if len(members) == 0 {
		return false
	}
	var target *WorkbenchModule
	for i := range s.Cards {
		if s.Cards[i].ID == targetID {
			target = &s.Cards[i]
			break
		}
	}
	if target == nil || (target.GroupID != nil && *target.GroupID == groupID) {
		return false
	}
	remaining := make([]WorkbenchModule, 0, len(s.Cards))
	for _, card := range s.Cards {
		if card.GroupID != nil && *card.GroupID == groupID {
			continue
		}
		remaining = append(remaining, card)
	}
	anchorID := targetID
	if target.GroupID != nil {
		var first, last *WorkbenchModule
		for i := range remaining {
			if remaining[i].GroupID != nil && *remaining[i].GroupID == *target.GroupID {
				if first == nil {
					first = &remaining[i]
				}
				last = &remaining[i]
			}
		}
		if first == nil || last == nil {
			return false
		}
		if after {
			anchorID = last.ID
		} else {
			anchorID = first.ID
		}
	}
	anchorIndex := -1
	for i := range remaining {
		if remaining[i].ID == anchorID {
			anchorIndex = i
			break
		}
	}
	if anchorIndex < 0 {
		return false
	}
	insertion := anchorIndex
	if after {
		insertion++
	}
	if insertion > len(remaining) {
		insertion = len(remaining)
	}
	rebuilt := make([]WorkbenchModule, 0, len(s.Cards))
	rebuilt = append(rebuilt, remaining[:insertion]...)
	rebuilt = append(rebuilt, members...)
	rebuilt = append(rebuilt, remaining[insertion:]...)
	s.Cards = rebuilt
	s.Normalize()
	return true
}

// Insert puts a card at a position; dropping inside a group joins that group.
func (s *WorkbenchState) Insert(module WorkbenchModule, index int) {
	if module.Styles == nil {
		module.Styles = []PlaceholderStyle{}
	}
	position := index
	if position < 0 {
		position = 0
	}
	if position > len(s.Cards) {
		position = len(s.Cards)
	}
	var prevGroup, nextGroup *string
	if position > 0 {
		prevGroup = s.Cards[position-1].GroupID
	}
	if position < len(s.Cards) {
		nextGroup = s.Cards[position].GroupID
	}
	if prevGroup != nil && nextGroup != nil && *prevGroup == *nextGroup {
		module.GroupID = prevGroup
	} else {
		module.GroupID = nil
	}
	s.Cards = append(s.Cards, WorkbenchModule{})
	copy(s.Cards[position+1:], s.Cards[position:])
	s.Cards[position] = module
	s.Normalize()
}

// Combined concatenates the non-empty card bodies with a blank line between
// them and shifts placeholder styles by UTF-16 offsets.
func (s WorkbenchState) Combined() (string, []PlaceholderStyle) {
	result := ""
	styles := []PlaceholderStyle{}
	for _, module := range s.Cards {
		if module.Body == "" {
			continue
		}
		if result != "" {
			result += "\n\n"
		}
		offset := UTF16Len(result)
		result += module.Body
		for _, style := range module.Styles {
			styles = append(styles, PlaceholderStyle{
				Location: style.Location + offset,
				Length:   style.Length,
				Color:    style.Color,
			})
		}
	}
	return result, styles
}

// Normalize removes one-card groups and re-compacts non-contiguous groups.
func (s *WorkbenchState) Normalize() {
	changed := true
	for changed {
		changed = false

		counts := map[string]int{}
		for _, card := range s.Cards {
			if card.GroupID != nil {
				counts[*card.GroupID]++
			}
		}
		for i := range s.Cards {
			if s.Cards[i].GroupID != nil && counts[*s.Cards[i].GroupID] < 2 {
				s.Cards[i].GroupID = nil
				changed = true
			}
		}

		members := map[string][]WorkbenchModule{}
		order := []string{}
		for _, card := range s.Cards {
			if card.GroupID == nil {
				continue
			}
			groupID := *card.GroupID
			if _, exists := members[groupID]; !exists {
				order = append(order, groupID)
			}
			members[groupID] = append(members[groupID], card)
		}
		compacted := false
		for _, groupID := range order {
			list := members[groupID]
			if len(list) <= 1 {
				continue
			}
			positions := []int{}
			for i, card := range s.Cards {
				if card.GroupID != nil && *card.GroupID == groupID {
					positions = append(positions, i)
				}
			}
			if len(positions) < 2 {
				continue
			}
			first, last := positions[0], positions[len(positions)-1]
			if last-first+1 == len(positions) {
				continue
			}
			rebuilt := make([]WorkbenchModule, 0, len(s.Cards))
			placed := map[string]bool{}
			for _, card := range s.Cards {
				if card.GroupID == nil {
					rebuilt = append(rebuilt, card)
					continue
				}
				cardGroup := *card.GroupID
				if placed[cardGroup] {
					continue
				}
				placed[cardGroup] = true
				if groupMembers, ok := members[cardGroup]; ok {
					rebuilt = append(rebuilt, groupMembers...)
				} else {
					rebuilt = append(rebuilt, card)
				}
			}
			s.Cards = rebuilt
			compacted = true
			break
		}
		if compacted {
			changed = true
		}
	}
}

// NewUUID returns an uppercase RFC 4122 version 4 UUID, matching Swift's
// UUID().uuidString shape so macOS can read workbench JSON written here.
func NewUUID() string {
	var bytes [16]byte
	if _, err := rand.Read(bytes[:]); err != nil {
		// crypto/rand failing is unrecoverable for card identity; fall back to a
		// deterministic value rather than panicking mid-edit.
		copy(bytes[:], []byte("promptshelf-uuid"))
	}
	bytes[6] = (bytes[6] & 0x0f) | 0x40
	bytes[8] = (bytes[8] & 0x3f) | 0x80
	encoded := hex.EncodeToString(bytes[:])
	return toUpper(encoded[0:8]) + "-" + toUpper(encoded[8:12]) + "-" +
		toUpper(encoded[12:16]) + "-" + toUpper(encoded[16:20]) + "-" +
		toUpper(encoded[20:32])
}

func toUpper(value string) string {
	out := []byte(value)
	for i, c := range out {
		if c >= 'a' && c <= 'f' {
			out[i] = c - 'a' + 'A'
		}
	}
	return string(out)
}

// SortedGroupIDs is used by tests and the UI for stable ordering.
func (s WorkbenchState) SortedGroupIDs() []string {
	ids := s.GroupIDs()
	sort.Strings(ids)
	return ids
}
