// Package domain holds PromptShelf's pure models and rules.
//
// It deliberately depends on nothing but the Go standard library: no SQLite,
// no Wails, no Windows APIs. The existing macOS app keeps the same separation
// between macos/Sources/Core and its UI, which is what makes the behaviour testable.
package domain

import (
	"strings"
)

// Error is a user-facing failure. The message is already localized to the
// user's interface language by the app layer when it can be; the domain layer
// returns the same Chinese fallbacks the Swift source uses so that old test
// fixtures keep matching.
type Error struct {
	Message string
}

func (e *Error) Error() string { return e.Message }

func InvalidInput(message string) error { return &Error{Message: message} }

// Folder is a node in the resource explorer. Folders nest without a depth
// limit. A trashed folder keeps its parent link so the trash can show the
// original hierarchy.
type Folder struct {
	ID          int64    `json:"id,string"`
	ParentID    *int64   `json:"parentID,string"`
	Name        string   `json:"name"`
	DeletedAt   *float64 `json:"deletedAt"`
	TrashRootID *int64   `json:"trashRootID,string"`
}

func (f Folder) IsTrashed() bool { return f.DeletedAt != nil }

// PlaceholderStyle colours one placeholder inside the body. Location and length
// are UTF-16 code-unit offsets, matching the database written by the macOS app
// (NSTextView uses UTF-16 too). Go strings are UTF-8 byte slices, so all
// conversions go through internal/domain/text.go.
type PlaceholderStyle struct {
	Location int    `json:"location"`
	Length   int    `json:"length"`
	Color    string `json:"color"`
}

// Prompt is the working copy of one prompt: draft text plus pointers into the
// version graph.
type Prompt struct {
	ID                int64              `json:"id,string"`
	FolderID          *int64             `json:"folderID,string"`
	Title             string             `json:"title"`
	Body              string             `json:"body"`
	Tags              string             `json:"tags"`
	Version           int                `json:"version"`
	UpdatedAt         float64            `json:"updatedAt"`
	BranchID          *int64             `json:"branchID,string"`
	BaseID            *int64             `json:"baseID,string"`
	DeletedAt         *float64           `json:"deletedAt"`
	PlaceholderStyles []PlaceholderStyle `json:"placeholderStyles"`
	// TrashFolderID is non-nil when the prompt was trashed together with a
	// folder; its value is the root folder of that deletion batch.
	TrashFolderID *int64 `json:"trashFolderID,string"`
	Summary       string `json:"summary"`
	Author        string `json:"author"`
}

// Revision is an immutable version snapshot.
type Revision struct {
	ID                int64              `json:"id,string"`
	PromptID          int64              `json:"promptID,string"`
	Number            int                `json:"number"`
	Title             string             `json:"title"`
	Body              string             `json:"body"`
	Tags              string             `json:"tags"`
	CreatedAt         float64            `json:"createdAt"`
	ParentID          *int64             `json:"parentID,string"`
	BranchID          *int64             `json:"branchID,string"`
	VersionName       string             `json:"versionName"`
	Note              string             `json:"note"`
	Summary           string             `json:"summary"`
	Details           string             `json:"details"`
	Archived          bool               `json:"archived"`
	PlaceholderStyles []PlaceholderStyle `json:"placeholderStyles"`
	// Locked revisions are read-only: rename, branch, merge, archive and
	// checkout as a working base are all refused.
	Locked bool `json:"locked"`
	// MergedFromID records the side branch node a merge copied from; the graph
	// draws a dashed line from it to this node.
	MergedFromID *int64 `json:"mergedFromID,string"`
	// Pending marks the ghost node created when a branch is started. It is not
	// part of the finished history until it is committed.
	Pending bool `json:"pending"`
}

type PromptBranch struct {
	ID       int64  `json:"id,string"`
	PromptID int64  `json:"promptID,string"`
	Name     string `json:"name"`
	TipID    *int64 `json:"tipID,string"`
	OriginID *int64 `json:"originID,string"`
}

// FoldGroup is a collapsed interval of consecutive versions. Folding only
// changes how the graph is drawn.
type FoldGroup struct {
	ID       int64 `json:"id,string"`
	PromptID int64 `json:"promptID,string"`
	BranchID int64 `json:"branchID,string"`
	FirstID  int64 `json:"firstID,string"`
	LastID   int64 `json:"lastID,string"`
	Count    int   `json:"count"`
}

// TagList splits the comma separated tag string. The stored separator is
// always ", " but users may type full-width punctuation inside a tag.
func TagList(value string) []string {
	parts := strings.Split(value, ",")
	out := make([]string, 0, len(parts))
	for _, part := range parts {
		part = strings.TrimSpace(part)
		if part != "" {
			out = append(out, part)
		}
	}
	return out
}

func NormalizeTags(value string) string {
	return strings.Join(TagList(value), ", ")
}

func SameStyles(a, b []PlaceholderStyle) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}
