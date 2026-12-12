package store

import (
	"os"
	"path/filepath"
	"testing"
)

func TestMailboxIsDefaultAndIgnoresLegacyInbox(t *testing.T) {
	root := t.TempDir()
	shared := filepath.Join(root, "shared")
	if err := os.MkdirAll(shared, 0o755); err != nil {
		t.Fatal(err)
	}
	s := openTestStore(t, filepath.Join(root, "store"))
	c, err := s.ConfigureSync("cloud", shared)
	if err != nil {
		t.Fatal(err)
	}
	if got := MailboxFolderStatus(c); got != "green" {
		t.Fatalf("v3 status = %q", got)
	}
	if _, err := os.Stat(filepath.Join(filepath.Join(shared, "PromptShelfSync", "v1"), "manifest.json")); !os.IsNotExist(err) {
		t.Fatalf("new setup wrote legacy manifest: %v", err)
	}
	if err := s.db.Exec("INSERT INTO sync_inbox(channel_id,event_id,kind,object_id,base_json,data_json,status,reason) VALUES (?, 'old-event', 'prompt', 'old-object', 'null', 'null', 'error', 'legacy failure')", c.ID); err != nil {
		t.Fatal(err)
	}
	if _, err := s.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	items, err := s.SyncIncomingV2()
	if err != nil {
		t.Fatal(err)
	}
	if len(items) != 0 {
		t.Fatalf("legacy inbox appeared: %+v", items)
	}
	if err := s.ApplySync("old-event", nil); err == nil {
		t.Fatal("legacy event was accepted")
	}
}

func TestMailboxUpgradesExistingChannelWithoutSwitch(t *testing.T) {
	root := t.TempDir()
	shared := filepath.Join(root, "shared")
	legacy := filepath.Join(filepath.Join(shared, "PromptShelfSync", "v1"), "manifest.json")
	if err := os.MkdirAll(filepath.Dir(legacy), 0o755); err != nil {
		t.Fatal(err)
	}
	const channelID = "11111111-1111-4111-8111-111111111111"
	if err := os.WriteFile(legacy, []byte(`{"version":"1","channel":"`+channelID+`"}`), 0o644); err != nil {
		t.Fatal(err)
	}
	s := openTestStore(t, filepath.Join(root, "store"))
	if err := s.db.Exec("INSERT INTO sync_channels(id,kind,path,active) VALUES (?, 'cloud', ?, 1)", channelID, shared); err != nil {
		t.Fatal(err)
	}
	if _, err := s.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	c, err := s.ActiveSyncChannel()
	if err != nil {
		t.Fatal(err)
	}
	if got := MailboxFolderStatus(c); got != "green" {
		t.Fatalf("upgraded status = %q", got)
	}
	if c.ID != channelID {
		t.Fatalf("channel changed to %q", c.ID)
	}
}

func TestMailboxConfigureUsesLegacyChannelOnlyForMigration(t *testing.T) {
	root := t.TempDir()
	shared := filepath.Join(root, "shared")
	legacy := filepath.Join(shared, "PromptShelfSync", "v1", "manifest.json")
	if err := os.MkdirAll(filepath.Dir(legacy), 0o755); err != nil { t.Fatal(err) }
	const channelID = "22222222-2222-4222-8222-222222222222"
	original := []byte(`{"version":"1","channel":"`+channelID+`"}`)
	if err := os.WriteFile(legacy, original, 0o644); err != nil { t.Fatal(err) }
	s := openTestStore(t, filepath.Join(root, "store"))
	c, err := s.ConfigureSync("cloud", shared)
	if err != nil { t.Fatal(err) }
	if c.ID != channelID || MailboxFolderStatus(c) != "green" { t.Fatalf("migration channel=%+v", c) }
	if after, err := os.ReadFile(legacy); err != nil || string(after) != string(original) { t.Fatalf("legacy manifest changed: %v", err) }
}

func TestMailboxMissingShareDoesNotRecreateIt(t *testing.T) {
	root := t.TempDir()
	shared := filepath.Join(root, "shared")
	if err := os.MkdirAll(shared, 0o755); err != nil {
		t.Fatal(err)
	}
	s := openTestStore(t, filepath.Join(root, "store"))
	if _, err := s.ConfigureSync("cloud", shared); err != nil {
		t.Fatal(err)
	}
	if err := os.RemoveAll(shared); err != nil {
		t.Fatal(err)
	}
	if _, err := s.ScanSyncV2(); err == nil {
		t.Fatal("missing share was accepted")
	}
	if _, err := os.Stat(shared); !os.IsNotExist(err) {
		t.Fatalf("missing share recreated: %v", err)
	}
}

func TestFullSnapshotDoesNotWriteLegacyGraphObjects(t *testing.T) {
	root := t.TempDir()
	shared := filepath.Join(root, "shared")
	if err := os.MkdirAll(shared, 0o755); err != nil {
		t.Fatal(err)
	}
	s := openTestStore(t, filepath.Join(root, "store"))
	if _, err := s.ConfigureSync("cloud", shared); err != nil {
		t.Fatal(err)
	}
	id, err := s.CreateDraftPrompt(nil, "完整快照")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.Commit(id, "v1", "", ""); err != nil {
		t.Fatal(err)
	}
	if _, err := s.PublishFullSnapshot(); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(shared, "PromptShelfSync", "v2")); !os.IsNotExist(err) {
		t.Fatalf("full snapshot wrote legacy v2 data: %v", err)
	}
}

func TestMailboxCoalescesAndCleansAfterApply(t *testing.T) {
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
	name := "快照测试"
	folderID, err := a.AddFolder("同步文件夹", nil)
	if err != nil {
		t.Fatal(err)
	}
	promptID, err := a.CreateDraftPrompt(&folderID, name)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = a.Commit(promptID, "v1", "", ""); err != nil {
		t.Fatal(err)
	}
	if _, err = a.ScanMailbox(); err != nil {
		t.Fatal(err)
	}
	device, err := a.syncDeviceID()
	if err != nil {
		t.Fatal(err)
	}
	c, err := a.ActiveSyncChannel()
	if err != nil {
		t.Fatal(err)
	}
	object, err := a.syncObjectID("prompt", promptID)
	if err != nil {
		t.Fatal(err)
	}
	slot := mailboxSlot(c, device, "prompt", object)
	if _, err = os.Stat(slot); err != nil {
		t.Fatal(err)
	}
	if _, err = b.ScanMailbox(); err != nil {
		t.Fatal(err)
	}
	if len(b.Folders) != 1 || b.Folders[0].Name != "同步文件夹" {
		t.Fatalf("remote folders=%+v", b.Folders)
	}
	if count, err := b.db.QueryInt("SELECT COUNT(*) FROM revisions"); err != nil || count != 1 {
		t.Fatalf("remote revisions=%d err=%v", count, err)
	}
	if _, err = a.ScanMailbox(); err != nil {
		t.Fatal(err)
	}
	if _, err = os.Stat(slot); !os.IsNotExist(err) {
		t.Fatalf("pending slot not cleaned: %v", err)
	}
	if _, err = b.ScanMailbox(); err != nil {
		t.Fatal(err)
	}
	receipts, err := filepath.Glob(filepath.Join(mailboxRoot(c), "receipts", "*", "*", "prompt", "*.json"))
	if err != nil || len(receipts) != 0 {
		t.Fatalf("acknowledged receipts not cleaned: %v err=%v", receipts, err)
	}
	if _, err = a.SaveDraft(promptID, name, "第一次修改", "", nil); err != nil {
		t.Fatal(err)
	}
	if _, err = a.ScanMailbox(); err != nil {
		t.Fatal(err)
	}
	first, err := os.ReadFile(slot)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = a.SaveDraft(promptID, name, "第二次修改", "", nil); err != nil {
		t.Fatal(err)
	}
	if _, err = a.ScanMailbox(); err != nil {
		t.Fatal(err)
	}
	second, err := os.ReadFile(slot)
	if err != nil {
		t.Fatal(err)
	}
	if string(first) == string(second) {
		t.Fatal("pending snapshot was not replaced")
	}
	files, err := filepath.Glob(filepath.Join(filepath.Dir(slot), "*.json"))
	if err != nil || len(files) != 1 {
		t.Fatalf("prompt pending files=%v err=%v", files, err)
	}
	if _, err = b.ScanMailbox(); err != nil {
		t.Fatal(err)
	}
	if _, err = a.ScanMailbox(); err != nil {
		t.Fatal(err)
	}
	if _, err = os.Stat(slot); !os.IsNotExist(err) {
		t.Fatalf("latest snapshot not cleaned: %v", err)
	}
	if b.Prompts[0].Body != "第二次修改" {
		t.Fatalf("receiver body=%q", b.Prompts[0].Body)
	}
}

func TestMailboxConflictChoiceConverges(t *testing.T) {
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
	id, err := a.CreateDraftPrompt(nil, "冲突")
	if err != nil {
		t.Fatal(err)
	}
	if _, err = a.Commit(id, "v1", "", ""); err != nil {
		t.Fatal(err)
	}
	for _, s := range []*Store{a, b, a} {
		if _, err = s.ScanMailbox(); err != nil {
			t.Fatal(err)
		}
	}
	object, err := a.syncObjectID("prompt", id)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = a.SaveDraft(id, "冲突", "Mac 内容", "", nil); err != nil {
		t.Fatal(err)
	}
	if _, err = b.SaveDraft(b.Prompts[0].ID, "冲突", "Windows 内容", "", nil); err != nil {
		t.Fatal(err)
	}
	for _, s := range []*Store{a, b, a} {
		if _, err = s.ScanMailbox(); err != nil {
			t.Fatal(err)
		}
	}
	items, err := b.MailboxIncoming()
	if err != nil || len(items) != 1 || items[0].Status != "conflict" {
		t.Fatalf("receiver conflicts=%+v err=%v", items, err)
	}
	if err = b.ResolveMailbox("mailbox:prompt:"+object, true); err != nil {
		t.Fatal(err)
	}
	for attempt := 0; attempt < 3; attempt++ {
		if _, err = a.ScanMailbox(); err != nil {
			t.Fatal(err)
		}
		if _, err = b.ScanMailbox(); err != nil {
			t.Fatal(err)
		}
	}
	for _, s := range []*Store{a, b} {
		if s.Prompts[0].Body != "Mac 内容" {
			t.Fatalf("body after resolution=%q", s.Prompts[0].Body)
		}
		items, err = s.MailboxIncoming()
		if err != nil || len(items) != 0 {
			t.Fatalf("remaining issues=%+v err=%v", items, err)
		}
	}
	if _, err = a.SaveDraft(id, "冲突", "保留本机内容", "", nil); err != nil {
		t.Fatal(err)
	}
	if _, err = b.SaveDraft(b.Prompts[0].ID, "冲突", "另一台内容", "", nil); err != nil {
		t.Fatal(err)
	}
	for _, s := range []*Store{a, b, a} {
		if _, err = s.ScanMailbox(); err != nil {
			t.Fatal(err)
		}
	}
	if err = a.ResolveMailbox("mailbox:prompt:"+object, false); err != nil {
		t.Fatal(err)
	}
	for attempt := 0; attempt < 3; attempt++ {
		if _, err = b.ScanMailbox(); err != nil {
			t.Fatal(err)
		}
		if _, err = a.ScanMailbox(); err != nil {
			t.Fatal(err)
		}
	}
	if a.Prompts[0].Body != "保留本机内容" || b.Prompts[0].Body != "保留本机内容" {
		t.Fatalf("local choice did not converge: a=%q b=%q", a.Prompts[0].Body, b.Prompts[0].Body)
	}
}

func TestMailboxInvalidFileRecoversWithoutPersistentIssue(t *testing.T) {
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
	id, err := a.CreateDraftPrompt(nil, "恢复测试")
	if err != nil {
		t.Fatal(err)
	}
	if _, err = a.Commit(id, "v1", "", ""); err != nil {
		t.Fatal(err)
	}
	if _, err = a.ScanMailbox(); err != nil {
		t.Fatal(err)
	}
	channel, err := a.ActiveSyncChannel()
	if err != nil {
		t.Fatal(err)
	}
	device, err := a.syncDeviceID()
	if err != nil {
		t.Fatal(err)
	}
	object, err := a.syncObjectID("prompt", id)
	if err != nil {
		t.Fatal(err)
	}
	slot := mailboxSlot(channel, device, "prompt", object)
	if err = os.WriteFile(slot, []byte("broken"), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err = b.ScanMailbox(); err != nil {
		t.Fatal(err)
	}
	issues, err := b.MailboxIncoming()
	if err != nil || len(issues) != 1 || issues[0].Status != "error" {
		t.Fatalf("issues=%+v err=%v", issues, err)
	}
	if err = os.Remove(slot); err != nil {
		t.Fatal(err)
	}
	if _, err = b.ScanMailbox(); err != nil {
		t.Fatal(err)
	}
	issues, err = b.MailboxIncoming()
	if err != nil || len(issues) != 0 {
		t.Fatalf("stale issues=%+v err=%v", issues, err)
	}
	if _, err = a.ScanMailbox(); err != nil {
		t.Fatal(err)
	}
	if _, err = b.ScanMailbox(); err != nil {
		t.Fatal(err)
	}
	if len(b.Prompts) != 1 || b.Prompts[0].Title != "恢复测试" {
		t.Fatalf("recovered prompts=%+v", b.Prompts)
	}
}

func TestMailboxCrossProtocol(t *testing.T) {
	root := os.Getenv("PROMPTSHELF_MAILBOX_CROSS_ROOT")
	if root == "" {
		t.Skip("cross-platform harness only")
	}
	mode := os.Getenv("PROMPTSHELF_MAILBOX_CROSS_MODE")
	shared := filepath.Join(root, "shared")
	if err := os.MkdirAll(shared, 0o755); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(root, "go.sqlite")
	s, err := OpenStore(path, false)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	if _, err = s.ConfigureSync("cloud", shared); err != nil {
		t.Fatal(err)
	}
	switch mode {
	case "go-send":
		id, err := s.CreateDraftPrompt(nil, "Go 邮箱测试")
		if err != nil {
			t.Fatal(err)
		}
		if _, err = s.SaveDraft(id, "Go 邮箱测试", "来自 Go 的完整正文", "跨端", nil); err != nil {
			t.Fatal(err)
		}
		if _, err = s.Commit(id, "Go v1", "", ""); err != nil {
			t.Fatal(err)
		}
		if _, err = s.ScanMailbox(); err != nil {
			t.Fatal(err)
		}
	case "go-receive":
		if _, err = s.ScanMailbox(); err != nil {
			t.Fatal(err)
		}
		if len(s.Prompts) != 1 || s.Prompts[0].Body != "来自 Swift 的完整正文" {
			t.Fatalf("received prompts=%+v", s.Prompts)
		}
		if count, err := s.db.QueryInt("SELECT COUNT(*) FROM revisions"); err != nil || count != 1 {
			t.Fatalf("revisions=%d err=%v", count, err)
		}
	case "go-ack":
		if _, err = s.ScanMailbox(); err != nil {
			t.Fatal(err)
		}
		files, err := filepath.Glob(filepath.Join(shared, "PromptShelfSync", "v3", "pending", "*", "prompt", "*.json"))
		if err != nil || len(files) != 0 {
			t.Fatalf("pending files=%v err=%v", files, err)
		}
	default:
		t.Fatalf("invalid cross mode %q", mode)
	}
}
