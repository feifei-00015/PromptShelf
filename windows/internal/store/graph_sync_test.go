package store

import (
	"os"
	"path/filepath"
	"testing"
)

// Set PROMPTSHELF_V2_CROSS_ROOT after the Swift complex-v2-publish fixture runs.
func TestGraphV2ImportSwiftComplexTree(t *testing.T) {
	root := os.Getenv("PROMPTSHELF_V2_CROSS_ROOT")
	if root == "" {
		t.Skip("cross-language fixture not configured")
	}
	receiver, err := OpenStore(filepath.Join(root, "go.sqlite"), false)
	if err != nil {
		t.Fatal(err)
	}
	defer receiver.Close()
	if _, err := receiver.ConfigureSync("cloud", filepath.Join(root, "transport")); err != nil {
		t.Fatal(err)
	}
	result, err := receiver.ScanSyncV2()
	if err != nil || result.Received != 5 {
		t.Fatalf("scan: %+v %v", result, err)
	}
	for _, kind := range []string{"folder", "prompt", "graph"} {
		items, err := receiver.SyncIncomingV2()
		if err != nil {
			t.Fatal(err)
		}
		for _, item := range items {
			if item.Kind == kind {
				if item.Status != "ready" {
					t.Fatalf("%s not ready: %+v", kind, item)
				}
				if err := receiver.ApplySync(item.ID, nil); err != nil {
					t.Fatalf("apply %s: %v", kind, err)
				}
			}
		}
	}
	var weeklyID int64
	for _, p := range receiver.Prompts {
		if p.Title == "周报生成" {
			weeklyID = p.ID
		}
	}
	if weeklyID == 0 {
		t.Fatal("weekly prompt missing")
	}
	if err := receiver.LoadRevisions(&weeklyID); err != nil {
		t.Fatal(err)
	}
	if len(receiver.Revisions) != 15 || len(receiver.Branches) != 4 || len(receiver.FoldGroups) != 2 {
		t.Fatalf("tree lost: revisions=%d branches=%d folds=%d", len(receiver.Revisions), len(receiver.Branches), len(receiver.FoldGroups))
	}
	archived, locked, merged := false, false, false
	for _, r := range receiver.Revisions {
		archived = archived || r.Archived
		locked = locked || r.Locked
		merged = merged || r.MergedFromID != nil
	}
	if !archived || !locked || !merged {
		t.Fatalf("special nodes lost: archived=%v locked=%v merged=%v", archived, locked, merged)
	}
	result, err = receiver.ScanSyncV2()
	if err != nil || result.Sent != 0 || result.Received != 0 {
		t.Fatalf("unchanged rescan: %+v %v", result, err)
	}
}
