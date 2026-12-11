package store

import (
	"os"
	"path/filepath"
	"testing"
)

func TestFullSnapshotReplacesLibraryAndIsolatesOldEvents(t *testing.T) {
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
	deviceB, err := b.syncDeviceID()
	if err != nil {
		t.Fatal(err)
	}
	oldID, err := b.CreateDraftPrompt(nil, "仅本机")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := b.Commit(oldID, "", "", ""); err != nil {
		t.Fatal(err)
	}
	if _, err := b.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	folder, err := a.AddFolder("共享文件夹", nil)
	if err != nil {
		t.Fatal(err)
	}
	prompt, err := a.CreateDraftPrompt(&folder, "来源提示词")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := a.Commit(prompt, "", "", ""); err != nil {
		t.Fatal(err)
	}
	snapshot, err := a.PublishFullSnapshot()
	if err != nil {
		t.Fatal(err)
	}
	items, err := b.ListFullSnapshots()
	if err != nil || len(items) != 1 || items[0].ID != snapshot.ID {
		t.Fatalf("list = %+v, %v", items, err)
	}
	pending, err := b.PendingFullSnapshot()
	if err != nil || pending == nil || pending.ID != snapshot.ID {
		t.Fatalf("pending = %+v, %v", pending, err)
	}
	if result, err := b.ScanSyncV2(); err != nil || result.Received != 0 {
		t.Fatalf("incremental scan continued before confirmation: %+v, %v", result, err)
	}
	if _, err := b.ApplyFullSnapshot(snapshot.ID); err != nil {
		t.Fatal(err)
	}
	if len(b.Prompts) != 1 || b.Prompts[0].Title != "来源提示词" || len(b.Folders) != 1 {
		t.Fatalf("library not replaced: prompts=%+v folders=%+v", b.Prompts, b.Folders)
	}
	newDevice, err := b.syncDeviceID()
	if err != nil || newDevice != deviceB {
		t.Fatalf("device changed: %s, %v", newDevice, err)
	}
	c, err := b.ActiveSyncChannel()
	if err != nil || c.Epoch != snapshot.ID || c.Path != shared {
		t.Fatalf("channel = %+v, %v", c, err)
	}
	if _, err := b.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	if _, err := a.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	if _, err := b.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	if len(b.Prompts) != 1 {
		t.Fatalf("old event returned: %+v", b.Prompts)
	}
	if _, err := b.CreateDraftPrompt(nil, "快照后的增量"); err != nil {
		t.Fatal(err)
	}
	if _, err := b.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	if _, err := a.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	for attempt := 0; attempt < 10; attempt++ {
		items, err := a.SyncIncomingV2()
		if err != nil {
			t.Fatal(err)
		}
		var ready *SyncIncoming
		for i := range items {
			if items[i].Status == "ready" {
				ready = &items[i]
				break
			}
		}
		if ready == nil {
			break
		}
		if err := a.ApplySync(ready.ID, nil); err != nil {
			t.Fatal(err)
		}
	}
	if len(a.Prompts) != 2 {
		t.Fatalf("post-snapshot change missing: %+v", a.Prompts)
	}
}

func TestFullSnapshotRejectsCorruptFileWithoutChangingLibrary(t *testing.T) {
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
	id, err := b.CreateDraftPrompt(nil, "保留本机")
	if err != nil {
		t.Fatal(err)
	}
	snapshot, err := a.PublishFullSnapshot()
	if err != nil {
		t.Fatal(err)
	}
	c, err := b.ActiveSyncChannel()
	if err != nil {
		t.Fatal(err)
	}
	dir, err := snapshotDirectory(c, snapshot.Device, snapshot.ID)
	if err != nil {
		t.Fatal(err)
	}
	file := filepath.Join(dir, "prompts.sqlite")
	content, err := os.ReadFile(file)
	if err != nil {
		t.Fatal(err)
	}
	content[len(content)-1] ^= 0x01
	if err := os.WriteFile(file, content, 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err := b.ApplyFullSnapshot(snapshot.ID); err == nil {
		t.Fatal("corrupt snapshot accepted")
	}
	if len(b.Prompts) != 1 || b.Prompts[0].ID != id {
		t.Fatalf("local library changed: %+v", b.Prompts)
	}
}

func TestFullSnapshotFromSwift(t *testing.T) {
	root := os.Getenv("PROMPTSHELF_FULL_CROSS_ROOT")
	if root == "" {
		t.Skip("cross-language fixture not configured")
	}
	shared := filepath.Join(root, "shared")
	receiver := openTestStore(t, filepath.Join(root, "go-receiver"))
	if _, err := receiver.ConfigureSync("cloud", shared); err != nil {
		t.Fatal(err)
	}
	items, err := receiver.ListFullSnapshots()
	if err != nil || len(items) == 0 {
		t.Fatalf("Mac snapshot missing: %v", err)
	}
	if _, err := receiver.ApplyFullSnapshot(items[0].ID); err != nil {
		t.Fatal(err)
	}
	if len(receiver.Prompts) != 1 || receiver.Prompts[0].Title != "Swift完整快照" {
		t.Fatalf("Mac snapshot not applied: %+v", receiver.Prompts)
	}
	if _, err := receiver.CreateDraftPrompt(nil, "Go完整快照"); err != nil {
		t.Fatal(err)
	}
	if _, err := receiver.PublishFullSnapshot(); err != nil {
		t.Fatal(err)
	}
}
