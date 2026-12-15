package app

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"promptshelf/internal/domain"
	"promptshelf/internal/store"
)

type fakeHost struct {
	clipboard   string
	pickDir     string
	pickFile    string
	hotkey      string
	hotkeyError error
	shown       int
	hidden      int
	events      []string
}

func (h *fakeHost) ClipboardSetText(text string) error {
	h.clipboard = text
	return nil
}

func (h *fakeHost) PickDirectory(string) (string, error) { return h.pickDir, nil }

func (h *fakeHost) PickFile(string, string, string) (string, error) { return h.pickFile, nil }

func (h *fakeHost) RegisterHotkey(accelerator string, _ func()) error {
	if h.hotkeyError != nil {
		return h.hotkeyError
	}
	h.hotkey = accelerator
	return nil
}

func (h *fakeHost) ShowQuickBall() { h.shown++ }

func (h *fakeHost) HideQuickBall() { h.hidden++ }

func (h *fakeHost) QuitApp() { h.events = append(h.events, "quit") }

func (h *fakeHost) Emit(event string, _ any) { h.events = append(h.events, event) }

func newTestService(t *testing.T, host *fakeHost) *Service {
	t.Helper()
	t.Setenv("LOCALAPPDATA", t.TempDir())
	service, err := NewService(host)
	if err != nil {
		t.Fatalf("new service: %v", err)
	}
	t.Cleanup(service.Close)
	return service
}

func TestBusySyncScanLeavesAppResponsive(t *testing.T) {
	service := newTestService(t, &fakeHost{})
	service.syncScanMu.Lock()
	defer service.syncScanMu.Unlock()
	done := make(chan error, 1)
	go func() {
		_, err := service.SyncScan()
		done <- err
	}()
	select {
	case err := <-done:
		if err == nil {
			t.Fatal("busy scan must report that it is still running")
		}
	case <-time.After(time.Second):
		t.Fatal("busy scan blocked the caller")
	}
	result, err := service.SyncStatus()
	if err != nil {
		t.Fatalf("status blocked by a scan: %v", err)
	}
	if result.Device == "" {
		t.Fatal("sync status must identify this device so the UI can select a remote snapshot")
	}
}

func TestPollExternalChanges(t *testing.T) {
	service := newTestService(t, &fakeHost{})
	other, err := store.OpenStore(service.store.Path(), false)
	if err != nil {
		t.Fatal(err)
	}
	defer other.Close()
	changed, err := service.PollExternalChanges()
	if err != nil || changed {
		t.Fatalf("initial poll: changed=%v err=%v", changed, err)
	}
	id, err := other.CreateDraftPrompt(nil, "")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := other.SaveDraft(id, "跨进程刷新", "另一进程更新", "", nil); err != nil {
		t.Fatal(err)
	}
	changed, err = service.PollExternalChanges()
	if err != nil || !changed {
		t.Fatalf("external poll: changed=%v err=%v", changed, err)
	}
	library, err := service.GetLibrary()
	if err != nil {
		t.Fatal(err)
	}
	found := false
	for _, prompt := range library.Prompts {
		if prompt.ID == id && prompt.Body == "另一进程更新" {
			found = true
		}
	}
	if !found {
		t.Fatal("external draft change was not loaded")
	}
	changed, err = service.PollExternalChanges()
	if err != nil || changed {
		t.Fatalf("unchanged poll: changed=%v err=%v", changed, err)
	}
}

func TestQuitAppForwardsToHost(t *testing.T) {
	host := &fakeHost{}
	service := newTestService(t, host)
	service.QuitApp()
	if len(host.events) == 0 || host.events[len(host.events)-1] != "quit" {
		t.Fatalf("quit was not forwarded: %v", host.events)
	}
}

func TestBootstrapSeedsAndDefaults(t *testing.T) {
	host := &fakeHost{}
	service := newTestService(t, host)
	bootstrap, err := service.Bootstrap()
	if err != nil {
		t.Fatal(err)
	}
	if len(bootstrap.Library.Prompts) != 2 {
		t.Fatalf("seed prompts = %d", len(bootstrap.Library.Prompts))
	}
	validLanguage := map[string]bool{"en": true, "zh-Hans": true, "ja": true, "ko": true}
	if !validLanguage[bootstrap.Preferences.Language] || bootstrap.Preferences.AccentHex != "#E8A23A" {
		t.Fatalf("preferences = %+v", bootstrap.Preferences)
	}
	if len(bootstrap.Workbench.Cards) != 2 {
		t.Fatalf("workbench cards = %d", len(bootstrap.Workbench.Cards))
	}
	if bootstrap.QuickBall.AssignedCount() != 2 {
		t.Fatalf("quick ball slots = %d", bootstrap.QuickBall.AssignedCount())
	}
	if host.hotkey != "Ctrl+Alt+Q" {
		t.Fatalf("hotkey = %q", host.hotkey)
	}
	if !strings.HasSuffix(bootstrap.DatabasePath, "prompts.sqlite") {
		t.Fatalf("database path = %s", bootstrap.DatabasePath)
	}
	if bootstrap.StorageWarning != "" {
		t.Fatalf("unexpected storage warning: %s", bootstrap.StorageWarning)
	}
}

func TestPreferences(t *testing.T) {
	host := &fakeHost{}
	service := newTestService(t, host)
	prefs, err := service.UpdatePreferences(Preferences{
		Language: "en", Theme: "dark", AccentHex: "e8a23a",
		PlaceholderPalette: []string{"#111111", "invalid", "#222222"},
		Layout:             LayoutPreferences{SidebarWidth: 10, HistoryWidth: 400, WorkbenchPanelWidth: 320, TagPanelHeight: 150},
	})
	if err != nil {
		t.Fatal(err)
	}
	if prefs.Language != "en" || prefs.Theme != "dark" || prefs.AccentHex != "#E8A23A" {
		t.Fatalf("prefs = %+v", prefs)
	}
	if len(prefs.PlaceholderPalette) != 2 || prefs.PlaceholderPalette[0] != "#111111" {
		t.Fatalf("palette = %v", prefs.PlaceholderPalette)
	}
	if prefs.Layout.SidebarWidth != 160 {
		t.Fatalf("sidebar width = %v", prefs.Layout.SidebarWidth)
	}
	if prefs.WindowsHotkey != "Ctrl+Alt+Q" {
		t.Fatalf("hotkey changed unexpectedly")
	}

	reloaded, err := NewService(host)
	if err != nil {
		t.Fatal(err)
	}
	defer reloaded.Close()
	loaded, _ := reloaded.GetPreferences()
	if loaded.Language != "en" || loaded.Theme != "dark" {
		t.Fatalf("preferences not persisted: %+v", loaded)
	}
}

func TestHotkeyConflictKeepsOldSettings(t *testing.T) {
	host := &fakeHost{}
	service := newTestService(t, host)
	host.hotkeyError = errors.New("hotkey already taken")
	before, _ := service.GetPreferences()
	incoming := before
	incoming.WindowsHotkey = "Ctrl+Shift+P"
	if _, err := service.UpdatePreferences(incoming); err == nil {
		t.Fatalf("conflict must fail")
	}
	after, _ := service.GetPreferences()
	if after.WindowsHotkey != before.WindowsHotkey {
		t.Fatalf("hotkey changed despite conflict")
	}
}

func TestLibraryWorkflow(t *testing.T) {
	host := &fakeHost{}
	service := newTestService(t, host)
	_, _ = service.Bootstrap()

	library, err := service.CreateFolder(CreateFolderRequest{Name: "项目"})
	if err != nil {
		t.Fatal(err)
	}
	folderID := ""
	for _, folder := range library.Folders {
		if folder.Name == "项目" {
			folderID = stringID(folder.ID)
		}
	}
	if folderID == "" {
		t.Fatalf("folder missing")
	}
	created, err := service.CreatePrompt(CreatePromptRequest{FolderID: &folderID, DefaultTitle: "新提示词"})
	if err != nil {
		t.Fatal(err)
	}
	promptID := created.PromptID
	saved, err := service.SaveDraft(SaveDraftRequest{
		PromptID: promptID, Title: "标题", Body: "访问【网址】", Tags: " 科研, ,写作 ", Styles: nil,
	})
	if err != nil {
		t.Fatal(err)
	}
	if saved.PendingID != nil {
		t.Fatalf("unexpected pending node")
	}

	commit, err := service.Commit(CommitRequest{
		PromptID: promptID, Title: "标题", Body: "访问【网址】", Tags: "科研, 写作",
		VersionName: "v1", Summary: "初稿", Details: "细节",
	})
	if err != nil {
		t.Fatal(err)
	}
	if len(commit.Graph.Revisions) != 1 || commit.Graph.Revisions[0].Body != "访问【网址】" {
		t.Fatalf("commit graph = %+v", commit.Graph.Revisions)
	}
	if commit.Graph.Revisions[0].Summary != "初稿" {
		t.Fatalf("summary")
	}

	graph, err := service.LoadGraph(PromptIDRequest{PromptID: promptID})
	if err != nil {
		t.Fatal(err)
	}
	mainID := ""
	for _, branch := range graph.Branches {
		if branch.OriginID == nil {
			mainID = stringID(branch.ID)
		}
	}
	branch, err := service.NewBranch(NewBranchRequest{
		PromptID: promptID, RevisionID: stringID(graph.Revisions[0].ID), Name: "支线",
	})
	if err != nil {
		t.Fatal(err)
	}
	if branch.BranchID == "" {
		t.Fatalf("branch id")
	}
	var pending *domain.Revision
	for i := range branch.Graph.Revisions {
		if branch.Graph.Revisions[i].Pending {
			pending = &branch.Graph.Revisions[i]
		}
	}
	if pending == nil {
		t.Fatalf("ghost node missing")
	}
	discarded, err := service.DiscardPending(RevisionRequest{
		PromptID: promptID, RevisionID: stringID(pending.ID),
	})
	if err != nil {
		t.Fatal(err)
	}
	if discarded.RevisionID != commit.RevisionID {
		t.Fatalf("discard did not return to source tip")
	}

	// Fold eligibility is computed in Go, not duplicated in TypeScript.
	graph, _ = service.LoadGraph(PromptIDRequest{PromptID: promptID})
	if len(graph.Revisions) < 1 {
		t.Fatalf("graph lost revisions")
	}
	reason, err := service.FoldEligibility(FoldRequest{PromptID: promptID, IDs: []string{}})
	if err != nil || reason == "" {
		t.Fatalf("fold eligibility = %q %v", reason, err)
	}

	// Copying a prompt strips placeholder brackets but keeps the content.
	copied, err := service.CopyPrompt(IDRequest{ID: promptID})
	if err != nil {
		t.Fatal(err)
	}
	if copied != "访问网址" || host.clipboard != "访问网址" {
		t.Fatalf("copy prompt = %q, clipboard = %q", copied, host.clipboard)
	}
	_ = mainID
}

func TestQuickBall(t *testing.T) {
	host := &fakeHost{}
	service := newTestService(t, host)
	bootstrap, _ := service.Bootstrap()
	weekly := ""
	for _, prompt := range bootstrap.Library.Prompts {
		if prompt.Title == "周报生成" {
			weekly = stringID(prompt.ID)
		}
	}
	if weekly == "" {
		t.Fatalf("weekly prompt missing")
	}
	settings, err := service.SaveQuickBall(SaveQuickBallRequest{
		Enabled: true, Slots: []*string{&weekly, nil},
	})
	if err != nil {
		t.Fatal(err)
	}
	if settings.PromptIDAt(0) == nil || *settings.PromptIDAt(0) != 1 {
		t.Fatalf("slot 0 = %v", settings.PromptIDAt(0))
	}
	// The macOS hotkey fields must survive a Windows slot edit.
	if settings.Hotkey.Key != "Q" || settings.Hotkey.KeyCode != 12 {
		t.Fatalf("macOS hotkey fields were rewritten: %+v", settings.Hotkey)
	}
	items, err := service.QuickBallItems()
	if err != nil {
		t.Fatal(err)
	}
	if len(items.Items) != 1 || items.Items[0].DisplayNumber != 1 {
		t.Fatalf("items = %+v", items.Items)
	}
	copied, err := service.CopyQuickBallSlot(QuickBallSlotRequest{Slot: 0})
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(copied, "【姓名（c2）】") || !strings.Contains(copied, "周报") {
		t.Fatalf("quick ball copy = %q", copied)
	}
	service.store.Prompts[0].Body = ""
	copied, err = service.CopyQuickBallSlot(QuickBallSlotRequest{Slot: 0})
	if err != nil || copied != service.store.Prompts[0].Title {
		t.Fatalf("empty-body quick ball copy = %q, %v", copied, err)
	}
	if _, err := service.CopyQuickBallSlot(QuickBallSlotRequest{Slot: 9}); err == nil {
		t.Fatalf("empty slot copied")
	}
	service.ShowQuickBall()
	if host.shown != 1 {
		t.Fatalf("quick ball not shown")
	}
	service.HideQuickBall()
	if host.hidden != 1 {
		t.Fatalf("quick ball not hidden")
	}
}

func TestStorageSwitchAndExport(t *testing.T) {
	host := &fakeHost{}
	service := newTestService(t, host)
	bootstrap, _ := service.Bootstrap()

	target := filepath.Join(t.TempDir(), "custom")
	host.pickDir = target
	switched, err := service.ChooseStorageFolder()
	if err != nil {
		t.Fatal(err)
	}
	if !strings.HasPrefix(switched.DatabasePath, target) {
		t.Fatalf("database did not move: %s", switched.DatabasePath)
	}
	if len(switched.Library.Prompts) != len(bootstrap.Library.Prompts) {
		t.Fatalf("prompts lost while moving storage")
	}
	if switched.Preferences.StorageFolder != target {
		t.Fatalf("storage preference = %q", switched.Preferences.StorageFolder)
	}
	// Data written after the move lives in the new database.
	created, err := service.CreatePrompt(CreatePromptRequest{DefaultTitle: "移动后"})
	if err != nil {
		t.Fatal(err)
	}
	if created.PromptID == "" {
		t.Fatalf("create after move")
	}

	exported, err := service.ExportMarkdown()
	if err != nil {
		t.Fatal(err)
	}
	if exported.PromptCount != len(switched.Library.Prompts)+1 {
		t.Fatalf("export count = %d", exported.PromptCount)
	}
	for _, file := range exported.Files {
		if _, err := os.Stat(file); err != nil {
			t.Fatalf("exported file missing: %s", file)
		}
	}

	reset, err := service.ResetStorageFolder()
	if err != nil {
		t.Fatal(err)
	}
	if reset.Preferences.StorageFolder != "" {
		t.Fatalf("reset kept custom folder")
	}
	if !strings.HasPrefix(reset.DatabasePath, AppDataDir()) {
		t.Fatalf("reset database = %s", reset.DatabasePath)
	}
}

func TestTextUtilities(t *testing.T) {
	service := newTestService(t, &fakeHost{})
	analysis := service.AnalyzeText(TextRequest{Text: "访问【网页网址（c1）】和😀"})
	if len(analysis.Tokens) != 1 || analysis.Tokens[0].ColorIndex == nil || *analysis.Tokens[0].ColorIndex != 1 {
		t.Fatalf("tokens = %+v", analysis.Tokens)
	}
	if analysis.PlainText != "访问网页网址和😀" {
		t.Fatalf("plain = %q", analysis.PlainText)
	}
	if analysis.UTF16Length != 15 {
		t.Fatalf("utf16 length = %d", analysis.UTF16Length)
	}
	result := service.Compare(CompareRequest{Old: "第一行\n第二行", New: "第一行\n改过的第二行"})
	if len(result.Rows) == 0 || !result.Complete {
		t.Fatalf("compare rows = %+v", result)
	}
}

func TestSettingsPersistAcrossRestart(t *testing.T) {
	host := &fakeHost{}
	t.Setenv("LOCALAPPDATA", t.TempDir())
	service, err := NewService(host)
	if err != nil {
		t.Fatal(err)
	}
	board := domain.NewWorkbenchState()
	board.Add("")
	if _, err := service.SaveWorkbench(board); err != nil {
		t.Fatal(err)
	}
	service.Close()

	reopened, err := NewService(host)
	if err != nil {
		t.Fatalf("reopen: %v", err)
	}
	defer reopened.Close()
	loaded, err := reopened.GetWorkbench()
	if err != nil {
		t.Fatal(err)
	}
	if len(loaded.Cards) != 1 {
		t.Fatalf("workbench not persisted: %+v", loaded)
	}
}

func TestImportDatabaseReplacesAndValidates(t *testing.T) {
	host := &fakeHost{}
	service := newTestService(t, host)

	// Build a separate v11 database with one prompt.
	sourcePath := filepath.Join(t.TempDir(), "source.sqlite")
	source, err := store.OpenStore(sourcePath, false)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := source.CreateDraftPrompt(nil, "导入来源"); err != nil {
		t.Fatal(err)
	}
	source.Close()

	bootstrap, err := service.ImportDatabase(sourcePath)
	if err != nil {
		t.Fatalf("import: %v", err)
	}
	if len(bootstrap.Library.Prompts) != 1 || bootstrap.Library.Prompts[0].Title != "导入来源" {
		t.Fatalf("imported library = %+v", bootstrap.Library.Prompts)
	}
	// A backup of the pre-import database must exist next to the current one.
	entries, _ := os.ReadDir(filepath.Dir(bootstrap.DatabasePath))
	foundBackup := false
	for _, entry := range entries {
		if strings.HasPrefix(entry.Name(), "prompts.before-import-") {
			foundBackup = true
		}
	}
	if !foundBackup {
		t.Fatalf("pre-import backup missing in %s", filepath.Dir(bootstrap.DatabasePath))
	}

	// A newer schema must be refused instead of being treated as empty.
	newerPath := filepath.Join(t.TempDir(), "newer.sqlite")
	newer, err := store.OpenStore(newerPath, false)
	if err != nil {
		t.Fatal(err)
	}
	if err := newer.Database().Exec("PRAGMA user_version = 17"); err != nil {
		t.Fatal(err)
	}
	newer.Close()
	if _, err := service.ImportDatabase(newerPath); err == nil {
		t.Fatalf("schema 17 was accepted")
	}
}
