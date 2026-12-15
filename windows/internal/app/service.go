package app

import (
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"sync"
	"time"

	"promptshelf/internal/domain"
	"promptshelf/internal/platform"
	"promptshelf/internal/store"
)

// Version is shown in the settings page and the installer.
const Version = "1.0.11"

// Host is the small platform surface the service needs. main_wails implements
// it with Wails; tests use a fake so the whole service runs headless.
type Host interface {
	ClipboardSetText(text string) error
	PickDirectory(title string) (string, error)
	RegisterHotkey(accelerator string, callback func()) error
	ShowQuickBall()
	HideQuickBall()
	QuitApp()
	Emit(event string, payload any)
}

type Service struct {
	mu         sync.Mutex
	syncScanMu sync.Mutex
	host       Host

	store *store.Store
	prefs Preferences

	storageWarning string
	hotkeyError    string
	activePromptID *int64
}

// NewService opens the database and registers the hotkey. A broken custom
// storage folder falls back to the default directory with a warning instead of
// trapping the user on an error screen with no way back to settings.
func NewService(host Host) (*Service, error) {
	service := &Service{host: host, prefs: loadPreferences()}
	if err := service.openStorage(); err != nil {
		return nil, err
	}
	if host != nil {
		if err := host.RegisterHotkey(service.prefs.WindowsHotkey, service.ShowQuickBall); err != nil {
			service.hotkeyError = err.Error()
		}
	}
	return service, nil
}

// ClientLog writes a frontend diagnostic to client.log. WebView2 console
// output is not visible in the packaged app, so uncaught errors and layout
// checks are forwarded here to make field reports actionable.
func (s *Service) ClientLog(message string) {
	dir := AppDataDir()
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return
	}
	file, err := os.OpenFile(filepath.Join(dir, "client.log"), os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o644)
	if err != nil {
		return
	}
	defer file.Close()
	_, _ = fmt.Fprintf(file, "%s %s\n", time.Now().Format("2006-01-02 15:04:05.000"), message)
}

// Close is called on application shutdown.
func (s *Service) Close() {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.store != nil {
		_ = s.store.Close()
		s.store = nil
	}
}

func (s *Service) openStorage() error {
	targetDirectory := defaultStorageDirectory()
	if s.prefs.StorageFolder != "" {
		info, err := os.Stat(s.prefs.StorageFolder)
		databasePath := filepath.Join(s.prefs.StorageFolder, "prompts.sqlite")
		if err != nil || !info.IsDir() {
			s.storageWarning = fmt.Sprintf("存储文件夹不存在：%s，已改用默认位置", s.prefs.StorageFolder)
		} else if _, statErr := os.Stat(databasePath); statErr != nil {
			s.storageWarning = fmt.Sprintf("存储文件夹里没有 prompts.sqlite：%s，已改用默认位置", s.prefs.StorageFolder)
		} else {
			targetDirectory = s.prefs.StorageFolder
		}
	}
	target := filepath.Join(targetDirectory, "prompts.sqlite")

	// Finish a storage move confirmed in a previous run: copy the newest
	// content from the old location once more before opening the new one.
	if source := s.prefs.PendingStorageSource; source != "" {
		if _, err := os.Stat(source); err == nil {
			if err := syncDatabase(source, target); err != nil {
				s.storageWarning = fmt.Sprintf("启动时同步原位置数据失败：%v", err)
			}
		}
		s.prefs.PendingStorageSource = ""
		_ = savePreferences(s.prefs)
	}

	opened, err := store.OpenStore(target, true)
	if err != nil {
		return err
	}
	s.store = opened
	if err := savePreferences(s.prefs); err != nil {
		return err
	}
	return nil
}

// syncDatabase copies source (a consistent SQLite database) over target using
// the online backup API. The source is opened normally so a WAL left by a
// previous run is included.
func syncDatabase(source, target string) error {
	if samePath(source, target) {
		return nil
	}
	opened, err := store.OpenStore(source, false)
	if err != nil {
		return err
	}
	defer opened.Close()
	return opened.Snapshot(target)
}

func samePath(a, b string) bool {
	absoluteA, errA := filepath.Abs(a)
	absoluteB, errB := filepath.Abs(b)
	if errA != nil || errB != nil {
		return filepath.Clean(a) == filepath.Clean(b)
	}
	return strings.EqualFold(filepath.Clean(absoluteA), filepath.Clean(absoluteB))
}

func (s *Service) Bootstrap() (Bootstrap, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.store == nil {
		return Bootstrap{}, domain.InvalidInput("数据库未打开")
	}
	workbench, err := s.store.LoadWorkbench()
	if err != nil {
		workbench = domain.NewWorkbenchState()
	}
	quickBall, err := s.store.LoadQuickBall()
	if err != nil {
		quickBall = domain.NewQuickBallSettings()
	}
	return Bootstrap{
		Library:          s.libraryLocked(),
		Workbench:        workbench,
		QuickBall:        quickBall,
		Preferences:      s.prefs,
		DatabasePath:     s.store.Path(),
		StorageDirectory: filepath.Dir(s.store.Path()),
		Version:          Version,
		Platform:         runtime.GOOS,
		StorageWarning:   s.storageWarning,
		HotkeyError:      s.hotkeyError,
		ExportDirectory:  s.exportDirectory(),
		SelfTest:         os.Getenv("PROMPTSHELF_SELFTEST") == "1",
	}, nil
}

func (s *Service) exportDirectory() string {
	return filepath.Join(platform.DownloadsDirectory(), "PromptShelf")
}

func (s *Service) emit(event string, payload any) {
	if s.host != nil {
		s.host.Emit(event, payload)
	}
}

// GetLibrary is used by secondary windows after a state event.
func (s *Service) GetLibrary() (LibrarySnapshot, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.libraryLocked(), nil
}

// PollExternalChanges refreshes the library when the other app writes the shared database.
func (s *Service) PollExternalChanges() (bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.store.RefreshExternalChanges()
}

// GetWorkbench returns the current workbench; detached windows reload with it.
func (s *Service) GetWorkbench() (domain.WorkbenchState, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.store.LoadWorkbench()
}

// GetQuickBall returns the stored settings.
func (s *Service) GetQuickBall() (domain.QuickBallSettings, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.store.LoadQuickBall()
}

func (s *Service) GetPreferences() (Preferences, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.prefs, nil
}

// UpdatePreferences validates and persists local preferences. The storage
// folder is changed through ChooseStorageFolder, not here.
func (s *Service) UpdatePreferences(incoming Preferences) (Preferences, error) {
	s.mu.Lock()
	defer s.mu.Unlock()

	updated := s.prefs
	switch incoming.Language {
	case "en", "zh-Hans", "ja", "ko":
		updated.Language = incoming.Language
	}
	switch incoming.Theme {
	case "system", "light", "dark":
		updated.Theme = incoming.Theme
	}
	if hex := NormalizeHex(incoming.AccentHex); hex != "" {
		updated.AccentHex = hex
	}
	if incoming.PlaceholderPalette != nil {
		updated.PlaceholderPalette = normalizePalette(incoming.PlaceholderPalette)
	}
	if incoming.Layout.SidebarWidth > 0 {
		updated.Layout = clampLayout(incoming.Layout)
	}
	if incoming.PreferredWindowPages != nil {
		updated.PreferredWindowPages = filterPages(incoming.PreferredWindowPages)
	}

	hotkeyChanged := incoming.WindowsHotkey != "" && incoming.WindowsHotkey != s.prefs.WindowsHotkey
	if hotkeyChanged {
		if s.host != nil {
			if err := s.host.RegisterHotkey(incoming.WindowsHotkey, s.ShowQuickBall); err != nil {
				s.hotkeyError = err.Error()
				return s.prefs, domain.InvalidInput("快捷键注册失败：" + err.Error())
			}
		}
		updated.WindowsHotkey = incoming.WindowsHotkey
		s.hotkeyError = ""
	}

	s.prefs = updated
	if err := savePreferences(s.prefs); err != nil {
		return s.prefs, err
	}
	s.emit("preferences:changed", nil)
	return s.prefs, nil
}

func clampLayout(layout LayoutPreferences) LayoutPreferences {
	clamp := func(value, min, max float64) float64 {
		if value < min {
			return min
		}
		if value > max {
			return max
		}
		return value
	}
	layout.SidebarWidth = clamp(layout.SidebarWidth, 160, 420)
	layout.HistoryWidth = clamp(layout.HistoryWidth, 240, 900)
	layout.WorkbenchPanelWidth = clamp(layout.WorkbenchPanelWidth, 320, 900)
	layout.TagPanelHeight = clamp(layout.TagPanelHeight, 90, 600)
	return layout
}

func filterPages(values []string) []string {
	allowed := map[string]bool{"versionTree": true, "workbench": true, "quickBall": true}
	out := []string{}
	seen := map[string]bool{}
	for _, value := range values {
		if allowed[value] && !seen[value] {
			seen[value] = true
			out = append(out, value)
		}
	}
	sort.Strings(out)
	return out
}

// ChooseStorageFolder asks for a directory and moves the database there. The
// current database is copied with a consistent snapshot before switching.
func (s *Service) ChooseStorageFolder() (Bootstrap, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.host == nil {
		return Bootstrap{}, domain.InvalidInput("当前环境不支持选择文件夹")
	}
	directory, err := s.host.PickDirectory("选择提示词数据文件夹")
	if err != nil {
		return Bootstrap{}, err
	}
	if directory == "" {
		return s.bootstrapLocked()
	}
	if err := s.switchStorageLocked(directory); err != nil {
		return Bootstrap{}, err
	}
	_ = savePreferences(s.prefs)
	return s.bootstrapLocked()
}

func (s *Service) ResetStorageFolder() (Bootstrap, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := s.switchStorageLocked(defaultStorageDirectory()); err != nil {
		return Bootstrap{}, err
	}
	s.prefs.StorageFolder = ""
	_ = savePreferences(s.prefs)
	return s.bootstrapLocked()
}

func (s *Service) switchStorageLocked(directory string) error {
	if err := os.MkdirAll(directory, 0o755); err != nil {
		return err
	}
	target := filepath.Join(directory, "prompts.sqlite")
	if samePath(target, s.store.Path()) {
		s.prefs.StorageFolder = directory
		return nil
	}
	if err := s.store.Snapshot(target); err != nil {
		return err
	}
	previousPath := s.store.Path()
	_ = s.store.Close()
	opened, err := store.OpenStore(target, true)
	if err != nil {
		// Keep the app usable by reopening the previous database.
		if recovered, reopenErr := store.OpenStore(previousPath, true); reopenErr == nil {
			s.store = recovered
		}
		return fmt.Errorf("无法打开新位置的数据库：%w", err)
	}
	s.store = opened
	s.prefs.StorageFolder = directory
	s.prefs.PendingStorageSource = ""
	s.storageWarning = ""
	s.emit("library:changed", nil)
	return nil
}

func (s *Service) bootstrapLocked() (Bootstrap, error) {
	workbench, err := s.store.LoadWorkbench()
	if err != nil {
		workbench = domain.NewWorkbenchState()
	}
	quickBall, err := s.store.LoadQuickBall()
	if err != nil {
		quickBall = domain.NewQuickBallSettings()
	}
	return Bootstrap{
		Library:          s.libraryLocked(),
		Workbench:        workbench,
		QuickBall:        quickBall,
		Preferences:      s.prefs,
		DatabasePath:     s.store.Path(),
		StorageDirectory: filepath.Dir(s.store.Path()),
		Version:          Version,
		Platform:         runtime.GOOS,
		StorageWarning:   s.storageWarning,
		HotkeyError:      s.hotkeyError,
		ExportDirectory:  s.exportDirectory(),
		SelfTest:         os.Getenv("PROMPTSHELF_SELFTEST") == "1",
	}, nil
}

// RevealStorageFolder opens the folder that holds prompts.sqlite in File
// Explorer, matching the macOS settings page's "Show in Finder" action.
func (s *Service) RevealStorageFolder() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.store == nil {
		return domain.InvalidInput("数据库未打开")
	}
	return platform.RevealDirectory(filepath.Dir(s.store.Path()))
}

// RevealExportFolder opens Downloads\PromptShelf in File Explorer. The folder
// is created first so the action also works before the first export.
func (s *Service) RevealExportFolder() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	directory := s.exportDirectory()
	if err := os.MkdirAll(directory, 0o755); err != nil {
		return err
	}
	return platform.RevealDirectory(directory)
}

// ExportMarkdown writes every live prompt to Downloads\PromptShelf, mirroring
// the in-app folder hierarchy.
func (s *Service) ExportMarkdown() (ExportResult, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	directory := s.exportDirectory()
	result, err := domain.PromptExporter.Export(s.store.Folders, s.store.Prompts, directory)
	if err != nil {
		return ExportResult{}, err
	}
	return ExportResult{
		PromptCount: result.PromptCount,
		FolderCount: result.FolderCount,
		Files:       result.Files,
		Directory:   directory,
	}, nil
}

// InspectDatabase validates a candidate import file without migrating it.
func (s *Service) InspectDatabase(path string) (int, error) {
	return store.SchemaVersion(path)
}
