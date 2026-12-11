package store

import (
	"os"
	"path/filepath"
	"testing"
)

func TestMetadataChangeDoesNotBlockVersionSync(t *testing.T) {
	root := t.TempDir()
	shared := filepath.Join(root, "shared")
	if err := os.MkdirAll(shared, 0o755); err != nil {
		t.Fatal(err)
	}
	a := openTestStore(t, filepath.Join(root, "a"))
	b := openTestStore(t, filepath.Join(root, "b"))
	for _, s := range []*Store{a, b} {
		if _, err := s.ConfigureSync("cloud", shared); err != nil {
			t.Fatal(err)
		}
	}
	id, err := a.CreateDraftPrompt(nil, "说明与版本")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := a.SaveDraft(id, "说明与版本", "起点", "", nil); err != nil {
		t.Fatal(err)
	}
	if _, err := a.Commit(id, "v1", "", ""); err != nil {
		t.Fatal(err)
	}
	if _, err := a.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	if _, err := b.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	for attempt := 0; attempt < 10; attempt++ {
		items, err := b.SyncIncomingV2()
		if err != nil {
			t.Fatal(err)
		}
		applied := false
		for _, item := range items {
			if item.Status == "ready" {
				if err := b.ApplySync(item.ID, nil); err != nil {
					t.Fatal(err)
				}
				applied = true
				break
			}
		}
		if !applied {
			break
		}
	}
	if len(b.Prompts) != 1 {
		t.Fatal("initial import failed")
	}
	if err := a.SaveMetadata(id, "A 的简介", ""); err != nil {
		t.Fatal(err)
	}
	bID := b.Prompts[0].ID
	if _, err := b.SaveDraft(bID, "说明与版本", "B 的正文", "", nil); err != nil {
		t.Fatal(err)
	}
	if _, err := b.Commit(bID, "v2", "", ""); err != nil {
		t.Fatal(err)
	}
	for _, s := range []*Store{a, b} {
		if _, err := s.ScanSyncV2(); err != nil {
			t.Fatal(err)
		}
	}
	items, err := b.SyncIncomingV2()
	if err != nil {
		t.Fatal(err)
	}
	var metadataEvent string
	for _, item := range items {
		if item.Kind == "prompt" {
			if item.Status != "ready" || len(item.Conflicts) != 0 {
				t.Fatalf("independent metadata needs no review: %+v", item)
			}
			metadataEvent = item.ID
		}
	}
	if metadataEvent == "" {
		t.Fatalf("metadata event missing: %+v", items)
	}
	if err := b.ApplySync(metadataEvent, nil); err != nil {
		t.Fatal(err)
	}
	if b.Prompts[0].Summary != "A 的简介" || b.Prompts[0].Body != "B 的正文" {
		t.Fatalf("independent changes lost: %+v", b.Prompts[0])
	}
	items, err = a.SyncIncomingV2()
	if err != nil {
		t.Fatal(err)
	}
	for _, item := range items {
		if item.Kind == "prompt" && item.Status == "ready" {
			if err := a.ApplySync(item.ID, nil); err != nil {
				t.Fatal(err)
			}
		}
	}
	if _, err := a.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	items, err = a.SyncIncomingV2()
	if err != nil {
		t.Fatal(err)
	}
	for _, item := range items {
		if item.Kind == "prompt" && item.Status == "ready" {
			if err := a.ApplySync(item.ID, nil); err != nil {
				t.Fatal(err)
			}
		}
	}
	items, err = a.SyncIncomingV2()
	if err != nil {
		t.Fatal(err)
	}
	var graphEvent string
	for _, item := range items {
		if item.Kind == "graph" {
			if item.Status != "ready" {
				t.Fatalf("metadata should not block graph import: %+v", item)
			}
			graphEvent = item.ID
		}
	}
	if graphEvent == "" {
		t.Fatalf("graph event missing: %+v", items)
	}
	if err := a.ApplySync(graphEvent, nil); err != nil {
		t.Fatal(err)
	}
	for attempt := 0; attempt < 20; attempt++ {
		for _, s := range []*Store{a, b} {
			if _, err := s.ScanSyncV2(); err != nil {
				t.Fatal(err)
			}
			for step := 0; step < 10; step++ {
				pending, err := s.SyncIncomingV2()
				if err != nil {
					t.Fatal(err)
				}
				var next string
				for _, item := range pending {
					if item.Status == "conflict" || item.Status == "error" {
						t.Fatalf("independent changes requested confirmation: %+v", item)
					}
					if item.Status == "ready" && next == "" {
						next = item.ID
					}
				}
				if next == "" {
					break
				}
				if err := s.ApplySync(next, nil); err != nil {
					t.Fatal(err)
				}
			}
		}
	}
	for _, s := range []*Store{a, b} {
		result, err := s.ScanSyncV2()
		if err != nil || result.Sent != 0 {
			t.Fatalf("independent changes did not settle: %+v %v", result, err)
		}
		if s.Prompts[0].Summary != "A 的简介" || s.Prompts[0].Body != "B 的正文" {
			t.Fatalf("merged prompt differs: %+v", s.Prompts[0])
		}
		promptID := s.Prompts[0].ID
		if err := s.LoadRevisions(&promptID); err != nil || len(s.Revisions) != 2 {
			t.Fatalf("version tree differs: revisions=%d err=%v", len(s.Revisions), err)
		}
	}
}
