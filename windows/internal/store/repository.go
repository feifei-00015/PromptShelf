package store

import (
	"database/sql"
	"encoding/json"
	"fmt"
	"path/filepath"
	"time"

	"promptshelf/internal/domain"
)

func nowSeconds() float64 {
	return float64(time.Now().UnixNano()) / 1e9
}

func secondsValue(value time.Time) float64 {
	return float64(value.UnixNano()) / 1e9
}

func nullableInt(value sql.NullInt64) *int64 {
	if !value.Valid {
		return nil
	}
	converted := value.Int64
	return &converted
}

func nullableFloat(value sql.NullFloat64) *float64 {
	if !value.Valid {
		return nil
	}
	converted := value.Float64
	return &converted
}

func nullableString(value sql.NullString) string {
	if !value.Valid {
		return ""
	}
	return value.String
}

func boolInt(value bool) int {
	if value {
		return 1
	}
	return 0
}

func stylesJSON(styles []domain.PlaceholderStyle) string {
	if styles == nil {
		styles = []domain.PlaceholderStyle{}
	}
	data, err := json.Marshal(styles)
	if err != nil {
		return "[]"
	}
	return string(data)
}

func decodeStyles(value string) []domain.PlaceholderStyle {
	if value == "" {
		return []domain.PlaceholderStyle{}
	}
	var styles []domain.PlaceholderStyle
	if err := json.Unmarshal([]byte(value), &styles); err != nil || styles == nil {
		return []domain.PlaceholderStyle{}
	}
	return styles
}

// MARK: - Reads

func (s *Store) readFolders(query string, args ...any) ([]domain.Folder, error) {
	rows, err := s.db.Query(query, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []domain.Folder{}
	for rows.Next() {
		var folder domain.Folder
		var parent, trashRoot sql.NullInt64
		var deletedAt sql.NullFloat64
		if err := rows.Scan(&folder.ID, &parent, &folder.Name, &deletedAt, &trashRoot); err != nil {
			return nil, sqliteError(err)
		}
		folder.ParentID = nullableInt(parent)
		folder.DeletedAt = nullableFloat(deletedAt)
		folder.TrashRootID = nullableInt(trashRoot)
		out = append(out, folder)
	}
	return out, sqliteError(rows.Err())
}

func (s *Store) queryFolders() ([]domain.Folder, error) {
	return s.readFolders(`SELECT id, parent_id, name, deleted_at, trash_root_id FROM folders
		WHERE deleted_at IS NULL ORDER BY name COLLATE NOCASE`)
}

func (s *Store) queryDeletedFolders() ([]domain.Folder, error) {
	return s.readFolders(`SELECT id, parent_id, name, deleted_at, trash_root_id FROM folders
		WHERE deleted_at IS NOT NULL ORDER BY name COLLATE NOCASE`)
}

func (s *Store) queryAllFolders() ([]domain.Folder, error) {
	return s.readFolders(`SELECT id, parent_id, name, deleted_at, trash_root_id FROM folders
		ORDER BY name COLLATE NOCASE`)
}

func (s *Store) queryPrompts() ([]domain.Prompt, error) {
	rows, err := s.db.Query(`SELECT p.id, p.folder_id, COALESCE(p.draft_title, '未命名提示词'),
		COALESCE(p.draft_body, ''), COALESCE(p.draft_tags, ''),
		COALESCE(b.number, 0), COALESCE(p.draft_saved_at, 0), p.branch_id, p.base_revision_id,
		p.deleted_at, COALESCE(p.draft_placeholder_styles, '[]'), p.trash_folder_id,
		COALESCE(p.summary, ''), COALESCE(p.author, '')
		FROM prompts p LEFT JOIN revisions b ON b.id = p.base_revision_id
		ORDER BY p.draft_saved_at DESC, p.id DESC`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []domain.Prompt{}
	for rows.Next() {
		var prompt domain.Prompt
		var folderID, branchID, baseID, trashFolderID sql.NullInt64
		var deletedAt sql.NullFloat64
		var styles string
		if err := rows.Scan(&prompt.ID, &folderID, &prompt.Title, &prompt.Body, &prompt.Tags,
			&prompt.Version, &prompt.UpdatedAt, &branchID, &baseID, &deletedAt, &styles,
			&trashFolderID, &prompt.Summary, &prompt.Author); err != nil {
			return nil, sqliteError(err)
		}
		prompt.FolderID = nullableInt(folderID)
		prompt.BranchID = nullableInt(branchID)
		prompt.BaseID = nullableInt(baseID)
		prompt.DeletedAt = nullableFloat(deletedAt)
		prompt.PlaceholderStyles = decodeStyles(styles)
		prompt.TrashFolderID = nullableInt(trashFolderID)
		out = append(out, prompt)
	}
	return out, sqliteError(rows.Err())
}

func (s *Store) queryRevisions(promptID int64) ([]domain.Revision, error) {
	rows, err := s.db.Query(`SELECT id, prompt_id, number, title, body, tags, created_at,
		parent_id, branch_id, COALESCE(version_name, ''), COALESCE(note, ''), COALESCE(archived, 0),
		COALESCE(summary, ''), COALESCE(details, ''), COALESCE(placeholder_styles, '[]'),
		COALESCE(locked, 0), merged_from_id, COALESCE(pending, 0)
		FROM revisions WHERE prompt_id = ? ORDER BY number DESC`, promptID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []domain.Revision{}
	for rows.Next() {
		var revision domain.Revision
		var parentID, branchID, mergedFrom sql.NullInt64
		var archived, locked, pending int
		var styles string
		if err := rows.Scan(&revision.ID, &revision.PromptID, &revision.Number, &revision.Title,
			&revision.Body, &revision.Tags, &revision.CreatedAt, &parentID, &branchID,
			&revision.VersionName, &revision.Note, &archived, &revision.Summary,
			&revision.Details, &styles, &locked, &mergedFrom, &pending); err != nil {
			return nil, sqliteError(err)
		}
		revision.ParentID = nullableInt(parentID)
		revision.BranchID = nullableInt(branchID)
		revision.Archived = archived != 0
		revision.PlaceholderStyles = decodeStyles(styles)
		revision.Locked = locked != 0
		revision.MergedFromID = nullableInt(mergedFrom)
		revision.Pending = pending != 0
		out = append(out, revision)
	}
	return out, sqliteError(rows.Err())
}

func (s *Store) queryBranches(promptID int64) ([]domain.PromptBranch, error) {
	rows, err := s.db.Query(`SELECT id, prompt_id, name, tip_id, origin_id FROM branches
		WHERE prompt_id = ? ORDER BY id`, promptID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []domain.PromptBranch{}
	for rows.Next() {
		var branch domain.PromptBranch
		var tipID, originID sql.NullInt64
		if err := rows.Scan(&branch.ID, &branch.PromptID, &branch.Name, &tipID, &originID); err != nil {
			return nil, sqliteError(err)
		}
		branch.TipID = nullableInt(tipID)
		branch.OriginID = nullableInt(originID)
		out = append(out, branch)
	}
	return out, sqliteError(rows.Err())
}

func (s *Store) queryFoldGroups(promptID int64) ([]domain.FoldGroup, error) {
	rows, err := s.db.Query(`SELECT id, prompt_id, branch_id, first_id, last_id, count
		FROM fold_groups WHERE prompt_id = ? ORDER BY id`, promptID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []domain.FoldGroup{}
	for rows.Next() {
		var group domain.FoldGroup
		if err := rows.Scan(&group.ID, &group.PromptID, &group.BranchID, &group.FirstID,
			&group.LastID, &group.Count); err != nil {
			return nil, sqliteError(err)
		}
		out = append(out, group)
	}
	return out, sqliteError(rows.Err())
}

// MARK: - Folders

func (s *Store) InsertFolder(name string, parentID *int64) (int64, error) {
	id, err := s.db.NextSyncSafeID("folder")
	if err != nil {
		return 0, err
	}
	return id, s.db.Exec("INSERT INTO folders(id, parent_id, name) VALUES (?, ?, ?)", id, parentID, name)
}

func (s *Store) RenameFolderRecord(id int64, name string) error {
	return s.db.Exec("UPDATE folders SET name = ? WHERE id = ?", name, id)
}

func (s *Store) MoveFolderRecord(id int64, parentID *int64) error {
	return s.db.Exec("UPDATE folders SET parent_id = ? WHERE id = ?", parentID, id)
}

// MarkFolderTrashed leaves already-trashed entries in their original batch so
// deleting a child and then its parent still restores separately.
func (s *Store) MarkFolderTrashed(id int64, at float64, rootID int64) error {
	return s.db.Exec(`UPDATE folders SET deleted_at = COALESCE(deleted_at, ?),
		trash_root_id = COALESCE(trash_root_id, ?) WHERE id = ? AND deleted_at IS NULL`,
		at, rootID, id)
}

func (s *Store) MarkPromptTrashedInFolder(id int64, at float64, rootID int64) error {
	return s.db.Exec(`UPDATE prompts SET deleted_at = COALESCE(deleted_at, ?),
		trash_folder_id = COALESCE(trash_folder_id, ?) WHERE id = ? AND deleted_at IS NULL`,
		at, rootID, id)
}

func (s *Store) RestoreFolderBatch(rootID int64) error {
	if err := s.db.Exec(`UPDATE folders SET deleted_at = NULL, trash_root_id = NULL
		WHERE trash_root_id = ?`, rootID); err != nil {
		return err
	}
	return s.db.Exec(`UPDATE prompts SET deleted_at = NULL, trash_folder_id = NULL
		WHERE trash_folder_id = ?`, rootID)
}

// PurgeFolderBatch deletes prompts first so the folder foreign key cannot move
// them to the root.
func (s *Store) PurgeFolderBatch(rootID int64) error {
	rows, err := s.db.Query(`SELECT id FROM folders WHERE trash_root_id = ?`, rootID)
	if err != nil {
		return err
	}
	folderIDs := []int64{}
	for rows.Next() {
		var id int64
		if err := rows.Scan(&id); err != nil {
			rows.Close()
			return sqliteError(err)
		}
		folderIDs = append(folderIDs, id)
	}
	rows.Close()
	if len(folderIDs) == 0 {
		return nil
	}
	if err := s.deletePromptsInFolders(folderIDs); err != nil {
		return err
	}
	return s.deleteFolders(folderIDs)
}

func (s *Store) PurgeAllTrashRecords() error {
	if err := s.db.Exec(`DELETE FROM prompts
		WHERE deleted_at IS NOT NULL
		   OR folder_id IN (SELECT id FROM folders WHERE deleted_at IS NOT NULL)`); err != nil {
		return err
	}
	return s.db.Exec("DELETE FROM folders WHERE deleted_at IS NOT NULL")
}

func (s *Store) deletePromptsInFolders(ids []int64) error {
	if len(ids) == 0 {
		return nil
	}
	placeholders := ""
	args := make([]any, 0, len(ids))
	for index, id := range ids {
		if index > 0 {
			placeholders += ", "
		}
		placeholders += "?"
		args = append(args, id)
	}
	return s.db.Exec("DELETE FROM prompts WHERE folder_id IN ("+placeholders+")", args...)
}

func (s *Store) deleteFolders(ids []int64) error {
	if len(ids) == 0 {
		return nil
	}
	placeholders := ""
	args := make([]any, 0, len(ids))
	for index, id := range ids {
		if index > 0 {
			placeholders += ", "
		}
		placeholders += "?"
		args = append(args, id)
	}
	return s.db.Exec("DELETE FROM folders WHERE id IN ("+placeholders+")", args...)
}

// MARK: - Prompts

func (s *Store) CreatePrompt(folderID *int64, defaultTitle string) (int64, error) {
	if defaultTitle == "" {
		defaultTitle = "未命名提示词"
	}
	var promptID int64
	err := s.db.Transaction(func() error {
		var err error
		promptID, err = s.db.NextSyncSafeID("prompt")
		if err != nil {
			return err
		}
		if err := s.db.Exec("INSERT INTO prompts(id, folder_id, draft_title) VALUES (?, ?, ?)", promptID, folderID, defaultTitle); err != nil {
			return err
		}
		branchID, err := s.insertBranchTx(promptID, "main", nil, nil)
		if err != nil {
			return err
		}
		return s.db.Exec("UPDATE prompts SET branch_id = ? WHERE id = ?", branchID, promptID)
	})
	return promptID, err
}

func (s *Store) UpdateMetadata(promptID int64, summary, author string) error {
	return s.db.Exec("UPDATE prompts SET summary = ?, author = ? WHERE id = ?", summary, author, promptID)
}

func (s *Store) UpdateTags(promptID int64, tags string) error {
	return s.db.Exec("UPDATE prompts SET draft_tags = ? WHERE id = ?", tags, promptID)
}

func (s *Store) UpdateDraft(promptID int64, title, body, tags string,
	styles []domain.PlaceholderStyle, savedAt float64) error {
	return s.db.Exec(`UPDATE prompts SET draft_title = ?, draft_body = ?, draft_tags = ?,
		draft_placeholder_styles = ?, draft_saved_at = ? WHERE id = ?`,
		title, body, tags, stylesJSON(styles), savedAt, promptID)
}

func (s *Store) MovePromptRecord(id int64, folderID *int64) error {
	return s.db.Exec("UPDATE prompts SET folder_id = ? WHERE id = ?", folderID, id)
}

func (s *Store) TrashPromptRecord(id int64, at float64) error {
	return s.db.Exec(`UPDATE prompts SET deleted_at = ?, trash_folder_id = NULL
		WHERE id = ? AND deleted_at IS NULL`, at, id)
}

func (s *Store) RestorePromptRecord(id int64) error {
	return s.db.Exec(`UPDATE prompts SET deleted_at = NULL, trash_folder_id = NULL
		WHERE id = ? AND deleted_at IS NOT NULL`, id)
}

func (s *Store) DeletePromptRecord(id int64) error {
	return s.db.Exec("DELETE FROM prompts WHERE id = ?", id)
}

func (s *Store) CreateDraftPromptRecord(title, body, tags string, folderID *int64,
	styles []domain.PlaceholderStyle, savedAt float64) (int64, error) {
	var promptID int64
	err := s.db.Transaction(func() error {
		var err error
		promptID, err = s.db.NextSyncSafeID("prompt")
		if err != nil {
			return err
		}
		if err := s.db.Exec(`INSERT INTO prompts(id, folder_id, draft_title, draft_body, draft_tags,
			draft_saved_at, draft_placeholder_styles) VALUES (?, ?, ?, ?, ?, ?, ?)`,
			promptID, folderID, title, body, tags, savedAt, stylesJSON(styles)); err != nil {
			return err
		}
		branchID, err := s.insertBranchTx(promptID, "main", nil, nil)
		if err != nil {
			return err
		}
		return s.db.Exec("UPDATE prompts SET branch_id = ? WHERE id = ?", branchID, promptID)
	})
	return promptID, err
}

// MARK: - Revisions

func (s *Store) RevisionID(promptID int64, versionName string) (*int64, error) {
	var id int64
	err := s.db.QueryRow(`SELECT id FROM revisions WHERE prompt_id = ? AND version_name = ?`,
		promptID, versionName).Scan(&id)
	if err == sql.ErrNoRows {
		return nil, nil
	}
	if err != nil {
		return nil, sqliteError(err)
	}
	return &id, nil
}

func (s *Store) NextNumber(promptID int64) (int, error) {
	var number int
	err := s.db.QueryRow("SELECT next_number FROM prompts WHERE id = ?", promptID).Scan(&number)
	if err == sql.ErrNoRows {
		return 1, nil
	}
	if err != nil {
		return 0, sqliteError(err)
	}
	return number, nil
}

func (s *Store) insertRevisionTx(promptID int64, number int, title, body, tags string,
	createdAt float64, parentID *int64, branchID *int64, versionName, summary, details string,
	styles []domain.PlaceholderStyle, locked bool, mergedFromID *int64, pending bool) (int64, error) {
	revisionID, err := s.db.NextSyncSafeID("revision")
	if err != nil {
		return 0, err
	}
	err = s.db.Exec(`INSERT INTO revisions(id, prompt_id, number, title, body, tags, created_at,
		parent_id, branch_id, version_name, note, summary, details, placeholder_styles,
		locked, merged_from_id, pending)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
		revisionID, promptID, number, title, body, tags, createdAt, parentID, branchID, versionName,
		summary, summary, details, stylesJSON(styles), boolInt(locked), mergedFromID,
		boolInt(pending))
	return revisionID, err
}

func (s *Store) InsertRevision(promptID int64, number int, title, body, tags string,
	createdAt float64, parentID *int64, branchID *int64, versionName, summary, details string,
	styles []domain.PlaceholderStyle, locked bool, mergedFromID *int64, pending bool) (int64, error) {
	var revisionID int64
	err := s.db.Transaction(func() error {
		id, err := s.insertRevisionTx(promptID, number, title, body, tags, createdAt,
			parentID, branchID, versionName, summary, details, styles, locked, mergedFromID, pending)
		revisionID = id
		return err
	})
	return revisionID, err
}

func (s *Store) PendingRevisionID(promptID int64, baseRevisionID *int64) (*int64, error) {
	if baseRevisionID == nil {
		return nil, nil
	}
	var id int64
	err := s.db.QueryRow(`SELECT id FROM revisions WHERE prompt_id = ? AND id = ? AND pending = 1`,
		promptID, *baseRevisionID).Scan(&id)
	if err == sql.ErrNoRows {
		return nil, nil
	}
	if err != nil {
		return nil, sqliteError(err)
	}
	return &id, nil
}

// AdvanceNextNumber reserves a number for a ghost node; the number is never
// reused, so ordering stays stable.
func (s *Store) AdvanceNextNumber(promptID int64) error {
	return s.db.Exec("UPDATE prompts SET next_number = next_number + 1 WHERE id = ?", promptID)
}

func (s *Store) UpdateRevisionContent(revisionID int64, title, body, tags string,
	styles []domain.PlaceholderStyle) error {
	return s.db.Exec(`UPDATE revisions SET title = ?, body = ?, tags = ?, placeholder_styles = ?
		WHERE id = ?`, title, body, tags, stylesJSON(styles), revisionID)
}

func (s *Store) SolidifyPending(revisionID int64, title, body, tags, versionName,
	summary, details string, styles []domain.PlaceholderStyle, createdAt float64) error {
	return s.db.Exec(`UPDATE revisions SET title = ?, body = ?, tags = ?, version_name = ?, note = ?,
		summary = ?, details = ?, placeholder_styles = ?, created_at = ?, pending = 0
		WHERE id = ?`, title, body, tags, versionName, summary, summary, details,
		stylesJSON(styles), createdAt, revisionID)
}

func (s *Store) DeleteRevision(id int64) error {
	return s.db.Exec("DELETE FROM revisions WHERE id = ?", id)
}

func (s *Store) DeleteBranch(id int64) error {
	return s.db.Exec("DELETE FROM branches WHERE id = ?", id)
}

func (s *Store) UpdateHeadAfterCommit(promptID, revisionID int64, branchID *int64) error {
	return s.db.Exec(`UPDATE prompts SET base_revision_id = ?, branch_id = ?,
		next_number = next_number + 1 WHERE id = ?`, revisionID, branchID, promptID)
}

func (s *Store) insertBranchTx(promptID int64, name string, tipID, originID *int64) (int64, error) {
	branchID, err := s.db.NextSyncSafeID("branch")
	if err != nil {
		return 0, err
	}
	return branchID, s.db.Exec("INSERT INTO branches(id, prompt_id, name, tip_id, origin_id) VALUES (?, ?, ?, ?, ?)", branchID, promptID, name, tipID, originID)
}

func (s *Store) InsertBranch(promptID int64, name string, tipID, originID *int64) (int64, error) {
	var branchID int64
	err := s.db.Transaction(func() error {
		id, err := s.insertBranchTx(promptID, name, tipID, originID)
		branchID = id
		return err
	})
	return branchID, err
}

func (s *Store) UpdateBranchTip(branchID, tipID int64) error {
	return s.db.Exec("UPDATE branches SET tip_id = ? WHERE id = ?", tipID, branchID)
}

func (s *Store) SetBranchTip(branchID int64, tipID *int64) error {
	return s.db.Exec("UPDATE branches SET tip_id = ? WHERE id = ?", tipID, branchID)
}

func (s *Store) SetBaseRevision(promptID int64, revisionID *int64) error {
	return s.db.Exec("UPDATE prompts SET base_revision_id = ? WHERE id = ?", revisionID, promptID)
}

// DeleteRevisionAndReparent reconnects child revisions and branch origins to
// the deleted node's parent.
// DeleteRevisionAndReparent must run inside the caller's transaction.
func (s *Store) DeleteRevisionAndReparent(promptID, revisionID int64, parentID *int64) error {
	if err := s.db.Exec(`UPDATE revisions SET parent_id = ? WHERE prompt_id = ? AND parent_id = ?`,
		parentID, promptID, revisionID); err != nil {
		return err
	}
	if err := s.db.Exec(`UPDATE branches SET origin_id = ? WHERE prompt_id = ? AND origin_id = ?`,
		parentID, promptID, revisionID); err != nil {
		return err
	}
	return s.db.Exec("DELETE FROM revisions WHERE id = ? AND prompt_id = ?", revisionID, promptID)
}

func (s *Store) MoveBranchTipIfNeeded(branchID *int64, fromRevisionID, newTipID int64) error {
	return s.db.Exec("UPDATE branches SET tip_id = ? WHERE id = ? AND tip_id = ?",
		newTipID, branchID, fromRevisionID)
}

func (s *Store) CheckoutDraft(promptID, revisionID int64, branchID *int64, at float64) error {
	return s.db.Exec(`UPDATE prompts SET base_revision_id = ?, branch_id = ?,
		draft_title = (SELECT title FROM revisions WHERE id = ?),
		draft_body = (SELECT body FROM revisions WHERE id = ?),
		draft_placeholder_styles = (SELECT placeholder_styles FROM revisions WHERE id = ?),
		draft_saved_at = ? WHERE id = ?`,
		revisionID, branchID, revisionID, revisionID, revisionID, at, promptID)
}

func (s *Store) SetArchived(revisionID int64, archived bool) error {
	return s.db.Exec("UPDATE revisions SET archived = ? WHERE id = ?", boolInt(archived), revisionID)
}

func (s *Store) SetLocked(revisionID int64, locked bool) error {
	return s.db.Exec("UPDATE revisions SET locked = ? WHERE id = ?", boolInt(locked), revisionID)
}

func (s *Store) RenameRevisionRecord(revisionID int64, versionName string) error {
	return s.db.Exec("UPDATE revisions SET version_name = ? WHERE id = ?", versionName, revisionID)
}

func (s *Store) ClearMergeReferences(toRevisionID int64) error {
	return s.db.Exec("UPDATE revisions SET merged_from_id = NULL WHERE merged_from_id = ?", toRevisionID)
}

func (s *Store) InsertFoldGroup(promptID, branchID, firstID, lastID int64, count int) error {
	id, err := s.db.NextSyncSafeID("fold")
	if err != nil {
		return err
	}
	return s.db.Exec("INSERT INTO fold_groups(id, prompt_id, branch_id, first_id, last_id, count) VALUES (?, ?, ?, ?, ?, ?)", id, promptID, branchID, firstID, lastID, count)
}

func (s *Store) DeleteFoldGroup(id int64) error {
	return s.db.Exec("DELETE FROM fold_groups WHERE id = ?", id)
}

// MARK: - Metadata and first-run data

func (s *Store) MetaValue(key string) (string, bool, error) {
	var value string
	err := s.db.QueryRow("SELECT value FROM meta WHERE key = ?", key).Scan(&value)
	if err == sql.ErrNoRows {
		return "", false, nil
	}
	if err != nil {
		return "", false, sqliteError(err)
	}
	return value, true, nil
}

func (s *Store) SetMetaValue(key, value string) error {
	return s.db.Exec("INSERT OR REPLACE INTO meta(key, value) VALUES (?, ?)", key, value)
}

func (s *Store) PromptCount() (int, error) {
	count, err := s.db.QueryInt("SELECT COUNT(*) FROM prompts")
	return int(count), err
}

func (s *Store) InsertSeedPrompt(folderID *int64, title, body, tags, summary, author string,
	savedAt float64) (int64, error) {
	id, err := s.db.NextSyncSafeID("prompt")
	if err != nil {
		return 0, err
	}
	return id, s.db.Exec(`INSERT INTO prompts(id, folder_id, draft_title, draft_body, draft_tags,
		draft_saved_at, draft_placeholder_styles, summary, author)
		VALUES (?, ?, ?, ?, ?, ?, '[]', ?, ?)`,
		id, folderID, title, body, tags, savedAt, summary, author)
}

func (s *Store) SetPromptHead(promptID, branchID, baseRevisionID int64, nextNumber int) error {
	return s.db.Exec(`UPDATE prompts SET branch_id = ?, base_revision_id = ?, next_number = ?
		WHERE id = ?`, branchID, baseRevisionID, nextNumber, promptID)
}

func (s *Store) WorkbenchJSON() (string, bool, error) {
	var data string
	err := s.db.QueryRow("SELECT data FROM workbench WHERE id = 1").Scan(&data)
	if err == sql.ErrNoRows {
		return "", false, nil
	}
	if err != nil {
		return "", false, sqliteError(err)
	}
	return data, true, nil
}

func (s *Store) SaveWorkbenchJSON(data string) error {
	return s.db.Exec("INSERT OR REPLACE INTO workbench(id, data) VALUES (1, ?)", data)
}

func (s *Store) QuickBallJSON() (string, bool, error) {
	var data string
	err := s.db.QueryRow("SELECT data FROM quick_ball WHERE id = 1").Scan(&data)
	if err == sql.ErrNoRows {
		return "", false, nil
	}
	if err != nil {
		return "", false, sqliteError(err)
	}
	return data, true, nil
}

func (s *Store) SaveQuickBallJSON(data string) error {
	return s.db.Exec("INSERT OR REPLACE INTO quick_ball(id, data) VALUES (1, ?)", data)
}

// IntegrityCheck is used by the import path and tests.
func (s *Store) IntegrityCheck() (string, error) {
	var result string
	if err := s.db.QueryRow("PRAGMA integrity_check").Scan(&result); err != nil {
		return "", sqliteError(err)
	}
	return result, nil
}

func (s *Store) ForeignKeyCheck() ([]string, error) {
	rows, err := s.db.Query("PRAGMA foreign_key_check")
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []string{}
	for rows.Next() {
		var table string
		var rowID int64
		var parent string
		var fkID int64
		if err := rows.Scan(&table, &rowID, &parent, &fkID); err != nil {
			return nil, sqliteError(err)
		}
		out = append(out, fmt.Sprintf("%s:%d -> %s:%d", table, rowID, parent, fkID))
	}
	return out, sqliteError(rows.Err())
}

// SchemaVersion reads PRAGMA user_version from a database file without running
// migrations, so the import path can refuse an incompatible snapshot instead
// of silently upgrading or treating it as empty.
func SchemaVersion(path string) (int, error) {
	// Open read-only: inspecting a candidate import must never migrate or
	// write to it. SQLite may still create/read transient -wal/-shm sidecars
	// when the file is in WAL mode; that is expected and does not change data.
	dsn := "file:" + filepath.ToSlash(path) + "?mode=ro"
	handle, err := sql.Open("sqlite", dsn)
	if err != nil {
		return 0, sqliteError(err)
	}
	defer handle.Close()
	handle.SetMaxOpenConns(1)
	var version int
	if err := handle.QueryRow("PRAGMA user_version").Scan(&version); err != nil {
		return 0, sqliteError(err)
	}
	return version, nil
}
