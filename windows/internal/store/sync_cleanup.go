package store

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"sort"
	"strings"
)

type syncReceipt struct {
	Channel    string            `json:"channel"`
	Drafts     map[string]string `json:"drafts"`
	Graphs     map[string]string `json:"graphs"`
	Pending    bool              `json:"pending"`
	Checkpoint string            `json:"checkpoint"`
}

type syncCheckpoint struct {
	Channel string            `json:"channel"`
	Heads   map[string]string `json:"heads"`
}

type syncEventFile struct {
	path, id, state string
}

func maintenanceRoot(c *SyncChannel) string {
	if c.Epoch != "" {
		return filepath.Join(c.Path, "PromptShelfSync", "epochs", c.Epoch, "maintenance")
	}
	return filepath.Join(c.Path, "PromptShelfSync", "maintenance")
}

func (s *Store) syncCheckpointID(c *SyncChannel, kind, object string) string {
	data, err := os.ReadFile(filepath.Join(maintenanceRoot(c), "checkpoint.json"))
	if err != nil {
		return ""
	}
	var checkpoint syncCheckpoint
	if json.Unmarshal(data, &checkpoint) != nil || checkpoint.Channel != c.ID {
		return ""
	}
	if kind == "graph" {
		return checkpoint.Heads["v2:"+object]
	}
	return checkpoint.Heads["v1:"+kind+":"+object]
}

func (s *Store) syncCleanup(c *SyncChannel, device string) error {
	defer func() { _ = s.compactSyncInbox(c) }()
	root := maintenanceRoot(c)
	devices := filepath.Join(root, "devices")
	receipts := filepath.Join(root, "receipts")
	for _, dir := range []string{devices, receipts} {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			return err
		}
	}
	devicePath := filepath.Join(devices, device+".txt")
	if _, err := os.Stat(devicePath); errors.Is(err, os.ErrNotExist) {
		if err := graphWriteAtomic(devicePath, []byte(device)); err != nil {
			return err
		}
	} else if err != nil {
		return err
	}

	drafts := map[string]string{}
	rows, err := s.db.Query("SELECT kind,object_id,payload FROM sync_baselines WHERE channel_id=?", c.ID)
	if err != nil {
		return err
	}
	for rows.Next() {
		var kind, object, payload string
		if err := rows.Scan(&kind, &object, &payload); err != nil {
			rows.Close()
			return err
		}
		drafts[kind+":"+object] = graphHash([]byte(payload))
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return err
	}
	graphs := map[string]string{}
	rows, err = s.db.Query("SELECT prompt_id,head FROM sync_graph_heads WHERE channel_id=?", c.ID)
	if err != nil {
		return err
	}
	for rows.Next() {
		var prompt, head string
		if err := rows.Scan(&prompt, &head); err != nil {
			rows.Close()
			return err
		}
		graphs[prompt] = head
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return err
	}
	var pendingV1, pendingV2 int
	if err := s.db.QueryRow("SELECT COUNT(*) FROM sync_inbox WHERE channel_id=? AND status IN ('ready','conflict','waiting','error')", c.ID).Scan(&pendingV1); err != nil {
		return err
	}
	if err := s.db.QueryRow("SELECT COUNT(*) FROM sync_graph_inbox WHERE channel_id=? AND status IN ('ready','conflict','waiting','error')", c.ID).Scan(&pendingV2); err != nil {
		return err
	}
	checkpointPath := filepath.Join(root, "checkpoint.json")
	checkpointData, err := os.ReadFile(checkpointPath)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	checkpointHash := ""
	if len(checkpointData) > 0 {
		checkpointHash = graphHash(checkpointData)
	}
	receipt := syncReceipt{c.ID, drafts, graphs, pendingV1+pendingV2 > 0, checkpointHash}
	data, err := json.Marshal(receipt)
	if err != nil {
		return err
	}
	receiptPath := filepath.Join(receipts, device+".json")
	if previous, err := os.ReadFile(receiptPath); err == nil && string(previous) == string(data) {
		// No new cloud write when the state is unchanged.
	} else if err := graphWriteAtomic(receiptPath, data); err != nil {
		return err
	}

	entries, err := os.ReadDir(devices)
	if err != nil {
		return err
	}
	registered := []string{}
	for _, entry := range entries {
		if strings.HasSuffix(entry.Name(), ".txt") {
			registered = append(registered, strings.TrimSuffix(entry.Name(), ".txt"))
		}
	}
	if len(registered) < 2 {
		return nil
	}
	for _, id := range registered {
		otherData, err := os.ReadFile(filepath.Join(receipts, id+".json"))
		if err != nil {
			return nil
		}
		var other syncReceipt
		if json.Unmarshal(otherData, &other) != nil || other.Channel != c.ID || other.Pending || !syncMapsEqual(other.Drafts, drafts) || !syncMapsEqual(other.Graphs, graphs) {
			return nil
		}
	}

	groups := map[string][]syncEventFile{}
	for _, version := range []string{"v1", "v2"} {
		root := syncEventRoot(c)
		if version == "v2" {
			root = graphRoot(c)
		}
		events := filepath.Join(root, "events")
		dirs, err := os.ReadDir(events)
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil {
			return err
		}
		for _, dir := range dirs {
			if !dir.IsDir() {
				continue
			}
			files, err := os.ReadDir(filepath.Join(events, dir.Name()))
			if err != nil {
				return err
			}
			for _, file := range files {
				if !strings.HasSuffix(file.Name(), ".json") {
					continue
				}
				path := filepath.Join(events, dir.Name(), file.Name())
				body, err := os.ReadFile(path)
				if err != nil {
					return err
				}
				if version == "v1" {
					var event SyncEvent
					if json.Unmarshal(body, &event) != nil || event.Channel != c.ID || file.Name() != event.ID+"-"+graphHash(body)+".json" {
						return nil
					}
					key := "v1:" + event.Kind + ":" + event.Object
					groups[key] = append(groups[key], syncEventFile{path, event.ID, graphHash([]byte(syncJSON(event.Data)))})
				} else {
					var event GraphEvent
					if json.Unmarshal(body, &event) != nil || event.Channel != c.ID || file.Name() != event.ID+"-"+graphHash(body)+".json" {
						return nil
					}
					key := "v2:" + event.Prompt
					groups[key] = append(groups[key], syncEventFile{path, event.ID, event.Head})
				}
			}
		}
	}
	heads := map[string]string{}
	for key, files := range groups {
		target := ""
		if strings.HasPrefix(key, "v1:") {
			target = drafts[strings.TrimPrefix(key, "v1:")]
		} else {
			target = graphs[strings.TrimPrefix(key, "v2:")]
		}
		if target == "" {
			continue
		}
		sort.Slice(files, func(i, j int) bool { return files[i].id < files[j].id })
		for _, file := range files {
			if file.state == target {
				heads[key] = file.id
			}
		}
	}
	desired, err := json.Marshal(syncCheckpoint{c.ID, heads})
	if err != nil {
		return err
	}
	if string(desired) != string(checkpointData) {
		return graphWriteAtomic(checkpointPath, desired)
	}
	for _, id := range registered {
		otherData, err := os.ReadFile(filepath.Join(receipts, id+".json"))
		if err != nil {
			return nil
		}
		var other syncReceipt
		if json.Unmarshal(otherData, &other) != nil || other.Checkpoint != graphHash(desired) {
			return nil
		}
	}
	for key, files := range groups {
		if len(files) < 2 || heads[key] == "" {
			continue
		}
		for _, file := range files {
			if file.id != heads[key] {
				if err := os.Remove(file.path); err != nil && !errors.Is(err, os.ErrNotExist) {
					return err
				}
			}
		}
	}
	return nil
}

func (s *Store) compactSyncInbox(c *SyncChannel) error {
	existing := func(version string) (map[string]bool, error) {
		root := syncEventRoot(c)
		if version == "v2" {
			root = graphRoot(c)
		}
		files, err := filepath.Glob(filepath.Join(root, "events", "*", "*.json"))
		if err != nil {
			return nil, err
		}
		ids := map[string]bool{}
		for _, file := range files {
			if name := filepath.Base(file); len(name) >= 36 {
				ids[name[:36]] = true
			}
		}
		return ids, nil
	}
	v1Files, err := existing("v1")
	if err != nil {
		return err
	}
	v2Files, err := existing("v2")
	if err != nil {
		return err
	}
	type v1Row struct{ id, kind, object, base, data, status string }
	rows, err := s.db.Query("SELECT event_id,kind,object_id,base_json,data_json,status FROM sync_inbox WHERE channel_id=? AND status IN ('applied','rejected')", c.ID)
	if err != nil {
		return err
	}
	v1 := []v1Row{}
	for rows.Next() {
		var row v1Row
		if err := rows.Scan(&row.id, &row.kind, &row.object, &row.base, &row.data, &row.status); err != nil {
			rows.Close()
			return err
		}
		v1 = append(v1, row)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return err
	}
	type v2Row struct{ id, prompt, base, head, status string }
	rows, err = s.db.Query("SELECT event_id,prompt_id,base,head,status FROM sync_graph_inbox WHERE channel_id=? AND status IN ('applied','rejected')", c.ID)
	if err != nil {
		return err
	}
	v2 := []v2Row{}
	for rows.Next() {
		var row v2Row
		if err := rows.Scan(&row.id, &row.prompt, &row.base, &row.head, &row.status); err != nil {
			rows.Close()
			return err
		}
		v2 = append(v2, row)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return err
	}
	needsCompaction := false
	for _, row := range v1 {
		if !v1Files[row.id] {
			needsCompaction = true
			break
		}
	}
	if !needsCompaction {
		for _, row := range v2 {
			if !v2Files[row.id] {
				needsCompaction = true
				break
			}
		}
	}
	if !needsCompaction {
		return nil
	}
	return s.db.Transaction(func() error {
		for _, row := range v1 {
			if v1Files[row.id] {
				continue
			}
			kind := row.kind
			if row.status != "applied" {
				kind = "seen"
			}
			if err := s.db.Exec("INSERT OR IGNORE INTO sync_history(channel_id,event_id,kind,object_id,base_hash,head_hash) VALUES (?,?,?,?,?,?)", c.ID, row.id, kind, row.object, graphHash([]byte(row.base)), graphHash([]byte(row.data))); err != nil {
				return err
			}
			if err := s.db.Exec("DELETE FROM sync_inbox WHERE channel_id=? AND event_id=?", c.ID, row.id); err != nil {
				return err
			}
		}
		for _, row := range v2 {
			if v2Files[row.id] {
				continue
			}
			kind := "graph"
			if row.status != "applied" {
				kind = "seen"
			}
			if err := s.db.Exec("INSERT OR IGNORE INTO sync_history(channel_id,event_id,kind,object_id,base_hash,head_hash) VALUES (?,?,?,?,?,?)", c.ID, row.id, kind, row.prompt, row.base, row.head); err != nil {
				return err
			}
			if err := s.db.Exec("DELETE FROM sync_graph_inbox WHERE channel_id=? AND event_id=?", c.ID, row.id); err != nil {
				return err
			}
		}
		return nil
	})
}

func syncMapsEqual(a, b map[string]string) bool {
	if len(a) != len(b) {
		return false
	}
	for key, value := range a {
		if b[key] != value {
			return false
		}
	}
	return true
}
