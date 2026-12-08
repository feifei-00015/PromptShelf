package app

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"

	"promptshelf/internal/domain"
	"promptshelf/internal/store"
)

// MARK: - Explorer

func (s *Service) CreateFolder(req CreateFolderRequest) (LibrarySnapshot, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	parentID, err := parseOptionalID(req.ParentID)
	if err != nil {
		return LibrarySnapshot{}, err
	}
	if _, err := s.store.AddFolder(req.Name, parentID); err != nil {
		return LibrarySnapshot{}, err
	}
	return s.changedLibraryLocked(), nil
}

func (s *Service) RenameFolder(req IDNameRequest) (LibrarySnapshot, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	id, err := parseID(req.ID)
	if err != nil {
		return LibrarySnapshot{}, err
	}
	if err := s.store.RenameFolder(id, req.Name); err != nil {
		return LibrarySnapshot{}, err
	}
	return s.changedLibraryLocked(), nil
}

func (s *Service) MoveFolder(req MoveRequest) (LibrarySnapshot, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	id, err := parseID(req.ID)
	if err != nil {
		return LibrarySnapshot{}, err
	}
	parentID, err := parseOptionalID(req.ParentID)
	if err != nil {
		return LibrarySnapshot{}, err
	}
	if err := s.store.MoveFolder(id, parentID); err != nil {
		return LibrarySnapshot{}, err
	}
	return s.changedLibraryLocked(), nil
}

func (s *Service) TrashFolder(req IDRequest) (LibrarySnapshot, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	id, err := parseID(req.ID)
	if err != nil {
		return LibrarySnapshot{}, err
	}
	if err := s.store.TrashFolder(id); err != nil {
		return LibrarySnapshot{}, err
	}
	return s.changedLibraryLocked(), nil
}

func (s *Service) RestoreFolder(req IDRequest) (LibrarySnapshot, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	id, err := parseID(req.ID)
	if err != nil {
		return LibrarySnapshot{}, err
	}
	if err := s.store.RestoreFolder(id); err != nil {
		return LibrarySnapshot{}, err
	}
	return s.changedLibraryLocked(), nil
}

func (s *Service) PurgeFolder(req IDRequest) (LibrarySnapshot, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	id, err := parseID(req.ID)
	if err != nil {
		return LibrarySnapshot{}, err
	}
	if err := s.store.PurgeFolder(id); err != nil {
		return LibrarySnapshot{}, err
	}
	return s.changedLibraryLocked(), nil
}

func (s *Service) PurgeAllTrash() (LibrarySnapshot, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := s.store.PurgeAllTrash(); err != nil {
		return LibrarySnapshot{}, err
	}
	return s.changedLibraryLocked(), nil
}

func (s *Service) CreatePrompt(req CreatePromptRequest) (CreatePromptResult, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	folderID, err := parseOptionalID(req.FolderID)
	if err != nil {
		return CreatePromptResult{}, err
	}
	id, err := s.store.CreateDraftPrompt(folderID, req.DefaultTitle)
	if err != nil {
		return CreatePromptResult{}, err
	}
	if err := s.store.LoadRevisions(&id); err != nil {
		return CreatePromptResult{}, err
	}
	s.emit("library:changed", nil)
	return CreatePromptResult{PromptID: stringID(id), Library: s.libraryLocked()}, nil
}

func (s *Service) SaveDraft(req SaveDraftRequest) (SaveDraftResult, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	promptID, err := parseID(req.PromptID)
	if err != nil {
		return SaveDraftResult{}, err
	}
	pendingID, err := s.store.SaveDraft(promptID, req.Title, req.Body, req.Tags, req.Styles)
	if err != nil {
		return SaveDraftResult{}, err
	}
	s.emit("library:changed", nil)
	return SaveDraftResult{PendingID: stringIDPtr(pendingID), Library: s.libraryLocked()}, nil
}

func (s *Service) SaveMetadata(req SaveMetadataRequest) (LibrarySnapshot, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	promptID, err := parseID(req.PromptID)
	if err != nil {
		return LibrarySnapshot{}, err
	}
	if err := s.store.SaveMetadata(promptID, req.Summary, req.Author); err != nil {
		return LibrarySnapshot{}, err
	}
	s.emit("library:changed", nil)
	return s.libraryLocked(), nil
}

func (s *Service) SaveTags(req SaveTagsRequest) (LibrarySnapshot, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	promptID, err := parseID(req.PromptID)
	if err != nil {
		return LibrarySnapshot{}, err
	}
	if err := s.store.SaveTags(promptID, req.Tags); err != nil {
		return LibrarySnapshot{}, err
	}
	return s.changedLibraryLocked(), nil
}

func (s *Service) MovePrompt(req MoveRequest) (LibrarySnapshot, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	promptID, err := parseID(req.ID)
	if err != nil {
		return LibrarySnapshot{}, err
	}
	folderID, err := parseOptionalID(req.ParentID)
	if err != nil {
		return LibrarySnapshot{}, err
	}
	if err := s.store.MovePrompt(promptID, folderID); err != nil {
		return LibrarySnapshot{}, err
	}
	return s.changedLibraryLocked(), nil
}

func (s *Service) TrashPrompt(req IDRequest) (LibrarySnapshot, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	id, err := parseID(req.ID)
	if err != nil {
		return LibrarySnapshot{}, err
	}
	if err := s.store.TrashPrompt(id); err != nil {
		return LibrarySnapshot{}, err
	}
	return s.changedLibraryLocked(), nil
}

func (s *Service) RestorePrompt(req IDRequest) (LibrarySnapshot, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	id, err := parseID(req.ID)
	if err != nil {
		return LibrarySnapshot{}, err
	}
	if err := s.store.RestorePrompt(id); err != nil {
		return LibrarySnapshot{}, err
	}
	return s.changedLibraryLocked(), nil
}

func (s *Service) DeletePrompt(req IDRequest) (LibrarySnapshot, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	id, err := parseID(req.ID)
	if err != nil {
		return LibrarySnapshot{}, err
	}
	if err := s.store.DeletePrompt(id); err != nil {
		return LibrarySnapshot{}, err
	}
	return s.changedLibraryLocked(), nil
}

func (s *Service) changedLibraryLocked() LibrarySnapshot {
	snapshot := s.libraryLocked()
	s.emit("library:changed", nil)
	return snapshot
}

// MARK: - Version graph

func (s *Service) LoadGraph(req PromptIDRequest) (GraphSnapshot, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	promptID, err := parseID(req.PromptID)
	if err != nil {
		return GraphSnapshot{}, err
	}
	if err := s.store.LoadRevisions(&promptID); err != nil {
		return GraphSnapshot{}, err
	}
	return s.graphLocked(promptID), nil
}

func (s *Service) Commit(req CommitRequest) (CommitResult, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	promptID, err := parseID(req.PromptID)
	if err != nil {
		return CommitResult{}, err
	}
	// The commit dialog commits what is on screen; save the draft first, just
	// like the macOS sheet does before solidifying a version.
	if _, err := s.store.SaveDraft(promptID, req.Title, req.Body, req.Tags, req.Styles); err != nil {
		return CommitResult{}, err
	}
	revisionID, err := s.store.Commit(promptID, req.VersionName, req.Summary, req.Details)
	if err != nil {
		return CommitResult{}, err
	}
	s.emit("library:changed", nil)
	return CommitResult{
		RevisionID: stringID(revisionID),
		Graph:      s.graphLocked(promptID),
		Library:    s.libraryLocked(),
	}, nil
}

func (s *Service) NewBranch(req NewBranchRequest) (NewBranchResult, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	promptID, err := parseID(req.PromptID)
	if err != nil {
		return NewBranchResult{}, err
	}
	revisionID, err := parseID(req.RevisionID)
	if err != nil {
		return NewBranchResult{}, err
	}
	branchID, err := s.store.NewBranch(promptID, revisionID, req.Name)
	if err != nil {
		return NewBranchResult{}, err
	}
	s.emit("library:changed", nil)
	return NewBranchResult{
		BranchID: stringID(branchID),
		Graph:    s.graphLocked(promptID),
		Library:  s.libraryLocked(),
	}, nil
}

func (s *Service) DiscardPending(req RevisionRequest) (RevisionResult, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	promptID, err := parseID(req.PromptID)
	if err != nil {
		return RevisionResult{}, err
	}
	revisionID, err := parseID(req.RevisionID)
	if err != nil {
		return RevisionResult{}, err
	}
	returnID, err := s.store.DiscardPending(promptID, revisionID)
	if err != nil {
		return RevisionResult{}, err
	}
	s.emit("library:changed", nil)
	return RevisionResult{
		RevisionID: stringID(returnID),
		Graph:      s.graphLocked(promptID),
		Library:    s.libraryLocked(),
	}, nil
}

func (s *Service) Checkout(req CheckoutRequest) (RevisionResult, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	promptID, err := parseID(req.PromptID)
	if err != nil {
		return RevisionResult{}, err
	}
	revisionID, err := parseID(req.RevisionID)
	if err != nil {
		return RevisionResult{}, err
	}
	branchID, err := parseOptionalID(req.BranchID)
	if err != nil {
		return RevisionResult{}, err
	}
	if err := s.store.Checkout(promptID, revisionID, branchID); err != nil {
		return RevisionResult{}, err
	}
	s.emit("library:changed", nil)
	return RevisionResult{
		RevisionID: stringID(revisionID),
		Graph:      s.graphLocked(promptID),
		Library:    s.libraryLocked(),
	}, nil
}

func (s *Service) RenameRevision(req RenameRevisionRequest) (GraphSnapshot, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	promptID, err := parseID(req.PromptID)
	if err != nil {
		return GraphSnapshot{}, err
	}
	revisionID, err := parseID(req.RevisionID)
	if err != nil {
		return GraphSnapshot{}, err
	}
	if err := s.store.RenameRevision(promptID, revisionID, req.Name); err != nil {
		return GraphSnapshot{}, err
	}
	s.emit("library:changed", nil)
	return s.graphLocked(promptID), nil
}

func (s *Service) LockRevision(req RevisionRequest) (GraphSnapshot, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	promptID, err := parseID(req.PromptID)
	if err != nil {
		return GraphSnapshot{}, err
	}
	revisionID, err := parseID(req.RevisionID)
	if err != nil {
		return GraphSnapshot{}, err
	}
	if err := s.store.Lock(revisionID, promptID); err != nil {
		return GraphSnapshot{}, err
	}
	s.emit("library:changed", nil)
	return s.graphLocked(promptID), nil
}

func (s *Service) UnlockRevision(req RevisionRequest) (GraphSnapshot, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	promptID, err := parseID(req.PromptID)
	if err != nil {
		return GraphSnapshot{}, err
	}
	revisionID, err := parseID(req.RevisionID)
	if err != nil {
		return GraphSnapshot{}, err
	}
	if err := s.store.Unlock(revisionID, promptID); err != nil {
		return GraphSnapshot{}, err
	}
	s.emit("library:changed", nil)
	return s.graphLocked(promptID), nil
}

func (s *Service) MergeEligibility(req MergeRequest) (string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	promptID, err := parseID(req.PromptID)
	if err != nil {
		return "", err
	}
	sourceID, err := parseID(req.SourceID)
	if err != nil {
		return "", err
	}
	targetID, err := parseID(req.TargetBranchID)
	if err != nil {
		return "", err
	}
	return s.store.MergeEligibility(promptID, sourceID, targetID)
}

func (s *Service) Merge(req MergeRequest) (RevisionResult, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	promptID, err := parseID(req.PromptID)
	if err != nil {
		return RevisionResult{}, err
	}
	sourceID, err := parseID(req.SourceID)
	if err != nil {
		return RevisionResult{}, err
	}
	targetID, err := parseID(req.TargetBranchID)
	if err != nil {
		return RevisionResult{}, err
	}
	revisionID, err := s.store.Merge(promptID, sourceID, targetID)
	if err != nil {
		return RevisionResult{}, err
	}
	s.emit("library:changed", nil)
	return RevisionResult{
		RevisionID: stringID(revisionID),
		Graph:      s.graphLocked(promptID),
		Library:    s.libraryLocked(),
	}, nil
}

func (s *Service) FoldEligibility(req FoldRequest) (string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	promptID, err := parseID(req.PromptID)
	if err != nil {
		return "", err
	}
	ids, err := parseIDs(req.IDs)
	if err != nil {
		return "", err
	}
	return s.store.FoldEligibility(promptID, ids)
}

func (s *Service) Fold(req FoldRequest) (GraphSnapshot, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	promptID, err := parseID(req.PromptID)
	if err != nil {
		return GraphSnapshot{}, err
	}
	ids, err := parseIDs(req.IDs)
	if err != nil {
		return GraphSnapshot{}, err
	}
	if err := s.store.Fold(promptID, ids); err != nil {
		return GraphSnapshot{}, err
	}
	s.emit("library:changed", nil)
	return s.graphLocked(promptID), nil
}

func (s *Service) Unfold(req FoldGroupRequest) (GraphSnapshot, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	promptID, err := parseID(req.PromptID)
	if err != nil {
		return GraphSnapshot{}, err
	}
	groupID, err := parseID(req.GroupID)
	if err != nil {
		return GraphSnapshot{}, err
	}
	if err := s.store.Unfold(groupID, promptID); err != nil {
		return GraphSnapshot{}, err
	}
	s.emit("library:changed", nil)
	return s.graphLocked(promptID), nil
}

func (s *Service) ArchiveRevision(req RevisionRequest) (GraphSnapshot, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	promptID, err := parseID(req.PromptID)
	if err != nil {
		return GraphSnapshot{}, err
	}
	revisionID, err := parseID(req.RevisionID)
	if err != nil {
		return GraphSnapshot{}, err
	}
	if err := s.store.Archive(revisionID, promptID); err != nil {
		return GraphSnapshot{}, err
	}
	s.emit("library:changed", nil)
	return s.graphLocked(promptID), nil
}

func (s *Service) UnarchiveRevision(req RevisionRequest) (GraphSnapshot, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	promptID, err := parseID(req.PromptID)
	if err != nil {
		return GraphSnapshot{}, err
	}
	revisionID, err := parseID(req.RevisionID)
	if err != nil {
		return GraphSnapshot{}, err
	}
	if err := s.store.Unarchive(revisionID, promptID); err != nil {
		return GraphSnapshot{}, err
	}
	s.emit("library:changed", nil)
	return s.graphLocked(promptID), nil
}

func (s *Service) PurgeArchivedRevision(req RevisionRequest) (GraphSnapshot, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	promptID, err := parseID(req.PromptID)
	if err != nil {
		return GraphSnapshot{}, err
	}
	revisionID, err := parseID(req.RevisionID)
	if err != nil {
		return GraphSnapshot{}, err
	}
	if err := s.store.PurgeArchivedRevision(promptID, revisionID); err != nil {
		return GraphSnapshot{}, err
	}
	s.emit("library:changed", nil)
	return s.graphLocked(promptID), nil
}

func (s *Service) RemoveVersionEligibility(req RevisionRequest) (string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	promptID, err := parseID(req.PromptID)
	if err != nil {
		return "", err
	}
	var revisionID *int64
	if req.RevisionID != "" {
		parsed, err := parseID(req.RevisionID)
		if err != nil {
			return "", err
		}
		revisionID = &parsed
	}
	return s.store.RemoveVersionEligibility(promptID, revisionID)
}

func (s *Service) RemoveVersion(req RevisionRequest) (GraphSnapshot, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	promptID, err := parseID(req.PromptID)
	if err != nil {
		return GraphSnapshot{}, err
	}
	revisionID, err := parseID(req.RevisionID)
	if err != nil {
		return GraphSnapshot{}, err
	}
	if err := s.store.RemoveVersion(promptID, revisionID); err != nil {
		return GraphSnapshot{}, err
	}
	s.emit("library:changed", nil)
	return s.graphLocked(promptID), nil
}

// MARK: - Workbench

func (s *Service) SaveWorkbench(state domain.WorkbenchState) (domain.WorkbenchState, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := s.store.SaveWorkbench(state); err != nil {
		return domain.WorkbenchState{}, err
	}
	s.emit("workbench:changed", nil)
	return state, nil
}

func (s *Service) SaveWorkbenchAsPrompt(req SaveWorkbenchAsPromptRequest) (CreatePromptResult, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	folderID, err := parseOptionalID(req.FolderID)
	if err != nil {
		return CreatePromptResult{}, err
	}
	id, err := s.store.SavePromptDraft(req.Title, req.Body, req.Tags, folderID, req.Styles)
	if err != nil {
		return CreatePromptResult{}, err
	}
	if err := s.store.LoadRevisions(&id); err != nil {
		return CreatePromptResult{}, err
	}
	s.emit("library:changed", nil)
	return CreatePromptResult{PromptID: stringID(id), Library: s.libraryLocked()}, nil
}

// PreviewWorkbench builds the generated output for the preview window: cards
// joined by a blank line, colour suffixes stripped, edits applied inside the
// brackets. The same Go rules are used by copy and save-as-prompt.
func (s *Service) PreviewWorkbench(req WorkbenchPreviewRequest) domain.WorkbenchPreview {
	s.mu.Lock()
	palette := s.prefs.PlaceholderPalette
	s.mu.Unlock()
	return req.State.Preview(palette, req.Edits)
}

// MARK: - Quick ball

func (s *Service) QuickBallItems() (QuickBallItemsResult, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	settings, err := s.store.LoadQuickBall()
	if err != nil {
		return QuickBallItemsResult{}, err
	}
	items := []QuickBallItem{}
	for slot, promptID := range settings.Slots {
		if promptID == nil {
			continue
		}
		for _, prompt := range s.store.Prompts {
			if prompt.ID == *promptID && prompt.DeletedAt == nil {
				items = append(items, QuickBallItem{
					Slot: slot, DisplayNumber: slot + 1,
					PromptID: stringID(prompt.ID), Title: prompt.Title,
				})
				break
			}
		}
	}
	return QuickBallItemsResult{
		Items: items, Enabled: settings.Enabled,
		Assigned: settings.AssignedCount(), Settings: settings,
	}, nil
}

func (s *Service) SaveQuickBall(req SaveQuickBallRequest) (domain.QuickBallSettings, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	// Keep the macOS hotkey fields untouched: only enabled and slots are edited
	// on Windows. This is what lets the macOS client still see its hotkey.
	settings, err := s.store.LoadQuickBall()
	if err != nil {
		return domain.QuickBallSettings{}, err
	}
	settings.Enabled = req.Enabled
	settings.Slots = make([]*int64, domain.QuickBallSlotCount)
	for index := 0; index < domain.QuickBallSlotCount && index < len(req.Slots); index++ {
		if req.Slots[index] == nil || *req.Slots[index] == "" {
			continue
		}
		parsed, err := parseID(*req.Slots[index])
		if err != nil {
			return domain.QuickBallSettings{}, err
		}
		settings.Slots[index] = &parsed
	}
	if err := s.store.SaveQuickBall(settings); err != nil {
		return domain.QuickBallSettings{}, err
	}
	s.emit("quickball:changed", nil)
	return settings, nil
}

func (s *Service) CopyQuickBallSlot(req QuickBallSlotRequest) (string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	settings, err := s.store.LoadQuickBall()
	if err != nil {
		return "", err
	}
	promptID := settings.PromptIDAt(req.Slot)
	if promptID == nil {
		return "", domain.InvalidInput("这个栏位还没有设置提示词")
	}
	for _, prompt := range s.store.Prompts {
		if prompt.ID == *promptID && prompt.DeletedAt == nil {
			text := prompt.Body
			if text == "" {
				text = prompt.Title
			}
			if text == "" {
				return "", domain.InvalidInput("栏位里的提示词没有可复制的内容")
			}
			return s.copyTextLocked(text)
		}
	}
	return "", domain.InvalidInput("栏位里的提示词已不存在")
}

func (s *Service) CopyPrompt(req IDRequest) (string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	id, err := parseID(req.ID)
	if err != nil {
		return "", err
	}
	for _, prompt := range s.store.Prompts {
		if prompt.ID == id {
			return s.copyTextLocked(domain.PlaceholderSyntax.PlainText(prompt.Body))
		}
	}
	return "", domain.InvalidInput("提示词不存在")
}

func (s *Service) CopyText(req TextRequest) (string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.copyTextLocked(req.Text)
}

func (s *Service) copyTextLocked(text string) (string, error) {
	if s.host == nil {
		return text, nil
	}
	if err := s.host.ClipboardSetText(text); err != nil {
		return "", err
	}
	return text, nil
}

func (s *Service) ShowQuickBall() {
	s.mu.Lock()
	enabled := true
	if s.store != nil {
		if settings, err := s.store.LoadQuickBall(); err == nil {
			enabled = settings.Enabled
		}
	}
	host := s.host
	s.mu.Unlock()
	if host != nil && enabled {
		host.ShowQuickBall()
	}
}

func (s *Service) HideQuickBall() {
	if s.host != nil {
		s.host.HideQuickBall()
	}
}

// QuitApp terminates the application after the frontend has flushed drafts and
// metadata. The window close handler asks the frontend first so closing the
// main window never drops an unsaved edit.
func (s *Service) QuitApp() {
	if s.host != nil {
		s.host.QuitApp()
	}
}

// MARK: - Text utilities

func (s *Service) AnalyzeText(req TextRequest) PlaceholderAnalysis {
	tokens := domain.PlaceholderSyntax.Tokens(req.Text)
	if tokens == nil {
		tokens = []domain.PlaceholderToken{}
	}
	palette := req.Palette
	if len(palette) == 0 {
		palette = s.prefs.PlaceholderPalette
	}
	colors := make([]string, len(tokens))
	for index, token := range tokens {
		var stored *string
		for i := range req.Styles {
			style := req.Styles[i]
			if style.Location <= token.Range.Location && token.Range.Location < style.Location+style.Length {
				stored = &style.Color
				break
			}
		}
		colors[index] = domain.PlaceholderColor.Resolve(token.ColorIndex, stored, palette)
	}
	return PlaceholderAnalysis{
		Tokens:      tokens,
		Colors:      colors,
		PlainText:   domain.PlaceholderSyntax.PlainText(req.Text),
		UTF16Length: domain.UTF16Len(req.Text),
	}
}

// VersionEligibility exposes the read-only rules so the graph can disable
// actions and show the same reasons the store would return.
func (s *Service) VersionEligibility(req EligibilityRequest) (string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	promptID, err := parseID(req.PromptID)
	if err != nil {
		return "", err
	}
	revisionID, err := parseID(req.RevisionID)
	if err != nil {
		return "", err
	}
	if err := s.store.LoadRevisions(&promptID); err != nil {
		return "", err
	}
	graph := s.store.Graph(promptID)
	switch req.Operation {
	case "archive":
		return domain.VersionRules.ArchiveEligibility(graph, revisionID), nil
	case "lock":
		return domain.VersionRules.LockEligibility(graph, revisionID), nil
	case "newBranch":
		return domain.VersionRules.NewBranchEligibility(graph, revisionID), nil
	case "remove":
		id := revisionID
		return domain.VersionRules.RemoveEligibility(graph, &id), nil
	case "merge":
		targets := mergeTargets(graph, revisionID)
		if len(targets) == 0 {
			return "没有可合并的目标分支。目标分支末端必须存在且未上锁。", nil
		}
		return "", nil
	}
	return "", domain.InvalidInput("未知的版本操作")
}

// MergeTargets returns the branches a node can be merged into, main line first.
func (s *Service) MergeTargets(req RevisionRequest) ([]domain.PromptBranch, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	promptID, err := parseID(req.PromptID)
	if err != nil {
		return nil, err
	}
	revisionID, err := parseID(req.RevisionID)
	if err != nil {
		return nil, err
	}
	if err := s.store.LoadRevisions(&promptID); err != nil {
		return nil, err
	}
	targets := mergeTargets(s.store.Graph(promptID), revisionID)
	if targets == nil {
		targets = []domain.PromptBranch{}
	}
	return targets, nil
}

func mergeTargets(graph domain.VersionGraph, sourceID int64) []domain.PromptBranch {
	var source *domain.Revision
	for i := range graph.Revisions {
		if graph.Revisions[i].ID == sourceID {
			source = &graph.Revisions[i]
			break
		}
	}
	if source == nil {
		return nil
	}
	out := []domain.PromptBranch{}
	for _, branch := range graph.Branches {
		if branch.ID == derefInt(source.BranchID) || branch.TipID == nil {
			continue
		}
		if domain.VersionRules.MergeEligibility(graph, sourceID, branch.ID) == "" {
			out = append(out, branch)
		}
	}
	// Main line first, then by id.
	for i := 1; i < len(out); i++ {
		current := out[i]
		j := i - 1
		for j >= 0 && branchLess(current, out[j]) {
			out[j+1] = out[j]
			j--
		}
		out[j+1] = current
	}
	return out
}

func branchLess(a, b domain.PromptBranch) bool {
	aMain := a.OriginID == nil
	bMain := b.OriginID == nil
	if aMain != bMain {
		return aMain
	}
	return a.ID < b.ID
}

func derefInt(value *int64) int64 {
	if value == nil {
		return 0
	}
	return *value
}

// SetActivePrompt records which prompt the active pane shows so a detached
// version tree can follow it.
func (s *Service) SetActivePrompt(req PromptIDRequest) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if req.PromptID == "" {
		s.activePromptID = nil
		return
	}
	id, err := parseID(req.PromptID)
	if err != nil {
		return
	}
	s.activePromptID = &id
}

func (s *Service) ActivePrompt() (*string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return stringIDPtr(s.activePromptID), nil
}

func (s *Service) Compare(req CompareRequest) domain.CompareResult {
	return domain.TextDiff.Compare(req.Old, req.New)
}

// MARK: - Maintenance

// ImportDatabase replaces the current database after validating the snapshot
// and keeping a backup next to the current file. The caller must confirm with
// the user first; the UI warns that this is a replacement, not a table merge.
func (s *Service) ImportDatabase(path string) (Bootstrap, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if path == "" {
		directory, err := s.pickFileLocked("选择要导入的 prompts.sqlite")
		if err != nil {
			return Bootstrap{}, err
		}
		path = directory
	}
	if path == "" {
		return s.bootstrapLocked()
	}
	if samePath(path, s.store.Path()) {
		return s.bootstrapLocked()
	}
	version, err := store.SchemaVersion(path)
	if err != nil {
		return Bootstrap{}, err
	}
	if version < 11 {
		return Bootstrap{}, domain.InvalidInput("这个数据库由更旧的版本创建，请先用 macOS 版打开并升级后再导入")
	}
	if version > 14 {
		return Bootstrap{}, domain.InvalidInput("这个数据库来自更新的客户端，请先升级 PromptShelf")
	}

	currentPath := s.store.Path()
	backupPath := filepath.Join(filepath.Dir(currentPath),
		fmt.Sprintf("prompts.before-import-%d.sqlite", time.Now().Unix()))
	if err := s.store.Snapshot(backupPath); err != nil {
		return Bootstrap{}, err
	}
	temporary := filepath.Join(filepath.Dir(currentPath), ".import-"+domain.NewUUID()+".sqlite")
	source, err := store.Open(path)
	if err != nil {
		return Bootstrap{}, err
	}
	if err := source.Backup(temporary); err != nil {
		_ = source.Close()
		return Bootstrap{}, err
	}
	_ = source.Close()

	_ = s.store.Close()
	previous := currentPath + ".import-old-" + domain.NewUUID()
	if err := os.Rename(currentPath, previous); err != nil {
		if recovered, reopenErr := store.OpenStore(currentPath, true); reopenErr == nil {
			s.store = recovered
		}
		return Bootstrap{}, err
	}
	if err := os.Rename(temporary, currentPath); err != nil {
		_ = os.Rename(previous, currentPath)
		if recovered, reopenErr := store.OpenStore(currentPath, true); reopenErr == nil {
			s.store = recovered
		}
		return Bootstrap{}, err
	}
	_ = os.Remove(previous)
	for _, suffix := range []string{"-wal", "-shm"} {
		_ = os.Remove(currentPath + suffix)
	}
	opened, err := store.OpenStore(currentPath, true)
	if err != nil {
		return Bootstrap{}, err
	}
	s.store = opened
	s.emit("library:changed", nil)
	return s.bootstrapLocked()
}

func (s *Service) pickFileLocked(title string) (string, error) {
	if picker, ok := s.host.(FileHost); ok {
		return picker.PickFile(title, "SQLite 数据库 (*.sqlite;*.db)", "*.sqlite;*.db")
	}
	return "", domain.InvalidInput("当前环境不支持选择文件")
}

// FileHost is an optional host capability used by the import path.
type FileHost interface {
	PickFile(title, filterName, filterPattern string) (string, error)
}

// PanelHost is an optional host capability for detached function windows.
// The panel's embedded/detached state stays in the frontend; the host only
// owns the native window.
type PanelHost interface {
	OpenPanel(page string, width, height int) error
	HidePanel(page string)
}

func (s *Service) OpenPanel(page string) error {
	host, ok := s.host.(PanelHost)
	if !ok {
		return domain.InvalidInput("当前环境不支持独立窗口")
	}
	switch page {
	case "versionTree", "workbench", "quickBall", "sync":
	default:
		return domain.InvalidInput("未知的功能页")
	}
	return host.OpenPanel(page, 380, 760)
}

func (s *Service) HidePanel(page string) {
	if host, ok := s.host.(PanelHost); ok {
		host.HidePanel(page)
	}
}

// SetHotkeyError lets main report a shortcut conflict that was discovered
// after the service finished starting.
func (s *Service) SetHotkeyError(message string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.hotkeyError = message
}

func (s *Service) SetWindowsHotkey(accelerator string) (Preferences, error) {
	if strings.TrimSpace(accelerator) == "" {
		return s.prefs, domain.InvalidInput("快捷键不能为空")
	}
	incoming := s.prefs
	incoming.WindowsHotkey = accelerator
	return s.UpdatePreferences(incoming)
}
