package store

import (
	"os"
	"path/filepath"
	"testing"
)

func TestGraphDeletionConvergesWithoutEcho(t *testing.T) {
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
	promptID, err := a.CreateDraftPrompt(nil, "测试删除")
	if err != nil {
		t.Fatal(err)
	}
	revisionID, err := a.Commit(promptID, "v1", "", "")
	if err != nil {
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
	if count, err := b.Database().QueryInt("SELECT COUNT(*) FROM revisions"); err != nil || count != 1 {
		t.Fatalf("initial import revisions=%d err=%v", count, err)
	}
	if err := a.Database().Transaction(func() error {
		if err := a.Database().Exec("UPDATE branches SET tip_id=NULL WHERE prompt_id=?", promptID); err != nil {
			return err
		}
		if err := a.Database().Exec("UPDATE prompts SET base_revision_id=NULL WHERE id=?", promptID); err != nil {
			return err
		}
		return a.Database().Exec("DELETE FROM revisions WHERE id=?", revisionID)
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := a.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	if _, err := b.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	items, err := b.SyncIncomingV2()
	if err != nil {
		t.Fatal(err)
	}
	var deletionID string
	for _, item := range items {
		if item.Kind == "graph" && item.Status == "ready" {
			deletionID = item.ID
		}
	}
	if deletionID == "" {
		t.Fatalf("missing ready deletion: %+v", items)
	}
	if err := b.ApplySync(deletionID, nil); err != nil {
		t.Fatal(err)
	}
	if count, err := b.Database().QueryInt("SELECT COUNT(*) FROM revisions"); err != nil || count != 0 {
		t.Fatalf("remote deletion not applied: revisions=%d err=%v", count, err)
	}
	for attempt := 0; attempt < 10; attempt++ {
		for _, s := range []*Store{a, b} {
			result, err := s.ScanSyncV2()
			if err != nil || result.Sent != 0 {
				t.Fatalf("scan %d sent echo: %+v err=%v", attempt, result, err)
			}
		}
	}
	branchID, err := a.Database().QueryInt("SELECT id FROM branches WHERE prompt_id=?", promptID)
	if err != nil {
		t.Fatal(err)
	}
	if err := a.Database().Transaction(func() error {
		if err := a.Database().Exec("INSERT INTO revisions(id,prompt_id,number,title,body,tags,created_at,branch_id,version_name) VALUES (?,?,1,'测试删除','恢复正文','',0,?,'v1')", revisionID, promptID, branchID); err != nil {
			return err
		}
		if err := a.Database().Exec("UPDATE branches SET tip_id=? WHERE id=?", revisionID, branchID); err != nil {
			return err
		}
		return a.Database().Exec("UPDATE prompts SET base_revision_id=? WHERE id=?", revisionID, promptID)
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := a.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	if _, err := b.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	items, err = b.SyncIncomingV2()
	if err != nil {
		t.Fatal(err)
	}
	var restoreID string
	for _, item := range items {
		if item.Kind == "graph" && item.Status == "ready" {
			restoreID = item.ID
		}
	}
	if restoreID == "" {
		t.Fatalf("missing ready restoration: %+v", items)
	}
	if err := b.ApplySync(restoreID, nil); err != nil {
		t.Fatal(err)
	}
	if count, err := b.Database().QueryInt("SELECT COUNT(*) FROM revisions WHERE body='恢复正文'"); err != nil || count != 1 {
		t.Fatalf("restoration with retained mapping failed: count=%d err=%v", count, err)
	}
	for attempt := 0; attempt < 10; attempt++ {
		for _, s := range []*Store{a, b} {
			result, err := s.ScanSyncV2()
			if err != nil || result.Sent != 0 {
				t.Fatalf("restoration scan %d sent echo: %+v err=%v", attempt, result, err)
			}
		}
	}
	remoteRevisionID, err := b.Database().QueryInt("SELECT id FROM revisions WHERE body='恢复正文'")
	if err != nil {
		t.Fatal(err)
	}
	if err := b.Database().Exec("UPDATE revisions SET body='B 离线编辑' WHERE id=?", remoteRevisionID); err != nil {
		t.Fatal(err)
	}
	if err := a.Database().Transaction(func() error {
		if err := a.Database().Exec("UPDATE branches SET tip_id=NULL WHERE prompt_id=?", promptID); err != nil {
			return err
		}
		if err := a.Database().Exec("UPDATE prompts SET base_revision_id=NULL WHERE id=?", promptID); err != nil {
			return err
		}
		return a.Database().Exec("DELETE FROM revisions WHERE id=?", revisionID)
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := a.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	if _, err := b.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	items, err = b.SyncIncomingV2()
	if err != nil {
		t.Fatal(err)
	}
	var deletionConflict SyncIncoming
	for _, item := range items {
		if item.Kind == "graph" && item.Status == "conflict" && len(item.Conflicts) > 0 {
			deletionConflict = item
			break
		}
	}
	if deletionConflict.ID == "" || deletionConflict.Remote[deletionConflict.Conflicts[0]] != "已删除" {
		t.Fatalf("delete/edit conflict missing: %+v", items)
	}
	if err := b.ApplySync(deletionConflict.ID, deletionConflict.Conflicts); err != nil {
		t.Fatal(err)
	}
	if count, err := b.Database().QueryInt("SELECT COUNT(*) FROM revisions"); err != nil || count != 0 {
		t.Fatalf("chosen remote deletion not applied: count=%d err=%v", count, err)
	}
	if _, err := a.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	items, err = a.SyncIncomingV2()
	if err != nil {
		t.Fatal(err)
	}
	var editConflictID string
	for _, item := range items {
		if item.Kind == "graph" && item.Status == "conflict" && len(item.Conflicts) > 0 {
			editConflictID = item.ID
			break
		}
	}
	if editConflictID == "" {
		t.Fatalf("edit/delete conflict missing: %+v", items)
	}
	if err := a.ApplySync(editConflictID, nil); err != nil {
		t.Fatal(err)
	}
	for attempt := 0; attempt < 20; attempt++ {
		if _, err := a.ScanSyncV2(); err != nil {
			t.Fatal(err)
		}
		if _, err := b.ScanSyncV2(); err != nil {
			t.Fatal(err)
		}
		for _, s := range []*Store{a, b} {
			incoming, err := s.SyncIncomingV2()
			if err != nil {
				t.Fatal(err)
			}
			for _, item := range incoming {
				if item.Kind == "graph" && item.Status == "ready" {
					if err := s.ApplySync(item.ID, nil); err != nil {
						t.Fatal(err)
					}
				}
			}
		}
	}
	for _, s := range []*Store{a, b} {
		if count, err := s.Database().QueryInt("SELECT COUNT(*) FROM revisions"); err != nil || count != 0 {
			t.Fatalf("resolved deletion did not converge: count=%d err=%v", count, err)
		}
		if count, err := s.Database().QueryInt("SELECT COUNT(*) FROM branches"); err != nil || count != 1 {
			t.Fatalf("resolved deletion created a branch: count=%d err=%v", count, err)
		}
		result, err := s.ScanSyncV2()
		if err != nil || result.Sent != 0 {
			t.Fatalf("resolved deletion still echoes: %+v err=%v", result, err)
		}
	}
}
