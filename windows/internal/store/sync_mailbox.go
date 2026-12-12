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

// Mailbox files are short-lived transport slots, not the authoritative library.
// Only their owner writes them. A receipt means the receiving SQLite transaction
// completed, not merely that Syncthing copied the file.
type mailboxState struct {
	Fields    map[string]string            `json:"fields"`
	Revisions map[string]map[string]string `json:"revisions"`
	Branches  map[string]map[string]string `json:"branches"`
	Folds     map[string]map[string]string `json:"folds"`
	Current   map[string]string            `json:"current"`
}

type mailboxEnvelope struct {
	Version    int      `json:"version"`
	Channel    string   `json:"channel"`
	Device     string   `json:"device"`
	DeviceName string   `json:"deviceName,omitempty"`
	Kind       string   `json:"kind"`
	Object     string   `json:"object"`
	ID         string   `json:"id"`
	Sequence   int64    `json:"sequence"`
	Base       string   `json:"base"`
	Resolves   []string `json:"resolves"`
	SavedAt    int64    `json:"savedAt"`
	Hash       string   `json:"hash"`
	Data       []byte   `json:"data"`
}

type mailboxReceipt struct {
	Version  int    `json:"version"`
	Channel  string `json:"channel"`
	Device   string `json:"device"`
	Sender   string `json:"sender"`
	Kind     string `json:"kind"`
	Object   string `json:"object"`
	ID       string `json:"id"`
	Sequence int64  `json:"sequence"`
}

func (s *Store) mailboxRef(kind string, id sql.NullInt64) (string, error) {
	if !id.Valid {
		return "", nil
	}
	return s.syncObjectID(kind, id.Int64)
}

func (s *Store) mailboxID(kind, object string) (any, error) {
	if object == "" {
		return nil, nil
	}
	id, ok, err := s.syncLocalID(kind, object)
	if err != nil {
		return nil, err
	}
	if !ok {
		return nil, domain.InvalidInput("同步对象引用尚未导入：" + kind)
	}
	return id, nil
}

func mailboxRoot(c *SyncChannel) string {
	if c.Epoch == "" {
		return filepath.Join(c.Path, "PromptShelfSync", "v3")
	}
	return filepath.Join(c.Path, "PromptShelfSync", "epochs", c.Epoch, "v3")
}

func MailboxFolderStatus(c *SyncChannel) string {
	if c == nil {
		return ""
	}
	info, err := os.Stat(c.Path)
	if err != nil || !info.IsDir() {
		return "red"
	}
	manifestPath := filepath.Join(mailboxRoot(c), "manifest.json")
	data, err := os.ReadFile(manifestPath)
	if err != nil {
		return "red"
	}
	var manifest map[string]string
	if json.Unmarshal(data, &manifest) != nil || manifest["version"] != "3" || manifest["channel"] != c.ID {
		return "red"
	}
	file, err := os.OpenFile(manifestPath, os.O_RDWR, 0)
	if err != nil {
		return "yellow"
	}
	file.Close()
	return "green"
}

func mailboxSlot(c *SyncChannel, device, kind, object string) string {
	return filepath.Join(mailboxRoot(c), "pending", device, kind, object+".json")
}

func mailboxReceiptPath(c *SyncChannel, receiver, sender, kind, object string) string {
	return filepath.Join(mailboxRoot(c), "receipts", receiver, sender, kind, object+".json")
}

func mailboxHash(data []byte) string {
	h := sha256.Sum256(data)
	return hex.EncodeToString(h[:])
}

func mailboxWrite(path string, data []byte) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	f, err := os.CreateTemp(filepath.Dir(path), ".mailbox-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	if _, err = f.Write(data); err != nil {
		f.Close()
		return err
	}
	if err = f.Sync(); err != nil {
		f.Close()
		return err
	}
	if err = f.Close(); err != nil {
		return err
	}
	return os.Rename(f.Name(), path)
}

func emptyMailboxState(fields map[string]string) mailboxState {
	return mailboxState{Fields: fields, Revisions: map[string]map[string]string{},
		Branches: map[string]map[string]string{}, Folds: map[string]map[string]string{}, Current: map[string]string{}}
}

func (s *Store) mailboxExport(kind, object string) (mailboxState, error) {
	fields, err := s.syncCurrent(kind, object)
	state := emptyMailboxState(fields)
	if err != nil || kind != "prompt" || fields == nil {
		return state, err
	}
	id, ok, err := s.syncLocalID("prompt", object)
	if err != nil || !ok {
		return state, err
	}
	rows, err := s.db.Query(`SELECT id,number,title,body,tags,created_at,parent_id,branch_id,version_name,note,summary,details,placeholder_styles,archived,locked,merged_from_id,pending FROM revisions WHERE prompt_id=?`, id)
	if err != nil {
		return state, err
	}
	for rows.Next() {
		var rid, number, archived, locked, pending int64
		var title, body, tags, versionName, note, summary, details, styles string
		var created float64
		var parent, branch, merged sql.NullInt64
		if err = rows.Scan(&rid, &number, &title, &body, &tags, &created, &parent, &branch, &versionName, &note, &summary, &details, &styles, &archived, &locked, &merged, &pending); err != nil {
			break
		}
		var key, parentID, branchID, mergedID string
		key, err = s.syncObjectID("revision", rid)
		if err == nil {
			parentID, err = s.mailboxRef("revision", parent)
		}
		if err == nil {
			branchID, err = s.mailboxRef("branch", branch)
		}
		if err == nil {
			mergedID, err = s.mailboxRef("revision", merged)
		}
		if err != nil {
			break
		}
		state.Revisions[key] = map[string]string{"number": strconv.FormatInt(number, 10), "title": title, "body": body, "tags": tags,
			"created": strconv.FormatFloat(created, 'f', -1, 64), "parent": parentID, "branch": branchID,
			"versionName": versionName, "note": note, "summary": summary, "details": details, "styles": styles,
			"archived": strconv.FormatInt(archived, 10), "locked": strconv.FormatInt(locked, 10), "mergedFrom": mergedID, "pending": strconv.FormatInt(pending, 10)}
	}
	if err == nil {
		err = rows.Err()
	}
	rows.Close()
	if err != nil {
		return state, err
	}

	rows, err = s.db.Query("SELECT id,name,tip_id,origin_id FROM branches WHERE prompt_id=?", id)
	if err != nil {
		return state, err
	}
	for rows.Next() {
		var bid int64
		var name string
		var tip, origin sql.NullInt64
		if err = rows.Scan(&bid, &name, &tip, &origin); err != nil {
			break
		}
		var key, tipID, originID string
		key, err = s.syncObjectID("branch", bid)
		if err == nil {
			tipID, err = s.mailboxRef("revision", tip)
		}
		if err == nil {
			originID, err = s.mailboxRef("revision", origin)
		}
		if err != nil {
			break
		}
		state.Branches[key] = map[string]string{"name": name, "tip": tipID, "origin": originID}
	}
	if err == nil {
		err = rows.Err()
	}
	rows.Close()
	if err != nil {
		return state, err
	}

	rows, err = s.db.Query("SELECT id,branch_id,first_id,last_id,count FROM fold_groups WHERE prompt_id=?", id)
	if err != nil {
		return state, err
	}
	for rows.Next() {
		var fid, branch, first, last, count int64
		if err = rows.Scan(&fid, &branch, &first, &last, &count); err != nil {
			break
		}
		var key, branchID, firstID, lastID string
		key, err = s.syncObjectID("fold", fid)
		if err == nil {
			branchID, err = s.mailboxRef("branch", sql.NullInt64{Int64: branch, Valid: true})
		}
		if err == nil {
			firstID, err = s.mailboxRef("revision", sql.NullInt64{Int64: first, Valid: true})
		}
		if err == nil {
			lastID, err = s.mailboxRef("revision", sql.NullInt64{Int64: last, Valid: true})
		}
		if err != nil {
			break
		}
		state.Folds[key] = map[string]string{"branch": branchID, "first": firstID, "last": lastID, "count": strconv.FormatInt(count, 10)}
	}
	if err == nil {
		err = rows.Err()
	}
	rows.Close()
	if err != nil {
		return state, err
	}

	var branch, base sql.NullInt64
	var next int64
	if err = s.db.QueryRow("SELECT branch_id,base_revision_id,next_number FROM prompts WHERE id=?", id).Scan(&branch, &base, &next); err != nil {
		return state, err
	}
	branchID, err := s.mailboxRef("branch", branch)
	if err != nil {
		return state, err
	}
	baseID, err := s.mailboxRef("revision", base)
	if err != nil {
		return state, err
	}
	state.Current = map[string]string{"branch": branchID, "base": baseID, "next": strconv.FormatInt(next, 10)}
	return state, nil
}

func mailboxStateBytes(state mailboxState) ([]byte, error) { return json.Marshal(state) }

func mailboxDecode(data []byte) (mailboxState, error) {
	var state mailboxState
	err := json.Unmarshal(data, &state)
	if err == nil && (state.Revisions == nil || state.Branches == nil || state.Folds == nil || state.Current == nil) {
		err = domain.InvalidInput("同步快照缺少版本树")
	}
	return state, err
}

func mailboxValidIdentifier(id string) bool {
	if len(id) != 36 {
		return false
	}
	for i, c := range id {
		if i == 8 || i == 13 || i == 18 || i == 23 {
			if c != '-' {
				return false
			}
		} else if !strings.ContainsRune("0123456789abcdefABCDEF", c) {
			return false
		}
	}
	return true
}

func mailboxRead(path string, c *SyncChannel, device, kind, object string) (mailboxEnvelope, mailboxState, error) {
	var e mailboxEnvelope
	var state mailboxState
	info, err := os.Stat(path)
	if err != nil {
		return e, state, err
	}
	if info.Size() > 64<<20 {
		return e, state, domain.InvalidInput("同步快照超过 64 MB")
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return e, state, err
	}
	if err = json.Unmarshal(data, &e); err != nil {
		return e, state, err
	}
	if e.Version != 3 || e.Channel != c.ID || e.Device != device || e.Kind != kind || e.Object != object ||
		!mailboxValidIdentifier(e.ID) || e.Sequence < 1 || mailboxHash(e.Data) != e.Hash {
		return e, state, domain.InvalidInput("同步快照的协议、身份或校验值无效")
	}
	state, err = mailboxDecode(e.Data)
	return e, state, err
}

func mailboxKeys[M ~map[string]V, V any](values M) []string {
	keys := make([]string, 0, len(values))
	for key := range values {
		keys = append(keys, key)
	}
	sort.Strings(keys)
	return keys
}

func mailboxNullable(value string) any {
	if value == "" {
		return nil
	}
	return value
}

func mailboxNumber(value string) (int64, error) { return strconv.ParseInt(value, 10, 64) }

func mailboxFloat(value string) (float64, error) { return strconv.ParseFloat(value, 64) }

var errMailboxWaiting = errors.New("等待引用的文件夹或版本对象")

func mailboxReferenced(values map[string]map[string]string, key string) bool {
	return key == "" || values[key] != nil
}

func mailboxValidateGraph(state mailboxState) error {
	for _, r := range state.Revisions {
		if !mailboxReferenced(state.Revisions, r["parent"]) || !mailboxReferenced(state.Revisions, r["mergedFrom"]) || !mailboxReferenced(state.Branches, r["branch"]) {
			return domain.InvalidInput("同步快照引用了不存在的版本或分支")
		}
	}
	for _, b := range state.Branches {
		if !mailboxReferenced(state.Revisions, b["tip"]) || !mailboxReferenced(state.Revisions, b["origin"]) {
			return domain.InvalidInput("同步快照的分支指向不存在的版本")
		}
	}
	for _, f := range state.Folds {
		if !mailboxReferenced(state.Branches, f["branch"]) || !mailboxReferenced(state.Revisions, f["first"]) || !mailboxReferenced(state.Revisions, f["last"]) {
			return domain.InvalidInput("同步快照的折叠组引用无效")
		}
	}
	if !mailboxReferenced(state.Branches, state.Current["branch"]) || !mailboxReferenced(state.Revisions, state.Current["base"]) {
		return domain.InvalidInput("同步快照的工作位置引用无效")
	}
	return nil
}

func mailboxContains(values []string, id string) bool {
	for _, value := range values {
		if value == id {
			return true
		}
	}
	return false
}

func mailboxReceiptData(c *SyncChannel, receiver, sender string, e mailboxEnvelope) ([]byte, error) {
	return json.Marshal(mailboxReceipt{Version: 3, Channel: c.ID, Device: receiver, Sender: sender,
		Kind: e.Kind, Object: e.Object, ID: e.ID, Sequence: e.Sequence})
}

func mailboxEnvelopeData(e mailboxEnvelope) ([]byte, error) { return json.Marshal(e) }

func mailboxError(kind, object string, err error) error {
	return fmt.Errorf("%s %s: %w", kind, object, err)
}

func (s *Store) mailboxBind(kind, object string) (int64, error) {
	if !mailboxValidIdentifier(object) {
		return 0, domain.InvalidInput("同步对象编号无效")
	}
	id, exists, err := s.syncLocalID(kind, object)
	if err != nil || exists {
		return id, err
	}
	id, err = s.db.NextSyncSafeID(kind)
	if err != nil {
		return 0, err
	}
	if err = s.db.Exec("INSERT INTO sync_objects(kind,local_id,object_id) VALUES (?,?,?)", kind, id, object); err != nil {
		return 0, err
	}
	return id, nil
}

// The incoming graph is a complete state, so importing it never merges fields
// or creates an extra branch. Existing UUID mappings keep local IDs stable.
func (s *Store) mailboxReplaceGraph(promptID int64, state mailboxState) error {
	if err := mailboxValidateGraph(state); err != nil {
		return err
	}
	if err := s.db.Exec("DELETE FROM fold_groups WHERE prompt_id=?", promptID); err != nil {
		return err
	}
	if err := s.db.Exec("UPDATE prompts SET branch_id=NULL,base_revision_id=NULL WHERE id=?", promptID); err != nil {
		return err
	}
	if err := s.db.Exec("DELETE FROM revisions WHERE prompt_id=?", promptID); err != nil {
		return err
	}
	if err := s.db.Exec("DELETE FROM branches WHERE prompt_id=?", promptID); err != nil {
		return err
	}

	for _, object := range mailboxKeys(state.Branches) {
		value := state.Branches[object]
		id, err := s.mailboxBind("branch", object)
		if err != nil {
			return err
		}
		if value["name"] == "" {
			return domain.InvalidInput("同步分支名称为空")
		}
		if err = s.db.Exec("INSERT INTO branches(id,prompt_id,name) VALUES (?,?,?)", id, promptID, value["name"]); err != nil {
			return err
		}
	}
	for _, object := range mailboxKeys(state.Revisions) {
		value := state.Revisions[object]
		id, err := s.mailboxBind("revision", object)
		if err != nil {
			return err
		}
		number, err := mailboxNumber(value["number"])
		if err != nil {
			return err
		}
		created, err := mailboxFloat(value["created"])
		if err != nil {
			return err
		}
		archived, err := mailboxNumber(value["archived"])
		if err != nil {
			return err
		}
		locked, err := mailboxNumber(value["locked"])
		if err != nil {
			return err
		}
		pending, err := mailboxNumber(value["pending"])
		if err != nil {
			return err
		}
		if err = s.db.Exec(`INSERT INTO revisions(id,prompt_id,number,title,body,tags,created_at,version_name,note,summary,details,placeholder_styles,archived,locked,pending) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)`,
			id, promptID, number, value["title"], value["body"], value["tags"], created, value["versionName"], value["note"],
			value["summary"], value["details"], value["styles"], archived, locked, pending); err != nil {
			return err
		}
	}
	for _, object := range mailboxKeys(state.Revisions) {
		value := state.Revisions[object]
		id, _, err := s.syncLocalID("revision", object)
		if err != nil {
			return err
		}
		parent, err := s.mailboxID("revision", value["parent"])
		if err != nil {
			return err
		}
		branch, err := s.mailboxID("branch", value["branch"])
		if err != nil {
			return err
		}
		merged, err := s.mailboxID("revision", value["mergedFrom"])
		if err != nil {
			return err
		}
		if err = s.db.Exec("UPDATE revisions SET parent_id=?,branch_id=?,merged_from_id=? WHERE id=?", parent, branch, merged, id); err != nil {
			return err
		}
	}
	for _, object := range mailboxKeys(state.Branches) {
		value := state.Branches[object]
		id, _, err := s.syncLocalID("branch", object)
		if err != nil {
			return err
		}
		tip, err := s.mailboxID("revision", value["tip"])
		if err != nil {
			return err
		}
		origin, err := s.mailboxID("revision", value["origin"])
		if err != nil {
			return err
		}
		if err = s.db.Exec("UPDATE branches SET tip_id=?,origin_id=? WHERE id=?", tip, origin, id); err != nil {
			return err
		}
	}
	for _, object := range mailboxKeys(state.Folds) {
		value := state.Folds[object]
		id, err := s.mailboxBind("fold", object)
		if err != nil {
			return err
		}
		branch, err := s.mailboxID("branch", value["branch"])
		if err != nil {
			return err
		}
		first, err := s.mailboxID("revision", value["first"])
		if err != nil {
			return err
		}
		last, err := s.mailboxID("revision", value["last"])
		if err != nil {
			return err
		}
		count, err := mailboxNumber(value["count"])
		if err != nil {
			return err
		}
		if err = s.db.Exec("INSERT INTO fold_groups(id,prompt_id,branch_id,first_id,last_id,count) VALUES (?,?,?,?,?,?)", id, promptID, branch, first, last, count); err != nil {
			return err
		}
	}
	branch, err := s.mailboxID("branch", state.Current["branch"])
	if err != nil {
		return err
	}
	base, err := s.mailboxID("revision", state.Current["base"])
	if err != nil {
		return err
	}
	next, err := mailboxNumber(state.Current["next"])
	if err != nil {
		return err
	}
	return s.db.Exec("UPDATE prompts SET branch_id=?,base_revision_id=?,next_number=MAX(?,(SELECT COALESCE(MAX(number),0)+1 FROM revisions WHERE prompt_id=?)) WHERE id=?",
		branch, base, next, promptID, promptID)
}

func (s *Store) mailboxApplyState(c *SyncChannel, e mailboxEnvelope, state mailboxState) error {
	return s.db.Transaction(func() error { return s.mailboxApplyStateTx(c, e, state) })
}

func (s *Store) mailboxApplyStateTx(c *SyncChannel, e mailboxEnvelope, state mailboxState) error {
	if e.Kind != "folder" && e.Kind != "prompt" {
		return domain.InvalidInput("同步对象类型无效")
	}
	if e.Kind == "prompt" && state.Fields != nil {
		if err := mailboxValidateGraph(state); err != nil {
			return err
		}
	}
	{
		if state.Fields != nil {
			refs := []string{"folder", "trashFolder"}
			if e.Kind == "folder" {
				refs = []string{"parent", "trashRoot"}
			}
			for _, key := range refs {
				if state.Fields[key] == "" {
					continue
				}
				folderID, ok, err := s.syncLocalID("folder", state.Fields[key])
				if err != nil {
					return err
				}
				if !ok {
					return errMailboxWaiting
				}
				var exists int
				err = s.db.QueryRow("SELECT 1 FROM folders WHERE id=?", folderID).Scan(&exists)
				if errors.Is(err, sql.ErrNoRows) {
					return errMailboxWaiting
				}
				if err != nil {
					return err
				}
			}
		}
		if err := s.writeSync(e.Kind, e.Object, state.Fields); err != nil {
			return err
		}
		if e.Kind == "prompt" && state.Fields != nil {
			id, ok, err := s.syncLocalID("prompt", e.Object)
			if err != nil {
				return err
			}
			if !ok {
				return domain.InvalidInput("同步提示词编号丢失")
			}
			if err := s.mailboxReplaceGraph(id, state); err != nil {
				return err
			}
		}
		actual, err := s.mailboxExport(e.Kind, e.Object)
		if err != nil {
			return err
		}
		actualData, err := mailboxStateBytes(actual)
		if err != nil {
			return err
		}
		remoteData, err := mailboxStateBytes(state)
		if err != nil {
			return err
		}
		if mailboxHash(actualData) != mailboxHash(remoteData) {
			return domain.InvalidInput("同步快照应用后内容不一致，已回滚")
		}
		if err = s.db.Exec("INSERT OR REPLACE INTO sync_mailbox_state(channel_id,kind,object_id,head_id,local_hash) VALUES (?,?,?,?,?)",
			c.ID, e.Kind, e.Object, e.ID, mailboxHash(actualData)); err != nil {
			return err
		}
		if err = s.db.Exec("INSERT OR REPLACE INTO sync_mailbox_seen(channel_id,device_id,kind,object_id,sequence,snapshot_id) VALUES (?,?,?,?,?,?)",
			c.ID, e.Device, e.Kind, e.Object, e.Sequence, e.ID); err != nil {
			return err
		}
		if err = s.db.Exec("DELETE FROM sync_mailbox_outbox WHERE channel_id=? AND kind=? AND object_id=?", c.ID, e.Kind, e.Object); err != nil {
			return err
		}
		return s.db.Exec("DELETE FROM sync_mailbox_conflict WHERE channel_id=? AND kind=? AND object_id=?", c.ID, e.Kind, e.Object)
	}
}

func ensureMailboxManifest(c *SyncChannel) error {
	manifest := filepath.Join(mailboxRoot(c), "manifest.json")
	data, err := os.ReadFile(manifest)
	if err == nil {
		var value map[string]string
		if json.Unmarshal(data, &value) != nil || value["version"] != "3" || value["channel"] != c.ID {
			return domain.InvalidInput("新版同步目录标识不匹配")
		}
	} else if errors.Is(err, os.ErrNotExist) {
		data, _ = json.Marshal(map[string]string{"version": "3", "channel": c.ID})
		if err = mailboxWrite(manifest, data); err != nil {
			return err
		}
	} else {
		return err
	}
	return nil
}

func (s *Store) mailboxNextSequence(c *SyncChannel, kind, object string) (int64, error) {
	var sequence int64
	err := s.db.QueryRow("SELECT sequence FROM sync_mailbox_counter WHERE channel_id=? AND kind=? AND object_id=?", c.ID, kind, object).Scan(&sequence)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return 0, err
	}
	sequence++
	if err = s.db.Exec("INSERT OR REPLACE INTO sync_mailbox_counter(channel_id,kind,object_id,sequence) VALUES (?,?,?,?)", c.ID, kind, object, sequence); err != nil {
		return 0, err
	}
	return sequence, nil
}

func (s *Store) mailboxQueue(c *SyncChannel, device, kind, object, base string, resolves []string, state mailboxState) (mailboxEnvelope, error) {
	var e mailboxEnvelope
	data, err := mailboxStateBytes(state)
	if err != nil {
		return e, err
	}
	err = s.db.Transaction(func() error {
		var queueErr error
		e, queueErr = s.mailboxQueueTx(c, device, kind, object, base, resolves, data)
		return queueErr
	})
	return e, err
}

func (s *Store) mailboxQueueTx(c *SyncChannel, device, kind, object, base string, resolves []string, data []byte) (mailboxEnvelope, error) {
	var e mailboxEnvelope
	sequence, err := s.mailboxNextSequence(c, kind, object)
	if err != nil {
		return e, err
	}
	e = mailboxEnvelope{Version: 3, Channel: c.ID, Device: device, Kind: kind, Object: object,
		ID: domain.NewUUID(), Sequence: sequence, Base: base, Resolves: resolves,
		SavedAt: time.Now().UnixMilli(), Hash: mailboxHash(data), Data: data}
	e.DeviceName, _ = os.Hostname()
	encoded, err := mailboxEnvelopeData(e)
	if err != nil {
		return e, err
	}
	if err = s.db.Exec("INSERT OR REPLACE INTO sync_mailbox_outbox(channel_id,kind,object_id,snapshot_id,sequence,payload) VALUES (?,?,?,?,?,?)",
		c.ID, kind, object, e.ID, sequence, string(encoded)); err != nil {
		return e, err
	}
	err = s.db.Exec("INSERT OR REPLACE INTO sync_mailbox_state(channel_id,kind,object_id,head_id,local_hash) VALUES (?,?,?,COALESCE((SELECT head_id FROM sync_mailbox_state WHERE channel_id=? AND kind=? AND object_id=?),''),?)",
		c.ID, kind, object, c.ID, kind, object, mailboxHash(data))
	return e, err
}

func (s *Store) mailboxLocalObjects(kind string) ([]string, error) {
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
		if err = rows.Scan(&id); err != nil {
			break
		}
		ids = append(ids, id)
	}
	if err == nil {
		err = rows.Err()
	}
	rows.Close()
	if err != nil {
		return nil, err
	}
	for _, id := range ids {
		if _, err = s.syncObjectID(kind, id); err != nil {
			return nil, err
		}
	}
	rows, err = s.db.Query("SELECT object_id FROM sync_objects WHERE kind=?", kind)
	if err != nil {
		return nil, err
	}
	objects := []string{}
	for rows.Next() {
		var object string
		if err = rows.Scan(&object); err != nil {
			break
		}
		objects = append(objects, object)
	}
	if err == nil {
		err = rows.Err()
	}
	rows.Close()
	return objects, err
}

func (s *Store) mailboxQueueChanges(c *SyncChannel, device string) (int, error) {
	count := 0
	for _, kind := range []string{"folder", "prompt"} {
		objects, err := s.mailboxLocalObjects(kind)
		if err != nil {
			return count, err
		}
		for _, object := range objects {
			current, err := s.mailboxExport(kind, object)
			if err != nil {
				return count, err
			}
			data, err := mailboxStateBytes(current)
			if err != nil {
				return count, err
			}
			hash := mailboxHash(data)
			var head, localHash string
			err = s.db.QueryRow("SELECT head_id,local_hash FROM sync_mailbox_state WHERE channel_id=? AND kind=? AND object_id=?", c.ID, kind, object).Scan(&head, &localHash)
			if err != nil && !errors.Is(err, sql.ErrNoRows) {
				return count, err
			}
			if current.Fields == nil && errors.Is(err, sql.ErrNoRows) {
				continue
			}
			if hash == localHash {
				continue
			}
			var existing string
			err = s.db.QueryRow("SELECT payload FROM sync_mailbox_outbox WHERE channel_id=? AND kind=? AND object_id=?", c.ID, kind, object).Scan(&existing)
			if err != nil && !errors.Is(err, sql.ErrNoRows) {
				return count, err
			}
			resolves := []string{}
			if err == nil {
				var old mailboxEnvelope
				if err = json.Unmarshal([]byte(existing), &old); err != nil {
					return count, err
				}
				resolves = old.Resolves
			}
			if _, err = s.mailboxQueue(c, device, kind, object, head, resolves, current); err != nil {
				return count, err
			}
			count++
		}
	}
	return count, nil
}

func (s *Store) mailboxOutbox(c *SyncChannel, kind, object string) (*mailboxEnvelope, error) {
	var payload string
	err := s.db.QueryRow("SELECT payload FROM sync_mailbox_outbox WHERE channel_id=? AND kind=? AND object_id=?", c.ID, kind, object).Scan(&payload)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var e mailboxEnvelope
	if err = json.Unmarshal([]byte(payload), &e); err != nil {
		return nil, err
	}
	return &e, nil
}

func (s *Store) mailboxFlush(c *SyncChannel, device string) (int, error) {
	rows, err := s.db.Query("SELECT kind,object_id,payload FROM sync_mailbox_outbox WHERE channel_id=? ORDER BY kind,object_id", c.ID)
	if err != nil {
		return 0, err
	}
	type item struct{ kind, object, payload string }
	items := []item{}
	for rows.Next() {
		var value item
		if err = rows.Scan(&value.kind, &value.object, &value.payload); err != nil {
			break
		}
		items = append(items, value)
	}
	if err == nil {
		err = rows.Err()
	}
	rows.Close()
	if err != nil {
		return 0, err
	}
	count := 0
	for _, value := range items {
		path := mailboxSlot(c, device, value.kind, value.object)
		if previous, readErr := os.ReadFile(path); readErr == nil && string(previous) == value.payload {
			continue
		}
		if err = mailboxWrite(path, []byte(value.payload)); err != nil {
			return count, err
		}
		count++
	}
	return count, nil
}

func (s *Store) mailboxRecordIssue(c *SyncChannel, kind, object, payload, status, reason string) error {
	return s.db.Exec("INSERT OR REPLACE INTO sync_mailbox_conflict(channel_id,kind,object_id,payload,status,reason) VALUES (?,?,?,?,?,?)",
		c.ID, kind, object, payload, status, reason)
}

func (s *Store) mailboxWriteReceipt(c *SyncChannel, receiver, sender string, e mailboxEnvelope) error {
	data, err := mailboxReceiptData(c, receiver, sender, e)
	if err != nil {
		return err
	}
	path := mailboxReceiptPath(c, receiver, sender, e.Kind, e.Object)
	if previous, readErr := os.ReadFile(path); readErr == nil && string(previous) == string(data) {
		return nil
	}
	return mailboxWrite(path, data)
}

func (s *Store) mailboxSeen(c *SyncChannel, e mailboxEnvelope) (int64, string, error) {
	var sequence int64
	var id string
	err := s.db.QueryRow("SELECT sequence,snapshot_id FROM sync_mailbox_seen WHERE channel_id=? AND device_id=? AND kind=? AND object_id=?",
		c.ID, e.Device, e.Kind, e.Object).Scan(&sequence, &id)
	if errors.Is(err, sql.ErrNoRows) {
		return 0, "", nil
	}
	return sequence, id, err
}

func (s *Store) mailboxReceive(c *SyncChannel, device string) (int, error) {
	root := filepath.Join(mailboxRoot(c), "pending")
	devices, err := os.ReadDir(root)
	if errors.Is(err, os.ErrNotExist) {
		return 0, nil
	}
	if err != nil {
		return 0, err
	}
	count := 0
	for _, sender := range devices {
		if !sender.IsDir() || sender.Name() == device {
			continue
		}
		for _, kind := range []string{"folder", "prompt"} {
			folder := filepath.Join(root, sender.Name(), kind)
			files, readErr := os.ReadDir(folder)
			if errors.Is(readErr, os.ErrNotExist) {
				continue
			}
			if readErr != nil {
				return count, readErr
			}
			for _, file := range files {
				if file.IsDir() || !strings.HasSuffix(file.Name(), ".json") {
					continue
				}
				object := strings.TrimSuffix(file.Name(), ".json")
				path := filepath.Join(folder, file.Name())
				if !mailboxValidIdentifier(object) || !mailboxValidIdentifier(sender.Name()) {
					_ = s.mailboxRecordIssue(c, kind, object, "", "error", "同步文件的对象或设备编号无效")
					continue
				}
				e, state, readErr := mailboxRead(path, c, sender.Name(), kind, object)
				if readErr != nil {
					_ = s.mailboxRecordIssue(c, kind, object, "", "error", readErr.Error())
					continue
				}
				seenSequence, seenID, readErr := s.mailboxSeen(c, e)
				if readErr != nil {
					return count, readErr
				}
				if e.Sequence <= seenSequence {
					if e.Sequence == seenSequence && e.ID == seenID {
						if readErr = s.mailboxWriteReceipt(c, device, sender.Name(), e); readErr != nil {
							return count, readErr
						}
					} else if e.Sequence == seenSequence {
						_ = s.mailboxRecordIssue(c, kind, object, "", "error", "同一代数出现不同的快照编号")
					}
					continue
				}
				pending, readErr := s.mailboxOutbox(c, kind, object)
				if readErr != nil {
					return count, readErr
				}
				if pending != nil && !mailboxContains(e.Resolves, pending.ID) {
					local, localErr := s.mailboxExport(kind, object)
					if localErr != nil {
						return count, localErr
					}
					localData, localErr := mailboxStateBytes(local)
					if localErr != nil {
						return count, localErr
					}
					remoteData, localErr := mailboxStateBytes(state)
					if localErr != nil {
						return count, localErr
					}
					if mailboxHash(localData) != mailboxHash(remoteData) {
						payload, _ := mailboxEnvelopeData(e)
						if localErr = s.mailboxRecordIssue(c, kind, object, string(payload), "conflict", "两台设备都修改了此项目，请选择一份完整状态"); localErr != nil {
							return count, localErr
						}
						continue
					}
				}
				if readErr = s.mailboxApplyState(c, e, state); errors.Is(readErr, errMailboxWaiting) {
					payload, _ := mailboxEnvelopeData(e)
					_ = s.mailboxRecordIssue(c, kind, object, string(payload), "waiting", readErr.Error())
					continue
				} else if readErr != nil {
					_ = s.mailboxRecordIssue(c, kind, object, "", "error", readErr.Error())
					continue
				}
				if readErr = s.mailboxWriteReceipt(c, device, sender.Name(), e); readErr != nil {
					return count, readErr
				}
				count++
			}
		}
	}
	return count, nil
}

func (s *Store) mailboxReceiveReceipts(c *SyncChannel, device string) error {
	root := filepath.Join(mailboxRoot(c), "receipts")
	receivers, err := os.ReadDir(root)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	for _, receiver := range receivers {
		if !receiver.IsDir() || receiver.Name() == device {
			continue
		}
		for _, kind := range []string{"folder", "prompt"} {
			folder := filepath.Join(root, receiver.Name(), device, kind)
			files, readErr := os.ReadDir(folder)
			if errors.Is(readErr, os.ErrNotExist) {
				continue
			}
			if readErr != nil {
				return readErr
			}
			for _, file := range files {
				if file.IsDir() || !strings.HasSuffix(file.Name(), ".json") {
					continue
				}
				object := strings.TrimSuffix(file.Name(), ".json")
				data, readErr := os.ReadFile(filepath.Join(folder, file.Name()))
				if readErr != nil {
					continue
				}
				var receipt mailboxReceipt
				if json.Unmarshal(data, &receipt) != nil || receipt.Version != 3 || receipt.Channel != c.ID || receipt.Device != receiver.Name() ||
					receipt.Sender != device || receipt.Kind != kind || receipt.Object != object {
					continue
				}
				pending, readErr := s.mailboxOutbox(c, kind, object)
				if readErr != nil {
					return readErr
				}
				if pending == nil || pending.ID != receipt.ID || pending.Sequence != receipt.Sequence {
					continue
				}
				if readErr = s.db.Transaction(func() error {
					if err := s.db.Exec("UPDATE sync_mailbox_state SET head_id=? WHERE channel_id=? AND kind=? AND object_id=?", pending.ID, c.ID, kind, object); err != nil {
						return err
					}
					return s.db.Exec("DELETE FROM sync_mailbox_outbox WHERE channel_id=? AND kind=? AND object_id=? AND snapshot_id=?", c.ID, kind, object, pending.ID)
				}); readErr != nil {
					return readErr
				}
				slot := mailboxSlot(c, device, kind, object)
				if existing, _, readErr := mailboxRead(slot, c, device, kind, object); readErr == nil && existing.ID == pending.ID {
					if readErr = os.Remove(slot); readErr != nil && !errors.Is(readErr, os.ErrNotExist) {
						return readErr
					}
				}
			}
		}
	}
	return nil
}

func (s *Store) mailboxCleanup(c *SyncChannel, device string) error {
	for _, kind := range []string{"folder", "prompt"} {
		folder := filepath.Join(mailboxRoot(c), "pending", device, kind)
		files, err := os.ReadDir(folder)
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil {
			return err
		}
		for _, file := range files {
			if file.IsDir() || !strings.HasSuffix(file.Name(), ".json") {
				continue
			}
			object := strings.TrimSuffix(file.Name(), ".json")
			pending, err := s.mailboxOutbox(c, kind, object)
			if err != nil {
				return err
			}
			if pending != nil {
				continue
			}
			if err = os.Remove(filepath.Join(folder, file.Name())); err != nil && !errors.Is(err, os.ErrNotExist) {
				return err
			}
		}
	}
	root := filepath.Join(mailboxRoot(c), "receipts", device)
	senders, err := os.ReadDir(root)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	for _, sender := range senders {
		if !sender.IsDir() {
			continue
		}
		for _, kind := range []string{"folder", "prompt"} {
			folder := filepath.Join(root, sender.Name(), kind)
			files, readErr := os.ReadDir(folder)
			if errors.Is(readErr, os.ErrNotExist) {
				continue
			}
			if readErr != nil {
				return readErr
			}
			for _, file := range files {
				if file.IsDir() || !strings.HasSuffix(file.Name(), ".json") {
					continue
				}
				object := strings.TrimSuffix(file.Name(), ".json")
				if _, readErr = os.Stat(mailboxSlot(c, sender.Name(), kind, object)); errors.Is(readErr, os.ErrNotExist) {
					_ = os.Remove(filepath.Join(folder, file.Name()))
				}
			}
		}
	}
	return nil
}

func (s *Store) ScanMailbox() (SyncScanResult, error) {
	result := SyncScanResult{}
	c, err := s.ActiveSyncChannel()
	if err != nil {
		return result, err
	}
	if c == nil {
		return result, domain.InvalidInput("请先选择同步目录")
	}
	if info, statErr := os.Stat(c.Path); statErr != nil || !info.IsDir() {
		return result, domain.InvalidInput("同步文件夹不可访问")
	}
	if pending, err := s.PendingFullSnapshot(); err != nil {
		return result, err
	} else if pending != nil {
		return result, nil
	}
	if err = ensureMailboxManifest(c); err != nil {
		return result, err
	}
	device, err := s.syncDeviceID()
	if err != nil {
		return result, err
	}
	result.Sent, err = s.mailboxQueueChanges(c, device)
	if err != nil {
		return result, err
	}
	if _, err = s.mailboxFlush(c, device); err != nil {
		return result, err
	}
	if err = s.db.Exec("DELETE FROM sync_mailbox_conflict WHERE channel_id=?", c.ID); err != nil {
		return result, err
	}
	result.Received, err = s.mailboxReceive(c, device)
	if err != nil {
		return result, err
	}
	if err = s.mailboxReceiveReceipts(c, device); err != nil {
		return result, err
	}
	if err = s.mailboxCleanup(c, device); err != nil {
		return result, err
	}
	if result.Received > 0 {
		err = s.Reload()
	}
	return result, err
}

func (s *Store) MailboxIncoming() ([]SyncIncoming, error) {
	c, err := s.ActiveSyncChannel()
	if err != nil || c == nil {
		return []SyncIncoming{}, err
	}
	rows, err := s.db.Query("SELECT kind,object_id,payload,status,reason FROM sync_mailbox_conflict WHERE channel_id=? ORDER BY kind,object_id", c.ID)
	if err != nil {
		return nil, err
	}
	type entry struct{ kind, object, payload, status, reason string }
	entries := []entry{}
	for rows.Next() {
		var value entry
		if err = rows.Scan(&value.kind, &value.object, &value.payload, &value.status, &value.reason); err != nil {
			break
		}
		entries = append(entries, value)
	}
	if err == nil {
		err = rows.Err()
	}
	rows.Close()
	if err != nil {
		return nil, err
	}
	items := make([]SyncIncoming, 0, len(entries))
	for _, value := range entries {
		item := SyncIncoming{ID: "mailbox:" + value.kind + ":" + value.object, Kind: value.kind, Object: value.object,
			Status: value.status, Reason: value.reason, Conflicts: []string{}, Labels: map[string]string{}}
		local, exportErr := s.mailboxExport(value.kind, value.object)
		if exportErr != nil {
			return nil, exportErr
		}
		item.Local = local.Fields
		if value.payload != "" {
			var e mailboxEnvelope
			if err = json.Unmarshal([]byte(value.payload), &e); err != nil {
				return nil, err
			}
			remote, decodeErr := mailboxDecode(e.Data)
			if decodeErr != nil {
				return nil, decodeErr
			}
			item.Remote = remote.Fields
			item.Labels["device"] = e.Device
			item.Labels["deviceName"] = e.DeviceName
			item.Labels["savedAt"] = strconv.FormatInt(e.SavedAt, 10)
			item.Labels["remoteVersions"] = strconv.Itoa(len(remote.Revisions))
			item.Labels["localVersions"] = strconv.Itoa(len(local.Revisions))
			item.Labels["remotePreview"] = mailboxPreview(remote)
			item.Labels["localPreview"] = mailboxPreview(local)
			if value.status == "conflict" {
				item.Conflicts = []string{"snapshot"}
			}
		}
		item.Title = item.Remote["title"]
		if item.Title == "" {
			item.Title = item.Local["title"]
		}
		if item.Title == "" {
			item.Title = item.Remote["name"]
		}
		if item.Title == "" {
			item.Title = item.Local["name"]
		}
		if item.Title == "" {
			item.Title = "已删除项目"
		}
		if id, ok, lookupErr := s.syncLocalID(value.kind, value.object); lookupErr != nil {
			return nil, lookupErr
		} else if ok {
			item.LocalID = strconv.FormatInt(id, 10)
		}
		items = append(items, item)
	}
	return items, nil
}

func mailboxPreview(state mailboxState) string {
	type line struct {
		number    int
		id, value string
	}
	lines := make([]line, 0, len(state.Revisions))
	for id, node := range state.Revisions {
		number, _ := strconv.Atoi(node["number"])
		branch := state.Branches[node["branch"]]["name"]
		value := fmt.Sprintf("v%d · %s · %s · %s\n%s", number, branch, node["versionName"], node["title"], node["body"])
		lines = append(lines, line{number, id, value})
	}
	sort.Slice(lines, func(i, j int) bool {
		if lines[i].number != lines[j].number {
			return lines[i].number < lines[j].number
		}
		return lines[i].id < lines[j].id
	})
	values := make([]string, len(lines))
	for i, line := range lines {
		values[i] = line.value
	}
	return strings.Join(values, "\n\n")
}

func (s *Store) ResolveMailbox(eventID string, chooseRemote bool) error {
	parts := strings.Split(eventID, ":")
	if len(parts) != 3 || parts[0] != "mailbox" || (parts[1] != "prompt" && parts[1] != "folder") {
		return domain.InvalidInput("待处理项目编号无效")
	}
	c, err := s.ActiveSyncChannel()
	if err != nil {
		return err
	}
	if c == nil {
		return domain.InvalidInput("请先选择同步目录")
	}
	kind, object := parts[1], parts[2]
	var payload, status string
	if err = s.db.QueryRow("SELECT payload,status FROM sync_mailbox_conflict WHERE channel_id=? AND kind=? AND object_id=?", c.ID, kind, object).Scan(&payload, &status); err != nil {
		return err
	}
	if status != "conflict" {
		return domain.InvalidInput("此项目尚不需要选择版本")
	}
	var remote mailboxEnvelope
	if err = json.Unmarshal([]byte(payload), &remote); err != nil {
		return err
	}
	remoteState, err := mailboxDecode(remote.Data)
	if err != nil {
		return err
	}
	localState, err := s.mailboxExport(kind, object)
	if err != nil {
		return err
	}
	pending, err := s.mailboxOutbox(c, kind, object)
	if err != nil {
		return err
	}
	resolves := []string{remote.ID}
	if pending != nil {
		resolves = append(resolves, pending.ID)
	}
	device, err := s.syncDeviceID()
	if err != nil {
		return err
	}
	chosen := localState
	if chooseRemote {
		chosen = remoteState
	}
	data, err := mailboxStateBytes(chosen)
	if err != nil {
		return err
	}
	err = s.db.Transaction(func() error {
		if chooseRemote {
			if err := s.mailboxApplyStateTx(c, remote, remoteState); err != nil {
				return err
			}
		} else {
			if err := s.db.Exec("INSERT OR REPLACE INTO sync_mailbox_seen(channel_id,device_id,kind,object_id,sequence,snapshot_id) VALUES (?,?,?,?,?,?)",
				c.ID, remote.Device, kind, object, remote.Sequence, remote.ID); err != nil {
				return err
			}
			if err := s.db.Exec("DELETE FROM sync_mailbox_conflict WHERE channel_id=? AND kind=? AND object_id=?", c.ID, kind, object); err != nil {
				return err
			}
		}
		_, err := s.mailboxQueueTx(c, device, kind, object, remote.ID, resolves, data)
		return err
	})
	if err != nil {
		return err
	}
	if _, err = s.mailboxFlush(c, device); err != nil {
		return err
	}
	if err = s.mailboxWriteReceipt(c, device, remote.Device, remote); err != nil {
		return err
	}
	return s.Reload()
}
