package store

import (
	"database/sql"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"promptshelf/internal/domain"
)

type SyncChannel struct {
	ID    string `json:"id"`
	Kind  string `json:"kind"`
	Path  string `json:"path"`
	Epoch string `json:"epoch,omitempty"`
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
	manifestPath := filepath.Join(path, "PromptShelfSync", "v3", "manifest.json")
	id := ""
	if data, readErr := os.ReadFile(manifestPath); readErr == nil {
		var manifest map[string]string
		if json.Unmarshal(data, &manifest) != nil || manifest["version"] != "3" || !mailboxValidIdentifier(manifest["channel"]) {
			return nil, domain.InvalidInput("同步目录的协议或标识无效")
		}
		id = manifest["channel"]
	} else if !errors.Is(readErr, os.ErrNotExist) {
		return nil, readErr
	}
	if id == "" {
		if data, readErr := os.ReadFile(filepath.Join(path, "PromptShelfSync", "v1", "manifest.json")); readErr == nil {
			var legacy map[string]string
			if json.Unmarshal(data, &legacy) == nil && legacy["version"] == "1" && mailboxValidIdentifier(legacy["channel"]) {
				id = legacy["channel"]
			}
		}
	}
	if id == "" {
		_ = s.db.QueryRow("SELECT id FROM sync_channels WHERE path=? ORDER BY active DESC LIMIT 1", path).Scan(&id)
		if !mailboxValidIdentifier(id) {
			id = ""
		}
	}
	if id == "" {
		id = domain.NewUUID()
	}
	c := &SyncChannel{ID: id, Kind: kind, Path: path}
	if err := ensureMailboxManifest(c); err != nil {
		return nil, err
	}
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

func (s *Store) SyncDeviceID() (string, error) { return s.syncDeviceID() }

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

func (s *Store) ScanSyncV2() (SyncScanResult, error) {
	return s.ScanMailbox()
}

func (s *Store) SyncIncomingV2() ([]SyncIncoming, error) {
	return s.MailboxIncoming()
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
	if !strings.HasPrefix(eventID, "mailbox:") {
		return domain.InvalidInput("待处理变更不存在")
	}
	return s.ResolveMailbox(eventID, mailboxContains(remoteFields, "snapshot"))
}

func (s *Store) RejectSync(eventID string) error {
	if !strings.HasPrefix(eventID, "mailbox:") {
		return domain.InvalidInput("待处理变更不存在")
	}
	return s.ResolveMailbox(eventID, false)
}
