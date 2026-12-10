// Package store owns the SQLite connection, schema migrations, SQL and
// snapshots. It mirrors the macOS v12 database so a consistent snapshot can
// move between the two clients without conversion.
package store

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"

	_ "modernc.org/sqlite"

	"promptshelf/internal/domain"
)

// DB wraps a single pinned SQLite connection.
//
// The macOS client uses one connection and composes transactions by calling
// repository methods that share it. database/sql's tx would hold the only
// pooled connection and deadlock if a repository method queried the pool again,
// so this wrapper pins one *sql.Conn and starts BEGIN IMMEDIATE itself. The app
// is single-window; a single writer connection keeps the pragmas effective and
// the transaction boundaries identical to the Swift implementation.
type DB struct {
	path    string
	sql     *sql.DB
	conn    *sql.Conn
	writeMu sync.Mutex
	inTx    bool
}

func Open(path string) (*DB, error) {
	if path == "" {
		return nil, domain.InvalidInput("数据库路径不能为空")
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return nil, fmt.Errorf("无法创建数据库目录：%w", err)
	}
	handle, err := sql.Open("sqlite", path)
	if err != nil {
		return nil, fmt.Errorf("无法打开数据库：%w", err)
	}
	handle.SetMaxOpenConns(1)
	handle.SetMaxIdleConns(1)
	handle.SetConnMaxLifetime(0)
	ctx := context.Background()
	conn, err := handle.Conn(ctx)
	if err != nil {
		_ = handle.Close()
		return nil, fmt.Errorf("无法打开数据库：%w", err)
	}
	db := &DB{path: path, sql: handle, conn: conn}
	for _, pragma := range []string{
		"PRAGMA foreign_keys = ON",
		"PRAGMA journal_mode = WAL",
		"PRAGMA busy_timeout = 5000",
		"PRAGMA synchronous = NORMAL",
	} {
		if _, err := conn.ExecContext(ctx, pragma); err != nil {
			_ = conn.Close()
			_ = handle.Close()
			return nil, fmt.Errorf("初始化数据库失败：%w", err)
		}
	}
	return db, nil
}

func (d *DB) Path() string { return d.path }

func (d *DB) Close() error {
	if d.conn != nil {
		_ = d.conn.Close()
	}
	return d.sql.Close()
}

func (d *DB) Exec(query string, args ...any) error {
	_, err := d.conn.ExecContext(context.Background(), query, args...)
	if err != nil {
		return sqliteError(err)
	}
	return nil
}

// Query runs a read query. Callers must close the rows before the next query,
// because the connection is pinned.
func (d *DB) Query(query string, args ...any) (*sql.Rows, error) {
	rows, err := d.conn.QueryContext(context.Background(), query, args...)
	if err != nil {
		return nil, sqliteError(err)
	}
	return rows, nil
}

func (d *DB) QueryRow(query string, args ...any) *sql.Row {
	return d.conn.QueryRowContext(context.Background(), query, args...)
}

func (d *DB) QueryInt(query string, args ...any) (int64, error) {
	var value int64
	if err := d.QueryRow(query, args...).Scan(&value); err != nil {
		return 0, sqliteError(err)
	}
	return value, nil
}

// NextSyncSafeID skips numeric IDs retained by deleted objects in sync_objects.
func (d *DB) NextSyncSafeID(kind string) (int64, error) {
	var table string
	switch kind {
	case "folder":
		table = "folders"
	case "prompt":
		table = "prompts"
	case "branch":
		table = "branches"
	case "revision":
		table = "revisions"
	case "fold":
		table = "fold_groups"
	default:
		return 0, fmt.Errorf("同步对象类型无效: %s", kind)
	}
	return d.QueryInt("SELECT MAX(COALESCE((SELECT MAX(id) FROM "+table+"), 0), COALESCE((SELECT MAX(local_id) FROM sync_objects WHERE kind = ?), 0)) + 1", kind)
}

func (d *DB) ExecReturningID(query string, args ...any) (int64, error) {
	var id int64
	if err := d.QueryRow(query, args...).Scan(&id); err != nil {
		return 0, sqliteError(err)
	}
	return id, nil
}

// Transaction starts BEGIN IMMEDIATE, runs fn, and commits or rolls back.
// Repository methods called inside fn use the same pinned connection, so they
// are part of the transaction exactly like the Swift implementation.
func (d *DB) Transaction(fn func() error) error {
	if d.inTx {
		return errors.New("不支持嵌套事务")
	}
	d.writeMu.Lock()
	defer d.writeMu.Unlock()
	if d.inTx {
		return errors.New("不支持嵌套事务")
	}
	if err := d.Exec("BEGIN IMMEDIATE"); err != nil {
		return err
	}
	d.inTx = true
	committed := false
	defer func() {
		d.inTx = false
		if !committed {
			_ = d.Exec("ROLLBACK")
		}
	}()
	if err := fn(); err != nil {
		return err
	}
	if err := d.Exec("COMMIT"); err != nil {
		return err
	}
	committed = true
	return nil
}

// Backup writes a consistent snapshot with VACUUM INTO. It writes a temporary
// file next to the destination, verifies it with PRAGMA integrity_check, then
// atomically replaces the target and removes stale WAL/SHM sidecars.
func (d *DB) Backup(destination string) error {
	if err := os.MkdirAll(filepath.Dir(destination), 0o755); err != nil {
		return fmt.Errorf("无法创建备份目录：%w", err)
	}
	temporary := filepath.Join(filepath.Dir(destination), ".backup-"+domain.NewUUID()+".sqlite")
	defer os.Remove(temporary)
	_ = os.Remove(temporary)

	if err := d.Exec("VACUUM INTO ?", temporary); err != nil {
		return fmt.Errorf("数据库备份失败：%w", err)
	}
	if err := verifyDatabase(temporary); err != nil {
		return fmt.Errorf("数据库备份校验失败：%w", err)
	}

	previous := ""
	if _, statErr := os.Stat(destination); statErr == nil {
		previous = destination + ".old-" + domain.NewUUID()
		if err := os.Rename(destination, previous); err != nil {
			return fmt.Errorf("无法替换数据库文件：%w", err)
		}
	}
	if err := os.Rename(temporary, destination); err != nil {
		if previous != "" {
			_ = os.Rename(previous, destination)
		}
		return fmt.Errorf("无法写入数据库文件：%w", err)
	}
	if previous != "" {
		_ = os.Remove(previous)
	}
	for _, suffix := range []string{"-wal", "-shm"} {
		_ = os.Remove(destination + suffix)
	}
	return nil
}

func verifyDatabase(path string) error {
	handle, err := sql.Open("sqlite", path)
	if err != nil {
		return err
	}
	defer handle.Close()
	handle.SetMaxOpenConns(1)
	var result string
	if err := handle.QueryRow("PRAGMA integrity_check").Scan(&result); err != nil {
		return err
	}
	if result != "ok" {
		return fmt.Errorf("integrity_check 返回 %q", result)
	}
	return nil
}

func sqliteError(err error) error {
	if err == nil {
		return nil
	}
	var domainErr *domain.Error
	if errors.As(err, &domainErr) {
		return err
	}
	message := err.Error()
	message = strings.TrimPrefix(message, "constraint failed: ")
	return &domain.Error{Message: message}
}
