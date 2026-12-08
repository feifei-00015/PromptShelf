package domain

import (
	"encoding/json"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"testing"
	"time"
)

func idPtr(value int64) *int64        { return &value }
func floatPtr(value float64) *float64 { return &value }
func rev(id int64, number int, parent *int64, branch int64, opts ...func(*Revision)) Revision {
	r := Revision{
		ID: id, PromptID: 1, Number: number, Title: "t", Body: "b",
		CreatedAt: float64(number), ParentID: parent, BranchID: idPtr(branch),
	}
	for _, opt := range opts {
		opt(&r)
	}
	return r
}

func TestVersionRules(t *testing.T) {
	graph := VersionGraph{
		PromptID: 1, BaseID: idPtr(7),
		Revisions: []Revision{
			rev(1, 1, nil, 1),
			rev(2, 2, idPtr(1), 1),
			rev(3, 3, idPtr(2), 1),
			rev(4, 4, idPtr(3), 1),
			rev(5, 5, idPtr(4), 1),
			rev(6, 3, idPtr(2), 2),
			rev(7, 6, idPtr(5), 1),
		},
		Branches: []PromptBranch{
			{ID: 1, PromptID: 1, Name: "main", TipID: idPtr(7)},
			{ID: 2, PromptID: 1, Name: "side", TipID: idPtr(6), OriginID: idPtr(2)},
		},
		FoldGroups: []FoldGroup{},
	}

	cases := []struct {
		ids  []int64
		want string
	}{
		{[]int64{}, "至少框选两个连续版本"},
		{[]int64{3, 4}, ""},
		{[]int64{3, 5}, "所选版本必须连续"},
		{[]int64{2, 3}, "起点、分叉点、分支末端和工作起点不能折叠"},
		{[]int64{5, 7}, "起点、分叉点、分支末端和工作起点不能折叠"},
		{[]int64{3, 3}, "不能重复选择版本"},
	}
	for _, c := range cases {
		if got := VersionRules.FoldEligibility(graph, c.ids); got != c.want {
			t.Errorf("fold %v = %q, want %q", c.ids, got, c.want)
		}
	}
	for _, id := range []int64{1, 2, 3, 6, 7} {
		if got := VersionRules.ArchiveEligibility(graph, id); got != "" {
			t.Errorf("archive %d = %q", id, got)
		}
	}
	if got := VersionRules.RemoveEligibility(graph, idPtr(4)); got != "" {
		t.Errorf("remove 4 = %q", got)
	}
	if got := VersionRules.RemoveEligibility(graph, idPtr(1)); got != "首个版本不能移除" {
		t.Errorf("remove 1 = %q", got)
	}
	if got := VersionRules.RemoveEligibility(graph, idPtr(2)); got != "分叉点不能移除" {
		t.Errorf("remove 2 = %q", got)
	}
	if got := VersionRules.NextForkName(2, map[string]bool{}); got != "从 #2 分出 1" {
		t.Errorf("fork name = %q", got)
	}
	if got := VersionRules.NextForkName(2, map[string]bool{"从 #2 分出 1": true, "从 #2 分出 2": true}); got != "从 #2 分出 3" {
		t.Errorf("fork name = %q", got)
	}
	if got := NormalizeTags(" 科研, ,写作 ,"); got != "科研, 写作" {
		t.Errorf("tags = %q", got)
	}
}

func TestPlaceholderSyntax(t *testing.T) {
	text := "访问【网页网址】与【Url（c1）】和【A(c12)】"
	tokens := PlaceholderSyntax.Tokens(text)
	if len(tokens) != 3 {
		t.Fatalf("tokens = %d", len(tokens))
	}
	if tokens[0].ColorIndex != nil || tokens[0].SuffixRange != nil {
		t.Errorf("plain token has suffix")
	}
	if tokens[1].ColorIndex == nil || *tokens[1].ColorIndex != 1 || tokens[1].SuffixRange == nil {
		t.Errorf("full width c1 not recognized")
	}
	if got := UTF16Slice(text, tokens[1].SuffixRange.Location, tokens[1].SuffixRange.Length); got != "（c1）" {
		t.Errorf("suffix = %q", got)
	}
	if tokens[2].ColorIndex == nil || *tokens[2].ColorIndex != 12 {
		t.Errorf("half width c12 not recognized")
	}
	if len(PlaceholderSyntax.Tokens("【】")) != 0 {
		t.Errorf("empty placeholder recognized")
	}
	block := "【\n占位符预览\n占位符预览（c2）\n】"
	blockTokens := PlaceholderSyntax.Tokens(block)
	if len(blockTokens) != 1 || !blockTokens[0].IsBlock {
		t.Fatalf("block token: %+v", blockTokens)
	}
	if blockTokens[0].ColorIndex == nil || *blockTokens[0].ColorIndex != 2 {
		t.Errorf("block color")
	}
	if PlaceholderSyntax.Tokens("【单行】")[0].IsBlock {
		t.Errorf("single line marked block")
	}
	if len(PlaceholderPaletteDefaults) != 7 {
		t.Errorf("palette size")
	}

	plainCases := map[string]string{
		"访问【网页网址（c1）】和【主题】":     "访问网页网址和主题",
		"普通（c1）文字":              "普通（c1）文字",
		"【😀（c2）】":               "😀",
		"【真的吗（c）】":              "真的吗",
		"访问【网页网址（c1）】和【真的吗（c）】": "访问网页网址和真的吗",
		"【外【内】】":                "外【内】",
	}
	for input, want := range plainCases {
		if got := PlaceholderSyntax.PlainText(input); got != want {
			t.Errorf("plain(%q) = %q, want %q", input, got, want)
		}
	}
}

func TestUTF16Offsets(t *testing.T) {
	if got := UTF16Len("😀"); got != 2 {
		t.Errorf("emoji units = %d", got)
	}
	if got := UTF16Len("中文a"); got != 3 {
		t.Errorf("cjk units = %d", got)
	}
	text := "😀abc"
	if got := UTF16ToByte(text, 2); got != 4 {
		t.Errorf("utf16->byte = %d", got)
	}
	if got := ByteToUTF16(text, 4); got != 2 {
		t.Errorf("byte->utf16 = %d", got)
	}
}

const compareOld = `你是一名资深代码审查员。请审查我提供的代码，并给出改进建议。

背景：
我们是一个小团队，代码 review 的时间有限。希望你能优先指出会影响上线的严重问题，不要纠结格式。

如果代码超过 300 行，我会分段发给你；你可以先告诉我需要补哪些上下文。

审查重点：
1. 正确性：边界条件、空值、并发。
2. 安全性：输入校验、权限、敏感信息。
3. 可维护性：命名、重复代码、过长函数。

输出要求：
先用一段话总结整体风险，再按严重程度列出问题。每个问题说明位置、原因和修复建议。最后给一个总体评价。

注意：
- 不要重写整段代码，只给最小修改。
- 如果信息不足，先提问。
- 用中文回答。
`

const compareNew = `# 角色
你是一名资深代码审查员，服务于一个每两天发一次版的小团队。

# 目标
在有限时间内，优先发现会导致线上故障、数据泄漏或难以维护的问题；格式问题只在影响可读性时提出。

# 审查维度
- 正确性：边界条件、空值、并发与重试。
- 安全性：输入校验、权限边界、敏感信息泄漏。
- 可维护性：命名、重复逻辑、过长函数。

# 输出格式
先给出一句话结论（通过 / 有风险 / 阻塞上线），再用表格列出问题：

| 严重程度 | 位置 | 问题 | 证据 | 最小修复 |
|---|---|---|---|---|
| 阻塞 | ... | ... | ... | ... |

最后补充：
1. 本次没有覆盖到的风险；
2. 建议补充的测试。

# 约束
- 只给最小修改，不重写整段代码。
- 信息不足时先提问，不要猜测。
- 如果代码片段不完整，明确指出缺少什么。
- 用中文回答；代码、标识符保持原文。
`

func TestTextSegmentation(t *testing.T) {
	oldPseudo := TextSegmentation.Split(compareOld)
	newPseudo := TextSegmentation.Split(compareNew)
	if len(oldPseudo) != 18 {
		t.Fatalf("A lines = %d", len(oldPseudo))
	}
	if len(newPseudo) != 21 {
		t.Fatalf("B lines = %d", len(newPseudo))
	}
	countBlock := func(lines []PseudoLine, block int) int {
		count := 0
		for _, line := range lines {
			if line.Block == block {
				count++
			}
		}
		return count
	}
	if got := countBlock(oldPseudo, 3); got != 2 {
		t.Errorf("background sentences = %d", got)
	}
	if got := countBlock(oldPseudo, 10); got != 3 {
		t.Errorf("output sentences = %d", got)
	}
	if got := countBlock(newPseudo, 4); got != 1 {
		t.Errorf("target sentences = %d", got)
	}
	for _, line := range newPseudo {
		if line.Text == "# 角色" && line.Kind != PseudoHeading {
			t.Errorf("heading not atomic: %+v", line)
		}
	}
	countKind := func(lines []PseudoLine, kind PseudoLineKind) int {
		count := 0
		for _, line := range lines {
			if line.Kind == kind {
				count++
			}
		}
		return count
	}
	if got := countKind(oldPseudo, PseudoList); got != 6 {
		t.Errorf("A list lines = %d", got)
	}
	if got := countKind(newPseudo, PseudoList); got != 9 {
		t.Errorf("B list lines = %d", got)
	}
}

func TestTextDiff(t *testing.T) {
	result := TextDiff.Compare(compareOld, compareNew)
	if result.OldLineCount != 18 || result.NewLineCount != 21 {
		t.Fatalf("line counts = %d/%d", result.OldLineCount, result.NewLineCount)
	}
	if !result.Complete {
		t.Errorf("result is not complete")
	}
	if len(result.Rows) != 15 {
		t.Fatalf("rows = %d", len(result.Rows))
	}
	counts := map[CompareStatus]int{}
	for _, row := range result.Rows {
		counts[row.Status]++
	}
	if counts[StatusInserted] != 2 || counts[StatusModified] != 6 ||
		counts[StatusRewrite] != 4 || counts[StatusFormat] != 3 {
		t.Errorf("status counts = %+v", counts)
	}
	rowIDs := func(lines []CompareLine) []string {
		out := []string{}
		for _, line := range lines {
			out = append(out, line.ID)
		}
		return out
	}
	if got := strings.Join(rowIDs(result.Rows[2].Old), ","); got != "A02,A03,A04,A05,A06" {
		t.Errorf("row 2 old = %s", got)
	}
	if got := strings.Join(rowIDs(result.Rows[2].New), ","); got != "B03,B04" {
		t.Errorf("row 2 new = %s", got)
	}
	if result.Rows[3].Status != StatusFormat || result.Rows[8].Status != StatusRewrite ||
		result.Rows[10].Status != StatusFormat || result.Rows[11].Status != StatusRewrite {
		t.Errorf("unexpected statuses")
	}
	hasInsertion := false
	for _, line := range result.Rows[1].New {
		for _, segment := range line.Segments {
			if segment.Kind == SegmentInsertion {
				hasInsertion = true
			}
		}
	}
	if !hasInsertion {
		t.Errorf("role sentence has no insertion")
	}
	if result.Rows[4].Old[0].Marker != "1. " {
		t.Errorf("old marker = %q", result.Rows[4].Old[0].Marker)
	}
	if result.Rows[4].New[0].Marker != "- " {
		t.Errorf("new marker = %q", result.Rows[4].New[0].Marker)
	}

	table := TextDiff.Compare("| 甲 | 乙 |", "| 甲乙 |")
	changed := false
	for _, row := range table.Rows {
		if row.Status != StatusSame {
			changed = true
		}
	}
	if !changed {
		t.Errorf("table column split not detected")
	}

	longOld := make([]string, 600)
	longNew := make([]string, 600)
	for i := 0; i < 600; i++ {
		longOld[i] = "第" + itoa(i) + "条：把指标从 " + itoa(i*3) + " 提升到 " + itoa(i*3+5) + "，并说明原因。"
		longNew[i] = "第" + itoa(i) + "条：把指标从 " + itoa(i*3) + " 提升到 " + itoa(i*3+7) + "，并说明原因。"
	}
	start := time.Now()
	longResult := TextDiff.Compare(strings.Join(longOld, "\n"), strings.Join(longNew, "\n"))
	if !longResult.Complete {
		t.Errorf("long compare incomplete")
	}
	if elapsed := time.Since(start); elapsed > 2*time.Second {
		t.Errorf("long compare took %s", elapsed)
	}

	composed := TextDiff.Compare("使用e\u0301检查", "使用é检查")
	if len(composed.Rows) != 1 || composed.Rows[0].Status != StatusSame {
		t.Errorf("canonically equivalent text should be the same: %+v", composed.Rows)
	}
	emoji := TextDiff.Compare("修复👨‍👩‍👧按钮", "修复👨‍👩‍👦按钮")
	if len(emoji.Rows) != 1 || emoji.Rows[0].Status != StatusModified {
		t.Fatalf("emoji replacement rows = %+v", emoji.Rows)
	}
	oldSegments := emoji.Rows[0].Old[0].Segments
	newSegments := emoji.Rows[0].New[0].Segments
	if len(oldSegments) != 3 || oldSegments[1].Text != "👨‍👩‍👧" || oldSegments[1].Kind != SegmentDeletion ||
		len(newSegments) != 3 || newSegments[1].Text != "👨‍👩‍👦" || newSegments[1].Kind != SegmentInsertion {
		t.Errorf("emoji must be highlighted as whole characters: old=%+v new=%+v", oldSegments, newSegments)
	}
}

func itoa(value int) string {
	if value == 0 {
		return "0"
	}
	digits := ""
	for value > 0 {
		digits = string(rune('0'+value%10)) + digits
		value /= 10
	}
	return digits
}

func TestWorkbench(t *testing.T) {
	board := NewWorkbenchState()
	first := board.Add("")
	second := board.Add("")
	third := board.Add("")
	demo := Prompt{ID: 9, Title: "演示", Body: "你好", Tags: "科研"}

	if !board.Fill(first, demo) {
		t.Fatalf("fill empty")
	}
	if board.Fill(first, demo) {
		t.Fatalf("filled card overwritten")
	}
	board.Edit(first, "你好【网址】", []PlaceholderStyle{{Location: 2, Length: 4, Color: "#5DADE2"}})
	board.Edit(second, "😀第二块", nil)
	board.Edit(third, "第三块", nil)
	body, _ := board.Combined()
	if body != "你好【网址】\n\n😀第二块\n\n第三块" {
		t.Errorf("combined = %q", body)
	}

	imported := NewWorkbenchState()
	importedID := imported.AddFromPrompt(demo, nil)
	if len(imported.Cards) != 1 || imported.Cards[0].ID != importedID ||
		imported.Cards[0].SourceID == nil || *imported.Cards[0].SourceID != demo.ID ||
		imported.Cards[0].Body != demo.Body {
		t.Errorf("import card mismatch")
	}
	if _, ok := imported.Duplicate(importedID, ""); !ok || len(imported.Cards) != 2 {
		t.Errorf("duplicate")
	}

	groupID, ok := board.GroupCards([]string{third, first})
	if !ok || len(board.Cards) != 3 {
		t.Fatalf("group selected")
	}
	if got := cardIDs(board); strings.Join(got, ",") != first+","+third+","+second {
		t.Errorf("group order = %v", got)
	}
	if board.Cards[0].GroupID == nil || *board.Cards[0].GroupID != groupID ||
		board.Cards[1].GroupID == nil || *board.Cards[1].GroupID != groupID {
		t.Errorf("group id mismatch")
	}
	if board.Cards[2].GroupID != nil {
		t.Errorf("unselected card grouped")
	}
	if !board.Move(first, third, false, false) {
		t.Errorf("reorder inside group")
	}
	if got := cardIDs(board); strings.Join(got, ",") != first+","+third+","+second {
		t.Errorf("reorder result = %v", got)
	}
	if board.Cards[0].GroupID == nil || board.Cards[1].GroupID == nil ||
		*board.Cards[0].GroupID != *board.Cards[1].GroupID {
		t.Errorf("reorder lost group")
	}
	board.Ungroup(groupID)
	for _, card := range board.Cards {
		if card.GroupID != nil {
			t.Errorf("ungroup left group")
		}
	}

	if !board.Group(first, third, true) {
		t.Errorf("group two cards")
	}
	if board.Cards[0].GroupID == nil || board.Cards[1].GroupID == nil {
		t.Errorf("two card group missing")
	}
	if got := cardIDs(board); strings.Join(got, ",") != third+","+first+","+second {
		t.Errorf("group inserts after target = %v", got)
	}
	if !board.Move(second, third, true, false) {
		t.Errorf("drop between grouped cards")
	}
	if got := cardIDs(board); strings.Join(got, ",") != third+","+second+","+first {
		t.Errorf("drop between joins group = %v", got)
	}
	for _, card := range board.Cards {
		if card.GroupID == nil {
			t.Errorf("dragged card did not join group")
		}
	}

	fourth := board.Add("")
	if !board.Move(second, fourth, true, false) {
		t.Errorf("drag out of group")
	}
	if got := cardIDs(board); strings.Join(got, ",") != third+","+first+","+fourth+","+second {
		t.Errorf("drag out order = %v", got)
	}
	if board.Cards[3].GroupID != nil {
		t.Errorf("dragged card kept group")
	}
	if board.Cards[0].GroupID == nil || board.Cards[1].GroupID == nil ||
		*board.Cards[0].GroupID != *board.Cards[1].GroupID {
		t.Errorf("remaining group broken")
	}

	board.ToggleCollapse(first)
	if card, _ := board.Card(first); !card.Collapsed {
		t.Errorf("collapse")
	}
	board.SetCollapsed(false)
	for _, card := range board.Cards {
		if card.Collapsed {
			t.Errorf("expand all")
		}
	}
	board.DeleteGroup(*board.Cards[0].GroupID)
	if got := cardIDs(board); strings.Join(got, ",") != fourth+","+second {
		t.Errorf("delete group = %v", got)
	}

	groupBoard := NewWorkbenchState()
	a, b, c, d := groupBoard.Add(""), groupBoard.Add(""), groupBoard.Add(""), groupBoard.Add("")
	wholeGroup, _ := groupBoard.GroupCards([]string{b, c})
	if !groupBoard.MoveGroup(wholeGroup, d, true) {
		t.Errorf("move whole group")
	}
	if got := cardIDs(groupBoard); strings.Join(got, ",") != a+","+d+","+b+","+c {
		t.Errorf("group moves as unit = %v", got)
	}
	if len(groupBoard.Members(wholeGroup)) != 2 {
		t.Errorf("group membership")
	}

	e, f := groupBoard.Add(""), groupBoard.Add("")
	groupBoard.GroupCards([]string{e, f})
	if !groupBoard.MoveGroup(wholeGroup, e, true) {
		t.Errorf("move group past another group")
	}
	if got := cardIDs(groupBoard); strings.Join(got, ",") != a+","+d+","+e+","+f+","+b+","+c {
		t.Errorf("group target boundary = %v", got)
	}

	offsetBoard := NewWorkbenchState()
	offsetA, offsetB := offsetBoard.Add(""), offsetBoard.Add("")
	offsetBoard.Edit(offsetA, "😀", nil)
	offsetBoard.Edit(offsetB, "【网址】", []PlaceholderStyle{{Location: 0, Length: 4, Color: "#5DADE2"}})
	_, styles := offsetBoard.Combined()
	if styles[0].Location != 4 {
		t.Errorf("emoji offset = %d", styles[0].Location)
	}
}

func cardIDs(board WorkbenchState) []string {
	out := make([]string, 0, len(board.Cards))
	for _, card := range board.Cards {
		out = append(out, card.ID)
	}
	return out
}

func TestWorkbenchLegacyJSON(t *testing.T) {
	legacy := `{"entries":[{"grouped":true,"modules":[{"name":"旧一"},{"name":"旧二"}]},{"grouped":false,"modules":[{"name":"旧三"}]}]}`
	var board WorkbenchState
	if err := json.Unmarshal([]byte(legacy), &board); err != nil {
		t.Fatal(err)
	}
	if len(board.Cards) != 3 {
		t.Fatalf("legacy cards = %d", len(board.Cards))
	}
	if board.Cards[0].GroupID == nil || board.Cards[1].GroupID == nil ||
		*board.Cards[0].GroupID != *board.Cards[1].GroupID {
		t.Errorf("legacy group")
	}
	if board.Cards[2].GroupID != nil {
		t.Errorf("legacy single grouped")
	}
	if board.Cards[0].Name != "旧一" || board.Cards[0].Color != "#5DADE2" {
		t.Errorf("legacy defaults = %+v", board.Cards[0])
	}

	encoded, err := json.Marshal(board)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(encoded), `"cards"`) {
		t.Errorf("encoded board has no cards key: %s", encoded)
	}
}

func TestWorkbenchPreview(t *testing.T) {
	board := NewWorkbenchState()
	a, b := board.Add(""), board.Add("")
	board.Edit(a, "开头【项目背景】。", []PlaceholderStyle{{Location: 2, Length: 6, Color: "#5DADE2"}})
	board.Edit(b, "结尾【技术栈（c2）】。", nil)
	preview := board.Preview(PlaceholderPaletteDefaults, nil)
	if preview.Text != "开头【项目背景】。\n\n结尾【技术栈】。" {
		t.Errorf("preview text = %q", preview.Text)
	}
	if len(preview.Segments) != 2 || preview.Segments[1].Range.Location != 11 {
		t.Errorf("segments = %+v", preview.Segments)
	}
	if len(preview.Placeholders) != 2 {
		t.Fatalf("placeholders = %d", len(preview.Placeholders))
	}
	if preview.Placeholders[0].Name != "项目背景" || preview.Placeholders[0].Color != "#5DADE2" {
		t.Errorf("stored color = %+v", preview.Placeholders[0])
	}
	if preview.Placeholders[1].Name != "技术栈" || preview.Placeholders[1].Color != PlaceholderPaletteDefaults[1] {
		t.Errorf("cN color = %+v", preview.Placeholders[1])
	}
	if preview.Placeholders[1].Range != (Range{Location: 13, Length: 5}) {
		t.Errorf("range = %+v", preview.Placeholders[1].Range)
	}

	bare := NewWorkbenchState()
	card := bare.Add("")
	bare.Edit(card, "【真的吗（c）】", nil)
	barePreview := bare.Preview(PlaceholderPaletteDefaults, nil)
	if barePreview.Text != "【真的吗】" || barePreview.Placeholders[0].Name != "真的吗" {
		t.Errorf("bare c preview = %+v", barePreview)
	}
	if PlaceholderSyntax.PlainText(barePreview.Text) != "真的吗" {
		t.Errorf("bare c plain text")
	}

	edited := board.Preview(PlaceholderPaletteDefaults, map[string]string{"项目背景": "SaaS 团队", "技术栈": "Swift"})
	if edited.Text != "开头【SaaS 团队】。\n\n结尾【Swift】。" {
		t.Errorf("edited = %q", edited.Text)
	}
	if edited.Placeholders[0].Name != "项目背景" || edited.Placeholders[0].Occurrence != 1 {
		t.Errorf("edit identity = %+v", edited.Placeholders[0])
	}

	leaveBoard := NewWorkbenchState()
	la, lb := leaveBoard.Add(""), leaveBoard.Add("")
	leaveBoard.Add("")
	leaveBoard.Add("")
	leaveBoard.GroupCards([]string{la, lb})
	_ = leaveBoard
}

func TestQuickBall(t *testing.T) {
	settings := NewQuickBallSettings()
	if !settings.Enabled || len(settings.Slots) != QuickBallSlotCount {
		t.Errorf("default settings")
	}
	if settings.Hotkey != DefaultQuickBallHotkey() || settings.Hotkey.DisplayString() != "⌃⌥Q" {
		t.Errorf("default hotkey = %q", settings.Hotkey.DisplayString())
	}
	if got := (QuickBallHotkey{KeyCode: 12, Key: "Q", Modifiers: ModifierControl}).DisplayString(); got != "⌃Q" {
		t.Errorf("control display = %q", got)
	}
	if got := (QuickBallHotkey{KeyCode: 12, Key: "Q", Modifiers: ModifierCommand | ModifierShift}).DisplayString(); got != "⇧⌘Q" {
		t.Errorf("ordered display = %q", got)
	}
	if settings.AssignedCount() != 0 {
		t.Errorf("slots assigned")
	}
	settings.SetPromptID(idPtr(7), 2)
	settings.SetPromptID(idPtr(9999), 11)
	if settings.PromptIDAt(2) == nil || *settings.PromptIDAt(2) != 7 || settings.AssignedCount() != 1 {
		t.Errorf("slot assignment")
	}
	settings.SetPromptID(idPtr(7), 9)
	if settings.PromptIDAt(9) == nil {
		t.Errorf("tenth slot")
	}

	partial := `{"enabled":false,"slots":[4]}`
	var decoded QuickBallSettings
	if err := json.Unmarshal([]byte(partial), &decoded); err != nil {
		t.Fatal(err)
	}
	if decoded.Enabled || len(decoded.Slots) != QuickBallSlotCount ||
		decoded.PromptIDAt(0) == nil || *decoded.PromptIDAt(0) != 4 || decoded.PromptIDAt(9) != nil {
		t.Errorf("partial quick ball = %+v", decoded)
	}

	if DragPayload.PromptID("prompt:12") == nil || *DragPayload.PromptID("prompt:12") != 12 {
		t.Errorf("drag prompt")
	}
	if DragPayload.PromptID("folder:3") != nil || DragPayload.FolderID("folder:3") == nil {
		t.Errorf("drag folder")
	}
	if DragPayload.PromptID("prompt:") != nil {
		t.Errorf("empty drag payload")
	}
}

func TestExporter(t *testing.T) {
	root := t.TempDir()
	exportFolder := Folder{ID: 1, Name: "Work"}
	nested := Folder{ID: 2, Name: "Nested", ParentID: idPtr(1)}
	body := "正文第一行\n第二行"
	prompt := Prompt{
		ID: 7, FolderID: idPtr(1), Title: "A/B", Body: body, Tags: "a, b",
		Version: 3, UpdatedAt: 100, Summary: "摘要", Author: "作者",
		PlaceholderStyles: []PlaceholderStyle{},
	}
	result, err := PromptExporter.Export([]Folder{exportFolder, nested}, []Prompt{prompt}, root)
	if err != nil {
		t.Fatal(err)
	}
	if result.PromptCount != 1 || result.FolderCount != 2 {
		t.Errorf("result = %+v", result)
	}
	exported := filepath.Join(root, "Work", "A-B.md")
	content, err := os.ReadFile(exported)
	if err != nil {
		t.Fatalf("read exported: %v", err)
	}
	text := string(content)
	for _, want := range []string{`title: "A/B"`, `tags: ["a", "b"]`, body} {
		if !strings.Contains(text, want) {
			t.Errorf("export missing %q in:\n%s", want, text)
		}
	}
	if _, err := os.Stat(filepath.Join(root, "Work", "Nested")); err != nil {
		t.Errorf("empty folder not exported")
	}

	caseRoot := t.TempDir()
	_, err = PromptExporter.Export(nil, []Prompt{
		{ID: 1, Title: "Test", Body: "第一条"},
		{ID: 2, Title: "test", Body: "第二条"},
	}, caseRoot)
	if err != nil {
		t.Fatal(err)
	}
	entries, _ := os.ReadDir(caseRoot)
	names := []string{}
	for _, entry := range entries {
		names = append(names, entry.Name())
	}
	sort.Strings(names)
	if len(names) != 2 {
		t.Errorf("case-insensitive filenames collided: %v", names)
	}

	folderRoot := t.TempDir()
	upper := Folder{ID: 1, Name: "Work"}
	lower := Folder{ID: 2, Name: "work"}
	folderResult, err := PromptExporter.Export([]Folder{upper, lower}, []Prompt{
		{ID: 1, FolderID: idPtr(1), Title: "甲", Body: "内容甲"},
		{ID: 2, FolderID: idPtr(2), Title: "乙", Body: "内容乙"},
	}, folderRoot)
	if err != nil {
		t.Fatal(err)
	}
	dirs, _ := os.ReadDir(folderRoot)
	countDirs := 0
	for _, dir := range dirs {
		if dir.IsDir() {
			countDirs++
		}
	}
	if folderResult.FolderCount != countDirs {
		t.Errorf("folder count %d, dirs %d", folderResult.FolderCount, countDirs)
	}
	matched, _ := regexp.MatchString(`\(1\)$`, "")
	_ = matched
}

func TestExporterSanitizesWindowsNames(t *testing.T) {
	root := t.TempDir()
	result, err := PromptExporter.Export(nil, []Prompt{
		{ID: 1, Title: `CON`, Body: "x"},
		{ID: 2, Title: `a:b*c?`, Body: "y"},
	}, root)
	if err != nil {
		t.Fatal(err)
	}
	if result.PromptCount != 2 {
		t.Errorf("count = %d", result.PromptCount)
	}
	entries, err := os.ReadDir(root)
	if err != nil {
		t.Fatal(err)
	}
	names := []string{}
	for _, entry := range entries {
		names = append(names, entry.Name())
	}
	sort.Strings(names)
	if len(names) != 2 || !strings.HasPrefix(names[0], "_CON") || strings.ContainsAny(names[1], ":*?") {
		t.Errorf("names = %v", names)
	}
}

func TestWorkbenchRoundTrip(t *testing.T) {
	board := NewWorkbenchState()
	a := board.Add("")
	b := board.Add("")
	board.GroupCards([]string{a, b})
	data, err := json.Marshal(board)
	if err != nil {
		t.Fatal(err)
	}
	var decoded WorkbenchState
	if err := json.Unmarshal(data, &decoded); err != nil {
		t.Fatal(err)
	}
	if len(decoded.Cards) != 2 || decoded.Cards[0].GroupID == nil ||
		*decoded.Cards[0].GroupID != *decoded.Cards[1].GroupID {
		t.Errorf("round trip lost group: %s", data)
	}
}

var _ = floatPtr
