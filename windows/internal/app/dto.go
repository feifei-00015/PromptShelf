package app

import (
	"fmt"
	"strconv"

	"promptshelf/internal/domain"
)

// LibrarySnapshot is the resource explorer state. Deleted prompts and folders
// stay in the snapshot so the trash can render them.
type LibrarySnapshot struct {
	Folders        []domain.Folder `json:"folders"`
	TrashedFolders []domain.Folder `json:"trashedFolders"`
	Prompts        []domain.Prompt `json:"prompts"`
}

type GraphSnapshot struct {
	PromptID   int64                 `json:"promptID,string"`
	BaseID     *int64                `json:"baseID,string"`
	Revisions  []domain.Revision     `json:"revisions"`
	Branches   []domain.PromptBranch `json:"branches"`
	FoldGroups []domain.FoldGroup    `json:"foldGroups"`
}

type Bootstrap struct {
	Library          LibrarySnapshot          `json:"library"`
	Workbench        domain.WorkbenchState    `json:"workbench"`
	QuickBall        domain.QuickBallSettings `json:"quickBall"`
	Preferences      Preferences              `json:"preferences"`
	DatabasePath     string                   `json:"databasePath"`
	StorageDirectory string                   `json:"storageDirectory"`
	Version          string                   `json:"version"`
	Platform         string                   `json:"platform"`
	StorageWarning   string                   `json:"storageWarning"`
	HotkeyError      string                   `json:"hotkeyError"`
	ExportDirectory  string                   `json:"exportDirectory"`
	SelfTest         bool                     `json:"selfTest"`
}

type PromptIDRequest struct {
	PromptID string `json:"promptID"`
}

type IDRequest struct {
	ID string `json:"id"`
}

type IDNameRequest struct {
	ID   string `json:"id"`
	Name string `json:"name"`
}

type MoveRequest struct {
	ID       string  `json:"id"`
	ParentID *string `json:"parentID"`
}

type CreateFolderRequest struct {
	Name     string  `json:"name"`
	ParentID *string `json:"parentID"`
}

type CreatePromptRequest struct {
	FolderID     *string `json:"folderID"`
	DefaultTitle string  `json:"defaultTitle"`
}

type CreatePromptResult struct {
	PromptID string          `json:"promptID"`
	Library  LibrarySnapshot `json:"library"`
}

type SaveDraftRequest struct {
	PromptID string                    `json:"promptID"`
	Title    string                    `json:"title"`
	Body     string                    `json:"body"`
	Tags     string                    `json:"tags"`
	Styles   []domain.PlaceholderStyle `json:"styles"`
}

type SaveDraftResult struct {
	PendingID *string         `json:"pendingID"`
	Library   LibrarySnapshot `json:"library"`
}

type SaveMetadataRequest struct {
	PromptID string `json:"promptID"`
	Summary  string `json:"summary"`
	Author   string `json:"author"`
}

type SaveTagsRequest struct {
	PromptID string `json:"promptID"`
	Tags     string `json:"tags"`
}

type CommitRequest struct {
	PromptID    string                    `json:"promptID"`
	Title       string                    `json:"title"`
	Body        string                    `json:"body"`
	Tags        string                    `json:"tags"`
	Styles      []domain.PlaceholderStyle `json:"styles"`
	VersionName string                    `json:"versionName"`
	Summary     string                    `json:"summary"`
	Details     string                    `json:"details"`
}

type CommitResult struct {
	RevisionID string          `json:"revisionID"`
	Graph      GraphSnapshot   `json:"graph"`
	Library    LibrarySnapshot `json:"library"`
}

type NewBranchRequest struct {
	PromptID   string `json:"promptID"`
	RevisionID string `json:"revisionID"`
	Name       string `json:"name"`
}

type NewBranchResult struct {
	BranchID string          `json:"branchID"`
	Graph    GraphSnapshot   `json:"graph"`
	Library  LibrarySnapshot `json:"library"`
}

type CheckoutRequest struct {
	PromptID   string  `json:"promptID"`
	RevisionID string  `json:"revisionID"`
	BranchID   *string `json:"branchID"`
}

type RevisionRequest struct {
	PromptID   string `json:"promptID"`
	RevisionID string `json:"revisionID"`
}

type RevisionResult struct {
	RevisionID string          `json:"revisionID"`
	Graph      GraphSnapshot   `json:"graph"`
	Library    LibrarySnapshot `json:"library"`
}

type RenameRevisionRequest struct {
	PromptID   string `json:"promptID"`
	RevisionID string `json:"revisionID"`
	Name       string `json:"name"`
}

type MergeRequest struct {
	PromptID       string `json:"promptID"`
	SourceID       string `json:"sourceID"`
	TargetBranchID string `json:"targetBranchID"`
}

type FoldRequest struct {
	PromptID string   `json:"promptID"`
	IDs      []string `json:"ids"`
}

type FoldGroupRequest struct {
	PromptID string `json:"promptID"`
	GroupID  string `json:"groupID"`
}

type WorkbenchSaveResult struct {
	Workbench domain.WorkbenchState `json:"workbench"`
}

type SaveWorkbenchAsPromptRequest struct {
	Title    string                    `json:"title"`
	Tags     string                    `json:"tags"`
	FolderID *string                   `json:"folderID"`
	Body     string                    `json:"body"`
	Styles   []domain.PlaceholderStyle `json:"styles"`
}

type QuickBallSlotRequest struct {
	Slot int `json:"slot"`
}

type QuickBallItem struct {
	Slot          int    `json:"slot"`
	DisplayNumber int    `json:"displayNumber"`
	PromptID      string `json:"promptID"`
	Title         string `json:"title"`
}

type QuickBallItemsResult struct {
	Items    []QuickBallItem          `json:"items"`
	Enabled  bool                     `json:"enabled"`
	Assigned int                      `json:"assigned"`
	Settings domain.QuickBallSettings `json:"settings"`
}

type SaveQuickBallRequest struct {
	Enabled bool      `json:"enabled"`
	Slots   []*string `json:"slots"`
}

type ExportResult struct {
	PromptCount int      `json:"promptCount"`
	FolderCount int      `json:"folderCount"`
	Files       []string `json:"files"`
	Directory   string   `json:"directory"`
}

type TextRequest struct {
	Text    string                    `json:"text"`
	Styles  []domain.PlaceholderStyle `json:"styles"`
	Palette []string                  `json:"palette"`
}

type WorkbenchPreviewRequest struct {
	State domain.WorkbenchState `json:"state"`
	Edits map[string]string     `json:"edits"`
}

type EligibilityRequest struct {
	PromptID   string `json:"promptID"`
	RevisionID string `json:"revisionID"`
	Operation  string `json:"operation"`
}

type CompareRequest struct {
	Old string `json:"old"`
	New string `json:"new"`
}

type PlaceholderAnalysis struct {
	Tokens      []domain.PlaceholderToken `json:"tokens"`
	Colors      []string                  `json:"colors"`
	PlainText   string                    `json:"plainText"`
	UTF16Length int                       `json:"utf16Length"`
}

func parseID(value string) (int64, error) {
	if value == "" {
		return 0, domain.InvalidInput("缺少 ID")
	}
	parsed, err := strconv.ParseInt(value, 10, 64)
	if err != nil {
		return 0, domain.InvalidInput(fmt.Sprintf("无效的 ID：%s", value))
	}
	return parsed, nil
}

func parseOptionalID(value *string) (*int64, error) {
	if value == nil || *value == "" {
		return nil, nil
	}
	parsed, err := parseID(*value)
	if err != nil {
		return nil, err
	}
	return &parsed, nil
}

func parseIDs(values []string) ([]int64, error) {
	out := make([]int64, 0, len(values))
	for _, value := range values {
		parsed, err := parseID(value)
		if err != nil {
			return nil, err
		}
		out = append(out, parsed)
	}
	return out, nil
}

func stringID(id int64) string { return strconv.FormatInt(id, 10) }

func stringIDPtr(id *int64) *string {
	if id == nil {
		return nil
	}
	value := stringID(*id)
	return &value
}

func (s *Service) libraryLocked() LibrarySnapshot {
	return LibrarySnapshot{
		Folders:        nonNilFolders(s.store.Folders),
		TrashedFolders: nonNilFolders(s.store.TrashedFolders),
		Prompts:        nonNilPrompts(s.store.Prompts),
	}
}

func nonNilFolders(values []domain.Folder) []domain.Folder {
	if values == nil {
		return []domain.Folder{}
	}
	return values
}

func nonNilPrompts(values []domain.Prompt) []domain.Prompt {
	if values == nil {
		return []domain.Prompt{}
	}
	return values
}

func (s *Service) graphLocked(promptID int64) GraphSnapshot {
	var base *int64
	for _, prompt := range s.store.Prompts {
		if prompt.ID == promptID {
			base = prompt.BaseID
			break
		}
	}
	revisions := s.store.Revisions
	if revisions == nil {
		revisions = []domain.Revision{}
	}
	branches := s.store.Branches
	if branches == nil {
		branches = []domain.PromptBranch{}
	}
	foldGroups := s.store.FoldGroups
	if foldGroups == nil {
		foldGroups = []domain.FoldGroup{}
	}
	return GraphSnapshot{
		PromptID: promptID, BaseID: base,
		Revisions: revisions, Branches: branches, FoldGroups: foldGroups,
	}
}
