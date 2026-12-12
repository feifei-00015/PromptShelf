package store

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"time"

	"promptshelf/internal/domain"
)

// A full snapshot is an explicit replacement offer, not an incremental event.
type FullSnapshot struct {
	Version   int    `json:"version"`
	Channel   string `json:"channel"`
	ID        string `json:"id"`
	Device    string `json:"device"`
	Name      string `json:"name"`
	CreatedAt int64  `json:"createdAt"`
	Size      int64  `json:"size"`
	SHA256    string `json:"sha256"`
	Prompts   int64  `json:"prompts"`
	Revisions int64  `json:"revisions"`
}

var snapshotID = regexp.MustCompile(`^[0-9a-fA-F-]{36}$`)

func snapshotRoot(c *SyncChannel) string {
	return filepath.Join(c.Path, "PromptShelfSync", "full")
}

func snapshotDirectory(c *SyncChannel, device, id string) (string, error) {
	if !snapshotID.MatchString(device) || !snapshotID.MatchString(id) {
		return "", domain.InvalidInput("完整快照标识无效")
	}
	return filepath.Join(snapshotRoot(c), device, id), nil
}

func snapshotHash(path string) (string, int64, error) {
	file, err := os.Open(path)
	if err != nil {
		return "", 0, err
	}
	defer file.Close()
	hash := sha256.New()
	size, err := io.Copy(hash, file)
	if err != nil {
		return "", 0, err
	}
	return hex.EncodeToString(hash.Sum(nil)), size, nil
}

func (s *Store) PublishFullSnapshot() (FullSnapshot, error) {
	c, err := s.ActiveSyncChannel()
	if err != nil {
		return FullSnapshot{}, err
	}
	if c == nil {
		return FullSnapshot{}, domain.InvalidInput("请先选择同步目录")
	}
	device, err := s.syncDeviceID()
	if err != nil {
		return FullSnapshot{}, err
	}
	if _, err = s.syncAllObjects("folder"); err != nil {
		return FullSnapshot{}, err
	}
	if _, err = s.syncAllObjects("prompt"); err != nil {
		return FullSnapshot{}, err
	}
	for _, item := range []struct{ kind, table string }{{"revision", "revisions"}, {"branch", "branches"}, {"fold", "fold_groups"}} {
		rows, err := s.db.Query("SELECT id FROM " + item.table)
		if err != nil {
			return FullSnapshot{}, err
		}
		ids := []int64{}
		for rows.Next() {
			var localID int64
			if err = rows.Scan(&localID); err != nil {
				break
			}
			ids = append(ids, localID)
		}
		if err == nil {
			err = rows.Err()
		}
		rows.Close()
		if err != nil {
			return FullSnapshot{}, err
		}
		for _, localID := range ids {
			if _, err = s.syncObjectID(item.kind, localID); err != nil {
				return FullSnapshot{}, err
			}
		}
	}
	id := domain.NewUUID()
	dir, err := snapshotDirectory(c, device, id)
	if err != nil {
		return FullSnapshot{}, err
	}
	if err = os.MkdirAll(dir, 0o755); err != nil {
		return FullSnapshot{}, err
	}
	path := filepath.Join(dir, "prompts.sqlite")
	if err = s.Snapshot(path); err != nil {
		return FullSnapshot{}, err
	}
	hash, size, err := snapshotHash(path)
	if err != nil {
		return FullSnapshot{}, err
	}
	prompts, err := s.db.QueryInt("SELECT COUNT(*) FROM prompts")
	if err != nil {
		return FullSnapshot{}, err
	}
	revisions, err := s.db.QueryInt("SELECT COUNT(*) FROM revisions")
	if err != nil {
		return FullSnapshot{}, err
	}
	name, _ := os.Hostname()
	item := FullSnapshot{Version: 1, Channel: c.ID, ID: id, Device: device,
		Name:      name,
		CreatedAt: time.Now().UnixMilli(), Size: size, SHA256: hash, Prompts: prompts, Revisions: revisions}
	data, err := json.Marshal(item)
	if err != nil {
		return FullSnapshot{}, err
	}
	if err = mailboxWrite(filepath.Join(dir, "manifest.json"), data); err != nil {
		return FullSnapshot{}, err
	}
	if err = s.db.Transaction(func() error { return s.activateSnapshotEpoch(c.ID, id) }); err != nil {
		return FullSnapshot{}, err
	}
	return item, nil
}

func (s *Store) ListFullSnapshots() ([]FullSnapshot, error) {
	c, err := s.ActiveSyncChannel()
	if err != nil || c == nil {
		return nil, err
	}
	paths, err := filepath.Glob(filepath.Join(snapshotRoot(c), "*", "*", "manifest.json"))
	if err != nil {
		return nil, err
	}
	items := []FullSnapshot{}
	for _, path := range paths {
		var item FullSnapshot
		data, readErr := os.ReadFile(path)
		if readErr != nil || json.Unmarshal(data, &item) != nil {
			continue
		}
		if item.Version != 1 || item.Channel != c.ID ||
			item.ID != filepath.Base(filepath.Dir(path)) ||
			item.Device != filepath.Base(filepath.Dir(filepath.Dir(path))) {
			continue
		}
		if _, err := snapshotDirectory(c, item.Device, item.ID); err != nil {
			continue
		}
		info, err := os.Stat(filepath.Join(filepath.Dir(path), "prompts.sqlite"))
		if err != nil || !info.Mode().IsRegular() || info.Size() != item.Size {
			continue
		}
		items = append(items, item)
	}
	sort.Slice(items, func(i, j int) bool { return items[i].CreatedAt > items[j].CreatedAt })
	return items, nil
}

func (s *Store) PendingFullSnapshot() (*FullSnapshot, error) {
	c, err := s.ActiveSyncChannel()
	if err != nil || c == nil {
		return nil, err
	}
	items, err := s.ListFullSnapshots()
	if err != nil || len(items) == 0 {
		return nil, err
	}
	if items[0].ID == c.Epoch {
		return nil, nil
	}
	return &items[0], nil
}

func (s *Store) ApplyFullSnapshot(id string) (FullSnapshot, error) {
	c, err := s.ActiveSyncChannel()
	if err != nil {
		return FullSnapshot{}, err
	}
	if c == nil {
		return FullSnapshot{}, domain.InvalidInput("请先选择同步目录")
	}
	items, err := s.ListFullSnapshots()
	if err != nil {
		return FullSnapshot{}, err
	}
	var selected *FullSnapshot
	for i := range items {
		if items[i].ID == id {
			selected = &items[i]
			break
		}
	}
	if selected == nil {
		return FullSnapshot{}, domain.InvalidInput("完整快照尚未到达")
	}
	dir, err := snapshotDirectory(c, selected.Device, selected.ID)
	if err != nil {
		return FullSnapshot{}, err
	}
	path := filepath.Join(dir, "prompts.sqlite")
	localCopy := filepath.Join(filepath.Dir(s.Path()), ".incoming-"+domain.NewUUID()+".sqlite")
	source, err := os.Open(path)
	if err != nil {
		return FullSnapshot{}, err
	}
	target, err := os.Create(localCopy)
	if err != nil {
		source.Close()
		return FullSnapshot{}, err
	}
	_, copyErr := io.Copy(target, source)
	closeErr := target.Close()
	source.Close()
	defer func() {
		for _, suffix := range []string{"", "-wal", "-shm"} {
			_ = os.Remove(localCopy + suffix)
		}
	}()
	if copyErr != nil {
		return FullSnapshot{}, copyErr
	}
	if closeErr != nil {
		return FullSnapshot{}, closeErr
	}
	hash, size, err := snapshotHash(localCopy)
	if err != nil {
		return FullSnapshot{}, err
	}
	if hash != selected.SHA256 || size != selected.Size {
		return FullSnapshot{}, domain.InvalidInput("完整快照尚未传输完整或校验失败")
	}
	version, err := SchemaVersion(localCopy)
	if err != nil {
		return FullSnapshot{}, err
	}
	if version != 15 && version != 16 {
		return FullSnapshot{}, domain.InvalidInput("完整快照数据库版本不兼容")
	}
	if err = verifyDatabase(localCopy); err != nil {
		return FullSnapshot{}, err
	}
	backup := filepath.Join(filepath.Dir(s.Path()), fmt.Sprintf("prompts.before-full-sync-%d-%s.sqlite", time.Now().UnixMilli(), domain.NewUUID()))
	if err = s.Snapshot(backup); err != nil {
		return FullSnapshot{}, err
	}
	if err = s.replaceContentFromSnapshot(localCopy, c.ID, selected.ID); err != nil {
		return FullSnapshot{}, err
	}
	if err = s.Reload(); err != nil {
		return FullSnapshot{}, err
	}
	return *selected, nil
}

func (s *Store) activateSnapshotEpoch(channel, id string) error {
	for _, table := range []string{"sync_inbox", "sync_graph_inbox", "sync_baselines", "sync_graph_heads", "sync_history", "sync_outbox", "sync_mailbox_state", "sync_mailbox_outbox", "sync_mailbox_seen", "sync_mailbox_counter", "sync_mailbox_conflict"} {
		if err := s.db.Exec("DELETE FROM "+table+" WHERE channel_id=?", channel); err != nil {
			return err
		}
	}
	return s.db.Exec("INSERT OR REPLACE INTO meta(key,value) VALUES (?,?)", "sync_epoch:"+channel, id)
}

func (s *Store) replaceContentFromSnapshot(path, channel, epoch string) error {
	if err := s.db.Exec("PRAGMA foreign_keys=OFF"); err != nil {
		return err
	}
	defer s.db.Exec("PRAGMA foreign_keys=ON")
	if err := s.db.Exec("ATTACH DATABASE ? AS incoming", path); err != nil {
		return err
	}
	defer s.db.Exec("DETACH DATABASE incoming")
	return s.db.Transaction(func() error {
		for _, table := range []string{"fold_groups", "revisions", "branches", "prompts", "folders", "workbench", "quick_ball", "sync_objects"} {
			if err := s.db.Exec("DELETE FROM main." + table); err != nil {
				return err
			}
		}
		for _, table := range []string{"folders", "prompts", "branches", "revisions", "fold_groups", "workbench", "quick_ball", "sync_objects"} {
			if err := s.db.Exec("INSERT INTO main." + table + " SELECT * FROM incoming." + table); err != nil {
				return err
			}
		}
		for _, table := range []string{"sync_inbox", "sync_graph_inbox", "sync_baselines", "sync_graph_heads", "sync_history", "sync_outbox", "sync_mailbox_state", "sync_mailbox_outbox", "sync_mailbox_seen", "sync_mailbox_counter", "sync_mailbox_conflict"} {
			if err := s.db.Exec("DELETE FROM " + table); err != nil {
				return err
			}
		}
		if err := s.db.Exec("DELETE FROM meta WHERE key LIKE 'sync_epoch:%'"); err != nil {
			return err
		}
		if err := s.db.Exec("INSERT INTO meta(key,value) VALUES (?,?)", "sync_epoch:"+channel, epoch); err != nil {
			return err
		}
		rows, err := s.db.Query("PRAGMA foreign_key_check")
		if err != nil {
			return err
		}
		invalid := rows.Next()
		err = rows.Err()
		rows.Close()
		if err != nil {
			return err
		}
		if invalid {
			return errors.New("完整快照的对象引用无效")
		}
		return nil
	})
}
