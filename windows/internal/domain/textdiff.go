package domain

import (
	"fmt"
	"strings"
	"unicode"

	"github.com/rivo/uniseg"
	textnorm "golang.org/x/text/unicode/norm"
)

type CompareStatus string

const (
	StatusSame     CompareStatus = "="
	StatusModified CompareStatus = "~"
	StatusFormat   CompareStatus = "±"
	StatusRewrite  CompareStatus = "⇄"
	StatusDeleted  CompareStatus = "−"
	StatusInserted CompareStatus = "+"
)

func (s CompareStatus) Label() string {
	switch s {
	case StatusSame:
		return "相同"
	case StatusModified:
		return "小改"
	case StatusFormat:
		return "标题"
	case StatusRewrite:
		return "改写"
	case StatusDeleted:
		return "删除"
	case StatusInserted:
		return "新增"
	}
	return string(s)
}

type TextSegmentKind string

const (
	SegmentEqual     TextSegmentKind = "equal"
	SegmentDeletion  TextSegmentKind = "deletion"
	SegmentInsertion TextSegmentKind = "insertion"
)

type TextSegment struct {
	Text string          `json:"text"`
	Kind TextSegmentKind `json:"kind"`
}

type CompareLine struct {
	ID       string         `json:"id"`
	Block    int            `json:"block"`
	Kind     PseudoLineKind `json:"kind"`
	Marker   string         `json:"marker"`
	Segments []TextSegment  `json:"segments"`
	Trailing string         `json:"trailing"`
}

func (l CompareLine) Body() string {
	var builder strings.Builder
	for _, segment := range l.Segments {
		builder.WriteString(segment.Text)
	}
	return builder.String()
}

func (l CompareLine) FullText() string { return l.Marker + l.Body() + l.Trailing }

type CompareRow struct {
	ID     int           `json:"id"`
	Status CompareStatus `json:"status"`
	Old    []CompareLine `json:"old"`
	New    []CompareLine `json:"new"`
}

type CompareResult struct {
	Rows         []CompareRow `json:"rows"`
	OldLineCount int          `json:"oldLineCount"`
	NewLineCount int          `json:"newLineCount"`
	Complete     bool         `json:"complete"`
}

type diffLine struct {
	id    string
	block int
	kind  PseudoLineKind
	text  string
}

type rawRow struct {
	status      CompareStatus
	old         []diffLine
	new         []diffLine
	sim         *float64
	plain       bool
	oldSegments []TextSegment
	newSegments []TextSegment
	hasSegments bool
}

type traceOp uint8

const (
	traceMatch traceOp = iota
	traceDelete
	traceInsert
)

type textStats struct {
	hunks   int
	changed int
	equal   int
	ratio   float64
}

var TextDiff = textDiff{}

type textDiff struct{}

func (textDiff) Compare(oldText, newText string) CompareResult {
	oldPseudo := TextSegmentation.Split(oldText)
	newPseudo := TextSegmentation.Split(newText)
	oldLines := make([]diffLine, 0, len(oldPseudo))
	for index, line := range oldPseudo {
		oldLines = append(oldLines, diffLine{
			id: fmt.Sprintf("A%02d", index+1), block: line.Block, kind: line.Kind, text: line.Text,
		})
	}
	newLines := make([]diffLine, 0, len(newPseudo))
	for index, line := range newPseudo {
		newLines = append(newLines, diffLine{
			id: fmt.Sprintf("B%02d", index+1), block: line.Block, kind: line.Kind, text: line.Text,
		})
	}

	rawRows := postProcess(align(oldLines, newLines))
	rows := make([]CompareRow, 0, len(rawRows))
	for index, row := range rawRows {
		rows = append(rows, makeRow(index+1, row))
	}

	oldIDs := map[string]bool{}
	for _, row := range rows {
		for _, line := range row.Old {
			oldIDs[line.ID] = true
		}
	}
	newIDs := map[string]bool{}
	for _, row := range rows {
		for _, line := range row.New {
			newIDs[line.ID] = true
		}
	}
	complete := len(oldIDs) == countOldIDs(rows) && len(newIDs) == countNewIDs(rows)
	if complete {
		for _, line := range oldLines {
			if !oldIDs[line.id] {
				complete = false
				break
			}
		}
	}
	if complete {
		for _, line := range newLines {
			if !newIDs[line.id] {
				complete = false
				break
			}
		}
	}

	return CompareResult{
		Rows: rows, OldLineCount: len(oldLines), NewLineCount: len(newLines), Complete: complete,
	}
}

func countOldIDs(rows []CompareRow) int {
	count := 0
	for _, row := range rows {
		count += len(row.Old)
	}
	return count
}

func countNewIDs(rows []CompareRow) int {
	count := 0
	for _, row := range rows {
		count += len(row.New)
	}
	return count
}

// align picks the exact DP for small inputs and patience-style anchors for
// large ones, keeping the comparison linear enough for long prompts.
func align(a, b []diffLine) []rawRow {
	if len(a)*len(b) <= 40_000 {
		return dpAlign(a, b)
	}
	return anchoredAlign(a, b)
}

func dpAlign(a, b []diffLine) []rawRow {
	const threshold = 0.45
	const inf = -1e15
	m, n := len(a), len(b)
	normsA := make([]string, m)
	for i := range a {
		normsA[i] = norm(a[i])
	}
	normsB := make([]string, n)
	for j := range b {
		normsB[j] = norm(b[j])
	}

	dp := make([][]float64, m+1)
	trace := make([][]traceOp, m+1)
	for i := 0; i <= m; i++ {
		dp[i] = make([]float64, n+1)
		trace[i] = make([]traceOp, n+1)
		for j := 0; j <= n; j++ {
			trace[i][j] = traceInsert
		}
	}
	for i := 1; i <= m; i++ {
		trace[i][0] = traceDelete
	}
	for j := 1; j <= n; j++ {
		trace[0][j] = traceInsert
	}

	if m > 0 && n > 0 {
		for i := 1; i <= m; i++ {
			for j := 1; j <= n; j++ {
				s := similarityWithNorm(a[i-1], normsA[i-1], b[j-1], normsB[j-1])
				match := inf
				if s >= threshold {
					match = dp[i-1][j-1] + (s - threshold)
				}
				del := dp[i-1][j]
				ins := dp[i][j-1]
				switch {
				case match >= del-1e-9 && match >= ins-1e-9:
					dp[i][j] = match
					trace[i][j] = traceMatch
				case del >= ins-1e-9:
					dp[i][j] = del
					trace[i][j] = traceDelete
				default:
					dp[i][j] = ins
					trace[i][j] = traceInsert
				}
			}
		}
	}

	type op struct {
		tag traceOp
		a   *diffLine
		b   *diffLine
	}
	ops := make([]op, 0, m+n)
	i, j := m, n
	for i > 0 || j > 0 {
		switch trace[i][j] {
		case traceMatch:
			ai, bj := a[i-1], b[j-1]
			ops = append(ops, op{tag: traceMatch, a: &ai, b: &bj})
			i--
			j--
		case traceDelete:
			ai := a[i-1]
			ops = append(ops, op{tag: traceDelete, a: &ai})
			i--
		case traceInsert:
			bj := b[j-1]
			ops = append(ops, op{tag: traceInsert, b: &bj})
			j--
		}
	}
	// Reverse.
	for left, right := 0, len(ops)-1; left < right; left, right = left+1, right-1 {
		ops[left], ops[right] = ops[right], ops[left]
	}

	rows := []rawRow{}
	pendingOld := []diffLine{}
	pendingNew := []diffLine{}
	flush := func() {
		if len(pendingOld) == 0 && len(pendingNew) == 0 {
			return
		}
		switch {
		case len(pendingOld) > 0 && len(pendingNew) > 0:
			rows = append(rows, rawRow{status: StatusRewrite, old: pendingOld, new: pendingNew})
		case len(pendingOld) > 0:
			rows = append(rows, rawRow{status: StatusDeleted, old: pendingOld})
		default:
			rows = append(rows, rawRow{status: StatusInserted, new: pendingNew})
		}
		pendingOld = []diffLine{}
		pendingNew = []diffLine{}
	}

	for _, item := range ops {
		switch item.tag {
		case traceMatch:
			flush()
			oldLine := *item.a
			newLine := *item.b
			oldNorm := norm(oldLine)
			newNorm := norm(newLine)
			status := StatusModified
			if oldNorm == newNorm {
				status = StatusSame
			}
			sim := similarityWithNorm(oldLine, oldNorm, newLine, newNorm)
			rows = append(rows, rawRow{
				status: status, old: []diffLine{oldLine}, new: []diffLine{newLine}, sim: &sim,
			})
		case traceDelete:
			pendingOld = append(pendingOld, *item.a)
		case traceInsert:
			pendingNew = append(pendingNew, *item.b)
		}
	}
	flush()
	return rows
}

func anchoredAlign(a, b []diffLine) []rawRow {
	anchors := uniqueLineAnchors(a, b)
	rows := []rawRow{}
	oldIndex, newIndex := 0, 0
	for _, anchor := range anchors {
		i, j := anchor[0], anchor[1]
		rows = append(rows, gapRows(a[oldIndex:i], b[newIndex:j])...)
		sim := 1.0
		rows = append(rows, rawRow{
			status: StatusSame, old: []diffLine{a[i]}, new: []diffLine{b[j]}, sim: &sim,
		})
		oldIndex = i + 1
		newIndex = j + 1
	}
	rows = append(rows, gapRows(a[oldIndex:], b[newIndex:])...)
	return rows
}

func uniqueLineAnchors(a, b []diffLine) [][2]int {
	countA := map[string]int{}
	for _, line := range a {
		countA[norm(line)]++
	}
	indexB := map[string]int{}
	for j, line := range b {
		key := norm(line)
		if _, exists := indexB[key]; !exists {
			indexB[key] = j
		} else {
			indexB[key] = -1
		}
	}
	candidates := [][2]int{}
	for i, line := range a {
		key := norm(line)
		if countA[key] != 1 {
			continue
		}
		if j, ok := indexB[key]; ok && j >= 0 {
			candidates = append(candidates, [2]int{i, j})
		}
	}
	if len(candidates) == 0 {
		return nil
	}

	tails := []int{}
	tailIndices := []int{}
	previous := make([]int, len(candidates))
	for i := range previous {
		previous[i] = -1
	}
	for k, candidate := range candidates {
		low, high := 0, len(tails)
		for low < high {
			mid := (low + high) / 2
			if tails[mid] < candidate[1] {
				low = mid + 1
			} else {
				high = mid
			}
		}
		if low == len(tails) {
			tails = append(tails, candidate[1])
			tailIndices = append(tailIndices, k)
		} else {
			tails[low] = candidate[1]
			tailIndices[low] = k
		}
		if low > 0 {
			previous[k] = tailIndices[low-1]
		}
	}
	result := [][2]int{}
	cursor := -1
	if len(tailIndices) > 0 {
		cursor = tailIndices[len(tailIndices)-1]
	}
	for cursor >= 0 {
		result = append(result, candidates[cursor])
		cursor = previous[cursor]
	}
	for left, right := 0, len(result)-1; left < right; left, right = left+1, right-1 {
		result[left], result[right] = result[right], result[left]
	}
	return result
}

func gapRows(oldLines, newLines []diffLine) []rawRow {
	if len(oldLines) == 0 {
		if len(newLines) == 0 {
			return nil
		}
		return []rawRow{{status: StatusInserted, new: newLines}}
	}
	if len(newLines) == 0 {
		return []rawRow{{status: StatusDeleted, old: oldLines}}
	}
	if len(oldLines)*len(newLines) <= 40_000 {
		return dpAlign(oldLines, newLines)
	}

	rows := []rawRow{}
	common := len(oldLines)
	if len(newLines) < common {
		common = len(newLines)
	}
	for k := 0; k < common; k++ {
		oldLine, newLine := oldLines[k], newLines[k]
		oldNorm, newNorm := norm(oldLine), norm(newLine)
		status := StatusModified
		if oldNorm == newNorm {
			status = StatusSame
		}
		sim := similarityWithNorm(oldLine, oldNorm, newLine, newNorm)
		rows = append(rows, rawRow{status: status, old: []diffLine{oldLine}, new: []diffLine{newLine}, sim: &sim})
	}
	if len(oldLines) > common {
		rows = append(rows, rawRow{status: StatusDeleted, old: oldLines[common:]})
	}
	if len(newLines) > common {
		rows = append(rows, rawRow{status: StatusInserted, new: newLines[common:]})
	}
	return rows
}

func postProcess(rows []rawRow) []rawRow {
	peeled := make([]rawRow, 0, len(rows))
	for _, row := range rows {
		if row.status == StatusRewrite && len(row.old) > 0 && len(row.new) > 0 {
			if len(row.old) == 1 && len(row.new) == 1 && isHeadingPair(row.old[0], row.new[0]) {
				sim := similarity(row.old[0], row.new[0])
				peeled = append(peeled, rawRow{status: StatusFormat, old: row.old, new: row.new, sim: &sim})
				continue
			}
			lastOld := row.old[len(row.old)-1]
			lastNew := row.new[len(row.new)-1]
			if isHeadingPair(lastOld, lastNew) {
				restOld := row.old[:len(row.old)-1]
				restNew := row.new[:len(row.new)-1]
				if len(restOld) > 0 || len(restNew) > 0 {
					status := StatusRewrite
					if len(restNew) == 0 {
						status = StatusDeleted
					} else if len(restOld) == 0 {
						status = StatusInserted
					}
					peeled = append(peeled, rawRow{status: status, old: restOld, new: restNew})
				}
				sim := similarity(lastOld, lastNew)
				peeled = append(peeled, rawRow{
					status: StatusFormat, old: []diffLine{lastOld}, new: []diffLine{lastNew}, sim: &sim,
				})
				continue
			}
		}
		peeled = append(peeled, row)
	}

	result := make([]rawRow, 0, len(peeled))
	for _, row := range peeled {
		if (row.status != StatusModified && row.status != StatusFormat) || len(row.old) != 1 || len(row.new) != 1 {
			result = append(result, row)
			continue
		}
		oldLine, newLine := row.old[0], row.new[0]
		_, oldBody, _ := splitMarkers(oldLine.text, oldLine.kind)
		_, newBody, _ := splitMarkers(newLine.text, newLine.kind)
		oldSegments, newSegments := characterSegments(oldBody, newBody)
		stats := segmentStats(oldSegments, newSegments,
			graphemeCount(oldBody), graphemeCount(newBody))

		if row.status == StatusModified {
			maxLength := graphemeCount(oldBody)
			if graphemeCount(newBody) > maxLength {
				maxLength = graphemeCount(newBody)
			}
			if stats.hunks > 4 || (stats.hunks >= 2 && stats.changed > int(float64(maxLength)*0.65)) {
				result = append(result, rawRow{status: StatusRewrite, old: row.old, new: row.new, sim: row.sim, plain: true})
				continue
			}
		}
		if row.status == StatusFormat && stats.ratio < 0.25 {
			result = append(result, rawRow{status: StatusFormat, old: row.old, new: row.new, sim: row.sim, plain: true})
			continue
		}
		row.oldSegments, row.newSegments, row.hasSegments = oldSegments, newSegments, true
		result = append(result, row)
	}
	return result
}

func isHeadingPair(oldLine, newLine diffLine) bool {
	if newLine.kind != PseudoHeading {
		return false
	}
	if oldLine.kind == PseudoHeading {
		return true
	}
	if oldLine.kind != PseudoText {
		return false
	}
	text := strings.Trim(oldLine.text, " \t")
	return (strings.HasSuffix(text, "：") || strings.HasSuffix(text, ":")) && graphemeCount(text) <= 20
}

func makeRow(index int, raw rawRow) CompareRow {
	oldLines := make([]CompareLine, 0, len(raw.old))
	for _, line := range raw.old {
		oldLines = append(oldLines, makeLine(line, raw.status, raw.plain, true, raw))
	}
	newLines := make([]CompareLine, 0, len(raw.new))
	for _, line := range raw.new {
		newLines = append(newLines, makeLine(line, raw.status, raw.plain, false, raw))
	}
	return CompareRow{ID: index, Status: raw.status, Old: oldLines, New: newLines}
}

func makeLine(line diffLine, status CompareStatus, plain, oldSide bool, pair rawRow) CompareLine {
	marker, body, trailing := splitMarkers(line.text, line.kind)
	canHighlight := !plain && (status == StatusModified || status == StatusFormat) && pair.hasSegments

	if canHighlight {
		if oldSide {
			return CompareLine{ID: line.id, Block: line.block, Kind: line.kind,
				Marker: marker, Segments: pair.oldSegments, Trailing: trailing}
		}
		return CompareLine{ID: line.id, Block: line.block, Kind: line.kind,
			Marker: marker, Segments: pair.newSegments, Trailing: trailing}
	}

	return CompareLine{ID: line.id, Block: line.block, Kind: line.kind,
		Marker: marker, Segments: []TextSegment{{Text: body, Kind: SegmentEqual}}, Trailing: trailing}
}

func characterSegments(oldText, newText string) ([]TextSegment, []TextSegment) {
	a := graphemes(oldText)
	b := graphemes(newText)
	if len(a) == 0 && len(b) == 0 {
		return nil, nil
	}
	if len(a) == 0 {
		return nil, []TextSegment{{Text: newText, Kind: SegmentInsertion}}
	}
	if len(b) == 0 {
		return []TextSegment{{Text: oldText, Kind: SegmentDeletion}}, nil
	}
	if len(a)*len(b) > 2_000_000 {
		return []TextSegment{{Text: oldText, Kind: SegmentEqual}},
			[]TextSegment{{Text: newText, Kind: SegmentEqual}}
	}
	aKeys, bKeys := make([]string, len(a)), make([]string, len(b))
	for i, value := range a {
		aKeys[i] = textnorm.NFC.String(value)
	}
	for i, value := range b {
		bKeys[i] = textnorm.NFC.String(value)
	}

	dp := make([][]int, len(a)+1)
	for i := range dp {
		dp[i] = make([]int, len(b)+1)
	}
	for i := 1; i <= len(a); i++ {
		for j := 1; j <= len(b); j++ {
			if aKeys[i-1] == bKeys[j-1] {
				dp[i][j] = dp[i-1][j-1] + 1
			} else if dp[i-1][j] > dp[i][j-1] {
				dp[i][j] = dp[i-1][j]
			} else {
				dp[i][j] = dp[i][j-1]
			}
		}
	}

	type charPair struct {
		oldChar *string
		newChar *string
	}
	ops := make([]charPair, 0, len(a)+len(b))
	i, j := len(a), len(b)
	for i > 0 || j > 0 {
		switch {
		case i > 0 && j > 0 && aKeys[i-1] == bKeys[j-1]:
			ac, bc := a[i-1], b[j-1]
			ops = append(ops, charPair{oldChar: &ac, newChar: &bc})
			i--
			j--
		case j > 0 && (i == 0 || dp[i][j-1] >= dp[i-1][j]):
			bc := b[j-1]
			ops = append(ops, charPair{newChar: &bc})
			j--
		case i > 0:
			ac := a[i-1]
			ops = append(ops, charPair{oldChar: &ac})
			i--
		default:
			i, j = 0, 0
		}
	}
	for left, right := 0, len(ops)-1; left < right; left, right = left+1, right-1 {
		ops[left], ops[right] = ops[right], ops[left]
	}

	oldSegments := []TextSegment{}
	newSegments := []TextSegment{}
	for _, item := range ops {
		switch {
		case item.oldChar != nil && item.newChar != nil:
			oldSegments = appendSegment(oldSegments, *item.oldChar, SegmentEqual)
			newSegments = appendSegment(newSegments, *item.newChar, SegmentEqual)
		case item.oldChar != nil:
			oldSegments = appendSegment(oldSegments, *item.oldChar, SegmentDeletion)
		case item.newChar != nil:
			newSegments = appendSegment(newSegments, *item.newChar, SegmentInsertion)
		}
	}
	return oldSegments, newSegments
}

func appendSegment(segments []TextSegment, text string, kind TextSegmentKind) []TextSegment {
	if len(segments) > 0 && segments[len(segments)-1].Kind == kind {
		segments[len(segments)-1].Text += text
		return segments
	}
	return append(segments, TextSegment{Text: text, Kind: kind})
}

func segmentStats(oldSegments, newSegments []TextSegment, oldLength, newLength int) textStats {
	oldHunks := hunkCount(oldSegments)
	hunks := oldHunks
	if hunks == 0 {
		hunks = hunkCount(newSegments)
	}
	changed := 0
	for _, segment := range oldSegments {
		if segment.Kind != SegmentEqual {
			changed += graphemeCount(segment.Text)
		}
	}
	for _, segment := range newSegments {
		if segment.Kind != SegmentEqual {
			changed += graphemeCount(segment.Text)
		}
	}
	equal := 0
	for _, segment := range oldSegments {
		if segment.Kind == SegmentEqual {
			equal += graphemeCount(segment.Text)
		}
	}
	total := oldLength + newLength
	ratio := 1.0
	if total > 0 {
		ratio = float64(2*equal) / float64(total)
	}
	return textStats{hunks: hunks, changed: changed, equal: equal, ratio: ratio}
}

func hunkCount(segments []TextSegment) int {
	count := 0
	inChange := false
	for _, segment := range segments {
		if segment.Kind == SegmentEqual {
			inChange = false
		} else if !inChange {
			count++
			inChange = true
		}
	}
	return count
}

func similarity(a, b diffLine) float64 {
	return similarityWithNorm(a, norm(a), b, norm(b))
}

func similarityWithNorm(a diffLine, normA string, b diffLine, normB string) float64 {
	if normA == "" || normB == "" {
		return 0
	}
	if normA == normB {
		return 1
	}
	aChars, bChars := graphemes(normA), graphemes(normB)
	shorter := len(aChars)
	longer := len(bChars)
	if longer < shorter {
		shorter, longer = longer, shorter
	}
	bonus := 0.0
	if a.kind == b.kind {
		bonus += 0.06
	}
	if (a.kind == PseudoList || a.kind == PseudoTable) && b.kind == a.kind {
		bonus += 0.06
	}
	upperBound := float64(2*shorter)/float64(shorter+longer) + bonus
	if upperBound < 0.45 {
		return upperBound
	}
	common := lcsLength(aChars, bChars)
	ratio := float64(2*common)/float64(len(aChars)+len(bChars)) + bonus
	if ratio > 1 {
		return 1
	}
	return ratio
}

func norm(line diffLine) string {
	_, body, trailing := splitMarkers(line.text, line.kind)
	text := body + trailing
	text = strings.ReplaceAll(text, "|", "｜")
	var builder strings.Builder
	for _, r := range text {
		if !unicode.IsSpace(r) {
			builder.WriteRune(r)
		}
	}
	return textnorm.NFC.String(builder.String())
}

func graphemes(value string) []string {
	result := []string{}
	iterator := uniseg.NewGraphemes(value)
	for iterator.Next() {
		result = append(result, iterator.Str())
	}
	return result
}

func graphemeCount(value string) int { return uniseg.GraphemeClusterCount(value) }

func lcsLength(a, b []string) int {
	if len(a) == 0 || len(b) == 0 {
		return 0
	}
	previous := make([]int, len(b)+1)
	current := make([]int, len(b)+1)
	for _, charA := range a {
		for j := 1; j <= len(b); j++ {
			if charA == b[j-1] {
				current[j] = previous[j-1] + 1
			} else if previous[j] > current[j-1] {
				current[j] = previous[j]
			} else {
				current[j] = current[j-1]
			}
		}
		previous, current = current, previous
		for j := range current {
			current[j] = 0
		}
	}
	return previous[len(b)]
}

func splitMarkers(text string, kind PseudoLineKind) (string, string, string) {
	body := text
	marker := ""
	switch kind {
	case PseudoList:
		if value := listMarker(body); value != "" {
			marker = value
			body = body[len(value):]
		}
	case PseudoHeading:
		if value := headingMarker(body); value != "" {
			marker = value
			body = body[len(value):]
		}
	}
	runes := []rune(body)
	if len(runes) > 0 {
		last := runes[len(runes)-1]
		if last == '：' || last == ':' {
			return marker, string(runes[:len(runes)-1]), string(last)
		}
	}
	return marker, body, ""
}

func listMarker(text string) string {
	for _, prefix := range []string{"- ", "* ", "+ "} {
		if strings.HasPrefix(text, prefix) {
			return prefix
		}
	}
	chars := []rune(text)
	i := 0
	for i < len(chars) && unicode.IsNumber(chars[i]) {
		i++
	}
	if i == 0 || i >= len(chars) {
		return ""
	}
	if chars[i] != '.' && chars[i] != ')' {
		return ""
	}
	i++
	var builder strings.Builder
	builder.WriteString(string(chars[:i]))
	for i < len(chars) && (chars[i] == ' ' || chars[i] == '\t') {
		builder.WriteRune(chars[i])
		i++
	}
	return builder.String()
}

func headingMarker(text string) string {
	chars := []rune(text)
	i := 0
	for i < len(chars) && chars[i] == '#' {
		i++
	}
	if i < 1 || i > 6 || i >= len(chars) {
		return ""
	}
	if chars[i] != ' ' && chars[i] != '\t' {
		return ""
	}
	for i < len(chars) && (chars[i] == ' ' || chars[i] == '\t') {
		i++
	}
	return string(chars[:i])
}
