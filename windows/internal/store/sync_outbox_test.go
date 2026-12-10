package store

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"

	"promptshelf/internal/domain"
)

func TestSyncPublishRetryKeepsOneEvent(t *testing.T) {
	for _, alreadyWritten := range []bool{false, true} {
		name := "before-file"
		if alreadyWritten {
			name = "after-file"
		}
		t.Run(name, func(t *testing.T) {
			root := t.TempDir()
			shared := filepath.Join(root, "shared")
			if err := os.MkdirAll(shared, 0o755); err != nil {
				t.Fatal(err)
			}
			path := filepath.Join(root, "local", "prompts.sqlite")
			s, err := OpenStore(path, false)
			if err != nil {
				t.Fatal(err)
			}
			c, err := s.ConfigureSync("cloud", shared)
			if err != nil {
				t.Fatal(err)
			}
			folder, err := s.AddFolder("待发布", nil)
			if err != nil {
				t.Fatal(err)
			}
			object, err := s.syncObjectID("folder", folder)
			if err != nil {
				t.Fatal(err)
			}
			value, err := s.syncCurrent("folder", object)
			if err != nil {
				t.Fatal(err)
			}
			device, err := s.syncDeviceID()
			if err != nil {
				t.Fatal(err)
			}
			if err := s.publishSync(c, device, "folder", object, nil, value); err != nil {
				t.Fatal(err)
			}
			var id, payload string
			if err := s.db.QueryRow("SELECT event_id,payload FROM sync_outbox WHERE channel_id=? AND kind='folder' AND object_id=?", c.ID, object).Scan(&id, &payload); err != nil {
				t.Fatal(err)
			}
			if alreadyWritten {
				dir := filepath.Join(syncRoot(shared), "events", device)
				if err := os.MkdirAll(dir, 0o755); err != nil {
					t.Fatal(err)
				}
				if err := os.WriteFile(filepath.Join(dir, id+"-"+graphHash([]byte(payload))+".json"), []byte(payload), 0o644); err != nil {
					t.Fatal(err)
				}
			} else {
				blocked := filepath.Join(syncRoot(shared), "events", device)
				if err := os.MkdirAll(filepath.Dir(blocked), 0o755); err != nil {
					t.Fatal(err)
				}
				if err := os.WriteFile(blocked, []byte("offline"), 0o644); err != nil {
					t.Fatal(err)
				}
				if _, err := s.flushSyncOutbox(c, "folder"); err == nil {
					t.Fatal("blocked event directory unexpectedly published")
				}
				if err := os.Remove(blocked); err != nil {
					t.Fatal(err)
				}
			}
			if err := s.Close(); err != nil {
				t.Fatal(err)
			}
			s, err = OpenStore(path, false)
			if err != nil {
				t.Fatal(err)
			}
			defer s.Close()
			first, err := s.ScanSyncV2()
			if err != nil || first.Sent != 1 {
				t.Fatalf("retry sent=%d err=%v", first.Sent, err)
			}
			second, err := s.ScanSyncV2()
			if err != nil || second.Sent != 0 {
				t.Fatalf("rescan sent=%d err=%v", second.Sent, err)
			}
			files, err := filepath.Glob(filepath.Join(syncRoot(shared), "events", device, "*.json"))
			if err != nil || len(files) != 1 || filepath.Base(files[0]) != id+"-"+graphHash([]byte(payload))+".json" {
				t.Fatalf("unexpected event files: %v err=%v", files, err)
			}
			pending, err := s.db.QueryInt("SELECT COUNT(*) FROM sync_outbox")
			if err != nil || pending != 0 {
				t.Fatalf("pending=%d err=%v", pending, err)
			}
		})
	}
}

func TestGraphPublishRetryKeepsOneEvent(t *testing.T) {
	for _, alreadyWritten := range []bool{false, true} {
		name := "before-file"
		if alreadyWritten {
			name = "after-file"
		}
		t.Run(name, func(t *testing.T) {
			root := t.TempDir()
			shared := filepath.Join(root, "shared")
			if err := os.MkdirAll(shared, 0o755); err != nil {
				t.Fatal(err)
			}
			path := filepath.Join(root, "local", "prompts.sqlite")
			s, err := OpenStore(path, false)
			if err != nil {
				t.Fatal(err)
			}
			c, err := s.ConfigureSync("cloud", shared)
			if err != nil {
				t.Fatal(err)
			}
			prompt, err := s.CreateDraftPrompt(nil, "测试版本")
			if err != nil {
				t.Fatal(err)
			}
			if _, err := s.Commit(prompt, "v1", "", ""); err != nil {
				t.Fatal(err)
			}
			if _, err := s.ScanSyncV2(); err != nil {
				t.Fatal(err)
			}
			object, err := s.syncObjectID("prompt", prompt)
			if err != nil {
				t.Fatal(err)
			}
			base, err := s.graphHead(c.ID, object)
			if err != nil {
				t.Fatal(err)
			}
			if _, err := s.SaveDraft(prompt, "测试版本", "新正文", "", nil); err != nil {
				t.Fatal(err)
			}
			if _, err := s.Commit(prompt, "v2", "", ""); err != nil {
				t.Fatal(err)
			}
			tree, err := s.graphSnapshot(prompt, c)
			if err != nil {
				t.Fatal(err)
			}
			head, err := graphPut(c, tree)
			if err != nil {
				t.Fatal(err)
			}
			current, err := s.syncCurrent("prompt", object)
			if err != nil {
				t.Fatal(err)
			}
			device, err := s.syncDeviceID()
			if err != nil {
				t.Fatal(err)
			}
			event := GraphEvent{Version: 2, Channel: c.ID, Device: device, ID: domain.NewUUID(), Prompt: object, Base: base, Head: head, PromptBase: current}
			payload, err := json.Marshal(event)
			if err != nil {
				t.Fatal(err)
			}
			if err := s.queueSyncEvent(c.ID, "graph", object, event.ID, payload, head); err != nil {
				t.Fatal(err)
			}
			if alreadyWritten {
				dir := filepath.Join(graphRoot(c), "events", device)
				if err := os.WriteFile(filepath.Join(dir, event.ID+"-"+graphHash(payload)+".json"), payload, 0o644); err != nil {
					t.Fatal(err)
				}
			}
			if err := s.Close(); err != nil {
				t.Fatal(err)
			}
			s, err = OpenStore(path, false)
			if err != nil {
				t.Fatal(err)
			}
			defer s.Close()
			first, err := s.scanGraph(c, device)
			if err != nil || first.Sent != 1 {
				t.Fatalf("retry sent=%d err=%v", first.Sent, err)
			}
			second, err := s.scanGraph(c, device)
			if err != nil || second.Sent != 0 {
				t.Fatalf("rescan sent=%d err=%v", second.Sent, err)
			}
			files, err := filepath.Glob(filepath.Join(graphRoot(c), "events", device, "*.json"))
			if err != nil || len(files) != 2 {
				t.Fatalf("graph event files=%v err=%v", files, err)
			}
			found := false
			for _, file := range files {
				if filepath.Base(file) == event.ID+"-"+graphHash(payload)+".json" {
					found = true
				}
			}
			if !found {
				t.Fatalf("replayed event missing: %v", files)
			}
		})
	}
}
