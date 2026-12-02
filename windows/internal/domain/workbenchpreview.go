package domain

import (
	"fmt"
	"strings"
)

type WorkbenchPreviewSegment struct {
	ID    string `json:"id"`
	Name  string `json:"name"`
	Color string `json:"color"`
	// Range is the segment's range in the preview text, in UTF-16 units.
	Range Range `json:"range"`
}

type WorkbenchPreviewPlaceholder struct {
	ID string `json:"id"`
	// Name is the original placeholder name; edits are keyed by it so equal
	// names are merged across cards.
	Name       string `json:"name"`
	Color      string `json:"color"`
	Range      Range  `json:"range"`
	ModuleID   string `json:"moduleID"`
	Occurrence int    `json:"occurrence"`
}

type WorkbenchPreview struct {
	// Text has suffixes stripped and replacement edits applied.
	Text         string                        `json:"text"`
	Segments     []WorkbenchPreviewSegment     `json:"segments"`
	Placeholders []WorkbenchPreviewPlaceholder `json:"placeholders"`
	Styles       []PlaceholderStyle            `json:"styles"`
}

type renderedModule struct {
	text         string
	placeholders []renderedPlaceholder
}

type renderedPlaceholder struct {
	name  string
	rng   Range
	color string
}

// Preview builds the generated output: cards joined by a blank line,
// `（cN）` suffixes stripped, edits applied inside the brackets only.
func (s WorkbenchState) Preview(palette []string, edits map[string]string) WorkbenchPreview {
	text := ""
	segments := []WorkbenchPreviewSegment{}
	placeholders := []WorkbenchPreviewPlaceholder{}
	styles := []PlaceholderStyle{}
	occurrence := 0

	for _, card := range s.Cards {
		if card.Body == "" {
			continue
		}
		if text != "" {
			text += "\n\n"
		}
		moduleStart := UTF16Len(text)
		rendered := renderWorkbenchCard(card, palette, edits)
		text += rendered.text
		segments = append(segments, WorkbenchPreviewSegment{
			ID:    card.ID,
			Name:  card.Name,
			Color: card.Color,
			Range: Range{Location: moduleStart, Length: UTF16Len(rendered.text)},
		})
		for _, item := range rendered.placeholders {
			occurrence++
			rng := Range{Location: moduleStart + item.rng.Location, Length: item.rng.Length}
			placeholders = append(placeholders, WorkbenchPreviewPlaceholder{
				ID:         fmt.Sprintf("%s-%d-%s", card.ID, rng.Location, item.name),
				Name:       item.name,
				Color:      item.color,
				Range:      rng,
				ModuleID:   card.ID,
				Occurrence: occurrence,
			})
			styles = append(styles, PlaceholderStyle{
				Location: rng.Location,
				Length:   rng.Length,
				Color:    item.color,
			})
		}
	}

	return WorkbenchPreview{
		Text:         text,
		Segments:     segments,
		Placeholders: placeholders,
		Styles:       styles,
	}
}

func renderWorkbenchCard(card WorkbenchModule, palette []string, edits map[string]string) renderedModule {
	tokens := PlaceholderSyntax.Tokens(card.Body)
	result := ""
	placeholders := []renderedPlaceholder{}
	cursorByte := 0

	for _, token := range tokens {
		startByte := UTF16ToByte(card.Body, token.Range.Location)
		if startByte < cursorByte {
			continue
		}
		result += card.Body[cursorByte:startByte]

		var original string
		if token.SuffixRange != nil {
			innerLength := token.SuffixRange.Location - token.Range.Location - 1
			original = UTF16Slice(card.Body, token.Range.Location+1, innerLength)
		} else {
			original = UTF16Slice(card.Body, token.Range.Location+1, token.Range.Length-2)
		}
		original = strings.TrimSpace(original)
		replacement := original
		if edit, ok := edits[original]; ok && edit != "" {
			replacement = edit
		}
		tokenText := "【" + replacement + "】"
		start := UTF16Len(result)
		result += tokenText
		color := resolvedPlaceholderColor(token, card.Styles, palette)
		placeholders = append(placeholders, renderedPlaceholder{
			name:  original,
			rng:   Range{Location: start, Length: UTF16Len(tokenText)},
			color: color,
		})
		cursorByte = UTF16ToByte(card.Body, token.Range.Location+token.Range.Length)
	}

	result += card.Body[cursorByte:]
	return renderedModule{text: result, placeholders: placeholders}
}

func resolvedPlaceholderColor(token PlaceholderToken, styles []PlaceholderStyle, palette []string) string {
	var stored *string
	for i := range styles {
		style := styles[i]
		if style.Location <= token.Range.Location && token.Range.Location < style.Location+style.Length {
			stored = &style.Color
			break
		}
	}
	return PlaceholderColor.Resolve(token.ColorIndex, stored, palette)
}
