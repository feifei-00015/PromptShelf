package store

import (
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"

	"promptshelf/internal/domain"
)

// The v1 directory protocol is shared with macos/Sources/Core/SyncEngine.swift.
// It transfers folders and current prompt drafts; version graphs remain local.
type SyncChannel struct {
	ID    string `json:"id"`
	Kind  string `json:"kind"`
	Path  string `json:"path"`
	Epoch string `json:"epoch,omitempty"`
}

type SyncEvent struct {
	Version   int               `json:"version"`
	Channel   string            `json:"channel"`
	Device    string            `json:"device"`
	ID        string            `json:"id"`
	Kind      string            `json:"kind"`
	Object    string            `json:"object"`
	Base      map[string]string `json:"base"`
	Data      map[string]string `json:"data"`
	GraphBase *string           `json:"graphBase,omitempty"`
}

type SyncIncoming struct {
	ID        string            `json:"id"`
	Kind      string            `json:"kind"`
	Object    string            `json:"object"`
	Base      map[string]string `json:"base"`
	Remote    map[string]string `json:"remote"`
	Local     map[string]string `json:"local"`
	Conflicts []string          `json:"conflicts"`
	Status    string            `json:"status"`
	Reason    string            `json:"reason"`
	Title     string            `json:"title"`
	GraphBase string            `json:"-"`
	LocalID   string            `json:"localID,omitempty"`
	FolderID  *string           `json:"folderID,omitempty"`
	Labels    map[string]string `json:"labels,omitempty"`
}

type SyncScanResult struct {
	Sent     int `json:"sent"`
	Received int `json:"received"`
}

func (s *Store) SyncChannels() ([]SyncChannel, error) {
	rows, err := s.db.Query("SELECT id, kind, path FROM sync_channels ORDER BY rowid")
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	result := []SyncChannel{}
	for rows.Next() {
		var c SyncChannel
		if err := rows.Scan(&c.ID, &c.Kind, &c.Path); err != nil {
			return nil, err
		}
		result = append(result, c)
	}
	return result, rows.Err()
}

func (s *Store) ActiveSyncChannel() (*SyncChannel, error) {
	var c SyncChannel
	err := s.db.QueryRow("SELECT id, kind, path FROM sync_channels WHERE active = 1 LIMIT 1").Scan(&c.ID, &c.Kind, &c.Path)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	err = s.db.QueryRow("SELECT value FROM meta WHERE key=?", "sync_epoch:"+c.ID).Scan(&c.Epoch)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return nil, err
	}
	return &c, nil
}

func syncRoot(path string) string { return filepath.Join(path, "PromptShelfSync", "v1") }

func syncEventRoot(c *SyncChannel) string {
	if c.Epoch == "" {
		return syncRoot(c.Path)
	}
	return filepath.Join(c.Path, "PromptShelfSync", "epochs", c.Epoch, "v1")
}

func SyncFolderStatus(c *SyncChannel) string {
	if c == nil {
		return ""
	}
	info, err := os.Stat(c.Path)
	if err != nil || !info.IsDir() {
		return "red"
	}
	manifestPath := filepath.Join(syncRoot(c.Path), "manifest.json")
	data, err := os.ReadFile(manifestPath)
	if err != nil {
		return "red"
	}
	var manifest map[string]string
	if json.Unmarshal(data, &manifest) != nil || manifest["version"] != "1" || manifest["channel"] != c.ID {
		return "red"
	}
	file, err := os.OpenFile(manifestPath, os.O_RDWR, 0)
	if err != nil {
		return "yellow"
	}
	file.Close()
	return "green"
}

func (s *Store) ConfigureSync(kind, path string) (*SyncChannel, error) {
	if kind != "tailscale" && kind != "cloud" {
		return nil, domain.InvalidInput("同步方式无效")
	}
	info, err := os.Stat(path)
	if err != nil || !info.IsDir() {
		return nil, domain.InvalidInput("请选择已有的本地文件夹或已挂载的共享目录")
	}
	path, err = filepath.Abs(path)
	if err != nil {
		return nil, err
	}
	root := syncRoot(path)
	manifestPath := filepath.Join(root, "manifest.json")
	var manifest map[string]string
	data, err := os.ReadFile(manifestPath)
	if errors.Is(err, os.ErrNotExist) {
		manifest = map[string]string{"version": "1", "channel": domain.NewUUID()}
		if err := os.MkdirAll(root, 0o755); err != nil {
			return nil, err
		}
		data, _ = json.Marshal(manifest)
		if err := os.WriteFile(manifestPath, data, 0o644); err != nil {
			return nil, err
		}
	} else if err != nil {
		return nil, err
	} else {
		if err := json.Unmarshal(data, &manifest); err != nil {
			return nil, err
		}
		if manifest["version"] != "1" || manifest["channel"] == "" {
			return nil, domain.InvalidInput("同步目录的协议或标识无效")
		}
	}
	c := &SyncChannel{ID: manifest["channel"], Kind: kind, Path: path}
	err = s.db.Transaction(func() error {
		if err := s.db.Exec("UPDATE sync_channels SET active = 0"); err != nil {
			return err
		}
		return s.db.Exec("INSERT OR REPLACE INTO sync_channels(id, kind, path, active) VALUES (?, ?, ?, 1)", c.ID, c.Kind, c.Path)
	})
	return c, err
}

func (s *Store) DeactivateSync() error { return s.db.Exec("UPDATE sync_channels SET active = 0") }

func (s *Store) syncDeviceID() (string, error) {
	var id string
	err := s.db.QueryRow("SELECT value FROM meta WHERE key = 'sync_device_id'").Scan(&id)
	if err == nil {
		return id, nil
	}
	if !errors.Is(err, sql.ErrNoRows) {
		return "", err
	}
	id = domain.NewUUID()
	return id, s.db.Exec("INSERT INTO meta(key, value) VALUES ('sync_device_id', ?)", id)
}

func (s *Store) syncObjectID(kind string, localID int64) (string, error) {
	var id string
	err := s.db.QueryRow("SELECT object_id FROM sync_objects WHERE kind = ? AND local_id = ?", kind, localID).Scan(&id)
	if err == nil {
		return id, nil
	}
	if !errors.Is(err, sql.ErrNoRows) {
		return "", err
	}
	id = domain.NewUUID()
	return id, s.db.Exec("INSERT INTO sync_objects(kind, local_id, object_id) VALUES (?, ?, ?)", kind, localID, id)
}

func (s *Store) syncLocalID(kind, object string) (int64, bool, error) {
	var id int64
	err := s.db.QueryRow("SELECT local_id FROM sync_objects WHERE kind = ? AND object_id = ?", kind, object).Scan(&id)
	if errors.Is(err, sql.ErrNoRows) {
		return 0, false, nil
	}
	return id, err == nil, err
}

func (s *Store) syncReference(kind string, id sql.NullInt64) (string, error) {
	if !id.Valid {
		return "", nil
	}
	return s.syncObjectID(kind, id.Int64)
}

func (s *Store) syncAllObjects(kind string) ([]string, error) {
	table := "prompts"
	if kind == "folder" {
		table = "folders"
	}
	rows, err := s.db.Query("SELECT id FROM " + table)
	if err != nil {
		return nil, err
	}
	ids := []int64{}
	for rows.Next() {
		var id int64
		if err := rows.Scan(&id); err != nil {
			rows.Close()
			return nil, err
		}
		ids = append(ids, id)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return nil, err
	}
	for _, id := range ids {
		if _, err := s.syncObjectID(kind, id); err != nil {
			return nil, err
		}
	}
	rows, err = s.db.Query("SELECT object_id FROM sync_objects WHERE kind = ?", kind)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	objects := []string{}
	for rows.Next() {
		var id string
		if err := rows.Scan(&id); err != nil {
			return nil, err
		}
		objects = append(objects, id)
	}
	return objects, rows.Err()
}

func floatText(value sql.NullFloat64) string {
	if !value.Valid {
		return ""
	}
	text := strconv.FormatFloat(value.Float64, 'f', -1, 64)
	if !strings.Contains(text, ".") {
		text += ".0"
	}
	return text
}

func (s *Store) syncCurrent(kind, object string) (map[string]string, error) {
	id, ok, err := s.syncLocalID(kind, object)
	if err != nil || !ok {
		return nil, err
	}
	if kind == "folder" {
		var parent, root sql.NullInt64
		var name string
		var deleted sql.NullFloat64
		err := s.db.QueryRow("SELECT parent_id, name, deleted_at, trash_root_id FROM folders WHERE id = ?", id).Scan(&parent, &name, &deleted, &root)
		if errors.Is(err, sql.ErrNoRows) {
			return nil, nil
		}
		if err != nil {
			return nil, err
		}
		parentID, err := s.syncReference("folder", parent)
		if err != nil {
			return nil, err
		}
		rootID, err := s.syncReference("folder", root)
		if err != nil {
			return nil, err
		}
		return map[string]string{"parent": parentID, "name": name, "deleted": floatText(deleted), "trashRoot": rootID}, nil
	}
	var folder, trash sql.NullInt64
	var title, body, tags, styles, summary, author string
	var deleted sql.NullFloat64
	err = s.db.QueryRow("SELECT folder_id, draft_title, draft_body, draft_tags, draft_placeholder_styles, summary, author, deleted_at, trash_folder_id FROM prompts WHERE id = ?", id).Scan(&folder, &title, &body, &tags, &styles, &summary, &author, &deleted, &trash)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	folderID, err := s.syncReference("folder", folder)
	if err != nil {
		return nil, err
	}
	trashID, err := s.syncReference("folder", trash)
	if err != nil {
		return nil, err
	}
	return map[string]string{"folder": folderID, "title": title, "body": body, "tags": tags, "styles": styles, "summary": summary, "author": author, "deleted": floatText(deleted), "trashFolder": trashID}, nil
}

func syncJSON(value map[string]string) string { data, _ := json.Marshal(value); return string(data) }
func parseSyncJSON(value string) map[string]string {
	var result map[string]string
	_ = json.Unmarshal([]byte(value), &result)
	return result
}
func syncEqual(a, b map[string]string) bool { return syncJSON(a) == syncJSON(b) }

func samePromptVersionContent(a, b map[string]string) bool {
	if a == nil || b == nil {
		return false
	}
	for _, field := range []string{"title", "body", "tags", "styles"} {
		left, leftOK := a[field]
		right, rightOK := b[field]
		if !leftOK || !rightOK || left != right {
			return false
		}
	}
	return true
}

func mergeSync(base, local, remote map[string]string) (map[string]string, []string) {
	if syncEqual(local, base) {
		return remote, nil
	}
	if syncEqual(remote, base) || syncEqual(local, remote) {
		return local, nil
	}
	if base == nil || local == nil || remote == nil {
		return local, []string{"删除"}
	}
	result := make(map[string]string, len(local))
	for k, v := range local {
		result[k] = v
	}
	keys := map[string]bool{}
	for k := range base {
		keys[k] = true
	}
	for k := range local {
		keys[k] = true
	}
	for k := range remote {
		keys[k] = true
	}
	conflicts := []string{}
	for field := range keys {
		old, left, right := base[field], local[field], remote[field]
		if left == old {
			result[field] = right
		} else if right != old && left != right {
			conflicts = append(conflicts, field)
		}
	}
	sort.Strings(conflicts)
	return result, conflicts
}

func (s *Store) syncBaseline(channel, kind, object string) (map[string]string, error) {
	var value string
	err := s.db.QueryRow("SELECT payload FROM sync_baselines WHERE channel_id = ? AND kind = ? AND object_id = ?", channel, kind, object).Scan(&value)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	return parseSyncJSON(value), nil
}

func (s *Store) syncNeedsPredecessor(channel, kind, object, eventID string, base, remote map[string]string) (bool, error) {
	if base != nil {
		local, err := s.syncCurrent(kind, object)
		if err != nil {
			return false, err
		}
		if local == nil {
			_, known, err := s.syncLocalID(kind, object)
			if err != nil {
				return false, err
			}
			c, err := s.ActiveSyncChannel()
			if err != nil {
				return false, err
			}
			if !known && (c == nil || s.syncCheckpointID(c, kind, object) != eventID) {
				return true, nil
			}
		}
		if !syncEqual(local, base) {
			var exists int
			err := s.db.QueryRow("SELECT 1 FROM sync_inbox WHERE channel_id=? AND kind=? AND object_id=? AND event_id!=? AND data_json=? AND status IN ('ready','conflict','waiting') LIMIT 1", channel, kind, object, eventID, syncJSON(base)).Scan(&exists)
			if err == nil {
				return true, nil
			}
			if !errors.Is(err, sql.ErrNoRows) {
				return false, err
			}
		}
	}
	if remote != nil {
		references := []string{remote["folder"], remote["trashFolder"]}
		if kind == "folder" {
			references = []string{remote["parent"], remote["trashRoot"]}
		}
		for _, folder := range references {
			if folder == "" {
				continue
			}
			id, known, err := s.syncLocalID("folder", folder)
			if err != nil {
				return false, err
			}
			if !known {
				return true, nil
			}
			var exists int
			err = s.db.QueryRow("SELECT 1 FROM folders WHERE id=?", id).Scan(&exists)
			if errors.Is(err, sql.ErrNoRows) {
				return true, nil
			}
			if err != nil {
				return false, err
			}
		}
	}
	return false, nil
}

func (s *Store) setSyncBaseline(channel, kind, object string, value map[string]string) error {
	return s.db.Exec("INSERT OR REPLACE INTO sync_baselines(channel_id,kind,object_id,payload) VALUES (?,?,?,?)", channel, kind, object, syncJSON(value))
}

func (s *Store) publishSync(c *SyncChannel, device, kind, object string, base, data map[string]string) error {
	event := SyncEvent{Version: 1, Channel: c.ID, Device: device, ID: domain.NewUUID(), Kind: kind, Object: object, Base: base, Data: data}
	if kind == "prompt" {
		head, err := s.graphHead(c.ID, object)
		if err != nil {
			return err
		}
		event.GraphBase = &head
	}
	bytes, err := json.Marshal(event)
	if err != nil {
		return err
	}
	return s.queueSyncEvent(c.ID, kind, object, event.ID, bytes, syncJSON(data))
}

func (s *Store) ScanSync() (SyncScanResult, error) {
	result := SyncScanResult{}
	c, err := s.ActiveSyncChannel()
	if err != nil {
		return result, err
	}
	if c == nil {
		return result, domain.InvalidInput("请先选择同步目录")
	}
	if c.Epoch != "" {
		root := syncEventRoot(c)
		if err := os.MkdirAll(root, 0o755); err != nil {
			return result, err
		}
		manifestPath := filepath.Join(root, "manifest.json")
		if _, err := os.Stat(manifestPath); errors.Is(err, os.ErrNotExist) {
			data, _ := json.Marshal(map[string]string{"version": "1", "channel": c.ID})
			if err := graphWriteAtomic(manifestPath, data); err != nil {
				return result, err
			}
		} else if err != nil {
			return result, err
		}
	}
	manifestBytes, err := os.ReadFile(filepath.Join(syncEventRoot(c), "manifest.json"))
	if err != nil {
		return result, err
	}
	var manifest map[string]string
	if err := json.Unmarshal(manifestBytes, &manifest); err != nil {
		return result, err
	}
	if manifest["channel"] != c.ID {
		return result, domain.InvalidInput("同步目录标识已变化，已停止读写")
	}
	device, err := s.syncDeviceID()
	if err != nil {
		return result, err
	}
	root := filepath.Join(syncEventRoot(c), "events")
	if err := os.MkdirAll(root, 0o755); err != nil {
		return result, err
	}
	for _, kind := range []string{"folder", "prompt"} {
		count, err := s.flushSyncOutbox(c, kind)
		result.Sent += count
		if err != nil {
			return result, err
		}
	}
	if err := s.db.Exec("DELETE FROM sync_inbox WHERE channel_id = ? AND status = 'error' AND event_id LIKE 'invalid:%'", c.ID); err != nil {
		return result, err
	}
	err = filepath.WalkDir(root, func(path string, entry os.DirEntry, walkErr error) error {
		if walkErr != nil {
			return walkErr
		}
		if entry.IsDir() || filepath.Ext(path) != ".json" || filepath.Base(filepath.Dir(path)) == device {
			return nil
		}
		data, readErr := os.ReadFile(path)
		digest := sha256.Sum256(data)
		var event SyncEvent
		validErr := readErr
		if validErr == nil {
			name := strings.TrimSuffix(filepath.Base(path), ".json")
			separator := strings.LastIndex(name, "-")
			if separator < 0 || name[separator+1:] != hex.EncodeToString(digest[:]) {
				validErr = fmt.Errorf("变更文件校验失败")
			}
		}
		if validErr == nil {
			validErr = json.Unmarshal(data, &event)
		}
		if validErr == nil && (event.Version != 1 || event.Channel != c.ID || event.Device != filepath.Base(filepath.Dir(path)) || (event.Kind != "folder" && event.Kind != "prompt") || strings.TrimSuffix(filepath.Base(path), ".json") != event.ID+"-"+hex.EncodeToString(digest[:])) {
			validErr = fmt.Errorf("变更文件的协议或通道不匹配")
		}
		if validErr != nil {
			_ = s.db.Exec("INSERT OR REPLACE INTO sync_inbox(channel_id,event_id,kind,object_id,base_json,data_json,status,reason) VALUES (?,?,'','','null','null','error',?)", c.ID, "invalid:"+filepath.Base(path), validErr.Error())
			return nil
		}
		var compacted int
		if err := s.db.QueryRow("SELECT 1 FROM sync_history WHERE channel_id=? AND event_id=?", c.ID, event.ID).Scan(&compacted); err == nil {
			return nil
		} else if !errors.Is(err, sql.ErrNoRows) {
			return err
		}
		var oldKind, oldObject, oldBase, oldData, oldGraph string
		err := s.db.QueryRow("SELECT kind,object_id,base_json,data_json,COALESCE(graph_base,'-') FROM sync_inbox WHERE channel_id = ? AND event_id = ?", c.ID, event.ID).Scan(&oldKind, &oldObject, &oldBase, &oldData, &oldGraph)
		if err == nil {
			graphBase := "-"
			if event.GraphBase != nil {
				graphBase = *event.GraphBase
			}
			if oldKind != event.Kind || oldObject != event.Object || oldBase != syncJSON(event.Base) || oldData != syncJSON(event.Data) || oldGraph != graphBase {
				_ = s.db.Exec("INSERT OR REPLACE INTO sync_inbox(channel_id,event_id,kind,object_id,base_json,data_json,status,reason) VALUES (?,?,'','','null','null','error',?)", c.ID, "invalid:"+filepath.Base(path), "同一变更编号出现不同内容")
			}
			return nil
		}
		if !errors.Is(err, sql.ErrNoRows) {
			return err
		}
		local, err := s.syncCurrent(event.Kind, event.Object)
		if err != nil {
			return err
		}
		_, conflicts := mergeSync(event.Base, local, event.Data)
		status := "ready"
		if len(conflicts) > 0 {
			status = "conflict"
		}
		waiting, err := s.syncNeedsPredecessor(c.ID, event.Kind, event.Object, event.ID, event.Base, event.Data)
		if err != nil {
			return err
		}
		if waiting {
			status = "waiting"
		}
		if err := s.db.Exec("INSERT INTO sync_inbox(channel_id,event_id,kind,object_id,base_json,data_json,status,graph_base) VALUES (?,?,?,?,?,?,?,?)", c.ID, event.ID, event.Kind, event.Object, syncJSON(event.Base), syncJSON(event.Data), status, event.GraphBase); err != nil {
			return err
		}
		result.Received++
		return nil
	})
	if err != nil {
		return result, err
	}
	for _, kind := range []string{"folder", "prompt"} {
		objects, err := s.syncAllObjects(kind)
		if err != nil {
			return result, err
		}
		for _, object := range objects {
			current, err := s.syncCurrent(kind, object)
			if err != nil {
				return result, err
			}
			base, err := s.syncBaseline(c.ID, kind, object)
			if err != nil {
				return result, err
			}
			if syncEqual(current, base) {
				continue
			}
			if err := s.publishSync(c, device, kind, object, base, current); err != nil {
				return result, err
			}
			count, err := s.flushSyncOutbox(c, kind)
			result.Sent += count
			if err != nil {
				return result, err
			}
		}
	}
	return result, nil
}

func (s *Store) ScanSyncV2() (SyncScanResult, error) {
	if pending, err := s.PendingFullSnapshot(); err != nil {
		return SyncScanResult{}, err
	} else if pending != nil {
		return SyncScanResult{}, nil
	}
	v1, err := s.ScanSync()
	if err != nil {
		return v1, err
	}
	c, err := s.ActiveSyncChannel()
	if err != nil {
		return v1, err
	}
	device, err := s.syncDeviceID()
	if err != nil {
		return v1, err
	}
	graph, err := s.scanGraph(c, device)
	if err != nil {
		return v1, err
	}
	v1.Sent += graph.Sent
	v1.Received += graph.Received
	_ = s.syncCleanup(c, device)
	return v1, nil
}

func (s *Store) SyncIncoming() ([]SyncIncoming, error) {
	c, err := s.ActiveSyncChannel()
	if err != nil {
		return nil, err
	}
	if c == nil {
		return []SyncIncoming{}, nil
	}
	rows, err := s.db.Query("SELECT event_id,kind,object_id,base_json,data_json,status,reason,COALESCE(graph_base,'-') FROM sync_inbox WHERE channel_id = ? AND status IN ('ready','conflict','waiting','error') ORDER BY rowid DESC", c.ID)
	if err != nil {
		return nil, err
	}
	items := []SyncIncoming{}
	for rows.Next() {
		var item SyncIncoming
		var base, remote, graphBase string
		if err := rows.Scan(&item.ID, &item.Kind, &item.Object, &base, &remote, &item.Status, &item.Reason, &graphBase); err != nil {
			rows.Close()
			return nil, err
		}
		item.Base = parseSyncJSON(base)
		item.Remote = parseSyncJSON(remote)
		item.GraphBase = graphBase
		items = append(items, item)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return nil, err
	}
	for i := range items {
		item := &items[i]
		item.Local, err = s.syncCurrent(item.Kind, item.Object)
		if err != nil {
			return nil, err
		}
		bootstrap := item.Local == nil && s.syncCheckpointID(c, item.Kind, item.Object) == item.ID
		_, conflicts := mergeSync(item.Base, item.Local, item.Remote)
		if bootstrap {
			conflicts = nil
		}
		item.Conflicts = append([]string{}, conflicts...)
		graphDiverged := false
		if !bootstrap && item.Kind == "prompt" && item.GraphBase != "-" && !samePromptVersionContent(item.Base, item.Remote) {
			compatible, graphErr := s.graphContextCompatible(c, item.Object, item.GraphBase)
			if graphErr != nil {
				return nil, graphErr
			}
			graphDiverged = !compatible
		}
		graphPending := false
		if graphDiverged {
			var exists int
			checkErr := s.db.QueryRow("SELECT 1 FROM sync_graph_inbox WHERE channel_id=? AND prompt_id=? AND head=? AND status='ready' LIMIT 1", c.ID, item.Object, item.GraphBase).Scan(&exists)
			if checkErr != nil && !errors.Is(checkErr, sql.ErrNoRows) {
				return nil, checkErr
			}
			graphPending = checkErr == nil
		}
		if item.Status != "error" {
			waiting, err := s.syncNeedsPredecessor(c.ID, item.Kind, item.Object, item.ID, item.Base, item.Remote)
			if err != nil {
				return nil, err
			}
			if waiting || graphPending {
				item.Status = "waiting"
				item.Reason = "等待前置变更或引用的文件夹"
			} else if graphDiverged || len(item.Conflicts) > 0 {
				item.Status = "conflict"
				if graphDiverged {
					item.Reason = "本地版本树与远端变更的起点不同，请确认"
				} else {
					item.Reason = "两端都从同一状态修改了此项目，请确认合并结果"
				}
			} else {
				item.Status = "ready"
				item.Reason = ""
			}
		}
		item.Title = item.Remote["title"]
		if item.Status == "error" {
			item.Title = "文件异常"
		}
		if item.Title == "" {
			item.Title = item.Remote["name"]
		}
		if item.Title == "" {
			item.Title = item.Local["title"]
		}
		if item.Title == "" {
			item.Title = item.Local["name"]
		}
		if item.Title == "" {
			item.Title = "已删除项目"
		}
	}
	return items, nil
}

func (s *Store) SyncIncomingV2() ([]SyncIncoming, error) {
	v1, err := s.SyncIncoming()
	if err != nil {
		return nil, err
	}
	c, err := s.ActiveSyncChannel()
	if err != nil || c == nil {
		return v1, err
	}
	graph, err := s.graphIncoming(c)
	if err != nil {
		return nil, err
	}
	items := append(v1, graph...)
	for i := range items {
		item := &items[i]
		kind := item.Kind
		if kind == "graph" {
			kind = "prompt"
		}
		id, ok, err := s.syncLocalID(kind, item.Object)
		if err != nil {
			return nil, err
		}
		if ok {
			item.LocalID = strconv.FormatInt(id, 10)
			if kind == "prompt" {
				var folderID sql.NullInt64
				if err := s.db.QueryRow("SELECT folder_id FROM prompts WHERE id = ?", id).Scan(&folderID); err != nil && !errors.Is(err, sql.ErrNoRows) {
					return nil, err
				}
				if folderID.Valid {
					value := strconv.FormatInt(folderID.Int64, 10)
					item.FolderID = &value
				}
			}
		} else if kind == "prompt" && item.Remote["folder"] != "" {
			folderID, known, err := s.syncLocalID("folder", item.Remote["folder"])
			if err != nil {
				return nil, err
			}
			if known {
				value := strconv.FormatInt(folderID, 10)
				item.FolderID = &value
			}
		}
		if item.Kind == "graph" && len(item.Conflicts) > 0 {
			item.Labels = map[string]string{}
			for _, object := range item.Conflicts {
				revisionID, known, err := s.syncLocalID("revision", object)
				if err != nil {
					return nil, err
				}
				if known {
					var name string
					var number int
					err := s.db.QueryRow("SELECT COALESCE(version_name, ''), number FROM revisions WHERE id = ?", revisionID).Scan(&name, &number)
					if err != nil && !errors.Is(err, sql.ErrNoRows) {
						return nil, err
					}
					if errors.Is(err, sql.ErrNoRows) {
						item.Labels[object] = "版本节点"
					} else if name != "" {
						item.Labels[object] = "版本「" + name + "」"
					} else {
						item.Labels[object] = fmt.Sprintf("第 %d 版", number)
					}
				} else {
					item.Labels[object] = "版本节点或折叠区间"
				}
			}
		} else {
			for _, field := range []string{"folder", "parent", "trashFolder", "trashRoot"} {
				for _, value := range []map[string]string{item.Base, item.Local, item.Remote} {
					reference := value[field]
					if reference == "" {
						continue
					}
					folderID, known, err := s.syncLocalID("folder", reference)
					if err != nil {
						return nil, err
					}
					if !known {
						continue
					}
					var name string
					err = s.db.QueryRow("SELECT name FROM folders WHERE id = ?", folderID).Scan(&name)
					if err != nil && !errors.Is(err, sql.ErrNoRows) {
						return nil, err
					}
					if errors.Is(err, sql.ErrNoRows) {
						continue
					}
					if item.Labels == nil {
						item.Labels = map[string]string{}
					}
					item.Labels[reference] = name
				}
			}
		}
	}
	return items, nil
}

func (s *Store) syncPromptContextCompatible(c *SyncChannel, object string, expected map[string]string) (bool, error) {
	current, err := s.syncCurrent("prompt", object)
	if err != nil {
		return false, err
	}
	if samePromptVersionContent(current, expected) {
		return true, nil
	}
	cursor, target := graphHash([]byte(syncJSON(current))), graphHash([]byte(syncJSON(expected)))
	if cursor == target {
		return true, nil
	}
	rows, err := s.db.Query("SELECT base_json,data_json FROM sync_inbox WHERE channel_id=? AND kind='prompt' AND object_id=? AND status='applied'", c.ID, object)
	if err != nil {
		return false, err
	}
	history := map[string]string{}
	for rows.Next() {
		var base, data string
		if err := rows.Scan(&base, &data); err != nil {
			rows.Close()
			return false, err
		}
		history[graphHash([]byte(data))] = graphHash([]byte(base))
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return false, err
	}
	rows, err = s.db.Query("SELECT base_hash,head_hash FROM sync_history WHERE channel_id=? AND kind='prompt' AND object_id=?", c.ID, object)
	if err != nil {
		return false, err
	}
	for rows.Next() {
		var base, head string
		if err := rows.Scan(&base, &head); err != nil {
			rows.Close()
			return false, err
		}
		history[head] = base
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return false, err
	}
	seen := map[string]bool{}
	for !seen[cursor] {
		seen[cursor] = true
		previous, ok := history[cursor]
		if !ok {
			return false, nil
		}
		cursor = previous
		if cursor == target {
			return true, nil
		}
	}
	return false, nil
}

func syncNull(value string) any {
	if value == "" {
		return nil
	}
	return value
}
func (s *Store) syncResolvedID(kind, object string) (any, error) {
	if object == "" {
		return nil, nil
	}
	id, ok, err := s.syncLocalID(kind, object)
	if err != nil {
		return nil, err
	}
	if !ok {
		return nil, domain.InvalidInput("所需的文件夹尚未同步，请先应用文件夹变更")
	}
	return id, nil
}

func (s *Store) writeSync(kind, object string, value map[string]string) error {
	id, exists, err := s.syncLocalID(kind, object)
	if err != nil {
		return err
	}
	if value == nil {
		if exists {
			table := "prompts"
			if kind == "folder" {
				table = "folders"
			}
			return s.db.Exec("DELETE FROM "+table+" WHERE id = ?", id)
		}
		return nil
	}
	if kind == "folder" {
		parent, err := s.syncResolvedID("folder", value["parent"])
		if err != nil {
			return err
		}
		root, err := s.syncResolvedID("folder", value["trashRoot"])
		if err != nil {
			return err
		}
		if exists {
			cursor, ok := parent.(int64)
			for ok {
				if cursor == id {
					return domain.InvalidInput("合并后文件夹会形成循环，请在冲突中调整移动操作")
				}
				var next sql.NullInt64
				if err := s.db.QueryRow("SELECT parent_id FROM folders WHERE id=?", cursor).Scan(&next); err != nil {
					return err
				}
				cursor, ok = next.Int64, next.Valid
			}
		}
		if exists {
			return s.db.Exec("UPDATE folders SET parent_id=?,name=?,deleted_at=?,trash_root_id=? WHERE id=?", parent, value["name"], syncNull(value["deleted"]), root, id)
		}
		newID, err := s.db.NextSyncSafeID("folder")
		if err != nil {
			return err
		}
		err = s.db.Exec("INSERT INTO folders(id,parent_id,name,deleted_at,trash_root_id) VALUES (?,?,?,?,?)", newID, parent, value["name"], syncNull(value["deleted"]), root)
		if err != nil {
			return err
		}
		return s.db.Exec("INSERT INTO sync_objects(kind,local_id,object_id) VALUES ('folder',?,?)", newID, object)
	}
	folder, err := s.syncResolvedID("folder", value["folder"])
	if err != nil {
		return err
	}
	trash, err := s.syncResolvedID("folder", value["trashFolder"])
	if err != nil {
		return err
	}
	if exists {
		if err := s.db.Exec("UPDATE prompts SET folder_id=?,draft_title=?,draft_body=?,draft_tags=?,draft_placeholder_styles=?,summary=?,author=?,deleted_at=?,trash_folder_id=?,draft_saved_at=? WHERE id=?", folder, value["title"], value["body"], value["tags"], value["styles"], value["summary"], value["author"], syncNull(value["deleted"]), trash, float64(time.Now().Unix()), id); err != nil {
			return err
		}
		return s.db.Exec("UPDATE revisions SET title=?,body=?,tags=?,placeholder_styles=? WHERE id=(SELECT base_revision_id FROM prompts WHERE id=?) AND pending=1", value["title"], value["body"], value["tags"], value["styles"], id)
	}
	newID, err := s.db.NextSyncSafeID("prompt")
	if err != nil {
		return err
	}
	err = s.db.Exec("INSERT INTO prompts(id,folder_id,draft_title,draft_body,draft_tags,draft_placeholder_styles,summary,author,deleted_at,trash_folder_id,draft_saved_at) VALUES (?,?,?,?,?,?,?,?,?,?,?)", newID, folder, value["title"], value["body"], value["tags"], value["styles"], value["summary"], value["author"], syncNull(value["deleted"]), trash, float64(time.Now().Unix()))
	if err != nil {
		return err
	}
	branchID, err := s.db.NextSyncSafeID("branch")
	if err != nil {
		return err
	}
	err = s.db.Exec("INSERT INTO branches(id,prompt_id,name) VALUES (?,?,'main')", branchID, newID)
	if err != nil {
		return err
	}
	if err := s.db.Exec("UPDATE prompts SET branch_id=? WHERE id=?", branchID, newID); err != nil {
		return err
	}
	return s.db.Exec("INSERT INTO sync_objects(kind,local_id,object_id) VALUES ('prompt',?,?)", newID, object)
}

func (s *Store) ApplySync(eventID string, remoteFields []string) error {
	if c, err := s.ActiveSyncChannel(); err != nil {
		return err
	} else if c != nil {
		var exists int
		if err := s.db.QueryRow("SELECT 1 FROM sync_graph_inbox WHERE channel_id=? AND event_id=? AND status='ready'", c.ID, eventID).Scan(&exists); err == nil {
			if err := s.applyGraph(c, eventID, remoteFields); err != nil {
				return err
			}
			return s.Reload()
		} else if !errors.Is(err, sql.ErrNoRows) {
			return err
		}
	}
	c, err := s.ActiveSyncChannel()
	if err != nil {
		return err
	}
	if c == nil {
		return domain.InvalidInput("请先启用同步")
	}
	items, err := s.SyncIncoming()
	if err != nil {
		return err
	}
	var item *SyncIncoming
	for i := range items {
		if items[i].ID == eventID {
			item = &items[i]
			break
		}
	}
	if item == nil || item.Status == "error" || item.Status == "waiting" {
		return domain.InvalidInput("待处理变更不存在")
	}
	merged, conflicts := mergeSync(item.Base, item.Local, item.Remote)
	if item.Local == nil && s.syncCheckpointID(c, item.Kind, item.Object) == item.ID {
		merged = item.Remote
		conflicts = nil
	}
	choices := map[string]bool{}
	for _, field := range remoteFields {
		choices[field] = true
	}
	for _, field := range conflicts {
		if field == "删除" {
			if choices[field] {
				merged = item.Remote
			} else {
				merged = item.Local
			}
		} else if choices[field] {
			merged[field] = item.Remote[field]
		}
	}
	err = s.db.Transaction(func() error {
		if err := s.writeSync(item.Kind, item.Object, merged); err != nil {
			return err
		}
		baseline := merged
		if !syncEqual(merged, item.Remote) {
			baseline = item.Remote
		}
		if err := s.setSyncBaseline(c.ID, item.Kind, item.Object, baseline); err != nil {
			return err
		}
		return s.db.Exec("UPDATE sync_inbox SET status='applied' WHERE channel_id=? AND event_id=?", c.ID, eventID)
	})
	if err != nil {
		return err
	}
	if err := s.Reload(); err != nil {
		return err
	}
	return nil // A later scan publishes any merged local result against the remote baseline.
}

func (s *Store) RejectSync(eventID string) error {
	if c, err := s.ActiveSyncChannel(); err != nil {
		return err
	} else if c != nil {
		var exists int
		if err := s.db.QueryRow("SELECT 1 FROM sync_graph_inbox WHERE channel_id=? AND event_id=? AND status='ready'", c.ID, eventID).Scan(&exists); err == nil {
			return s.rejectGraph(c, eventID)
		} else if !errors.Is(err, sql.ErrNoRows) {
			return err
		}
	}
	c, err := s.ActiveSyncChannel()
	if err != nil {
		return err
	}
	if c == nil {
		return nil
	}
	items, err := s.SyncIncoming()
	if err != nil {
		return err
	}
	for _, item := range items {
		if item.ID == eventID && item.Status != "error" {
			return s.db.Transaction(func() error {
				if err := s.setSyncBaseline(c.ID, item.Kind, item.Object, item.Remote); err != nil {
					return err
				}
				return s.db.Exec("UPDATE sync_inbox SET status='rejected' WHERE channel_id=? AND event_id=?", c.ID, eventID)
			})
		}
	}
	return nil
}
