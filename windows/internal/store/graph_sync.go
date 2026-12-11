package store

import (
	"bytes"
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

	"promptshelf/internal/domain"
)

// GraphTree is the v2 tree object. Revision values are hashes of immutable objects.
type GraphTree struct {
	Revisions map[string]string            `json:"revisions"`
	Branches  map[string]map[string]string `json:"branches"`
	Folds     map[string]map[string]string `json:"folds"`
	Current   map[string]string            `json:"current"`
}

type GraphEvent struct {
	Version    int               `json:"version"`
	Channel    string            `json:"channel"`
	Device     string            `json:"device"`
	ID         string            `json:"id"`
	Prompt     string            `json:"prompt"`
	Base       string            `json:"base"`
	Head       string            `json:"head"`
	PromptBase map[string]string `json:"promptBase,omitempty"`
}

func graphRoot(c *SyncChannel) string {
	if c.Epoch == "" {
		return filepath.Join(c.Path, "PromptShelfSync", "v2")
	}
	return filepath.Join(c.Path, "PromptShelfSync", "epochs", c.Epoch, "v2")
}
func graphHash(b []byte) string { h := sha256.Sum256(b); return hex.EncodeToString(h[:]) }
func graphEmpty() GraphTree {
	return GraphTree{map[string]string{}, map[string]map[string]string{}, map[string]map[string]string{}, map[string]string{}}
}

func graphWriteAtomic(path string, data []byte) error {
	file, err := os.CreateTemp(filepath.Dir(path), ".graph-*")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	if _, err := file.Write(data); err != nil {
		file.Close()
		return err
	}
	if err := file.Close(); err != nil {
		return err
	}
	return os.Rename(file.Name(), path)
}

func graphPut(c *SyncChannel, value any) (string, error) {
	var buffer bytes.Buffer
	encoder := json.NewEncoder(&buffer)
	encoder.SetEscapeHTML(false)
	if tree, ok := value.(GraphTree); ok {
		value = map[string]any{"revisions": tree.Revisions, "branches": tree.Branches, "folds": tree.Folds, "current": tree.Current}
	}
	if err := encoder.Encode(value); err != nil {
		return "", err
	}
	b := bytes.TrimSuffix(buffer.Bytes(), []byte("\n"))
	hash := graphHash(b)
	dir := filepath.Join(graphRoot(c), "objects", hash[:2])
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return "", err
	}
	path := filepath.Join(dir, hash+".json")
	if _, err := os.Stat(path); errors.Is(err, os.ErrNotExist) {
		if err := graphWriteAtomic(path, b); err != nil {
			return "", err
		}
	} else if err != nil {
		return "", err
	}
	return hash, nil
}

func graphGet(c *SyncChannel, hash string, value any) error {
	if len(hash) != 64 {
		return domain.InvalidInput("V2 对象编号无效")
	}
	if _, err := hex.DecodeString(hash); err != nil {
		return domain.InvalidInput("V2 对象编号无效")
	}
	b, err := os.ReadFile(filepath.Join(graphRoot(c), "objects", hash[:2], hash+".json"))
	if err != nil {
		return err
	}
	if graphHash(b) != hash {
		return domain.InvalidInput("V2 对象校验失败")
	}
	return json.Unmarshal(b, value)
}

func (s *Store) graphRef(kind string, id sql.NullInt64) (string, error) {
	if !id.Valid {
		return "", nil
	}
	return s.syncObjectID(kind, id.Int64)
}
func (s *Store) graphID(kind, object string) (any, error) {
	if object == "" {
		return nil, nil
	}
	id, ok, err := s.syncLocalID(kind, object)
	if err != nil {
		return nil, err
	}
	if !ok {
		return nil, domain.InvalidInput("V2 对象引用尚未导入：" + kind)
	}
	return id, nil
}
func (s *Store) graphBind(kind string, id int64, object string) error {
	return s.db.Exec("INSERT INTO sync_objects(kind,local_id,object_id) VALUES (?,?,?)", kind, id, object)
}
func (s *Store) graphSnapshot(promptID int64, c *SyncChannel) (GraphTree, error) {
	tree := graphEmpty()
	rows, err := s.db.Query(`SELECT id, number, title, body, tags, created_at, parent_id, branch_id, version_name, note, summary, details, placeholder_styles, archived, locked, merged_from_id, pending FROM revisions WHERE prompt_id = ?`, promptID)
	if err != nil {
		return tree, err
	}
	type rev struct {
		id, number, archived, locked, pending                          int64
		title, body, tags, versionName, note, summary, details, styles string
		created                                                        float64
		parent, branch, merged                                         sql.NullInt64
	}
	revisions := []rev{}
	for rows.Next() {
		var r rev
		if err := rows.Scan(&r.id, &r.number, &r.title, &r.body, &r.tags, &r.created, &r.parent, &r.branch, &r.versionName, &r.note, &r.summary, &r.details, &r.styles, &r.archived, &r.locked, &r.merged, &r.pending); err != nil {
			rows.Close()
			return tree, err
		}
		revisions = append(revisions, r)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return tree, err
	}
	for _, r := range revisions {
		object, err := s.syncObjectID("revision", r.id)
		if err != nil {
			return tree, err
		}
		parent, err := s.graphRef("revision", r.parent)
		if err != nil {
			return tree, err
		}
		branch, err := s.graphRef("branch", r.branch)
		if err != nil {
			return tree, err
		}
		merged, err := s.graphRef("revision", r.merged)
		if err != nil {
			return tree, err
		}
		value := map[string]string{"number": strconv.FormatInt(r.number, 10), "title": r.title, "body": r.body, "tags": r.tags, "created": strconv.FormatFloat(r.created, 'f', -1, 64), "parent": parent, "branch": branch, "versionName": r.versionName, "note": r.note, "summary": r.summary, "details": r.details, "styles": r.styles, "archived": strconv.FormatInt(r.archived, 10), "locked": strconv.FormatInt(r.locked, 10), "mergedFrom": merged, "pending": strconv.FormatInt(r.pending, 10)}
		hash, err := graphPut(c, value)
		if err != nil {
			return tree, err
		}
		tree.Revisions[object] = hash
	}
	branchRows, err := s.db.Query("SELECT id,name,tip_id,origin_id FROM branches WHERE prompt_id = ?", promptID)
	if err != nil {
		return tree, err
	}
	type br struct {
		id          int64
		name        string
		tip, origin sql.NullInt64
	}
	branches := []br{}
	for branchRows.Next() {
		var b br
		if err := branchRows.Scan(&b.id, &b.name, &b.tip, &b.origin); err != nil {
			branchRows.Close()
			return tree, err
		}
		branches = append(branches, b)
	}
	err = branchRows.Err()
	branchRows.Close()
	if err != nil {
		return tree, err
	}
	for _, b := range branches {
		object, err := s.syncObjectID("branch", b.id)
		if err != nil {
			return tree, err
		}
		tip, err := s.graphRef("revision", b.tip)
		if err != nil {
			return tree, err
		}
		origin, err := s.graphRef("revision", b.origin)
		if err != nil {
			return tree, err
		}
		tree.Branches[object] = map[string]string{"name": b.name, "tip": tip, "origin": origin}
	}
	foldRows, err := s.db.Query("SELECT id,branch_id,first_id,last_id,count FROM fold_groups WHERE prompt_id = ?", promptID)
	if err != nil {
		return tree, err
	}
	type fold struct{ id, branch, first, last, count int64 }
	folds := []fold{}
	for foldRows.Next() {
		var f fold
		if err := foldRows.Scan(&f.id, &f.branch, &f.first, &f.last, &f.count); err != nil {
			foldRows.Close()
			return tree, err
		}
		folds = append(folds, f)
	}
	err = foldRows.Err()
	foldRows.Close()
	if err != nil {
		return tree, err
	}
	for _, f := range folds {
		object, err := s.syncObjectID("fold", f.id)
		if err != nil {
			return tree, err
		}
		branch, err := s.graphRef("branch", sql.NullInt64{Int64: f.branch, Valid: true})
		if err != nil {
			return tree, err
		}
		first, err := s.graphRef("revision", sql.NullInt64{Int64: f.first, Valid: true})
		if err != nil {
			return tree, err
		}
		last, err := s.graphRef("revision", sql.NullInt64{Int64: f.last, Valid: true})
		if err != nil {
			return tree, err
		}
		tree.Folds[object] = map[string]string{"branch": branch, "first": first, "last": last, "count": strconv.FormatInt(f.count, 10)}
	}
	var currentBranch, currentBase sql.NullInt64
	var next int64
	err = s.db.QueryRow("SELECT branch_id,base_revision_id,next_number FROM prompts WHERE id = ?", promptID).Scan(&currentBranch, &currentBase, &next)
	if err != nil {
		return tree, err
	}
	branch, err := s.graphRef("branch", currentBranch)
	if err != nil {
		return tree, err
	}
	base, err := s.graphRef("revision", currentBase)
	if err != nil {
		return tree, err
	}
	tree.Current = map[string]string{"branch": branch, "base": base, "next": strconv.FormatInt(next, 10)}
	return tree, nil
}

func (s *Store) graphHead(channel, prompt string) (string, error) {
	var head string
	err := s.db.QueryRow("SELECT head FROM sync_graph_heads WHERE channel_id = ? AND prompt_id = ?", channel, prompt).Scan(&head)
	if errors.Is(err, sql.ErrNoRows) {
		return "", nil
	}
	return head, err
}
func (s *Store) graphSetHead(channel, prompt, head string) error {
	local := head
	if c, err := s.ActiveSyncChannel(); err != nil {
		return err
	} else if c != nil {
		if id, ok, err := s.syncLocalID("prompt", prompt); err != nil {
			return err
		} else if ok {
			tree, err := s.graphSnapshot(id, c)
			if err != nil {
				return err
			}
			value, err := graphPut(c, tree)
			if err != nil {
				return err
			}
			local = value
		} else {
			local = ""
		}
	}
	return s.db.Exec("INSERT OR REPLACE INTO sync_graph_heads(channel_id,prompt_id,head,local_hash) VALUES (?,?,?,?)", channel, prompt, head, local)
}

func (s *Store) graphCurrentHash(c *SyncChannel, prompt string) (string, error) {
	id, ok, err := s.syncLocalID("prompt", prompt)
	if err != nil || !ok {
		return "", err
	}
	if head, err := s.graphHead(c.ID, prompt); err != nil {
		return "", err
	} else if head == "" {
		var material int
		if err := s.db.QueryRow("SELECT (SELECT COUNT(*) FROM revisions WHERE prompt_id=?) + (SELECT COUNT(*) FROM fold_groups WHERE prompt_id=?) + (SELECT COUNT(*) FROM branches WHERE prompt_id=? AND (name!='main' OR tip_id IS NOT NULL OR origin_id IS NOT NULL))", id, id, id).Scan(&material); err != nil {
			return "", err
		}
		if material == 0 {
			return "", nil
		}
	}
	tree, err := s.graphSnapshot(id, c)
	if err != nil {
		return "", err
	}
	return graphPut(c, tree)
}

func (s *Store) graphContextHead(c *SyncChannel, prompt string) (string, error) {
	current, err := s.graphCurrentHash(c, prompt)
	if err != nil {
		return "", err
	}
	var head, local string
	err = s.db.QueryRow("SELECT head,local_hash FROM sync_graph_heads WHERE channel_id=? AND prompt_id=?", c.ID, prompt).Scan(&head, &local)
	if errors.Is(err, sql.ErrNoRows) {
		return current, nil
	}
	if err != nil {
		return "", err
	}
	if local == "" || local == current {
		return head, nil
	}
	return current, nil
}

func (s *Store) graphContextCompatible(c *SyncChannel, prompt, expected string) (bool, error) {
	cursor, err := s.graphContextHead(c, prompt)
	if err != nil {
		return false, err
	}
	if cursor == expected {
		return true, nil
	}
	rows, err := s.db.Query("SELECT base,head FROM sync_graph_inbox WHERE channel_id=? AND prompt_id=? AND status='applied'", c.ID, prompt)
	if err != nil {
		return false, err
	}
	history := map[string]string{}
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
	rows, err = s.db.Query("SELECT base_hash,head_hash FROM sync_history WHERE channel_id=? AND kind='graph' AND object_id=?", c.ID, prompt)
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
		if cursor == expected {
			return true, nil
		}
	}
	return false, nil
}

func (s *Store) scanGraph(c *SyncChannel, device string) (SyncScanResult, error) {
	result := SyncScanResult{}
	root := graphRoot(c)
	manifestPath := filepath.Join(root, "manifest.json")
	data, err := os.ReadFile(manifestPath)
	if errors.Is(err, os.ErrNotExist) {
		if err := os.MkdirAll(root, 0o755); err != nil {
			return result, err
		}
		data, _ = json.Marshal(map[string]string{"version": "2", "channel": c.ID})
		if err := graphWriteAtomic(manifestPath, data); err != nil {
			return result, err
		}
	} else if err != nil {
		return result, err
	}
	var manifest map[string]string
	if err := json.Unmarshal(data, &manifest); err != nil {
		return result, err
	}
	if manifest["version"] != "2" || manifest["channel"] != c.ID {
		return result, domain.InvalidInput("V2 同步目录标识不匹配")
	}
	events := filepath.Join(root, "events")
	if err := os.MkdirAll(events, 0o755); err != nil {
		return result, err
	}
	count, err := s.flushSyncOutbox(c, "graph")
	result.Sent += count
	if err != nil {
		return result, err
	}
	if err := s.db.Exec("DELETE FROM sync_graph_inbox WHERE channel_id = ? AND status = 'error' AND event_id LIKE 'invalid:%'", c.ID); err != nil {
		return result, err
	}
	err = filepath.WalkDir(events, func(path string, entry os.DirEntry, walkErr error) error {
		if walkErr != nil {
			return walkErr
		}
		if entry.IsDir() || filepath.Ext(path) != ".json" || filepath.Base(filepath.Dir(path)) == device {
			return nil
		}
		b, err := os.ReadFile(path)
		var event GraphEvent
		if err == nil {
			err = json.Unmarshal(b, &event)
		}
		if err == nil && (event.Version != 2 || event.Channel != c.ID || event.Device != filepath.Base(filepath.Dir(path)) || filepath.Base(path) != event.ID+"-"+graphHash(b)+".json") {
			err = fmt.Errorf("V2 事件校验失败")
		}
		if err == nil {
			var tree GraphTree
			err = graphGet(c, event.Head, &tree)
			if err == nil {
				for _, hash := range tree.Revisions {
					var node map[string]string
					if err = graphGet(c, hash, &node); err != nil {
						break
					}
				}
			}
		}
		if err == nil && event.Base != "" {
			var tree GraphTree
			err = graphGet(c, event.Base, &tree)
		}
		if err != nil {
			_ = s.db.Exec("INSERT OR REPLACE INTO sync_graph_inbox(channel_id,event_id,prompt_id,base,head,status,reason) VALUES (?,?,'','','','error',?)", c.ID, "invalid:"+filepath.Base(path), err.Error())
			return nil
		}
		var compacted int
		if err := s.db.QueryRow("SELECT 1 FROM sync_history WHERE channel_id=? AND event_id=?", c.ID, event.ID).Scan(&compacted); err == nil {
			return nil
		} else if !errors.Is(err, sql.ErrNoRows) {
			return err
		}
		var exists int
		e := s.db.QueryRow("SELECT 1 FROM sync_graph_inbox WHERE channel_id = ? AND event_id = ?", c.ID, event.ID).Scan(&exists)
		if e == nil {
			return nil
		}
		if !errors.Is(e, sql.ErrNoRows) {
			return e
		}
		var promptBase any
		if event.PromptBase != nil {
			promptBase = syncJSON(event.PromptBase)
		}
		if err := s.db.Exec("INSERT INTO sync_graph_inbox(channel_id,event_id,prompt_id,base,head,status,prompt_base) VALUES (?,?,?,?,?,'ready',?)", c.ID, event.ID, event.Prompt, event.Base, event.Head, promptBase); err != nil {
			return err
		}
		result.Received++
		return nil
	})
	if err != nil {
		return result, err
	}
	rows, err := s.db.Query("SELECT id FROM prompts")
	if err != nil {
		return result, err
	}
	ids := []int64{}
	for rows.Next() {
		var id int64
		if err := rows.Scan(&id); err != nil {
			rows.Close()
			return result, err
		}
		ids = append(ids, id)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return result, err
	}
	for _, id := range ids {
		object, err := s.syncObjectID("prompt", id)
		if err != nil {
			return result, err
		}
		tree, err := s.graphSnapshot(id, c)
		if err != nil {
			return result, err
		}
		head, err := graphPut(c, tree)
		if err != nil {
			return result, err
		}
		old, err := s.graphHead(c.ID, object)
		if err != nil {
			return result, err
		}
		if head == old {
			continue
		}
		promptBase, err := s.syncCurrent("prompt", object)
		if err != nil {
			return result, err
		}
		event := GraphEvent{Version: 2, Channel: c.ID, Device: device, ID: domain.NewUUID(), Prompt: object, Base: old, Head: head, PromptBase: promptBase}
		b, err := json.Marshal(event)
		if err != nil {
			return result, err
		}
		if err := s.queueSyncEvent(c.ID, "graph", object, event.ID, b, head); err != nil {
			return result, err
		}
		count, err := s.flushSyncOutbox(c, "graph")
		result.Sent += count
		if err != nil {
			return result, err
		}
	}
	return result, nil
}

func (s *Store) graphIncoming(c *SyncChannel) ([]SyncIncoming, error) {
	rows, err := s.db.Query("SELECT event_id,prompt_id,base,head,status,reason,COALESCE(prompt_base,'null') FROM sync_graph_inbox WHERE channel_id = ? AND status IN ('ready','error') ORDER BY rowid ASC", c.ID)
	if err != nil {
		return nil, err
	}
	type row struct{ id, prompt, base, head, status, reason, promptBase string }
	entries := []row{}
	for rows.Next() {
		var r row
		if err := rows.Scan(&r.id, &r.prompt, &r.base, &r.head, &r.status, &r.reason, &r.promptBase); err != nil {
			rows.Close()
			return nil, err
		}
		entries = append(entries, r)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return nil, err
	}
	items := []SyncIncoming{}
	for _, r := range entries {
		item := SyncIncoming{ID: r.id, Kind: "graph", Object: r.prompt, Status: r.status, Reason: r.reason, Title: "版本树", Conflicts: []string{}}
		if r.status == "error" {
			item.Title = "文件异常"
		} else {
			var tree GraphTree
			if err := graphGet(c, r.head, &tree); err != nil {
				return nil, err
			}
			item.Remote = map[string]string{"title": "版本树", "body": fmt.Sprintf("%d 个版本 · %d 条分支 · %d 个折叠组", len(tree.Revisions), len(tree.Branches), len(tree.Folds))}
			promptID, ok, err := s.syncLocalID("prompt", r.prompt)
			if err != nil {
				return nil, err
			}
			var localRevision int
			revisionErr := sql.ErrNoRows
			if ok {
				revisionErr = s.db.QueryRow("SELECT 1 FROM revisions WHERE prompt_id=? LIMIT 1", promptID).Scan(&localRevision)
			}
			if revisionErr != nil && !errors.Is(revisionErr, sql.ErrNoRows) {
				return nil, revisionErr
			}
			checkpointBootstrap := false
			if s.syncCheckpointID(c, "graph", r.prompt) == r.id && revisionErr != nil {
				baseline, err := s.syncBaseline(c.ID, "prompt", r.prompt)
				if err != nil {
					return nil, err
				}
				localPrompt, err := s.syncCurrent("prompt", r.prompt)
				if err != nil {
					return nil, err
				}
				head, err := s.graphHead(c.ID, r.prompt)
				if err != nil {
					return nil, err
				}
				checkpointBootstrap = head == "" && syncEqual(localPrompt, baseline)
			}
			promptDiverged := false
			if r.promptBase != "null" && !checkpointBootstrap {
				compatible, err := s.syncPromptContextCompatible(c, r.prompt, parseSyncJSON(r.promptBase))
				if err != nil {
					return nil, err
				}
				promptDiverged = !compatible
			}
			promptPending := false
			if promptDiverged {
				var exists int
				checkErr := s.db.QueryRow("SELECT 1 FROM sync_inbox WHERE channel_id=? AND kind='prompt' AND object_id=? AND data_json=? AND status IN ('ready','waiting') LIMIT 1", c.ID, r.prompt, r.promptBase).Scan(&exists)
				if checkErr != nil && !errors.Is(checkErr, sql.ErrNoRows) {
					return nil, checkErr
				}
				promptPending = checkErr == nil
			}
			knownDeletedRevision := false
			if ok && revisionErr != nil && r.base != "" {
				var baseTree GraphTree
				if err := graphGet(c, r.base, &baseTree); err != nil {
					return nil, err
				}
				for object := range baseTree.Revisions {
					_, known, err := s.syncLocalID("revision", object)
					if err != nil {
						return nil, err
					}
					if known {
						knownDeletedRevision = true
						break
					}
				}
			}
			if ok && (revisionErr == nil || knownDeletedRevision) {
				base := graphEmpty()
				if r.base != "" {
					if err := graphGet(c, r.base, &base); err != nil {
						return nil, err
					}
				}
				local, err := s.graphSnapshot(promptID, c)
				if err != nil {
					return nil, err
				}
				localHead, err := s.graphContextHead(c, r.prompt)
				if err != nil {
					return nil, err
				}
				diverged := localHead != r.base && r.head != r.base && localHead != r.head
				item.Base = map[string]string{}
				item.Local = map[string]string{}
				for object, hash := range tree.Revisions {
					here, hasLocal := local.Revisions[object]
					old, hasBase := base.Revisions[object]
					if hasLocal && (here == old || here == hash) || !hasLocal && (!hasBase || old == hash) {
						continue
					}
					item.Conflicts = append(item.Conflicts, object)
					item.Remote[object], err = graphRevisionPreview(c, hash)
					if err != nil {
						return nil, err
					}
					if hasBase {
						item.Base[object], err = graphRevisionPreview(c, old)
						if err != nil {
							return nil, err
						}
					}
					if hasLocal {
						item.Local[object], err = graphRevisionPreview(c, here)
						if err != nil {
							return nil, err
						}
					} else {
						item.Local[object] = "已删除"
					}
				}
				for object, old := range base.Revisions {
					if _, remoteHas := tree.Revisions[object]; remoteHas {
						continue
					}
					if here, localHas := local.Revisions[object]; localHas && here != old {
						item.Conflicts = append(item.Conflicts, object)
						item.Remote[object] = "已删除"
						item.Base[object], err = graphRevisionPreview(c, old)
						if err != nil {
							return nil, err
						}
						item.Local[object], err = graphRevisionPreview(c, here)
						if err != nil {
							return nil, err
						}
					}
				}
				for object, value := range tree.Folds {
					if local.Folds[object] == nil || graphMapEqual(local.Folds[object], base.Folds[object]) || graphMapEqual(local.Folds[object], value) {
						continue
					}
					item.Conflicts = append(item.Conflicts, object)
					item.Remote[object] = fmt.Sprint(value)
					item.Base[object] = fmt.Sprint(base.Folds[object])
					item.Local[object] = fmt.Sprint(local.Folds[object])
				}
				sort.Strings(item.Conflicts)
				if diverged && len(item.Conflicts) == 0 {
					item.Status = "conflict"
					item.Reason = "两端都修改了此提示词的版本树，请确认合并结果"
				}
			}
			var predecessor int
			depErr := s.db.QueryRow("SELECT 1 FROM sync_graph_inbox WHERE channel_id=? AND head=? AND event_id!=? AND status='ready' LIMIT 1", c.ID, r.base, r.id).Scan(&predecessor)
			if depErr != nil && !errors.Is(depErr, sql.ErrNoRows) {
				return nil, depErr
			}
			if !ok || depErr == nil || promptPending {
				item.Status = "waiting"
				item.Reason = "请先应用对应提示词或前一条版本树变更"
			} else if promptDiverged || len(item.Conflicts) > 0 {
				item.Status = "conflict"
				if promptDiverged {
					item.Reason = "本地草稿与远端版本树的起点不同，请确认"
				}
			}
		}
		items = append(items, item)
	}
	return items, nil
}

func graphRevisionPreview(c *SyncChannel, hash string) (string, error) {
	var node map[string]string
	if err := graphGet(c, hash, &node); err != nil {
		return "", err
	}
	return node["versionName"] + " · " + node["title"] + "\n" + node["body"], nil
}

func (s *Store) graphUniqueBranchName(promptID int64, desired string) (string, error) {
	name := desired
	for i := 2; ; i++ {
		var exists int
		err := s.db.QueryRow("SELECT 1 FROM branches WHERE prompt_id = ? AND name = ?", promptID, name).Scan(&exists)
		if errors.Is(err, sql.ErrNoRows) {
			return name, nil
		}
		if err != nil {
			return "", err
		}
		name = fmt.Sprintf("%s %d", desired, i)
	}
}
func (s *Store) graphWriteRevision(promptID int64, id *int64, value map[string]string) (int64, error) {
	number, _ := strconv.ParseInt(value["number"], 10, 64)
	var occupied int64
	err := s.db.QueryRow("SELECT id FROM revisions WHERE prompt_id = ? AND number = ?", promptID, number).Scan(&occupied)
	if err == nil && (id == nil || occupied != *id) {
		err = s.db.QueryRow("SELECT COALESCE(MAX(number),0)+1 FROM revisions WHERE prompt_id = ?", promptID).Scan(&number)
	}
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return 0, err
	}
	created, _ := strconv.ParseFloat(value["created"], 64)
	archived, _ := strconv.Atoi(value["archived"])
	locked, _ := strconv.Atoi(value["locked"])
	pending, _ := strconv.Atoi(value["pending"])
	fields := []any{number, value["title"], value["body"], value["tags"], created, value["versionName"], value["note"], value["summary"], value["details"], value["styles"], archived, locked, pending}
	if id != nil {
		fields = append(fields, *id)
		return *id, s.db.Exec("UPDATE revisions SET number=?,title=?,body=?,tags=?,created_at=?,version_name=?,note=?,summary=?,details=?,placeholder_styles=?,archived=?,locked=?,pending=? WHERE id=?", fields...)
	}
	newID, err := s.db.NextSyncSafeID("revision")
	if err != nil {
		return 0, err
	}
	fields = append([]any{newID, promptID}, fields...)
	if err := s.db.Exec("INSERT INTO revisions(id,prompt_id,number,title,body,tags,created_at,version_name,note,summary,details,placeholder_styles,archived,locked,pending) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)", fields...); err != nil {
		return 0, err
	}
	return newID, nil
}

func graphMapEqual(a, b map[string]string) bool {
	if len(a) != len(b) {
		return false
	}
	for k, v := range a {
		if b[k] != v {
			return false
		}
	}
	return true
}
func (s *Store) applyGraph(c *SyncChannel, eventID string, remoteFields []string) error {
	var prompt, baseHash, head string
	err := s.db.QueryRow("SELECT prompt_id,base,head FROM sync_graph_inbox WHERE channel_id=? AND event_id=? AND status='ready'", c.ID, eventID).Scan(&prompt, &baseHash, &head)
	if err != nil {
		return err
	}
	promptID, ok, err := s.syncLocalID("prompt", prompt)
	if err != nil {
		return err
	}
	if !ok {
		return domain.InvalidInput("请先导入对应提示词")
	}
	var remote GraphTree
	if err := graphGet(c, head, &remote); err != nil {
		return err
	}
	for object, value := range remote.Branches {
		if value["name"] == "main" {
			if _, ok, err := s.syncLocalID("branch", object); err != nil {
				return err
			} else if ok {
				break
			}
			var branchID int64
			if err := s.db.QueryRow("SELECT id FROM branches WHERE prompt_id=? AND name='main' LIMIT 1", promptID).Scan(&branchID); err == nil {
				var mapped int
				if err := s.db.QueryRow("SELECT 1 FROM sync_objects WHERE kind='branch' AND local_id=?", branchID).Scan(&mapped); errors.Is(err, sql.ErrNoRows) {
					if err := s.graphBind("branch", branchID, object); err != nil {
						return err
					}
				} else if err != nil {
					return err
				}
			} else if !errors.Is(err, sql.ErrNoRows) {
				return err
			}
			break
		}
	}
	base := graphEmpty()
	if baseHash != "" {
		if err := graphGet(c, baseHash, &base); err != nil {
			return err
		}
	}
	local, err := s.graphSnapshot(promptID, c)
	if err != nil {
		return err
	}
	localHead, err := graphPut(c, local)
	if err != nil {
		return err
	}
	selected := map[string]bool{}
	for _, field := range remoteFields {
		selected[field] = true
	}
	return s.db.Transaction(func() error {
		branchKeys := make([]string, 0, len(remote.Branches))
		for k := range remote.Branches {
			branchKeys = append(branchKeys, k)
		}
		sort.Strings(branchKeys)
		for _, object := range branchKeys {
			if _, ok, err := s.syncLocalID("branch", object); err != nil {
				return err
			} else if ok {
				continue
			}
			name, err := s.graphUniqueBranchName(promptID, remote.Branches[object]["name"])
			if err != nil {
				return err
			}
			id, err := s.db.NextSyncSafeID("branch")
			if err != nil {
				return err
			}
			if err := s.db.Exec("INSERT INTO branches(id,prompt_id,name) VALUES (?,?,?)", id, promptID, name); err != nil {
				return err
			}
			if err := s.graphBind("branch", id, object); err != nil {
				return err
			}
		}
		revisionKeys := make([]string, 0, len(remote.Revisions))
		for k := range remote.Revisions {
			revisionKeys = append(revisionKeys, k)
		}
		sort.Strings(revisionKeys)
		for _, object := range revisionKeys {
			hash := remote.Revisions[object]
			var value map[string]string
			if err := graphGet(c, hash, &value); err != nil {
				return err
			}
			id, exists, err := s.syncLocalID("revision", object)
			if err != nil {
				return err
			}
			if exists {
				localHash, localPresent := local.Revisions[object]
				baseHash, basePresent := base.Revisions[object]
				if localPresent && localHash == hash || (localHash != baseHash && !selected[object]) {
					continue
				}
				if localPresent {
					if _, err := s.graphWriteRevision(promptID, &id, value); err != nil {
						return err
					}
				} else {
					if basePresent && !selected[object] {
						continue
					}
					newID, err := s.graphWriteRevision(promptID, nil, value)
					if err != nil {
						return err
					}
					if err := s.db.Exec("UPDATE sync_objects SET local_id=? WHERE kind='revision' AND object_id=?", newID, object); err != nil {
						return err
					}
				}
			} else {
				id, err := s.graphWriteRevision(promptID, nil, value)
				if err != nil {
					return err
				}
				if err := s.graphBind("revision", id, object); err != nil {
					return err
				}
			}
		}
		for _, object := range revisionKeys {
			if _, present := local.Revisions[object]; !present {
				if _, existedBefore := base.Revisions[object]; existedBefore && !selected[object] {
					continue
				}
			}
			if _, exists := local.Revisions[object]; exists && local.Revisions[object] != base.Revisions[object] && !selected[object] {
				continue
			}
			var value map[string]string
			if err := graphGet(c, remote.Revisions[object], &value); err != nil {
				return err
			}
			id, _, err := s.syncLocalID("revision", object)
			if err != nil {
				return err
			}
			parent, err := s.graphID("revision", value["parent"])
			if err != nil {
				return err
			}
			branch, err := s.graphID("branch", value["branch"])
			if err != nil {
				return err
			}
			merged, err := s.graphID("revision", value["mergedFrom"])
			if err != nil {
				return err
			}
			if err := s.db.Exec("UPDATE revisions SET parent_id=?,branch_id=?,merged_from_id=? WHERE id=?", parent, branch, merged, id); err != nil {
				return err
			}
		}
		for _, object := range branchKeys {
			value := remote.Branches[object]
			id, _, err := s.syncLocalID("branch", object)
			if err != nil {
				return err
			}
			here, has := local.Branches[object]
			if has && base.Branches[object] != nil && !graphMapEqual(here, base.Branches[object]) && !graphMapEqual(here, value) {
				if graphMapEqual(value, base.Branches[object]) {
					continue
				}
				if here["tip"] != value["tip"] && value["tip"] != "" {
					tip, err := s.graphID("revision", value["tip"])
					if err != nil {
						return err
					}
					origin, err := s.graphID("revision", value["origin"])
					if err != nil {
						return err
					}
					name, err := s.graphUniqueBranchName(promptID, value["name"]+" (远端)")
					if err != nil {
						return err
					}
					id, err := s.db.NextSyncSafeID("branch")
					if err != nil {
						return err
					}
					if err := s.db.Exec("INSERT INTO branches(id,prompt_id,name,tip_id,origin_id) VALUES (?,?,?,?,?)", id, promptID, name, tip, origin); err != nil {
						return err
					}
				}
				continue
			}
			tip, err := s.graphID("revision", value["tip"])
			if err != nil {
				return err
			}
			origin, err := s.graphID("revision", value["origin"])
			if err != nil {
				return err
			}
			if err := s.db.Exec("UPDATE branches SET tip_id=?,origin_id=? WHERE id=?", tip, origin, id); err != nil {
				return err
			}
		}
		foldKeys := make([]string, 0, len(remote.Folds))
		for k := range remote.Folds {
			foldKeys = append(foldKeys, k)
		}
		sort.Strings(foldKeys)
		for _, object := range foldKeys {
			value := remote.Folds[object]
			here, has := local.Folds[object]
			if has && !graphMapEqual(here, base.Folds[object]) && !graphMapEqual(here, value) && !selected[object] {
				continue
			}
			branch, err := s.graphID("branch", value["branch"])
			if err != nil {
				return err
			}
			first, err := s.graphID("revision", value["first"])
			if err != nil {
				return err
			}
			last, err := s.graphID("revision", value["last"])
			if err != nil {
				return err
			}
			count, _ := strconv.Atoi(value["count"])
			id, exists, err := s.syncLocalID("fold", object)
			if err != nil {
				return err
			}
			if exists {
				err = s.db.Exec("UPDATE fold_groups SET branch_id=?,first_id=?,last_id=?,count=? WHERE id=?", branch, first, last, count, id)
			} else {
				var id int64
				id, err = s.db.NextSyncSafeID("fold")
				if err == nil {
					err = s.db.Exec("INSERT INTO fold_groups(id,prompt_id,branch_id,first_id,last_id,count) VALUES (?,?,?,?,?,?)", id, promptID, branch, first, last, count)
				}
				if err == nil {
					err = s.graphBind("fold", id, object)
				}
			}
			if err != nil {
				return err
			}
		}
		for object, old := range base.Folds {
			if _, present := remote.Folds[object]; present {
				continue
			}
			if here, exists := local.Folds[object]; exists && (graphMapEqual(here, old) || selected[object]) {
				id, ok, err := s.syncLocalID("fold", object)
				if err != nil {
					return err
				}
				if ok {
					if err := s.db.Exec("DELETE FROM fold_groups WHERE id=?", id); err != nil {
						return err
					}
				}
			}
		}
		if graphMapEqual(local.Current, base.Current) || len(local.Revisions) == 0 {
			branch, err := s.graphID("branch", remote.Current["branch"])
			if err != nil {
				return err
			}
			currentBase, err := s.graphID("revision", remote.Current["base"])
			if err != nil {
				return err
			}
			next, _ := strconv.Atoi(remote.Current["next"])
			if err := s.db.Exec("UPDATE prompts SET branch_id=?,base_revision_id=?,next_number=MAX(next_number,?) WHERE id=?", branch, currentBase, next, promptID); err != nil {
				return err
			}
		}
		if err := s.db.Exec("UPDATE prompts SET next_number=MAX(next_number,(SELECT COALESCE(MAX(number),0)+1 FROM revisions WHERE prompt_id=?)) WHERE id=?", promptID, promptID); err != nil {
			return err
		}
		for object, old := range base.Revisions {
			if _, present := remote.Revisions[object]; present {
				continue
			}
			if here, exists := local.Revisions[object]; exists && (here == old || selected[object]) {
				id, ok, err := s.syncLocalID("revision", object)
				if err != nil {
					return err
				}
				if ok {
					if err := s.db.Exec("DELETE FROM revisions WHERE id=?", id); err != nil {
						return err
					}
				}
			}
		}
		for object, old := range base.Branches {
			if _, present := remote.Branches[object]; present {
				continue
			}
			if here, exists := local.Branches[object]; exists && (graphMapEqual(here, old) || selected[object]) {
				id, ok, err := s.syncLocalID("branch", object)
				if err != nil {
					return err
				}
				if ok {
					if err := s.db.Exec("DELETE FROM branches WHERE id=?", id); err != nil {
						return err
					}
				}
			}
		}
		if localHead == baseHash {
			actual, err := s.graphSnapshot(promptID, c)
			if err != nil {
				return err
			}
			actualHead, err := graphPut(c, actual)
			if err != nil {
				return err
			}
			if actualHead != head {
				return domain.InvalidInput("版本树接收后与目标快照不一致，已回滚")
			}
		}
		if err := s.graphSetHead(c.ID, prompt, head); err != nil {
			return err
		}
		return s.db.Exec("UPDATE sync_graph_inbox SET status='applied' WHERE channel_id=? AND event_id=?", c.ID, eventID)
	})
}

func (s *Store) rejectGraph(c *SyncChannel, eventID string) error {
	return s.db.Exec("UPDATE sync_graph_inbox SET status='rejected' WHERE channel_id=? AND event_id=?", c.ID, eventID)
}
