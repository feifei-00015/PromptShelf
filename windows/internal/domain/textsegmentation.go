package domain

import (
	"strings"
	"unicode"
)

type PseudoLineKind string

const (
	PseudoText    PseudoLineKind = "text"
	PseudoHeading PseudoLineKind = "heading"
	PseudoList    PseudoLineKind = "list"
	PseudoTable   PseudoLineKind = "table"
	PseudoCode    PseudoLineKind = "code"
	PseudoFence   PseudoLineKind = "fence"
)

type PseudoLine struct {
	ID    int            `json:"id"`
	Block int            `json:"block"`
	Kind  PseudoLineKind `json:"kind"`
	Text  string         `json:"text"`
}

type lineClass int

const (
	lineBlank lineClass = iota
	lineFence
	lineCode
	lineHeadingClass
	lineList
	lineTable
	lineText
)

var sentenceEnd = map[rune]bool{'。': true, '！': true, '？': true, '!': true, '?': true}
var sentenceClosing = map[rune]bool{'”': true, '’': true, '」': true, '』': true, '）': true, '】': true, '》': true, '〉': true}
var urlPrefixes = []string{"http://", "https://"}
var abbreviations = []string{"e.g", "i.e", "mr", "mrs", "dr", "vs", "etc"}

// TextSegmentation is the rule-only line splitter used by the compare view. It
// does not call any NLP library: paragraphs split into sentences, while
// headings, list items, table rows and code lines stay atomic.
var TextSegmentation = textSegmentation{}

type textSegmentation struct{}

func (textSegmentation) Split(text string) []PseudoLine {
	normalized := strings.ReplaceAll(text, "\r\n", "\n")
	normalized = strings.ReplaceAll(normalized, "\r", "\n")

	result := []PseudoLine{}
	block := 0
	lineID := 0
	inFence := false

	lines := strings.Split(normalized, "\n")
	for _, line := range lines {
		trimmed := trimSpaces(line)
		kind := classifyLine(trimmed, inFence)
		if kind == lineFence {
			inFence = !inFence
		}
		if kind == lineBlank {
			continue
		}
		block++
		switch kind {
		case lineFence:
			lineID++
			result = append(result, PseudoLine{ID: lineID, Block: block, Kind: PseudoFence, Text: trimmed})
		case lineCode:
			lineID++
			result = append(result, PseudoLine{ID: lineID, Block: block, Kind: PseudoCode, Text: line})
		case lineHeadingClass:
			lineID++
			result = append(result, PseudoLine{ID: lineID, Block: block, Kind: PseudoHeading, Text: trimmed})
		case lineList:
			lineID++
			result = append(result, PseudoLine{ID: lineID, Block: block, Kind: PseudoList, Text: trimmed})
		case lineTable:
			lineID++
			result = append(result, PseudoLine{ID: lineID, Block: block, Kind: PseudoTable, Text: trimmed})
		case lineText:
			for _, sentence := range splitSentences(line) {
				lineID++
				result = append(result, PseudoLine{ID: lineID, Block: block, Kind: PseudoText, Text: sentence})
			}
		}
	}
	return result
}

func classifyLine(trimmed string, inFence bool) lineClass {
	if strings.HasPrefix(trimmed, "```") {
		return lineFence
	}
	if inFence {
		return lineCode
	}
	if trimmed == "" {
		return lineBlank
	}
	if isHeading(trimmed) {
		return lineHeadingClass
	}
	if strings.HasPrefix(trimmed, "|") {
		return lineTable
	}
	if isList(trimmed) {
		return lineList
	}
	return lineText
}

func isHeading(s string) bool {
	chars := []rune(s)
	count := 0
	for count < len(chars) && chars[count] == '#' {
		count++
	}
	if count < 1 || count > 6 || count >= len(chars) {
		return false
	}
	return chars[count] == ' ' || chars[count] == '\t'
}

func isList(s string) bool {
	for _, prefix := range []string{"- ", "* ", "+ "} {
		if strings.HasPrefix(s, prefix) {
			return true
		}
	}
	chars := []rune(s)
	i := 0
	for i < len(chars) && unicode.IsNumber(chars[i]) {
		i++
	}
	if i == 0 || i >= len(chars) {
		return false
	}
	if chars[i] != '.' && chars[i] != ')' {
		return false
	}
	i++
	if i >= len(chars) {
		return true
	}
	return chars[i] == ' ' || chars[i] == '\t'
}

func splitSentences(line string) []string {
	chars := []rune(line)
	result := []string{}
	buffer := []rune{}

	flush := func() {
		sentence := trimSpaces(string(buffer))
		if sentence != "" {
			result = append(result, sentence)
		}
		buffer = buffer[:0]
	}

	i := 0
	for i < len(chars) {
		c := chars[i]

		if c == '【' {
			j := i + 1
			for j < len(chars) && chars[j] != '】' {
				j++
			}
			if j < len(chars) {
				j++
			}
			buffer = append(buffer, chars[i:j]...)
			i = j
			continue
		}

		if c == '`' {
			j := i + 1
			for j < len(chars) && chars[j] != '`' {
				j++
			}
			if j < len(chars) {
				j++
			}
			buffer = append(buffer, chars[i:j]...)
			i = j
			continue
		}

		if startsURL(chars, i) {
			j := i
			for j < len(chars) && !unicode.IsSpace(chars[j]) && !strings.ContainsRune("。！？，、；：）】", chars[j]) {
				j++
			}
			buffer = append(buffer, chars[i:j]...)
			i = j
			continue
		}

		if sentenceEnd[c] || (c == '.' && dotIsEnd(chars, i)) {
			buffer = append(buffer, c)
			i++
			for i < len(chars) && sentenceEnd[chars[i]] {
				buffer = append(buffer, chars[i])
				i++
			}
			for i < len(chars) && sentenceClosing[chars[i]] {
				buffer = append(buffer, chars[i])
				i++
			}
			flush()
			continue
		}

		buffer = append(buffer, c)
		i++
	}
	flush()
	if len(result) == 0 {
		return []string{trimSpaces(line)}
	}
	return result
}

func startsURL(chars []rune, index int) bool {
	for _, prefix := range urlPrefixes {
		prefixRunes := []rune(prefix)
		if index+len(prefixRunes) <= len(chars) {
			match := true
			for k, r := range prefixRunes {
				if chars[index+k] != r {
					match = false
					break
				}
			}
			if match {
				return true
			}
		}
	}
	return false
}

func dotIsEnd(chars []rune, index int) bool {
	if index+1 < len(chars) && !unicode.IsSpace(chars[index+1]) && !sentenceClosing[chars[index+1]] {
		return false
	}
	if index > 0 && unicode.IsNumber(chars[index-1]) {
		return false
	}
	start := index - 4
	if start < 0 {
		start = 0
	}
	before := strings.ToLower(string(chars[start:index]))
	for _, abbreviation := range abbreviations {
		if strings.HasSuffix(before, abbreviation) {
			return false
		}
	}
	return true
}

func trimSpaces(value string) string {
	return strings.TrimFunc(value, func(r rune) bool {
		return r == '\t' || unicode.Is(unicode.Zs, r)
	})
}
