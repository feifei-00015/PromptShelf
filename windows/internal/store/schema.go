package store

import (
	"fmt"
	"path/filepath"
	"time"
)

// migrate creates the base tables and walks the schema to user_version=16,
// exactly like macos/Sources/Core/Schema.swift. Each step keeps the pre-upgrade
// snapshot the macOS version keeps.
func (s *Store) migrate() error {
	if err := s.createBaseTables(); err != nil {
		return err
	}
	return s.migrateVersioning()
}

func (s *Store) createBaseTables() error {
	statements := []string{
		`CREATE TABLE IF NOT EXISTS folders (
			id INTEGER PRIMARY KEY,
			parent_id INTEGER REFERENCES folders(id) ON DELETE SET NULL,
			name TEXT NOT NULL
		)`,
		`CREATE TABLE IF NOT EXISTS prompts (
			id INTEGER PRIMARY KEY,
			folder_id INTEGER REFERENCES folders(id) ON DELETE SET NULL
		)`,
		`CREATE TABLE IF NOT EXISTS revisions (
			id INTEGER PRIMARY KEY,
			prompt_id INTEGER NOT NULL REFERENCES prompts(id) ON DELETE CASCADE,
			number INTEGER NOT NULL,
			title TEXT NOT NULL,
			body TEXT NOT NULL,
			tags TEXT NOT NULL DEFAULT '',
			created_at REAL NOT NULL,
			UNIQUE(prompt_id, number)
		)`,
	}
	for _, statement := range statements {
		if err := s.db.Exec(statement); err != nil {
			return err
		}
	}
	return nil
}

func (s *Store) migrateVersioning() error {
	version, err := s.db.QueryInt("PRAGMA user_version")
	if err != nil {
		return err
	}

	if version == 0 {
		existing, err := s.db.QueryInt("SELECT COUNT(*) FROM prompts")
		if err != nil {
			return err
		}
		if existing > 0 {
			if err := s.backupBeforeMigration("v2"); err != nil {
				return err
			}
		}
		err = s.db.Transaction(func() error {
			steps := []string{
				`ALTER TABLE prompts ADD COLUMN draft_title TEXT NOT NULL DEFAULT '未命名提示词'`,
				`ALTER TABLE prompts ADD COLUMN draft_body TEXT NOT NULL DEFAULT ''`,
				`ALTER TABLE prompts ADD COLUMN draft_tags TEXT NOT NULL DEFAULT ''`,
				`ALTER TABLE prompts ADD COLUMN draft_saved_at REAL NOT NULL DEFAULT 0`,
				`ALTER TABLE prompts ADD COLUMN branch_id INTEGER`,
				`ALTER TABLE prompts ADD COLUMN base_revision_id INTEGER`,
				`ALTER TABLE prompts ADD COLUMN next_number INTEGER NOT NULL DEFAULT 1`,
				`ALTER TABLE revisions ADD COLUMN parent_id INTEGER`,
				`ALTER TABLE revisions ADD COLUMN branch_id INTEGER`,
				`ALTER TABLE revisions ADD COLUMN version_name TEXT NOT NULL DEFAULT ''`,
				`ALTER TABLE revisions ADD COLUMN note TEXT NOT NULL DEFAULT ''`,
				`ALTER TABLE revisions ADD COLUMN archived INTEGER NOT NULL DEFAULT 0`,
				`CREATE TABLE branches (id INTEGER PRIMARY KEY, prompt_id INTEGER NOT NULL REFERENCES prompts(id) ON DELETE CASCADE, name TEXT NOT NULL, tip_id INTEGER, origin_id INTEGER, UNIQUE(prompt_id, name))`,
				`CREATE TABLE fold_groups (id INTEGER PRIMARY KEY, prompt_id INTEGER NOT NULL REFERENCES prompts(id) ON DELETE CASCADE, branch_id INTEGER NOT NULL, first_id INTEGER NOT NULL, last_id INTEGER NOT NULL, count INTEGER NOT NULL)`,
			}
			for _, step := range steps {
				if execErr := s.db.Exec(step); execErr != nil {
					return sqliteError(execErr)
				}
			}
			rows, err := s.db.Query("SELECT id FROM prompts")
			if err != nil {
				return sqliteError(err)
			}
			promptIDs := []int64{}
			for rows.Next() {
				var promptID int64
				if err := rows.Scan(&promptID); err != nil {
					rows.Close()
					return sqliteError(err)
				}
				promptIDs = append(promptIDs, promptID)
			}
			rows.Close()
			for _, promptID := range promptIDs {
				branchID, err := s.db.ExecReturningID("INSERT INTO branches(prompt_id, name) VALUES (?, 'main') RETURNING id", promptID)
				if err != nil {
					return sqliteError(err)
				}
				oldRows, err := s.db.Query("SELECT id FROM revisions WHERE prompt_id = ? ORDER BY number", promptID)
				if err != nil {
					return sqliteError(err)
				}
				oldIDs := []int64{}
				for oldRows.Next() {
					var revisionID int64
					if err := oldRows.Scan(&revisionID); err != nil {
						oldRows.Close()
						return sqliteError(err)
					}
					oldIDs = append(oldIDs, revisionID)
				}
				oldRows.Close()
				var parent any
				for _, revisionID := range oldIDs {
					if err := s.db.Exec("UPDATE revisions SET parent_id = ?, branch_id = ? WHERE id = ?",
						parent, branchID, revisionID); err != nil {
						return sqliteError(err)
					}
					parent = revisionID
				}
				if err := s.db.Exec("UPDATE branches SET tip_id = ? WHERE id = ?", parent, branchID); err != nil {
					return sqliteError(err)
				}
				var maxNumber int64
				if err := s.db.QueryRow("SELECT COALESCE(MAX(number), 0) FROM revisions WHERE prompt_id = ?",
					promptID).Scan(&maxNumber); err != nil {
					return sqliteError(err)
				}
				if err := s.db.Exec(`UPDATE prompts SET branch_id = ?, base_revision_id = ?, next_number = ?,
					draft_title = COALESCE((SELECT title FROM revisions WHERE id = ?), '未命名提示词'),
					draft_body = COALESCE((SELECT body FROM revisions WHERE id = ?), ''),
					draft_tags = COALESCE((SELECT tags FROM revisions WHERE id = ?), ''),
					draft_saved_at = COALESCE((SELECT created_at FROM revisions WHERE id = ?), 0)
					WHERE id = ?`,
					branchID, parent, maxNumber+1, parent, parent, parent, parent, promptID); err != nil {
					return sqliteError(err)
				}
			}
			err = s.db.Exec("PRAGMA user_version = 2")
			return sqliteError(err)
		})
		if err != nil {
			return err
		}
	}

	if version < 3 {
		if version == 2 {
			if err := s.backupBeforeMigration("v3"); err != nil {
				return err
			}
		}
		if err := s.stepTransaction(
			`ALTER TABLE revisions ADD COLUMN summary TEXT NOT NULL DEFAULT ''`,
			`ALTER TABLE revisions ADD COLUMN details TEXT NOT NULL DEFAULT ''`,
			`UPDATE revisions SET summary = note WHERE note <> ''`,
			`PRAGMA user_version = 3`,
		); err != nil {
			return err
		}
	}
	if version < 4 {
		if version == 3 {
			if err := s.backupBeforeMigration("v4"); err != nil {
				return err
			}
		}
		if err := s.stepTransaction(
			`ALTER TABLE prompts ADD COLUMN deleted_at REAL`,
			`ALTER TABLE prompts ADD COLUMN draft_placeholder_styles TEXT NOT NULL DEFAULT '[]'`,
			`ALTER TABLE revisions ADD COLUMN placeholder_styles TEXT NOT NULL DEFAULT '[]'`,
			`PRAGMA user_version = 4`,
		); err != nil {
			return err
		}
	}
	if version < 5 {
		if version == 4 {
			if err := s.backupBeforeMigration("v5"); err != nil {
				return err
			}
		}
		if err := s.stepTransaction(
			`CREATE TABLE workbench (id INTEGER PRIMARY KEY CHECK (id = 1), data TEXT NOT NULL)`,
			`PRAGMA user_version = 5`,
		); err != nil {
			return err
		}
	}
	if version < 6 {
		if version == 5 {
			if err := s.backupBeforeMigration("v6"); err != nil {
				return err
			}
		}
		if err := s.stepTransaction(
			`ALTER TABLE folders ADD COLUMN deleted_at REAL`,
			`ALTER TABLE folders ADD COLUMN trash_root_id INTEGER`,
			`ALTER TABLE prompts ADD COLUMN trash_folder_id INTEGER`,
			`PRAGMA user_version = 6`,
		); err != nil {
			return err
		}
	}
	if version < 7 {
		if version == 6 {
			if err := s.backupBeforeMigration("v7"); err != nil {
				return err
			}
		}
		if err := s.stepTransaction(
			`ALTER TABLE prompts ADD COLUMN summary TEXT NOT NULL DEFAULT ''`,
			`ALTER TABLE prompts ADD COLUMN author TEXT NOT NULL DEFAULT ''`,
			`PRAGMA user_version = 7`,
		); err != nil {
			return err
		}
	}
	if version < 8 {
		if version == 7 {
			if err := s.backupBeforeMigration("v8"); err != nil {
				return err
			}
		}
		if err := s.stepTransaction(
			`ALTER TABLE revisions ADD COLUMN locked INTEGER NOT NULL DEFAULT 0`,
			`ALTER TABLE revisions ADD COLUMN merged_from_id INTEGER`,
			`PRAGMA user_version = 8`,
		); err != nil {
			return err
		}
	}
	if version < 9 {
		if version == 8 {
			if err := s.backupBeforeMigration("v9"); err != nil {
				return err
			}
		}
		if err := s.stepTransaction(
			`ALTER TABLE revisions ADD COLUMN pending INTEGER NOT NULL DEFAULT 0`,
			`PRAGMA user_version = 9`,
		); err != nil {
			return err
		}
	}
	if version < 10 {
		if version == 9 {
			if err := s.backupBeforeMigration("v10"); err != nil {
				return err
			}
		}
		if err := s.stepTransaction(
			`CREATE TABLE quick_ball (id INTEGER PRIMARY KEY CHECK (id = 1), data TEXT NOT NULL)`,
			`PRAGMA user_version = 10`,
		); err != nil {
			return err
		}
	}
	if version < 11 {
		if version == 10 {
			if err := s.backupBeforeMigration("v11"); err != nil {
				return err
			}
		}
		err := s.db.Transaction(func() error {
			if err := s.db.Exec(`CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)`); err != nil {
				return sqliteError(err)
			}
			var existing int64
			if err := s.db.QueryRow("SELECT COUNT(*) FROM prompts").Scan(&existing); err != nil {
				return sqliteError(err)
			}
			if existing > 0 {
				if err := s.db.Exec(`INSERT OR REPLACE INTO meta(key, value) VALUES ('seed', 'installed')`); err != nil {
					return sqliteError(err)
				}
			}
			err := s.db.Exec("PRAGMA user_version = 11")
			return sqliteError(err)
		})
		if err != nil {
			return err
		}
	}
	if version < 12 {
		if version == 11 {
			if err := s.backupBeforeMigration("v12"); err != nil {
				return err
			}
		}
		if err := s.stepTransaction(
			`CREATE TABLE sync_objects (kind TEXT NOT NULL, local_id INTEGER NOT NULL, object_id TEXT NOT NULL, PRIMARY KEY(kind, local_id), UNIQUE(kind, object_id))`,
			`CREATE TABLE sync_channels (id TEXT PRIMARY KEY, kind TEXT NOT NULL, path TEXT NOT NULL, active INTEGER NOT NULL DEFAULT 0)`,
			`CREATE TABLE sync_baselines (channel_id TEXT NOT NULL, kind TEXT NOT NULL, object_id TEXT NOT NULL, payload TEXT NOT NULL, PRIMARY KEY(channel_id, kind, object_id))`,
			`CREATE TABLE sync_inbox (channel_id TEXT NOT NULL, event_id TEXT NOT NULL, kind TEXT NOT NULL, object_id TEXT NOT NULL, base_json TEXT NOT NULL, data_json TEXT NOT NULL, status TEXT NOT NULL, reason TEXT NOT NULL DEFAULT '', PRIMARY KEY(channel_id, event_id))`,
			`PRAGMA user_version = 12`,
		); err != nil {
			return err
		}
	}
	if version < 13 {
		if version == 12 {
			if err := s.backupBeforeMigration("v13"); err != nil {
				return err
			}
		}
		if err := s.stepTransaction(
			`CREATE TABLE sync_graph_heads (channel_id TEXT NOT NULL, prompt_id TEXT NOT NULL, head TEXT NOT NULL, PRIMARY KEY(channel_id, prompt_id))`,
			`CREATE TABLE sync_graph_inbox (channel_id TEXT NOT NULL, event_id TEXT NOT NULL, prompt_id TEXT NOT NULL, base TEXT NOT NULL, head TEXT NOT NULL, status TEXT NOT NULL, reason TEXT NOT NULL DEFAULT '', PRIMARY KEY(channel_id, event_id))`,
			`PRAGMA user_version = 13`,
		); err != nil {
			return err
		}
	}
	if version < 14 {
		if version == 13 {
			if err := s.backupBeforeMigration("v14"); err != nil {
				return err
			}
		}
		if err := s.stepTransaction(
			`ALTER TABLE sync_inbox ADD COLUMN graph_base TEXT`,
			`ALTER TABLE sync_graph_inbox ADD COLUMN prompt_base TEXT`,
			`ALTER TABLE sync_graph_heads ADD COLUMN local_hash TEXT NOT NULL DEFAULT ''`,
			`CREATE TABLE sync_history (channel_id TEXT NOT NULL, event_id TEXT NOT NULL, kind TEXT NOT NULL, object_id TEXT NOT NULL, base_hash TEXT NOT NULL, head_hash TEXT NOT NULL, PRIMARY KEY(channel_id, event_id))`,
			`PRAGMA user_version = 14`,
		); err != nil {
			return err
		}
	}
	if version < 15 {
		if version == 14 {
			if err := s.backupBeforeMigration("v15"); err != nil {
				return err
			}
		}
		if err := s.stepTransaction(
			`CREATE TABLE sync_outbox (channel_id TEXT NOT NULL, kind TEXT NOT NULL, object_id TEXT NOT NULL, event_id TEXT NOT NULL, payload TEXT NOT NULL, committed_value TEXT NOT NULL, PRIMARY KEY(channel_id, kind, object_id))`,
			`PRAGMA user_version = 15`,
		); err != nil {
			return err
		}
	}
	if version < 16 {
		if version == 15 {
			if err := s.backupBeforeMigration("v16"); err != nil {
				return err
			}
		}
		if err := s.stepTransaction(
			`CREATE TABLE sync_mailbox_state (channel_id TEXT NOT NULL, kind TEXT NOT NULL, object_id TEXT NOT NULL, head_id TEXT NOT NULL DEFAULT '', local_hash TEXT NOT NULL DEFAULT '', PRIMARY KEY(channel_id,kind,object_id))`,
			`CREATE TABLE sync_mailbox_outbox (channel_id TEXT NOT NULL, kind TEXT NOT NULL, object_id TEXT NOT NULL, snapshot_id TEXT NOT NULL, sequence INTEGER NOT NULL, payload TEXT NOT NULL, PRIMARY KEY(channel_id,kind,object_id))`,
			`CREATE TABLE sync_mailbox_seen (channel_id TEXT NOT NULL, device_id TEXT NOT NULL, kind TEXT NOT NULL, object_id TEXT NOT NULL, sequence INTEGER NOT NULL, snapshot_id TEXT NOT NULL, PRIMARY KEY(channel_id,device_id,kind,object_id))`,
			`CREATE TABLE sync_mailbox_counter (channel_id TEXT NOT NULL, kind TEXT NOT NULL, object_id TEXT NOT NULL, sequence INTEGER NOT NULL, PRIMARY KEY(channel_id,kind,object_id))`,
			`CREATE TABLE sync_mailbox_conflict (channel_id TEXT NOT NULL, kind TEXT NOT NULL, object_id TEXT NOT NULL, payload TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'conflict', reason TEXT NOT NULL DEFAULT '', PRIMARY KEY(channel_id,kind,object_id))`,
			`PRAGMA user_version = 16`,
		); err != nil {
			return err
		}
	}
	return nil
}

func (s *Store) stepTransaction(statements ...string) error {
	return s.db.Transaction(func() error {
		for _, statement := range statements {
			if err := s.db.Exec(statement); err != nil {
				return sqliteError(err)
			}
		}
		return nil
	})
}

func (s *Store) backupBeforeMigration(label string) error {
	name := fmt.Sprintf("prompts.pre-%s-%d.sqlite", label, time.Now().Unix())
	return s.db.Backup(filepath.Join(filepath.Dir(s.db.Path()), name))
}
