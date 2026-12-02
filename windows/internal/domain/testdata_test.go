package domain

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
)

func readFixture(t *testing.T, name string) []byte {
	t.Helper()
	path := filepath.Join("..", "..", "testdata", name)
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("read %s: %v", name, err)
	}
	return data
}

func TestModernWorkbenchFixture(t *testing.T) {
	var board WorkbenchState
	if err := json.Unmarshal(readFixture(t, "workbench-modern.json"), &board); err != nil {
		t.Fatal(err)
	}
	if len(board.Cards) != 3 {
		t.Fatalf("cards = %d", len(board.Cards))
	}
	if len(board.GroupIDs()) != 1 {
		t.Fatalf("groups = %d", len(board.GroupIDs()))
	}
	if board.Cards[0].GroupID == nil || board.Cards[1].GroupID == nil ||
		*board.Cards[0].GroupID != *board.Cards[1].GroupID {
		t.Fatalf("first two cards are not one group")
	}
	if board.Cards[2].GroupID != nil {
		t.Fatalf("independent card was grouped")
	}
	if !board.Cards[1].Collapsed {
		t.Fatalf("collapsed flag lost")
	}
	if board.Cards[0].SourceID == nil || *board.Cards[0].SourceID != 7 {
		t.Fatalf("sourceID lost")
	}
	if len(board.Cards[0].Styles) != 1 ||
		board.Cards[0].Styles[0] != (PlaceholderStyle{Location: 2, Length: 6, Color: "#5DADE2"}) {
		t.Fatalf("style lost: %+v", board.Cards[0].Styles)
	}
}

func TestLegacyWorkbenchFixture(t *testing.T) {
	var board WorkbenchState
	if err := json.Unmarshal(readFixture(t, "workbench-legacy.json"), &board); err != nil {
		t.Fatal(err)
	}
	if len(board.Cards) != 3 {
		t.Fatalf("legacy cards = %d", len(board.Cards))
	}
	if board.Cards[0].Name != "旧一" || board.Cards[1].Name != "旧二" || board.Cards[2].Name != "旧三" {
		t.Fatalf("legacy names = %+v", board.Cards)
	}
	if board.Cards[0].GroupID == nil || board.Cards[1].GroupID == nil ||
		*board.Cards[0].GroupID != *board.Cards[1].GroupID {
		t.Fatalf("legacy group lost")
	}
	if board.Cards[2].GroupID != nil {
		t.Fatalf("legacy single was grouped")
	}
}

func TestQuickBallFixture(t *testing.T) {
	var settings QuickBallSettings
	if err := json.Unmarshal(readFixture(t, "quickball.json"), &settings); err != nil {
		t.Fatal(err)
	}
	if settings.Enabled {
		t.Fatalf("enabled flag lost")
	}
	if len(settings.Slots) != QuickBallSlotCount {
		t.Fatalf("slots = %d", len(settings.Slots))
	}
	if settings.PromptIDAt(0) == nil || *settings.PromptIDAt(0) != 4 {
		t.Fatalf("slot 0 = %v", settings.PromptIDAt(0))
	}
	if settings.PromptIDAt(2) == nil || *settings.PromptIDAt(2) != 9 {
		t.Fatalf("slot 2 = %v", settings.PromptIDAt(2))
	}
	if settings.PromptIDAt(9) != nil {
		t.Fatalf("unexpected slot 9")
	}
	if settings.Hotkey.DisplayString() != "⌃⌥Q" {
		t.Fatalf("hotkey = %q", settings.Hotkey.DisplayString())
	}
}

func TestVersionScenarioFixture(t *testing.T) {
	var graph VersionGraph
	if err := json.Unmarshal(readFixture(t, "version-scenario.json"), &graph); err != nil {
		t.Fatal(err)
	}
	if len(graph.Revisions) != 7 || len(graph.Branches) != 2 {
		t.Fatalf("graph shape = %d/%d", len(graph.Revisions), len(graph.Branches))
	}
	checks := []struct {
		ids  []int64
		want string
	}{
		{[]int64{3, 4}, ""},
		{[]int64{3, 5}, "所选版本必须连续"},
		{[]int64{2, 3}, "起点、分叉点、分支末端和工作起点不能折叠"},
		{[]int64{5, 7}, "起点、分叉点、分支末端和工作起点不能折叠"},
	}
	for _, check := range checks {
		if got := VersionRules.FoldEligibility(graph, check.ids); got != check.want {
			t.Errorf("fold %v = %q, want %q", check.ids, got, check.want)
		}
	}
	if got := VersionRules.RemoveEligibility(graph, ptrInt64(1)); got != "首个版本不能移除" {
		t.Errorf("remove root = %q", got)
	}
	if got := VersionRules.RemoveEligibility(graph, ptrInt64(2)); got != "分叉点不能移除" {
		t.Errorf("remove fork = %q", got)
	}
	if got := VersionRules.RemoveEligibility(graph, ptrInt64(4)); got != "" {
		t.Errorf("remove middle = %q", got)
	}
}

func ptrInt64(value int64) *int64 { return &value }
