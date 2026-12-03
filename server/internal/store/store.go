// Package store persists server state in one SQLite file (WAL mode).
//
// Entities are protobuf blobs keyed by id, so the schema evolves with domestique.proto. Transcripts are
// one row per item with a per-session monotonic seq: rewriting an item gives it a new seq, so
// "everything after seq N" is always the set of items a client is missing.
package store

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"strings"
	"sync"
	"time"

	"google.golang.org/protobuf/proto"
	_ "modernc.org/sqlite"

	domestiquev1 "github.com/arbarlow/domestique/server/gen/domestique/v1"
)

var ErrNotFound = errors.New("not found")

type Store struct {
	db *sql.DB
	mu sync.Mutex // serialises seq allocation per session
}

func Open(path string) (*Store, error) {
	dsn := "file:" + path + "?_pragma=journal_mode(WAL)&_pragma=synchronous(NORMAL)&_pragma=busy_timeout(5000)&_pragma=foreign_keys(ON)"
	db, err := sql.Open("sqlite", dsn)
	if err != nil {
		return nil, err
	}
	// One writer connection keeps SQLite simple; reads are fast enough on the same connection.
	db.SetMaxOpenConns(1)
	s := &Store{db: db}
	if err := s.renameRiders(); err != nil {
		db.Close()
		return nil, fmt.Errorf("migrate riders to sessions: %w", err)
	}
	if err := s.migrate(); err != nil {
		db.Close()
		return nil, err
	}
	return s, nil
}

func (s *Store) Close() error { return s.db.Close() }

func hasRiders(db *sql.DB) (bool, error) {
	var n int
	err := db.QueryRow(`SELECT (SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'riders')
		AND NOT (SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'sessions')`).Scan(&n)
	return n != 0, err
}

// NeedsRename reports whether the database at path still has the pre-rename riders table. Opening it
// would migrate it, which an older server still running on the file can't survive.
func NeedsRename(path string) (bool, error) {
	if _, err := os.Stat(path); errors.Is(err, os.ErrNotExist) {
		return false, nil
	}
	db, err := sql.Open("sqlite", "file:"+path+"?_pragma=busy_timeout(5000)")
	if err != nil {
		return false, err
	}
	defer db.Close()
	return hasRiders(db)
}

// renameRiders moves a database from before the rename to the current table and column names,
// atomically. Row data is untouched.
func (s *Store) renameRiders() error {
	if legacy, err := hasRiders(s.db); err != nil || !legacy {
		return err
	}
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	for _, stmt := range []string{
		`ALTER TABLE riders RENAME TO sessions`,
		`ALTER TABLE transcript RENAME COLUMN rider_id TO session_id`,
	} {
		if _, err := tx.Exec(stmt); err != nil {
			return err
		}
	}
	return tx.Commit()
}

func (s *Store) migrate() error {
	_, err := s.db.Exec(`
CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS repositories (id TEXT PRIMARY KEY, data BLOB NOT NULL, updated_at INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS workspaces (id TEXT PRIMARY KEY, repository_id TEXT NOT NULL, data BLOB NOT NULL, updated_at INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS sessions (id TEXT PRIMARY KEY, workspace_id TEXT NOT NULL, data BLOB NOT NULL, updated_at INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS transcript (
  session_id TEXT NOT NULL,
  item_id TEXT NOT NULL,
  seq INTEGER NOT NULL,
  pos INTEGER NOT NULL,
  data BLOB NOT NULL,
  PRIMARY KEY (session_id, item_id)
);
CREATE INDEX IF NOT EXISTS transcript_seq ON transcript (session_id, seq);
CREATE TABLE IF NOT EXISTS tokens (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  scope INTEGER NOT NULL,
  hash TEXT NOT NULL UNIQUE,
  created_at INTEGER NOT NULL,
  last_used_at INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS sandbox_providers (
  id TEXT PRIMARY KEY,
  data BLOB NOT NULL,
  api_key TEXT NOT NULL DEFAULT '',
  updated_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS mcp_servers (
  id TEXT PRIMARY KEY,
  data BLOB NOT NULL,
  secrets TEXT NOT NULL DEFAULT '{}',
  updated_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS artifacts (
  workspace_id TEXT NOT NULL,
  id TEXT NOT NULL,
  content BLOB NOT NULL,
  PRIMARY KEY (workspace_id, id)
);
`)
	return err
}

// ---- meta

func (s *Store) Meta(key string) (string, error) {
	var v string
	err := s.db.QueryRow(`SELECT value FROM meta WHERE key = ?`, key).Scan(&v)
	if errors.Is(err, sql.ErrNoRows) {
		return "", nil
	}
	return v, err
}

func (s *Store) SetMeta(key, value string) error {
	_, err := s.db.Exec(`INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value`, key, value)
	return err
}

// ---- generic entity helpers

func now() int64 { return time.Now().UnixMilli() }

func loadAll[T proto.Message](db *sql.DB, query string, newT func() T, args ...any) ([]T, error) {
	rows, err := db.Query(query, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []T
	for rows.Next() {
		var b []byte
		if err := rows.Scan(&b); err != nil {
			return nil, err
		}
		m := newT()
		if err := proto.Unmarshal(b, m); err != nil {
			return nil, err
		}
		out = append(out, m)
	}
	return out, rows.Err()
}

// ---- repositories

func (s *Store) Repositories() ([]*domestiquev1.Repository, error) {
	return loadAll(s.db, `SELECT data FROM repositories ORDER BY rowid`, func() *domestiquev1.Repository { return &domestiquev1.Repository{} })
}

func (s *Store) PutRepository(r *domestiquev1.Repository) error {
	b, err := proto.Marshal(r)
	if err != nil {
		return err
	}
	_, err = s.db.Exec(`INSERT INTO repositories (id, data, updated_at) VALUES (?, ?, ?)
ON CONFLICT(id) DO UPDATE SET data = excluded.data, updated_at = excluded.updated_at`, r.Id, b, now())
	return err
}

func (s *Store) DeleteRepository(id string) error {
	_, err := s.db.Exec(`DELETE FROM repositories WHERE id = ?`, id)
	return err
}

// ---- workspaces

func (s *Store) Workspaces() ([]*domestiquev1.Workspace, error) {
	return loadAll(s.db, `SELECT data FROM workspaces ORDER BY rowid`, func() *domestiquev1.Workspace { return &domestiquev1.Workspace{} })
}

func (s *Store) PutWorkspace(w *domestiquev1.Workspace) error {
	b, err := proto.Marshal(w)
	if err != nil {
		return err
	}
	_, err = s.db.Exec(`INSERT INTO workspaces (id, repository_id, data, updated_at) VALUES (?, ?, ?, ?)
ON CONFLICT(id) DO UPDATE SET data = excluded.data, updated_at = excluded.updated_at`, w.Id, w.RepositoryId, b, now())
	return err
}

// DeleteWorkspace deletes a workspace, its sessions and their transcripts.
func (s *Store) DeleteWorkspace(id string) error {
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err := tx.Exec(`DELETE FROM transcript WHERE session_id IN (SELECT id FROM sessions WHERE workspace_id = ?)`, id); err != nil {
		return err
	}
	if _, err := tx.Exec(`DELETE FROM sessions WHERE workspace_id = ?`, id); err != nil {
		return err
	}
	if _, err := tx.Exec(`DELETE FROM artifacts WHERE workspace_id = ?`, id); err != nil {
		return err
	}
	if _, err := tx.Exec(`DELETE FROM workspaces WHERE id = ?`, id); err != nil {
		return err
	}
	return tx.Commit()
}

// ---- artifacts (their metadata lives on the workspace; this is the content)

func (s *Store) PutArtifactContent(workspaceID, id string, content []byte) error {
	if content == nil {
		content = []byte{}
	}
	_, err := s.db.Exec(`INSERT INTO artifacts (workspace_id, id, content) VALUES (?, ?, ?)
ON CONFLICT(workspace_id, id) DO UPDATE SET content = excluded.content`, workspaceID, id, content)
	return err
}

// ArtifactContent returns ErrNotFound for an unknown artifact.
func (s *Store) ArtifactContent(workspaceID, id string) ([]byte, error) {
	var b []byte
	err := s.db.QueryRow(`SELECT content FROM artifacts WHERE workspace_id = ? AND id = ?`, workspaceID, id).Scan(&b)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	return b, err
}

func (s *Store) DeleteArtifactContent(workspaceID, id string) error {
	_, err := s.db.Exec(`DELETE FROM artifacts WHERE workspace_id = ? AND id = ?`, workspaceID, id)
	return err
}

// ImportedSession is a session and its transcript, in display order.
type ImportedSession struct {
	Session *domestiquev1.Session
	Items   []*domestiquev1.TranscriptItem
}

// ImportWorkspace writes a workspace with its sessions and transcripts in one transaction. Each
// session's items get seqs (and so positions) 1..n in the order given. Returns each session's last seq.
func (s *Store) ImportWorkspace(w *domestiquev1.Workspace, sessions []ImportedSession) ([]uint64, error) {
	tx, err := s.db.Begin()
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	b, err := proto.Marshal(w)
	if err != nil {
		return nil, err
	}
	if _, err := tx.Exec(`INSERT INTO workspaces (id, repository_id, data, updated_at) VALUES (?, ?, ?, ?)`, w.Id, w.RepositoryId, b, now()); err != nil {
		return nil, err
	}
	last := make([]uint64, len(sessions))
	for i, r := range sessions {
		// Clear rows a crash may have orphaned (the caller checked the session id is unused).
		if _, err := tx.Exec(`DELETE FROM transcript WHERE session_id = ?`, r.Session.Id); err != nil {
			return nil, err
		}
		var seq uint64
		for _, it := range r.Items {
			b, err := proto.Marshal(it)
			if err != nil {
				return nil, err
			}
			seq++
			if _, err := tx.Exec(`INSERT INTO transcript (session_id, item_id, seq, pos, data) VALUES (?, ?, ?, ?, ?)`,
				r.Session.Id, it.Id, int64(seq), int64(seq), b); err != nil {
				return nil, err
			}
		}
		last[i] = seq
		meta := proto.Clone(r.Session).(*domestiquev1.Session)
		meta.LastSeq = seq
		b, err := proto.Marshal(meta)
		if err != nil {
			return nil, err
		}
		if _, err := tx.Exec(`INSERT INTO sessions (id, workspace_id, data, updated_at) VALUES (?, ?, ?, ?)`, meta.Id, meta.WorkspaceId, b, now()); err != nil {
			return nil, err
		}
	}
	return last, tx.Commit()
}

// ---- sessions

func (s *Store) Sessions() ([]*domestiquev1.Session, error) {
	return loadAll(s.db, `SELECT data FROM sessions ORDER BY rowid`, func() *domestiquev1.Session { return &domestiquev1.Session{} })
}

func (s *Store) PutSession(r *domestiquev1.Session) error {
	b, err := proto.Marshal(r)
	if err != nil {
		return err
	}
	_, err = s.db.Exec(`INSERT INTO sessions (id, workspace_id, data, updated_at) VALUES (?, ?, ?, ?)
ON CONFLICT(id) DO UPDATE SET data = excluded.data, updated_at = excluded.updated_at`, r.Id, r.WorkspaceId, b, now())
	return err
}

// Session returns a stored session, open or closed, or nil if there's none.
func (s *Store) Session(id string) (*domestiquev1.Session, error) {
	var b []byte
	err := s.db.QueryRow(`SELECT data FROM sessions WHERE id = ?`, id).Scan(&b)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	m := &domestiquev1.Session{}
	return m, proto.Unmarshal(b, m)
}

// DeleteClosedSessions deletes a workspace's closed sessions and their transcripts.
func (s *Store) DeleteClosedSessions(workspaceID string) error {
	sessions, err := s.Sessions()
	if err != nil {
		return err
	}
	for _, m := range sessions {
		if m.WorkspaceId == workspaceID && m.ClosedAtMs != 0 {
			if err := s.DeleteSession(m.Id); err != nil {
				return err
			}
		}
	}
	return nil
}

func (s *Store) DeleteSession(id string) error {
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err := tx.Exec(`DELETE FROM transcript WHERE session_id = ?`, id); err != nil {
		return err
	}
	if _, err := tx.Exec(`DELETE FROM sessions WHERE id = ?`, id); err != nil {
		return err
	}
	return tx.Commit()
}

// ---- transcript

// LastSeq returns the highest seq persisted for a session (0 if none).
func (s *Store) LastSeq(sessionID string) (uint64, error) {
	var seq sql.NullInt64
	err := s.db.QueryRow(`SELECT MAX(seq) FROM transcript WHERE session_id = ?`, sessionID).Scan(&seq)
	return uint64(seq.Int64), err
}

// PutItems writes items for a session, assigning consecutive seqs after `after`. Returns the new last
// seq. The caller (the session goroutine) owns seq allocation for its session.
func (s *Store) PutItems(sessionID string, after uint64, items []*domestiquev1.TranscriptItem) (uint64, error) {
	if len(items) == 0 {
		return after, nil
	}
	tx, err := s.db.Begin()
	if err != nil {
		return after, err
	}
	defer tx.Rollback()
	// pos is the seq of the first write and never changes: display order.
	stmt, err := tx.Prepare(`INSERT INTO transcript (session_id, item_id, seq, pos, data) VALUES (?, ?, ?, ?, ?)
ON CONFLICT(session_id, item_id) DO UPDATE SET seq = excluded.seq, data = excluded.data`)
	if err != nil {
		return after, err
	}
	defer stmt.Close()
	seq := after
	for _, it := range items {
		b, err := proto.Marshal(it)
		if err != nil {
			return after, err
		}
		seq++
		if _, err := stmt.Exec(sessionID, it.Id, int64(seq), int64(seq), b); err != nil {
			return after, err
		}
	}
	if err := tx.Commit(); err != nil {
		return after, err
	}
	return seq, nil
}

// ItemsAfter returns up to limit items with seq > after, in seq order (for paging).
func (s *Store) ItemsAfter(sessionID string, after uint64, limit int) ([]*domestiquev1.TranscriptEntry, error) {
	return s.items(`SELECT seq, pos, data FROM transcript WHERE session_id = ? AND seq > ? ORDER BY seq LIMIT ?`, sessionID, after, limit)
}

// ItemsAfterInOrder returns every item with seq > after, in display (creation) order (for replay).
func (s *Store) ItemsAfterInOrder(sessionID string, after uint64) ([]*domestiquev1.TranscriptEntry, error) {
	return s.items(`SELECT seq, pos, data FROM transcript WHERE session_id = ? AND seq > ? ORDER BY pos LIMIT ?`, sessionID, after, 0)
}

func (s *Store) items(query, sessionID string, after uint64, limit int) ([]*domestiquev1.TranscriptEntry, error) {
	if limit <= 0 {
		limit = 1 << 30
	}
	rows, err := s.db.Query(query, sessionID, int64(after), limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []*domestiquev1.TranscriptEntry
	for rows.Next() {
		var seq, pos int64
		var b []byte
		if err := rows.Scan(&seq, &pos, &b); err != nil {
			return nil, err
		}
		it := &domestiquev1.TranscriptItem{}
		if err := proto.Unmarshal(b, it); err != nil {
			return nil, err
		}
		out = append(out, &domestiquev1.TranscriptEntry{Seq: uint64(seq), Item: it, Position: uint64(pos)})
	}
	return out, rows.Err()
}

// ---- tokens

// TokenPrefix marks server secrets so they're recognisable in config files and secret scanners.
const TokenPrefix = "dq_"

// legacyTokenPrefix is on tokens issued before the rename; they stay valid.
const legacyTokenPrefix = "tc_"

func hashToken(secret string) string {
	h := sha256.Sum256([]byte(secret))
	return hex.EncodeToString(h[:])
}

func randomHex(n int) string {
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		panic(err)
	}
	return hex.EncodeToString(b)
}

// CreateToken stores a new token and returns its info and the secret (shown once).
//
// Secrets are 256 random bits, so a fast hash is enough (no password stretching needed).
func (s *Store) CreateToken(name string, scope domestiquev1.TokenScope) (*domestiquev1.TokenInfo, string, error) {
	if scope == domestiquev1.TokenScope_TOKEN_SCOPE_UNSPECIFIED {
		return nil, "", fmt.Errorf("token scope is required")
	}
	secret := TokenPrefix + randomHex(32)
	info := &domestiquev1.TokenInfo{Id: "tok_" + randomHex(6), Name: name, Scope: scope, CreatedAtMs: now()}
	_, err := s.db.Exec(`INSERT INTO tokens (id, name, scope, hash, created_at) VALUES (?, ?, ?, ?, ?)`,
		info.Id, name, int32(scope), hashToken(secret), info.CreatedAtMs)
	if err != nil {
		return nil, "", err
	}
	return info, secret, nil
}

// Authenticate returns the token's info, or ErrNotFound.
func (s *Store) Authenticate(secret string) (*domestiquev1.TokenInfo, error) {
	if !strings.HasPrefix(secret, TokenPrefix) && !strings.HasPrefix(secret, legacyTokenPrefix) {
		return nil, ErrNotFound
	}
	want := hashToken(secret)
	info := &domestiquev1.TokenInfo{}
	var scope int32
	var hash string
	err := s.db.QueryRow(`SELECT id, name, scope, hash, created_at, last_used_at FROM tokens WHERE hash = ?`, want).
		Scan(&info.Id, &info.Name, &scope, &hash, &info.CreatedAtMs, &info.LastUsedAtMs)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, err
	}
	if subtle.ConstantTimeCompare([]byte(hash), []byte(want)) != 1 {
		return nil, ErrNotFound
	}
	info.Scope = domestiquev1.TokenScope(scope)
	info.LastUsedAtMs = now()
	_, _ = s.db.Exec(`UPDATE tokens SET last_used_at = ? WHERE id = ?`, info.LastUsedAtMs, info.Id)
	return info, nil
}

func (s *Store) Tokens() ([]*domestiquev1.TokenInfo, error) {
	rows, err := s.db.Query(`SELECT id, name, scope, created_at, last_used_at FROM tokens ORDER BY created_at`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []*domestiquev1.TokenInfo
	for rows.Next() {
		t := &domestiquev1.TokenInfo{}
		var scope int32
		if err := rows.Scan(&t.Id, &t.Name, &scope, &t.CreatedAtMs, &t.LastUsedAtMs); err != nil {
			return nil, err
		}
		t.Scope = domestiquev1.TokenScope(scope)
		out = append(out, t)
	}
	return out, rows.Err()
}

func (s *Store) RevokeToken(id string) error {
	res, err := s.db.Exec(`DELETE FROM tokens WHERE id = ?`, id)
	if err != nil {
		return err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return ErrNotFound
	}
	return nil
}

// ServerID returns this server's stable id, creating it on first use.
func (s *Store) ServerID(ctx context.Context) (string, error) {
	_ = ctx
	id, err := s.Meta("server_id")
	if err != nil || id != "" {
		return id, err
	}
	id = "dq_" + randomHex(8)
	return id, s.SetMeta("server_id", id)
}

// Item returns one transcript item, or nil if it doesn't exist.
func (s *Store) Item(sessionID, itemID string) (*domestiquev1.TranscriptItem, error) {
	var b []byte
	err := s.db.QueryRow(`SELECT data FROM transcript WHERE session_id = ? AND item_id = ?`, sessionID, itemID).Scan(&b)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	it := &domestiquev1.TranscriptItem{}
	return it, proto.Unmarshal(b, it)
}

// ---- sandbox providers

// StoredSandboxProvider is a provider saved over the Domestique protocol, with its API key ("" = none stored).
type StoredSandboxProvider struct {
	Provider *domestiquev1.SandboxProvider
	APIKey   string
}

func (s *Store) SandboxProviders() ([]StoredSandboxProvider, error) {
	rows, err := s.db.Query(`SELECT data, api_key FROM sandbox_providers ORDER BY rowid`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []StoredSandboxProvider
	for rows.Next() {
		var b []byte
		var key string
		if err := rows.Scan(&b, &key); err != nil {
			return nil, err
		}
		p := &domestiquev1.SandboxProvider{}
		if err := proto.Unmarshal(b, p); err != nil {
			return nil, err
		}
		out = append(out, StoredSandboxProvider{Provider: p, APIKey: key})
	}
	return out, rows.Err()
}

// PutSandboxProvider upserts a provider. apiKey nil keeps the stored key.
func (s *Store) PutSandboxProvider(p *domestiquev1.SandboxProvider, apiKey *string) error {
	b, err := proto.Marshal(p)
	if err != nil {
		return err
	}
	if apiKey == nil {
		_, err = s.db.Exec(`INSERT INTO sandbox_providers (id, data, updated_at) VALUES (?, ?, ?)
ON CONFLICT(id) DO UPDATE SET data = excluded.data, updated_at = excluded.updated_at`, p.Id, b, now())
		return err
	}
	_, err = s.db.Exec(`INSERT INTO sandbox_providers (id, data, api_key, updated_at) VALUES (?, ?, ?, ?)
ON CONFLICT(id) DO UPDATE SET data = excluded.data, api_key = excluded.api_key, updated_at = excluded.updated_at`, p.Id, b, *apiKey, now())
	return err
}

func (s *Store) DeleteSandboxProvider(id string) error {
	res, err := s.db.Exec(`DELETE FROM sandbox_providers WHERE id = ?`, id)
	if err != nil {
		return err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return ErrNotFound
	}
	return nil
}

// ---- MCP servers

// StoredMcpServer is a server and its secret values.
type StoredMcpServer struct {
	Server  *domestiquev1.McpServer
	Env     map[string]string
	Headers map[string]string
}

type mcpSecrets struct {
	Env     map[string]string `json:"env,omitempty"`
	Headers map[string]string `json:"headers,omitempty"`
}

func (s *Store) McpServers() ([]StoredMcpServer, error) {
	rows, err := s.db.Query(`SELECT data, secrets FROM mcp_servers ORDER BY rowid`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []StoredMcpServer
	for rows.Next() {
		var b []byte
		var raw string
		if err := rows.Scan(&b, &raw); err != nil {
			return nil, err
		}
		m := &domestiquev1.McpServer{}
		if err := proto.Unmarshal(b, m); err != nil {
			return nil, err
		}
		var sec mcpSecrets
		if err := json.Unmarshal([]byte(raw), &sec); err != nil {
			return nil, err
		}
		out = append(out, StoredMcpServer{Server: m, Env: sec.Env, Headers: sec.Headers})
	}
	return out, rows.Err()
}

// PutMcpServer upserts a server with exactly these secrets.
func (s *Store) PutMcpServer(m StoredMcpServer) error {
	b, err := proto.Marshal(m.Server)
	if err != nil {
		return err
	}
	raw, err := json.Marshal(mcpSecrets{Env: m.Env, Headers: m.Headers})
	if err != nil {
		return err
	}
	_, err = s.db.Exec(`INSERT INTO mcp_servers (id, data, secrets, updated_at) VALUES (?, ?, ?, ?)
ON CONFLICT(id) DO UPDATE SET data = excluded.data, secrets = excluded.secrets, updated_at = excluded.updated_at`, m.Server.Id, b, string(raw), now())
	return err
}

func (s *Store) DeleteMcpServer(id string) error {
	res, err := s.db.Exec(`DELETE FROM mcp_servers WHERE id = ?`, id)
	if err != nil {
		return err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return ErrNotFound
	}
	return nil
}
