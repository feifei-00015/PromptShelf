package main

import (
	"embed"
	"errors"
	"log"
	"math"
	"sync"
	"time"

	"github.com/wailsapp/wails/v3/pkg/application"
	"github.com/wailsapp/wails/v3/pkg/events"

	promptshelf "promptshelf/internal/app"
	"promptshelf/internal/platform"
)

//go:embed all:frontend/dist
var assets embed.FS

const (
	quickBallSize = 760
	defaultPanelW = 380
	defaultPanelH = 760
)

// wailsHost implements promptshelf.Host with Wails primitives.
type wailsHost struct {
	app     *application.App
	service *promptshelf.Service

	quickBall  *application.WebviewWindow
	mainWindow *application.WebviewWindow

	focusMu            sync.Mutex
	previousForeground uintptr

	mu             sync.Mutex
	hotkey         string
	hotkeyCallback func()
	panels         map[string]*application.WebviewWindow

	// quitting is set once the frontend has flushed drafts and asked to quit.
	// closeRequested stops a second click on the window X from emitting the
	// flush event twice while the first flush is still running.
	quitting       bool
	closeRequested bool
}

func newHost() *wailsHost {
	return &wailsHost{panels: map[string]*application.WebviewWindow{}}
}

func (h *wailsHost) ClipboardSetText(text string) error {
	if !h.app.Clipboard.SetText(text) {
		return errors.New("无法写入剪贴板")
	}
	return nil
}

func (h *wailsHost) PickDirectory(title string) (string, error) {
	return h.app.Dialog.OpenFile().
		SetTitle(title).
		CanChooseDirectories(true).
		CanChooseFiles(false).
		PromptForSingleSelection()
}

func (h *wailsHost) PickFile(title, filterName, filterPattern string) (string, error) {
	dialog := h.app.Dialog.OpenFile().
		SetTitle(title).
		CanChooseDirectories(false).
		CanChooseFiles(true)
	if filterName != "" && filterPattern != "" {
		dialog = dialog.AddFilter(filterName, filterPattern)
	}
	return dialog.PromptForSingleSelection()
}

// RegisterHotkey replaces the previously registered accelerator. Wails reports
// an error when Windows already assigned the combination to another app; the
// service turns that into a visible message and keeps the old shortcut.
func (h *wailsHost) RegisterHotkey(accelerator string, callback func()) error {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.app == nil {
		h.hotkey = accelerator
		h.hotkeyCallback = callback
		return nil
	}
	previous := h.hotkey
	previousCallback := h.hotkeyCallback
	if previous != "" && h.app.GlobalShortcut.IsRegistered(previous) {
		_ = h.app.GlobalShortcut.Unregister(previous)
	}
	if err := h.app.GlobalShortcut.Register(accelerator, callback); err != nil {
		// Restore the working shortcut instead of leaving the user with none.
		if previous != "" && previousCallback != nil {
			_ = h.app.GlobalShortcut.Register(previous, previousCallback)
		}
		return err
	}
	h.hotkey = accelerator
	h.hotkeyCallback = callback
	return nil
}

func (h *wailsHost) applyStoredHotkey() error {
	h.mu.Lock()
	accelerator := h.hotkey
	callback := h.hotkeyCallback
	h.mu.Unlock()
	if accelerator == "" || callback == nil || h.app == nil {
		return nil
	}
	return h.RegisterHotkey(accelerator, callback)
}

func (h *wailsHost) ShowQuickBall() {
	if h.quickBall == nil {
		return
	}
	// macOS toggles the ball with the same shortcut; pressing it while the
	// ball is open hides it instead of re-centering the window.
	if h.quickBall.IsVisible() {
		h.HideQuickBall()
		return
	}
	items, err := h.service.QuickBallItems()
	if err != nil {
		return
	}
	if len(items.Items) == 0 {
		h.mainWindow.Show()
		h.mainWindow.Focus()
		h.app.Event.Emit("quickball:open-settings", nil)
		return
	}
	h.focusMu.Lock()
	h.previousForeground = platform.ForegroundWindow()
	h.focusMu.Unlock()
	radius := 170.0
	if len(items.Items) > 2 {
		radius = math.Max(radius, 67/math.Sin(math.Pi/float64(len(items.Items))))
	}
	side := max(360, int(math.Ceil((radius+112)*2+40)))
	width, height := side, side
	x, y := platform.CursorPosition()

	// Wails window coordinates are DIPs; the cursor is in physical pixels.
	scale := 1.0
	var workArea *application.Rect
	for _, screen := range h.app.Screen.GetAll() {
		physical := screen.PhysicalBounds
		if x >= physical.X && x <= physical.X+physical.Width &&
			y >= physical.Y && y <= physical.Y+physical.Height {
			if screen.ScaleFactor > 0 {
				scale = float64(screen.ScaleFactor)
			}
			area := screen.WorkArea
			workArea = &area
			break
		}
	}
	if workArea == nil {
		if primary := h.app.Screen.GetPrimary(); primary != nil {
			area := primary.WorkArea
			workArea = &area
			if primary.ScaleFactor > 0 {
				scale = float64(primary.ScaleFactor)
			}
		}
	}
	if workArea != nil {
		// Keep the ring within the work area; the frontend scales its stage.
		limit := workArea.Width
		if workArea.Height < limit {
			limit = workArea.Height
		}
		limit -= 24
		if limit < 400 {
			limit = 400
		}
		if width > limit || height > limit {
			width, height = limit, limit
		}
	}
	h.quickBall.SetSize(width, height)
	left := int(float64(x)/scale) - width/2
	top := int(float64(y)/scale) - height/2
	if workArea != nil {
		if left < workArea.X {
			left = workArea.X
		}
		if top < workArea.Y {
			top = workArea.Y
		}
		if left+width > workArea.X+workArea.Width {
			left = workArea.X + workArea.Width - width
		}
		if top+height > workArea.Y+workArea.Height {
			top = workArea.Y + workArea.Height - height
		}
	}
	h.quickBall.SetPosition(left, top)
	h.quickBall.Show()
	h.quickBall.Focus()
	h.app.Event.Emit("quickball:opened", nil)
}

func (h *wailsHost) HideQuickBall() {
	if h.quickBall != nil {
		h.quickBall.Hide()
	}
	h.focusMu.Lock()
	previous := h.previousForeground
	h.previousForeground = 0
	h.focusMu.Unlock()
	platform.RestoreForeground(previous)
}

func (h *wailsHost) Emit(name string, payload any) {
	if h.app != nil {
		h.app.Event.Emit(name, payload)
	}
}

// QuitApp is called by the frontend once every draft has been flushed.
func (h *wailsHost) QuitApp() {
	h.mu.Lock()
	if h.quitting {
		h.mu.Unlock()
		return
	}
	h.quitting = true
	h.mu.Unlock()
	if h.app != nil {
		h.app.Quit()
	}
}

// requestQuit asks the frontend to flush drafts first. It returns true only
// when shutdown may proceed immediately.
func (h *wailsHost) requestQuit() bool {
	h.mu.Lock()
	if h.quitting {
		h.mu.Unlock()
		return true
	}
	if h.closeRequested {
		h.mu.Unlock()
		return false
	}
	h.closeRequested = true
	h.mu.Unlock()

	h.Emit("app:before-quit", nil)
	// Never trap the user behind a broken WebView.
	time.AfterFunc(4*time.Second, h.QuitApp)
	return false
}

func (h *wailsHost) OpenPanel(page string, width, height int) error {
	h.mu.Lock()
	if existing := h.panels[page]; existing != nil {
		h.mu.Unlock()
		existing.Show()
		existing.Focus()
		return nil
	}
	h.mu.Unlock()
	if h.app == nil {
		return errors.New("应用尚未启动")
	}
	title := map[string]string{
		"versionTree": "PromptShelf 版本树",
		"workbench":   "PromptShelf 工作台",
		"quickBall":   "PromptShelf 快捷球设置",
	}[page]
	if title == "" {
		title = "PromptShelf"
	}
	if width <= 0 {
		width = defaultPanelW
	}
	if height <= 0 {
		height = defaultPanelH
	}
	window := h.app.Window.NewWithOptions(application.WebviewWindowOptions{
		Name:      "panel-" + page,
		Title:     title,
		Width:     width,
		Height:    height,
		MinWidth:  320,
		MinHeight: 420,
		URL:       "/?window=" + page,
	})
	h.mu.Lock()
	h.panels[page] = window
	h.mu.Unlock()
	window.OnWindowEvent(events.Common.WindowClosing, func(*application.WindowEvent) {
		h.mu.Lock()
		delete(h.panels, page)
		h.mu.Unlock()
		h.app.Event.Emit("panel:closed", page)
	})
	window.Show()
	window.Focus()
	return nil
}

func (h *wailsHost) HidePanel(page string) {
	h.mu.Lock()
	window := h.panels[page]
	h.mu.Unlock()
	if window != nil {
		window.Hide()
	}
}

func main() {
	host := newHost()
	service, err := promptshelf.NewService(host)
	if err != nil {
		log.Fatal(err)
	}
	host.service = service

	app := application.New(application.Options{
		Name:        "PromptShelf",
		Description: "本地提示词管理器",
		Services: []application.Service{
			application.NewService(service),
		},
		Assets: application.AssetOptions{
			Handler: application.AssetFileServerFS(assets),
		},
		Windows: application.WindowsOptions{
			// The quick ball lives in a hidden window, so closing the main
			// window must not be interpreted as "last window closed".
			DisableQuitOnLastWindowClosed: true,
		},
		Mac: application.MacOptions{
			ApplicationShouldTerminateAfterLastWindowClosed: false,
		},
		ShouldQuit: func() bool {
			return host.requestQuit()
		},
		OnShutdown: func() {
			service.Close()
		},
	})
	host.app = app

	mainWindow := app.Window.NewWithOptions(application.WebviewWindowOptions{
		Name:             "main",
		Title:            "PromptShelf",
		Width:            1180,
		Height:           760,
		MinWidth:         860,
		MinHeight:        560,
		BackgroundColour: application.NewRGB(24, 26, 31),
		URL:              "/",
	})
	host.mainWindow = mainWindow
	mainWindow.OnWindowEvent(events.Common.WindowClosing, func(event *application.WindowEvent) {
		// Let the frontend save the active draft and metadata before the
		// SQLite connection closes. Without this, closing the window within
		// the autosave interval would silently lose the last edit.
		if host.requestQuit() {
			return
		}
		event.Cancel()
	})

	// The quick ball window is frameless, transparent and hidden until the
	// global shortcut asks for it. Keeping it alive avoids a visible window
	// when the feature is idle.
	host.quickBall = app.Window.NewWithOptions(application.WebviewWindowOptions{
		Name:             "quickball",
		Title:            "PromptShelf 快捷球",
		Width:            quickBallSize,
		Height:           quickBallSize,
		Frameless:        true,
		AlwaysOnTop:      true,
		Hidden:           true,
		BackgroundType:   application.BackgroundTypeTransparent,
		BackgroundColour: application.NewRGBA(0, 0, 0, 0),
		URL:              "/?window=quickball",
		Windows: application.WindowsWindow{
			HiddenOnTaskbar:                   true,
			DisableFramelessWindowDecorations: true,
		},
	})

	if err := host.applyStoredHotkey(); err != nil {
		service.SetHotkeyError(err.Error())
		log.Printf("global shortcut unavailable: %v", err)
	}

	if err := app.Run(); err != nil {
		log.Fatal(err)
	}
}
