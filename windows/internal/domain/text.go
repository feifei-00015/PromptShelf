package domain

import "unicode/utf8"

// Range is an offset/length pair in UTF-16 code units, the unit the database
// stores for PlaceholderStyle and the unit JavaScript strings use.
type Range struct {
	Location int `json:"location"`
	Length   int `json:"length"`
}

// UTF16Len returns the number of UTF-16 code units in s. Go strings are UTF-8,
// so this is not len(s): a Chinese character is one unit but three bytes, and
// an emoji outside the BMP is two units but four bytes.
func UTF16Len(s string) int {
	n := 0
	for _, r := range s {
		if r > 0xFFFF {
			n += 2
		} else {
			n++
		}
	}
	return n
}

// ByteToUTF16 converts a UTF-8 byte offset (which must fall on a rune
// boundary) into a UTF-16 code-unit offset.
func ByteToUTF16(s string, byteOffset int) int {
	if byteOffset <= 0 {
		return 0
	}
	if byteOffset > len(s) {
		byteOffset = len(s)
	}
	return UTF16Len(s[:byteOffset])
}

// UTF16ToByte converts a UTF-16 code-unit offset into a UTF-8 byte offset.
// Offsets inside a surrogate pair clamp to the start of that rune.
func UTF16ToByte(s string, units int) int {
	if units <= 0 {
		return 0
	}
	seen := 0
	for i, r := range s {
		width := 1
		if r > 0xFFFF {
			width = 2
		}
		if seen+width > units {
			return i
		}
		seen += width
		if seen == units {
			// Continue to include the whole rune; the loop index is a byte
			// offset, but returning i+size is clearer.
			return i + utf8.RuneLen(r)
		}
	}
	return len(s)
}

// UTF16Slice returns the substring between two UTF-16 offsets.
func UTF16Slice(s string, location, length int) string {
	start := UTF16ToByte(s, location)
	end := UTF16ToByte(s, location+length)
	if start > end {
		return ""
	}
	return s[start:end]
}
