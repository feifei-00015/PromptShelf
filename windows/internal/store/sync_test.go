package store

import (
	"fmt"
	"os"
	"path/filepath"
	"testing"
)

func TestSyncFolderStatus(t *testing.T) {
	if got := SyncFolderStatus(nil); got != "" {
		t.Fatalf("inactive status = %q", got)
	}
	shared := t.TempDir()
	s := openTestStore(t, filepath.Join(t.TempDir(), "store"))
	channel, err := s.ConfigureSync("cloud", shared)
	if err != nil {
		t.Fatal(err)
	}
	if got := SyncFolderStatus(channel); got != "green" {
		t.Fatalf("configured status = %q", got)
	}
	if err := os.WriteFile(filepath.Join(syncRoot(shared), "manifest.json"), []byte(`{"version":"1","channel":"wrong"}`), 0o644); err != nil {
		t.Fatal(err)
	}
	if got := SyncFolderStatus(channel); got != "red" {
		t.Fatalf("mismatched manifest status = %q", got)
	}
	if got := SyncFolderStatus(&SyncChannel{ID: channel.ID, Path: filepath.Join(shared, "missing")}); got != "red" {
		t.Fatalf("missing folder status = %q", got)
	}
}

func TestSyncImportAvoidsReusedLocalIDs(t *testing.T) {
	root := t.TempDir()
	shared := filepath.Join(root, "shared")
	if err := os.MkdirAll(shared, 0o755); err != nil {
		t.Fatal(err)
	}
	a := openTestStore(t, filepath.Join(root, "a"))
	b := openTestStore(t, filepath.Join(root, "b"))
	if _, err := a.ConfigureSync("cloud", shared); err != nil {
		t.Fatal(err)
	}
	if _, err := b.ConfigureSync("cloud", shared); err != nil {
		t.Fatal(err)
	}
	for _, kind := range []string{"folder", "prompt", "branch", "revision"} {
		if err := b.db.Exec("INSERT INTO sync_objects(kind,local_id,object_id) VALUES (?,1,?)", kind, kind+"-old"); err != nil {
			t.Fatal(err)
		}
	}
	folder, err := a.AddFolder("重新导入", nil)
	if err != nil {
		t.Fatal(err)
	}
	prompt, err := a.CreateDraftPrompt(&folder, "重新导入")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := a.Commit(prompt, "", "", ""); err != nil {
		t.Fatal(err)
	}
	if _, err := a.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	if _, err := b.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	for _, kind := range []string{"folder", "prompt", "graph"} {
		items, err := b.SyncIncomingV2()
		if err != nil {
			t.Fatal(err)
		}
		for _, item := range items {
			if item.Kind == kind && item.Status == "ready" {
				if err := b.ApplySync(item.ID, nil); err != nil {
					t.Fatal(err)
				}
			}
		}
	}
	if len(b.Folders) != 1 || b.Folders[0].ID != 2 || len(b.Prompts) != 1 || b.Prompts[0].ID != 2 {
		t.Fatalf("import reused historical ID: folders=%+v prompts=%+v", b.Folders, b.Prompts)
	}
	if err := b.LoadRevisions(&b.Prompts[0].ID); err != nil {
		t.Fatal(err)
	}
	if len(b.Revisions) != 1 || b.Revisions[0].ID != 2 || len(b.Branches) != 1 || b.Branches[0].ID != 2 {
		t.Fatalf("graph import reused historical ID: revisions=%+v branches=%+v", b.Revisions, b.Branches)
	}
}

func TestLocalCreationAvoidsReusedSyncIDs(t *testing.T) {
	s := openTestStore(t, filepath.Join(t.TempDir(), "store"))
	for _, kind := range []string{"folder", "prompt", "branch", "revision"} {
		if err := s.db.Exec("INSERT INTO sync_objects(kind,local_id,object_id) VALUES (?,1,?)", kind, kind+"-old"); err != nil {
			t.Fatal(err)
		}
	}
	folder, err := s.AddFolder("本地新建", nil)
	if err != nil {
		t.Fatal(err)
	}
	prompt, err := s.CreateDraftPrompt(&folder, "本地新建")
	if err != nil {
		t.Fatal(err)
	}
	revision, err := s.Commit(prompt, "", "", "")
	if err != nil {
		t.Fatal(err)
	}
	if folder != 2 || prompt != 2 || revision != 2 {
		t.Fatalf("local creation reused historical IDs: folder=%d prompt=%d revision=%d", folder, prompt, revision)
	}
}

func TestSyncRescanClearsOnlyResolvedFileErrors(t *testing.T) {
	root := t.TempDir()
	s := openTestStore(t, filepath.Join(root, "store"))
	shared := filepath.Join(root, "shared")
	if err := os.MkdirAll(shared, 0o755); err != nil {
		t.Fatal(err)
	}
	c, err := s.ConfigureSync("cloud", shared)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	if err := s.db.Exec("INSERT INTO sync_inbox(channel_id,event_id,kind,object_id,base_json,data_json,status,reason) VALUES (?, 'invalid:old-v1.json', '', '', 'null', 'null', 'error', 'read P:')", c.ID); err != nil {
		t.Fatal(err)
	}
	if err := s.db.Exec("INSERT INTO sync_graph_inbox(channel_id,event_id,prompt_id,base,head,status,reason) VALUES (?, 'invalid:old-v2.json', '', '', '', 'error', 'read P:')", c.ID); err != nil {
		t.Fatal(err)
	}
	v1File := filepath.Join(syncRoot(shared), "events", "remote", "broken-v1.json")
	v2File := filepath.Join(graphRoot(c), "events", "remote", "broken-v2.json")
	for _, path := range []string{v1File, v2File} {
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte("{"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := s.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	for _, table := range []string{"sync_inbox", "sync_graph_inbox"} {
		var stale, current int
		if err := s.db.QueryRow("SELECT count(*) FROM "+table+" WHERE channel_id=? AND status='error' AND reason='read P:'", c.ID).Scan(&stale); err != nil {
			t.Fatal(err)
		}
		if err := s.db.QueryRow("SELECT count(*) FROM "+table+" WHERE channel_id=? AND status='error'", c.ID).Scan(&current); err != nil {
			t.Fatal(err)
		}
		if stale != 0 || current != 1 {
			t.Fatalf("%s: stale=%d current=%d", table, stale, current)
		}
	}
	for _, path := range []string{v1File, v2File} {
		if err := os.Remove(path); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := s.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	for _, table := range []string{"sync_inbox", "sync_graph_inbox"} {
		var errors int
		if err := s.db.QueryRow("SELECT count(*) FROM "+table+" WHERE channel_id=? AND status='error'", c.ID).Scan(&errors); err != nil {
			t.Fatal(err)
		}
		if errors != 0 {
			t.Fatalf("%s: %d resolved errors remain", table, errors)
		}
	}
}

func TestSyncRoundTripConflictAndChannelSwitch(t *testing.T) {
	root := t.TempDir()
	a := openTestStore(t, filepath.Join(root, "a"))
	b := openTestStore(t, filepath.Join(root, "b"))
	shared := filepath.Join(root, "shared")
	if err := os.MkdirAll(shared, 0o755); err != nil {
		t.Fatal(err)
	}
	if _, err := a.ConfigureSync("cloud", shared); err != nil {
		t.Fatal(err)
	}
	if _, err := b.ConfigureSync("tailscale", shared); err != nil {
		t.Fatal(err)
	}
	folderID, err := a.AddFolder("同步文件夹", nil)
	if err != nil {
		t.Fatal(err)
	}
	promptID, err := a.CreateDraftPrompt(&folderID, "同步标题")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := a.SaveDraft(promptID, "同步标题", "来自 A", "tag", nil); err != nil {
		t.Fatal(err)
	}
	sent, err := a.ScanSync()
	if err != nil || sent.Sent != 2 {
		t.Fatalf("send: %+v %v", sent, err)
	}
	received, err := b.ScanSync()
	if err != nil || received.Received != 2 {
		t.Fatalf("receive: %+v %v", received, err)
	}
	if len(b.Prompts) != 0 {
		t.Fatal("remote change applied before confirmation")
	}
	items, err := b.SyncIncoming()
	if err != nil {
		t.Fatal(err)
	}
	for _, item := range items {
		if item.Conflicts == nil {
			t.Fatalf("incoming conflicts must be an empty array, not null: %+v", item)
		}
		if item.Kind == "prompt" && item.Status != "waiting" {
			t.Fatalf("prompt should wait for folder: %+v", item)
		}
	}
	for _, item := range items {
		if item.Kind == "folder" {
			if err := b.ApplySync(item.ID, nil); err != nil {
				t.Fatal(err)
			}
		}
	}
	items, err = b.SyncIncoming()
	if err != nil {
		t.Fatal(err)
	}
	located, err := b.SyncIncomingV2()
	if err != nil {
		t.Fatal(err)
	}
	for _, item := range located {
		if item.Kind == "prompt" && (item.FolderID == nil || *item.FolderID != fmt.Sprint(b.Folders[0].ID)) {
			t.Fatalf("prompt location missing after folder arrived: %+v", item)
		}
	}
	for _, item := range items {
		if item.Kind == "prompt" && item.Status != "ready" {
			t.Fatalf("prompt should be ready: %+v", item)
		}
	}
	for _, item := range items {
		if item.Kind == "prompt" {
			if err := b.ApplySync(item.ID, nil); err != nil {
				t.Fatal(err)
			}
		}
	}
	if len(b.Prompts) != 1 || b.Prompts[0].Body != "来自 A" {
		t.Fatalf("imported prompts: %+v", b.Prompts)
	}
	repeated, err := b.ScanSync()
	if err != nil || repeated.Sent != 0 || repeated.Received != 0 {
		t.Fatalf("repeat: %+v %v", repeated, err)
	}
	if _, err := a.SaveDraft(promptID, "同步标题", "来自 A2", "tag", nil); err != nil {
		t.Fatal(err)
	}
	if _, err := b.SaveDraft(b.Prompts[0].ID, "同步标题", "来自 B2", "tag", nil); err != nil {
		t.Fatal(err)
	}
	if _, err := a.ScanSync(); err != nil {
		t.Fatal(err)
	}
	if _, err := b.ScanSync(); err != nil {
		t.Fatal(err)
	}
	items, err = b.SyncIncoming()
	if err != nil {
		t.Fatal(err)
	}
	found := false
	for _, item := range items {
		if item.Kind == "prompt" && len(item.Conflicts) > 0 {
			found = true
			if err := b.ApplySync(item.ID, []string{"body"}); err != nil {
				t.Fatal(err)
			}
		}
	}
	if !found || b.Prompts[0].Body != "来自 A2" {
		t.Fatalf("conflict selection: %+v", b.Prompts)
	}
	if _, err := a.SaveDraft(promptID, "A 的新标题", "来自 A2", "tag", nil); err != nil {
		t.Fatal(err)
	}
	if _, err := b.SaveDraft(b.Prompts[0].ID, "同步标题", "B 的新正文", "tag", nil); err != nil {
		t.Fatal(err)
	}
	if _, err := a.ScanSync(); err != nil {
		t.Fatal(err)
	}
	if _, err := b.ScanSync(); err != nil {
		t.Fatal(err)
	}
	if err := b.db.Exec("UPDATE sync_inbox SET status='conflict', reason='旧的冲突提示' WHERE kind='prompt' AND status='ready'"); err != nil {
		t.Fatal(err)
	}
	items, err = b.SyncIncoming()
	if err != nil {
		t.Fatal(err)
	}
	for _, item := range items {
		if item.Kind == "prompt" {
			if len(item.Conflicts) != 0 {
				t.Fatalf("independent fields conflict: %+v", item)
			}
			if item.Status != "ready" {
				t.Fatalf("independent fields should apply automatically: %+v", item)
			}
			if item.Reason != "" {
				t.Fatalf("resolved conflict retained a stale reason: %+v", item)
			}
			if err := b.ApplySync(item.ID, nil); err != nil {
				t.Fatal(err)
			}
		}
	}
	if b.Prompts[0].Title != "A 的新标题" || b.Prompts[0].Body != "B 的新正文" {
		t.Fatalf("independent fields lost: %+v", b.Prompts[0])
	}
	if _, err := a.SaveDraft(promptID, "A 的新标题", "A 再次修改", "tag", nil); err != nil {
		t.Fatal(err)
	}
	if _, err := a.ScanSync(); err != nil {
		t.Fatal(err)
	}
	if _, err := b.ScanSync(); err != nil {
		t.Fatal(err)
	}
	items, err = b.SyncIncoming()
	if err != nil {
		t.Fatal(err)
	}
	for _, item := range items {
		if item.Kind == "prompt" {
			if err := b.RejectSync(item.ID); err != nil {
				t.Fatal(err)
			}
		}
	}
	if b.Prompts[0].Body != "B 的新正文" {
		t.Fatal("reject changed local prompt")
	}
	rejected, err := b.ScanSync()
	if err != nil || rejected.Sent != 1 {
		t.Fatalf("reject resolution: %+v %v", rejected, err)
	}
	other := filepath.Join(root, "other")
	if err := os.MkdirAll(other, 0o755); err != nil {
		t.Fatal(err)
	}
	if _, err := b.ConfigureSync("cloud", other); err != nil {
		t.Fatal(err)
	}
	switched, err := b.ScanSync()
	if err != nil || switched.Received != 0 {
		t.Fatalf("switch: %+v %v", switched, err)
	}
}

func TestSwiftEventRoundTrip(t *testing.T) {
	root := os.Getenv("PROMPTSHELF_CROSS_SYNC_DIR")
	if root == "" {
		t.Skip("cross-platform fixture not requested")
	}
	b, err := OpenStore(filepath.Join(root, "go.sqlite"), false)
	if err != nil {
		t.Fatal(err)
	}
	defer b.Close()
	if _, err := b.ConfigureSync("cloud", filepath.Join(root, "transport")); err != nil {
		t.Fatal(err)
	}
	result, err := b.ScanSync()
	if err != nil || result.Received != 2 {
		t.Fatalf("read Swift events: %+v %v", result, err)
	}
	items, err := b.SyncIncoming()
	if err != nil {
		t.Fatal(err)
	}
	for _, item := range items {
		if item.Kind == "folder" {
			if err := b.ApplySync(item.ID, nil); err != nil {
				t.Fatal(err)
			}
		}
	}
	for _, item := range items {
		if item.Kind == "prompt" {
			if err := b.ApplySync(item.ID, nil); err != nil {
				t.Fatal(err)
			}
		}
	}
	if len(b.Prompts) != 1 || b.Prompts[0].Body != "来自 Swift" || len(b.Folders) != 1 {
		t.Fatalf("Swift import: %+v %+v", b.Folders, b.Prompts)
	}
	if _, err := b.SaveDraft(b.Prompts[0].ID, "跨平台提示词", "来自 Go", "sync", nil); err != nil {
		t.Fatal(err)
	}
	if _, err := b.ScanSync(); err != nil {
		t.Fatal(err)
	}
}

func TestSwiftMultiPublishScenario(t *testing.T) {
	root := os.Getenv("PROMPTSHELF_CROSS_SYNC_DIR")
	if root == "" || os.Getenv("PROMPTSHELF_CROSS_SYNC_MODE") != "multi-publish" {
		t.Skip("multi-publish fixture not requested")
	}
	b, err := OpenStore(filepath.Join(root, "go-data", "PromptShelf", "prompts.sqlite"), false)
	if err != nil {
		t.Fatal(err)
	}
	defer b.Close()
	if err := b.Database().Exec("INSERT OR REPLACE INTO meta(key,value) VALUES ('seed','installed')"); err != nil {
		t.Fatal(err)
	}
	if _, err := b.ConfigureSync("cloud", filepath.Join(root, "transport")); err != nil {
		t.Fatal(err)
	}
	result, err := b.ScanSync()
	if err != nil || result.Received != 4 {
		t.Fatalf("expected 4 Mac events: %+v %v", result, err)
	}
	for applied := 0; applied < 4; applied++ {
		items, err := b.SyncIncoming()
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
			t.Fatalf("no applicable predecessor after %d events: %+v", applied, items)
		}
		if err := b.ApplySync(ready.ID, nil); err != nil {
			t.Fatal(err)
		}
	}
	if len(b.Prompts) != 2 {
		t.Fatalf("imported prompts = %d", len(b.Prompts))
	}
	for _, prompt := range b.Prompts {
		if prompt.Body != "第3稿" {
			t.Fatalf("latest draft not imported: %+v", prompt)
		}
	}
	revisions, err := b.Database().QueryInt("SELECT COUNT(*) FROM revisions")
	if err != nil || revisions != 0 {
		t.Fatalf("v1 unexpectedly transferred Mac revisions: %d %v", revisions, err)
	}
	for _, prompt := range b.Prompts {
		if prompt.Title == "逐次发布" {
			if _, err := b.SaveDraft(prompt.ID, prompt.Title, "Go 离线修改", prompt.Tags, nil); err != nil {
				t.Fatal(err)
			}
			if _, err := b.Commit(prompt.ID, "Go-local", "本地版本", ""); err != nil {
				t.Fatal(err)
			}
			break
		}
	}
	revisions, err = b.Database().QueryInt("SELECT COUNT(*) FROM revisions")
	if err != nil || revisions != 1 {
		t.Fatalf("Go local revision not retained: %d %v", revisions, err)
	}
}

func TestSwiftMultiConflictScenario(t *testing.T) {
	root := os.Getenv("PROMPTSHELF_CROSS_SYNC_DIR")
	if root == "" || os.Getenv("PROMPTSHELF_CROSS_SYNC_MODE") != "multi-conflict" {
		t.Skip("multi-conflict fixture not requested")
	}
	b, err := OpenStore(filepath.Join(root, "go-data", "PromptShelf", "prompts.sqlite"), false)
	if err != nil {
		t.Fatal(err)
	}
	defer b.Close()
	result, err := b.ScanSync()
	if err != nil || result.Received != 1 {
		t.Fatalf("expected one Mac conflict event: %+v %v", result, err)
	}
	items, err := b.SyncIncoming()
	if err != nil || len(items) != 1 {
		t.Fatalf("incoming conflict: %+v %v", items, err)
	}
	item := items[0]
	if item.Status != "conflict" || len(item.Conflicts) != 1 || item.Conflicts[0] != "body" ||
		item.Base["body"] != "第3稿" || item.Local["body"] != "Go 离线修改" || item.Remote["body"] != "Mac 离线修改" {
		t.Fatalf("wrong conflict detail: %+v", item)
	}
	revisions, err := b.Database().QueryInt("SELECT COUNT(*) FROM revisions")
	if err != nil || revisions != 1 {
		t.Fatalf("incoming conflict changed Go version tree: %d %v", revisions, err)
	}
}

func TestSwiftComplexTreeScenario(t *testing.T) {
	root := os.Getenv("PROMPTSHELF_CROSS_SYNC_DIR")
	if root == "" || os.Getenv("PROMPTSHELF_CROSS_SYNC_MODE") != "complex-publish" {
		t.Skip("complex-tree fixture not requested")
	}
	b, err := OpenStore(filepath.Join(root, "go-data", "PromptShelf", "prompts.sqlite"), false)
	if err != nil {
		t.Fatal(err)
	}
	defer b.Close()
	if _, err := b.ConfigureSync("cloud", filepath.Join(root, "transport")); err != nil {
		t.Fatal(err)
	}
	result, err := b.ScanSync()
	if err != nil || result.Received != 5 {
		t.Fatalf("expected 5 complex-tree draft events: %+v %v", result, err)
	}
	for applied := 0; applied < 5; applied++ {
		items, err := b.SyncIncoming()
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
			t.Fatalf("complex-tree event chain stalled after %d: %+v", applied, items)
		}
		if err := b.ApplySync(ready.ID, nil); err != nil {
			t.Fatal(err)
		}
	}
	mac, err := OpenStore(filepath.Join(root, "mac.sqlite"), false)
	if err != nil {
		t.Fatal(err)
	}
	defer mac.Close()
	var macBody, goBody string
	for _, prompt := range mac.Prompts {
		if prompt.Title == "周报生成" {
			macBody = prompt.Body
		}
	}
	for _, prompt := range b.Prompts {
		if prompt.Title == "周报生成" {
			goBody = prompt.Body
		}
	}
	if macBody == "" || goBody != macBody || len(b.Prompts) != 2 {
		t.Fatalf("complex-tree latest draft not imported: mac=%q go=%q prompts=%d", macBody, goBody, len(b.Prompts))
	}
	macRevisions, err := mac.Database().QueryInt("SELECT COUNT(*) FROM revisions")
	if err != nil || macRevisions < 15 {
		t.Fatalf("Mac complex tree lost: %d %v", macRevisions, err)
	}
	goRevisions, err := b.Database().QueryInt("SELECT COUNT(*) FROM revisions")
	if err != nil || goRevisions != 0 {
		t.Fatalf("v1 unexpectedly transferred version history: %d %v", goRevisions, err)
	}
	goFolds, err := b.Database().QueryInt("SELECT COUNT(*) FROM fold_groups")
	if err != nil || goFolds != 0 {
		t.Fatalf("v1 unexpectedly transferred fold groups: %d %v", goFolds, err)
	}
}

func TestSyncFieldConflictKeepsIndependentChanges(t *testing.T) {
	root := t.TempDir()
	a := openTestStore(t, filepath.Join(root, "a"))
	b := openTestStore(t, filepath.Join(root, "b"))
	shared := filepath.Join(root, "shared")
	if err := os.MkdirAll(shared, 0o755); err != nil {
		t.Fatal(err)
	}
	if _, err := a.ConfigureSync("cloud", shared); err != nil {
		t.Fatal(err)
	}
	if _, err := b.ConfigureSync("cloud", shared); err != nil {
		t.Fatal(err)
	}
	id, err := a.CreateDraftPrompt(nil, "字段测试")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := a.SaveDraft(id, "字段测试", "共同正文", "共同标签", nil); err != nil {
		t.Fatal(err)
	}
	if err := a.SaveMetadata(id, "共同简介", ""); err != nil {
		t.Fatal(err)
	}
	if _, err := a.ScanSync(); err != nil {
		t.Fatal(err)
	}
	if _, err := b.ScanSync(); err != nil {
		t.Fatal(err)
	}
	items, err := b.SyncIncoming()
	if err != nil || len(items) != 1 {
		t.Fatalf("initial import: %+v %v", items, err)
	}
	if err := b.ApplySync(items[0].ID, nil); err != nil {
		t.Fatal(err)
	}
	if _, err := a.SaveDraft(id, "字段测试", "Mac 正文", "共同标签", nil); err != nil {
		t.Fatal(err)
	}
	if err := a.SaveMetadata(id, "Mac 简介", ""); err != nil {
		t.Fatal(err)
	}
	localID := b.Prompts[0].ID
	if _, err := b.SaveDraft(localID, "字段测试", "Go 正文", "Go 标签", nil); err != nil {
		t.Fatal(err)
	}
	if _, err := a.ScanSync(); err != nil {
		t.Fatal(err)
	}
	if _, err := b.ScanSync(); err != nil {
		t.Fatal(err)
	}
	items, err = b.SyncIncoming()
	if err != nil || len(items) != 1 {
		t.Fatalf("field conflict: %+v %v", items, err)
	}
	item := items[0]
	if item.Status != "conflict" || len(item.Conflicts) != 1 || item.Conflicts[0] != "body" ||
		item.Base["body"] != "共同正文" || item.Local["body"] != "Go 正文" || item.Remote["body"] != "Mac 正文" {
		t.Fatalf("wrong field conflict: %+v", item)
	}
	if err := b.ApplySync(item.ID, nil); err != nil {
		t.Fatal(err)
	}
	got := b.Prompts[0]
	if got.Body != "Go 正文" || got.Tags != "Go 标签" || got.Summary != "Mac 简介" {
		t.Fatalf("independent fields lost: %+v", got)
	}
	resolution, err := b.ScanSync()
	if err != nil || resolution.Sent != 1 {
		t.Fatalf("merged result should publish one resolution event: %+v %v", resolution, err)
	}
}

func TestSyncDraftAndVersionTreeAreOneConflictUnit(t *testing.T) {
	root := t.TempDir()
	a := openTestStore(t, filepath.Join(root, "a"))
	b := openTestStore(t, filepath.Join(root, "b"))
	shared := filepath.Join(root, "shared")
	if err := os.MkdirAll(shared, 0o755); err != nil {
		t.Fatal(err)
	}
	if _, err := a.ConfigureSync("cloud", shared); err != nil {
		t.Fatal(err)
	}
	if _, err := b.ConfigureSync("cloud", shared); err != nil {
		t.Fatal(err)
	}
	id, err := a.CreateDraftPrompt(nil, "共同标题")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := a.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	if _, err := b.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	for _, kind := range []string{"prompt", "graph"} {
		items, err := b.SyncIncomingV2()
		if err != nil {
			t.Fatal(err)
		}
		for _, item := range items {
			if item.Kind == kind {
				if item.Status != "ready" {
					t.Fatalf("initial %s: %+v", kind, item)
				}
				if err := b.ApplySync(item.ID, nil); err != nil {
					t.Fatal(err)
				}
			}
		}
	}
	if _, err := a.SaveDraft(id, "A 的标题", "", "", nil); err != nil {
		t.Fatal(err)
	}
	bID := b.Prompts[0].ID
	branchID, err := b.Database().QueryInt("SELECT branch_id FROM prompts WHERE id=?", bID)
	if err != nil {
		t.Fatal(err)
	}
	if err := b.Database().Exec("INSERT INTO revisions(prompt_id,number,title,body,tags,created_at,branch_id,version_name) VALUES (?,?,?,'','',0,?,?)", bID, 1, "共同标题", branchID, "B 的节点"); err != nil {
		t.Fatal(err)
	}
	if _, err := a.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	if _, err := b.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	bItems, err := b.SyncIncomingV2()
	if err != nil {
		t.Fatal(err)
	}
	var promptConflict bool
	for _, item := range bItems {
		if item.Kind == "prompt" && item.Status == "conflict" {
			promptConflict = true
		}
	}
	if !promptConflict {
		t.Fatalf("B should flag draft/tree divergence: %+v", bItems)
	}
	if _, err := a.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	aItems, err := a.SyncIncomingV2()
	if err != nil {
		t.Fatal(err)
	}
	var graphConflict bool
	for _, item := range aItems {
		if item.Kind == "graph" && item.Status == "conflict" {
			graphConflict = true
		}
	}
	if !graphConflict {
		t.Fatalf("A should flag tree/draft divergence: %+v", aItems)
	}
}

func TestSyncCleanupKeepsCheckpointForNewDevice(t *testing.T) {
	root := t.TempDir()
	a := openTestStore(t, filepath.Join(root, "a"))
	b := openTestStore(t, filepath.Join(root, "b"))
	shared := filepath.Join(root, "shared")
	if err := os.MkdirAll(shared, 0o755); err != nil {
		t.Fatal(err)
	}
	if _, err := a.ConfigureSync("cloud", shared); err != nil {
		t.Fatal(err)
	}
	if _, err := b.ConfigureSync("cloud", shared); err != nil {
		t.Fatal(err)
	}
	id, err := a.CreateDraftPrompt(nil, "清理测试")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := a.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	if _, err := b.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 2; i++ {
		items, err := b.SyncIncomingV2()
		if err != nil {
			t.Fatal(err)
		}
		for _, item := range items {
			if item.Status == "ready" {
				if err := b.ApplySync(item.ID, nil); err != nil {
					t.Fatal(err)
				}
			}
		}
	}
	for i := 1; i <= 3; i++ {
		if _, err := a.SaveDraft(id, "清理测试", fmt.Sprintf("第 %d 次", i), "", nil); err != nil {
			t.Fatal(err)
		}
		if _, err := a.ScanSyncV2(); err != nil {
			t.Fatal(err)
		}
	}
	eventPattern := filepath.Join(shared, "PromptShelfSync", "v1", "events", "*", "*.json")
	before, err := filepath.Glob(eventPattern)
	if err != nil {
		t.Fatal(err)
	}
	if len(before) != 4 {
		t.Fatalf("expected four draft events before cleanup, got %d", len(before))
	}
	oldFiles := map[string][]byte{}
	for _, file := range before {
		body, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		oldFiles[file] = body
	}
	if _, err := b.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 5; i++ {
		items, err := b.SyncIncomingV2()
		if err != nil {
			t.Fatal(err)
		}
		var ready *SyncIncoming
		for j := range items {
			if items[j].Status == "ready" {
				ready = &items[j]
				break
			}
		}
		if ready == nil {
			break
		}
		if err := b.ApplySync(ready.ID, nil); err != nil {
			t.Fatal(err)
		}
	}
	for i := 0; i < 5; i++ {
		if _, err := a.ScanSyncV2(); err != nil {
			t.Fatal(err)
		}
		if _, err := b.ScanSyncV2(); err != nil {
			t.Fatal(err)
		}
	}
	after, err := filepath.Glob(eventPattern)
	if err != nil {
		t.Fatal(err)
	}
	if len(after) != 1 {
		t.Fatalf("cleanup retained %d old draft events", len(after))
	}
	historyCount, err := b.Database().QueryInt("SELECT COUNT(*) FROM sync_history WHERE kind='prompt'")
	if err != nil || historyCount < 3 {
		t.Fatalf("old inbox payloads were not compacted: %d %v", historyCount, err)
	}
	c := openTestStore(t, filepath.Join(root, "c"))
	if _, err := c.ConfigureSync("cloud", shared); err != nil {
		t.Fatal(err)
	}
	if _, err := c.ScanSyncV2(); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 2; i++ {
		items, err := c.SyncIncomingV2()
		if err != nil {
			t.Fatal(err)
		}
		var ready *SyncIncoming
		for j := range items {
			if items[j].Status == "ready" {
				ready = &items[j]
				break
			}
		}
		if ready == nil {
			t.Fatalf("new device cannot bootstrap: %+v", items)
		}
		if err := c.ApplySync(ready.ID, nil); err != nil {
			t.Fatal(err)
		}
	}
	if len(c.Prompts) != 1 || c.Prompts[0].Body != "第 3 次" {
		t.Fatalf("new device lost latest draft: %+v", c.Prompts)
	}
	for _, old := range before {
		if old == after[0] {
			continue
		}
		// An old cloud client may restore a file after cleanup.
		if err := os.WriteFile(old, oldFiles[old], 0o644); err != nil {
			t.Fatal(err)
		}
		rescan, err := b.ScanSyncV2()
		if err != nil || rescan.Received != 0 {
			t.Fatalf("resurrected event was reimported: %+v %v", rescan, err)
		}
		break
	}
}

func TestSyncDeleteEditConflictDefaultsToLocal(t *testing.T) {
	root := t.TempDir()
	a := openTestStore(t, filepath.Join(root, "a"))
	b := openTestStore(t, filepath.Join(root, "b"))
	shared := filepath.Join(root, "shared")
	if err := os.MkdirAll(shared, 0o755); err != nil {
		t.Fatal(err)
	}
	if _, err := a.ConfigureSync("cloud", shared); err != nil {
		t.Fatal(err)
	}
	if _, err := b.ConfigureSync("cloud", shared); err != nil {
		t.Fatal(err)
	}
	id, err := a.CreateDraftPrompt(nil, "删除冲突")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := a.SaveDraft(id, "删除冲突", "原文", "", nil); err != nil {
		t.Fatal(err)
	}
	if _, err := a.ScanSync(); err != nil {
		t.Fatal(err)
	}
	if _, err := b.ScanSync(); err != nil {
		t.Fatal(err)
	}
	items, err := b.SyncIncoming()
	if err != nil || len(items) != 1 {
		t.Fatalf("initial import: %+v %v", items, err)
	}
	if err := b.ApplySync(items[0].ID, nil); err != nil {
		t.Fatal(err)
	}
	if err := a.TrashPrompt(id); err != nil {
		t.Fatal(err)
	}
	if err := a.DeletePrompt(id); err != nil {
		t.Fatal(err)
	}
	if _, err := b.SaveDraft(b.Prompts[0].ID, "删除冲突", "Go 修改", "", nil); err != nil {
		t.Fatal(err)
	}
	if _, err := a.ScanSync(); err != nil {
		t.Fatal(err)
	}
	if _, err := b.ScanSync(); err != nil {
		t.Fatal(err)
	}
	items, err = b.SyncIncoming()
	if err != nil || len(items) != 1 || items[0].Status != "conflict" ||
		len(items[0].Conflicts) != 1 || items[0].Conflicts[0] != "删除" {
		t.Fatalf("delete/edit conflict missing: %+v %v", items, err)
	}
	if err := b.ApplySync(items[0].ID, nil); err != nil {
		t.Fatal(err)
	}
	if len(b.Prompts) != 1 || b.Prompts[0].Body != "Go 修改" {
		t.Fatalf("default local choice deleted the edited prompt: %+v", b.Prompts)
	}
	resolution, err := b.ScanSync()
	if err != nil || resolution.Sent != 1 {
		t.Fatalf("keeping local edit should publish resurrection: %+v %v", resolution, err)
	}
}

func TestSyncMultiFieldUIFixture(t *testing.T) {
	root := os.Getenv("PROMPTSHELF_SYNC_UI_FIXTURE_DIR")
	if root == "" {
		t.Skip("UI fixture not requested")
	}
	a := openTestStore(t, filepath.Join(root, "sender"))
	b, err := OpenStore(filepath.Join(root, "go-data", "PromptShelf", "prompts.sqlite"), false)
	if err != nil {
		t.Fatal(err)
	}
	defer b.Close()
	if err := b.Database().Exec("INSERT OR REPLACE INTO meta(key,value) VALUES ('seed','installed')"); err != nil {
		t.Fatal(err)
	}
	shared := filepath.Join(root, "shared")
	if err := os.MkdirAll(shared, 0o755); err != nil {
		t.Fatal(err)
	}
	if _, err := a.ConfigureSync("cloud", shared); err != nil {
		t.Fatal(err)
	}
	if _, err := b.ConfigureSync("cloud", shared); err != nil {
		t.Fatal(err)
	}
	id, err := a.CreateDraftPrompt(nil, "共同标题")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := a.SaveDraft(id, "共同标题", "共同正文", "", nil); err != nil {
		t.Fatal(err)
	}
	if _, err := a.ScanSync(); err != nil {
		t.Fatal(err)
	}
	if _, err := b.ScanSync(); err != nil {
		t.Fatal(err)
	}
	items, err := b.SyncIncoming()
	if err != nil || len(items) != 1 {
		t.Fatalf("initial import: %+v %v", items, err)
	}
	if err := b.ApplySync(items[0].ID, nil); err != nil {
		t.Fatal(err)
	}
	if _, err := a.SaveDraft(id, "Mac 标题", "Mac 正文", "", nil); err != nil {
		t.Fatal(err)
	}
	if _, err := b.SaveDraft(b.Prompts[0].ID, "Go 标题", "Go 正文", "", nil); err != nil {
		t.Fatal(err)
	}
	if _, err := a.ScanSync(); err != nil {
		t.Fatal(err)
	}
	if _, err := b.ScanSync(); err != nil {
		t.Fatal(err)
	}
	items, err = b.SyncIncoming()
	if err != nil || len(items) != 1 || items[0].Status != "conflict" ||
		len(items[0].Conflicts) != 2 || items[0].Conflicts[0] != "body" || items[0].Conflicts[1] != "title" {
		t.Fatalf("two-field UI fixture missing: %+v %v", items, err)
	}
}
