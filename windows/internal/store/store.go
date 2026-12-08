package store

import (
	"encoding/json"
	"strings"

	"promptshelf/internal/domain"
)

// Store is the application operation layer: it organizes draft saving,
// committing, branching, checkout, folding and trash operations, and exposes
// the observable library data. Pure eligibility lives in domain.VersionRules;
// all SQL lives in repository.go.
type Store struct {
	db                  *DB
	observedDataVersion int64

	Folders        []domain.Folder
	TrashedFolders []domain.Folder
	Prompts        []domain.Prompt
	Revisions      []domain.Revision
	Branches       []domain.PromptBranch
	FoldGroups     []domain.FoldGroup

	revisionsPromptID *int64
}

// OpenStore opens (and migrates) the database at path. seedExampleData is true
// only for the app's real first launch; tests pass false and keep an empty
// library.
func OpenStore(path string, seedExampleData bool) (*Store, error) {
	db, err := Open(path)
	if err != nil {
		return nil, err
	}
	s := &Store{db: db}
	if err := s.migrate(); err != nil {
		_ = db.Close()
		return nil, err
	}
	if seedExampleData {
		// A failed seed must not block startup: the library stays as-is and the
		// next launch can try again.
		_ = s.InstallSeedIfNeeded()
	}
	if err := s.Reload(); err != nil {
		_ = db.Close()
		return nil, err
	}
	s.observedDataVersion, err = db.QueryInt("PRAGMA data_version")
	if err != nil {
		_ = db.Close()
		return nil, err
	}
	return s, nil
}

func (s *Store) Close() error { return s.db.Close() }

func (s *Store) Database() *DB { return s.db }

func (s *Store) Path() string { return s.db.Path() }

// RefreshExternalChanges detects writes made through another database connection.
func (s *Store) RefreshExternalChanges() (bool, error) {
	version, err := s.db.QueryInt("PRAGMA data_version")
	if err != nil || version == s.observedDataVersion {
		return false, err
	}
	if err := s.Reload(); err != nil {
		return false, err
	}
	s.observedDataVersion = version
	return true, nil
}

// Reload refreshes the resource explorer data. It leaves the version graph
// alone, which mirrors the macOS store.
func (s *Store) Reload() error {
	folders, err := s.queryFolders()
	if err != nil {
		return err
	}
	trashed, err := s.queryDeletedFolders()
	if err != nil {
		return err
	}
	prompts, err := s.queryPrompts()
	if err != nil {
		return err
	}
	s.Folders = folders
	s.TrashedFolders = trashed
	s.Prompts = prompts
	return nil
}

// LoadRevisions loads the graph of one prompt. A nil id clears it.
func (s *Store) LoadRevisions(promptID *int64) error {
	if promptID == nil {
		s.Revisions = []domain.Revision{}
		s.Branches = []domain.PromptBranch{}
		s.FoldGroups = []domain.FoldGroup{}
		s.revisionsPromptID = nil
		return nil
	}
	revisions, err := s.queryRevisions(*promptID)
	if err != nil {
		return err
	}
	branches, err := s.queryBranches(*promptID)
	if err != nil {
		return err
	}
	foldGroups, err := s.queryFoldGroups(*promptID)
	if err != nil {
		return err
	}
	s.Revisions = revisions
	s.Branches = branches
	s.FoldGroups = foldGroups
	value := *promptID
	s.revisionsPromptID = &value
	return nil
}

// ensureGraph makes sure the in-memory graph belongs to promptID. The macOS
// view model calls loadGraph explicitly; doing it here also keeps every store
// operation correct when several panes are open.
func (s *Store) ensureGraph(promptID int64) error {
	if s.revisionsPromptID != nil && *s.revisionsPromptID == promptID {
		return nil
	}
	return s.LoadRevisions(&promptID)
}

func (s *Store) Graph(promptID int64) domain.VersionGraph {
	var base *int64
	for _, prompt := range s.Prompts {
		if prompt.ID == promptID {
			base = prompt.BaseID
			break
		}
	}
	return domain.VersionGraph{
		PromptID: promptID, BaseID: base,
		Revisions: s.Revisions, Branches: s.Branches, FoldGroups: s.FoldGroups,
	}
}

func (s *Store) prompt(promptID int64) (domain.Prompt, bool) {
	for _, prompt := range s.Prompts {
		if prompt.ID == promptID {
			return prompt, true
		}
	}
	return domain.Prompt{}, false
}

func (s *Store) revision(revisionID int64) (domain.Revision, bool) {
	for _, revision := range s.Revisions {
		if revision.ID == revisionID {
			return revision, true
		}
	}
	return domain.Revision{}, false
}

func samePtr(a, b *int64) bool {
	if a == nil || b == nil {
		return a == nil && b == nil
	}
	return *a == *b
}

func (s *Store) Snapshot(to string) error { return s.db.Backup(to) }

func (s *Store) LoadWorkbench() (domain.WorkbenchState, error) {
	data, ok, err := s.WorkbenchJSON()
	if err != nil {
		return domain.WorkbenchState{}, err
	}
	if !ok {
		return domain.NewWorkbenchState(), nil
	}
	var state domain.WorkbenchState
	if err := json.Unmarshal([]byte(data), &state); err != nil {
		return domain.WorkbenchState{}, err
	}
	return state, nil
}

func (s *Store) SaveWorkbench(value domain.WorkbenchState) error {
	data, err := json.Marshal(value)
	if err != nil {
		return err
	}
	return s.SaveWorkbenchJSON(string(data))
}

func (s *Store) LoadQuickBall() (domain.QuickBallSettings, error) {
	data, ok, err := s.QuickBallJSON()
	if err != nil {
		return domain.QuickBallSettings{}, err
	}
	if !ok {
		return domain.NewQuickBallSettings(), nil
	}
	var settings domain.QuickBallSettings
	if err := json.Unmarshal([]byte(data), &settings); err != nil {
		return domain.QuickBallSettings{}, err
	}
	return settings, nil
}

func (s *Store) SaveQuickBall(value domain.QuickBallSettings) error {
	value.NormalizeSlots()
	data, err := json.Marshal(value)
	if err != nil {
		return err
	}
	return s.SaveQuickBallJSON(string(data))
}

func trimName(value string) string { return strings.TrimSpace(value) }
