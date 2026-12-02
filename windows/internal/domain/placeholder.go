package domain

import (
	"regexp"
	"strconv"
	"strings"
)

// PlaceholderToken is one `【名称】`, `【名称（cN）】` or `【名称（c）】`.
type PlaceholderToken struct {
	// Range covers the whole `【…】` in UTF-16 units.
	Range Range `json:"range"`
	// SuffixRange covers `（cN）` / `（c）`; nil when there is no colour suffix.
	SuffixRange *Range `json:"suffixRange"`
	// ColorIndex is the 1-based palette index; nil for `（c）` or no suffix.
	ColorIndex *int `json:"colorIndex"`
	// IsBlock is true when the placeholder content spans lines; the UI renders
	// those as a code block.
	IsBlock bool `json:"isBlock"`
}

const placeholderWhitespace = `[\s\p{Zs}]`

var (
	tokenPattern  = regexp.MustCompile(`【[^】]+】`)
	suffixPattern = regexp.MustCompile(`(?i)[（(]` + placeholderWhitespace + `*c` +
		placeholderWhitespace + `*(\d{1,2})?` + placeholderWhitespace + `*[）)]` +
		placeholderWhitespace + `*$`)
)

// PlaceholderSyntax is the single source of truth for the `【…】` syntax. The
// raw database string is never rewritten in the display layer.
var PlaceholderSyntax = placeholderSyntax{}

type placeholderSyntax struct{}

// Tokens returns every placeholder in order, with UTF-16 ranges.
func (placeholderSyntax) Tokens(text string) []PlaceholderToken {
	matches := tokenPattern.FindAllStringIndex(text, -1)
	if len(matches) == 0 {
		return nil
	}
	out := make([]PlaceholderToken, 0, len(matches))
	for _, match := range matches {
		innerStart := match[0] + len("【")
		innerEnd := match[1] - len("】")
		if innerEnd <= innerStart {
			continue
		}
		inner := text[innerStart:innerEnd]
		innerLocation := ByteToUTF16(text, innerStart)

		var suffixRange *Range
		var colorIndex *int
		if loc := suffixPattern.FindStringSubmatchIndex(inner); loc != nil {
			start := innerLocation + ByteToUTF16(inner, loc[0])
			length := UTF16Len(inner[loc[0]:loc[1]])
			suffixRange = &Range{Location: start, Length: length}
			if len(loc) >= 4 && loc[2] >= 0 {
				value, err := strconv.Atoi(inner[loc[2]:loc[3]])
				if err == nil {
					colorIndex = &value
				}
			}
		}
		out = append(out, PlaceholderToken{
			Range: Range{
				Location: ByteToUTF16(text, match[0]),
				Length:   UTF16Len(text[match[0]:match[1]]),
			},
			SuffixRange: suffixRange,
			ColorIndex:  colorIndex,
			IsBlock:     strings.ContainsAny(inner, "\n\r\u2028\u2029"),
		})
	}
	return out
}

// PlainText is the finished form used for copy: brackets and the `（cN）`
// suffix are removed, only the content stays. The editor and previews keep the
// bracketed form.
func (placeholderSyntax) PlainText(text string) string {
	matches := tokenPattern.FindAllStringIndex(text, -1)
	if len(matches) == 0 {
		return text
	}
	var builder strings.Builder
	builder.Grow(len(text))
	cursor := 0
	for _, match := range matches {
		if match[0] < cursor {
			continue
		}
		innerStart := match[0] + len("【")
		innerEnd := match[1] - len("】")
		if innerEnd < innerStart {
			continue
		}
		inner := text[innerStart:innerEnd]
		if loc := suffixPattern.FindStringSubmatchIndex(inner); loc != nil {
			inner = inner[:loc[0]]
		}
		builder.WriteString(text[cursor:match[0]])
		builder.WriteString(inner)
		cursor = match[1]
	}
	builder.WriteString(text[cursor:])
	return builder.String()
}

// PlaceholderColor resolves the colour of one placeholder. An explicit `（cN）`
// wins, then the stored style from older data, then the first palette colour.
// The editor, read-only preview and workbench preview all share this rule.
var PlaceholderColor = placeholderColor{}

type placeholderColor struct{}

func (placeholderColor) Resolve(index *int, stored *string, palette []string) string {
	if index != nil && *index >= 1 && *index <= len(palette) {
		return palette[*index-1]
	}
	if stored != nil {
		return *stored
	}
	if len(palette) > 0 {
		return palette[0]
	}
	return PlaceholderPaletteDefaults[0]
}

// PlaceholderPaletteDefaults is the default seven-colour rainbow.
var PlaceholderPaletteDefaults = []string{
	"#E85D5D", "#E8A23A", "#E8D24A", "#66BB88", "#4DB6AC", "#5DADE2", "#9B72CF",
}

// PlaceholderPaletteMaximum caps the user-editable palette.
const PlaceholderPaletteMaximum = 20
