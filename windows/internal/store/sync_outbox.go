package store

import (
	"bytes"
	"errors"
	"os"
	"path/filepath"
)

// A pending event is replayed with identical bytes after a crash or failed write.
func (s *Store) queueSyncEvent(channel, kind, object, id string, payload []byte, value string) error {
	return s.db.Exec("INSERT INTO sync_outbox(channel_id,kind,object_id,event_id,payload,committed_value) VALUES (?,?,?,?,?,?)",
		channel, kind, object, id, string(payload), value)
}

func (s *Store) flushSyncOutbox(c *SyncChannel, kind string) (int, error) {
	rows, err := s.db.Query("SELECT object_id,event_id,payload,committed_value FROM sync_outbox WHERE channel_id=? AND kind=? ORDER BY rowid", c.ID, kind)
	if err != nil {
		return 0, err
	}
	type pending struct{ object, id, payload, value string }
	var items []pending
	for rows.Next() {
		var item pending
		if err := rows.Scan(&item.object, &item.id, &item.payload, &item.value); err != nil {
			rows.Close()
			return 0, err
		}
		items = append(items, item)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return 0, err
	}
	device, err := s.syncDeviceID()
	if err != nil {
		return 0, err
	}
	protocol := "v1"
	if kind == "graph" {
		protocol = "v2"
	}
	count := 0
	for _, item := range items {
		root := syncEventRoot(c)
		if protocol == "v2" {
			root = graphRoot(c)
		}
		dir := filepath.Join(root, "events", device)
		if err := os.MkdirAll(dir, 0o755); err != nil {
			return count, err
		}
		payload := []byte(item.payload)
		path := filepath.Join(dir, item.id+"-"+graphHash(payload)+".json")
		if existing, err := os.ReadFile(path); err == nil {
			if !bytes.Equal(existing, payload) {
				return count, errors.New("待发布事件与已有文件不一致")
			}
		} else if errors.Is(err, os.ErrNotExist) {
			if err := graphWriteAtomic(path, payload); err != nil {
				return count, err
			}
		} else {
			return count, err
		}
		err := s.db.Transaction(func() error {
			if kind == "graph" {
				if err := s.graphSetHead(c.ID, item.object, item.value); err != nil {
					return err
				}
			} else if err := s.db.Exec("INSERT OR REPLACE INTO sync_baselines(channel_id,kind,object_id,payload) VALUES (?,?,?,?)", c.ID, kind, item.object, item.value); err != nil {
				return err
			}
			return s.db.Exec("DELETE FROM sync_outbox WHERE channel_id=? AND kind=? AND object_id=?", c.ID, kind, item.object)
		})
		if err != nil {
			return count, err
		}
		count++
	}
	return count, nil
}
