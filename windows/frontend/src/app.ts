import { Events } from '@wailsio/runtime';
import { api, errorMessage } from './api';
import {
  applyBootstrap, applyPreferences, notify, onChange, panelCollapsed, promptByID, saveLayout,
  setPanelCollapsed, state, flushAll, flushPane, activePane,
  paneHasChanges, paneMetadataChanged, saveDraft, copyPaneBody, createPromptNow,
  choosePrompt, revisionInPane, hydratePaneIfNeeded, isPaneEditing,
} from './state';
import { t } from './i18n';
import { h, icon, toast } from './ui';
import { renderExplorer } from './explorer';
import { renderEditors, selectRevision } from './editor';
import { observeTreeWidth, renderFunctionPanel } from './panels';
import { openSettings } from './settings';
import { openFolderDialog, openRenameFolderDialog } from './forms';
import { openCommitDialog } from './dialogs';
import type { FunctionPage, SyncStatus } from './types';

let lastSignature = '';
let lastSelection = '';
let selectionRequest = 0;
let syncKickTimer = 0;

function queueSyncAfterLocalChange(): void {
  window.clearTimeout(syncKickTimer);
  syncKickTimer = window.setTimeout(() => { void autoSyncTick(); }, 250);
}

export function mountApp(): void {
  const root = document.getElementById('app')!;
  const shell = h('div', { class: 'shell' });
  const explorerHost = h('div', { class: 'explorer-host' });
  const editorHost = h('div', { class: 'editor-host-shell' });
  const panelHost = h('div', { class: 'panel-host' });
  const sidebarHandle = h('div', { class: 'resize-handle', title: t('拖动调整宽度') });
  const panelHandle = h('div', { class: 'resize-handle panel-handle', title: t('拖动调整宽度') });
  shell.append(explorerHost, sidebarHandle, editorHost, panelHandle, panelHost);
  root.replaceChildren(shell);

  applySizes(shell);

  const render = () => {
    if (!state.ready) return;
    // Explorer
    const active = document.activeElement as HTMLInputElement | null;
    const searchFocused = active?.matches('.search-box input') ?? false;
    const searchCaret = searchFocused ? active?.selectionStart ?? 0 : 0;
    const explorerScroll = explorerHost.querySelector<HTMLElement>('.explorer-tree')?.scrollTop ?? 0;
    explorerHost.replaceChildren(renderExplorer({
      onCreatePrompt: (folderID) => { void createPromptNow(folderID); },
      onCreateFolder: (parentID) => openFolderDialog(parentID),
      onRenameFolder: (folder) => openRenameFolderDialog(folder),
      onSettings: () => openSettings(),
      onSearch: (value) => {
        state.explorer.search = value;
        notify();
      },
    }));
    const tree = explorerHost.querySelector<HTMLElement>('.explorer-tree');
    if (tree) tree.scrollTop = explorerScroll;
    if (searchFocused) {
      const input = explorerHost.querySelector<HTMLInputElement>('.search-box input');
      if (input) {
        input.focus();
        const caret = Math.min(searchCaret, input.value.length);
        input.setSelectionRange(caret, caret);
      }
    }

    // Editor: rebuild only when the structure changes, so typing keeps focus,
    // caret and IME composition.
    const previousPane = editorHost.querySelector('.pane-wrap.active');
    const signature = editorSignature();
    if (signature !== lastSignature || !editorHost.firstChild) {
      const scrolls = [...editorHost.querySelectorAll<HTMLElement>('.pane-wrap')].map((wrapper) => ({
        id: wrapper.dataset.paneId,
        content: wrapper.querySelector<HTMLElement>('.pane-content')?.scrollTop ?? 0,
        body: wrapper.querySelector<HTMLElement>('.pe-input')?.scrollTop ?? 0,
      }));
      const focused = document.activeElement as HTMLInputElement | HTMLTextAreaElement | null;
      const focusedPaneID = focused && editorHost.contains(focused)
        ? focused.closest<HTMLElement>('.pane-wrap')?.dataset.paneId : undefined;
      const focusedField = ['pe-input', 'title-input', 'summary-input', 'text-input']
        .find((name) => focused?.classList.contains(name));
      const selection = focusedField && focused ? [focused.selectionStart, focused.selectionEnd] : null;
      lastSignature = signature;
      editorHost.replaceChildren(renderEditors());
      for (const scroll of scrolls) {
        const index = state.panes.findIndex((pane) => pane.id === scroll.id);
        if (index < 0) continue;
        const wrapper = editorHost.querySelector<HTMLElement>(`.pane-wrap[data-pane-index="${index}"]`);
        const content = wrapper?.querySelector<HTMLElement>('.pane-content');
        const body = wrapper?.querySelector<HTMLElement>('.pe-input');
        if (content) content.scrollTop = scroll.content;
        if (body) body.scrollTop = scroll.body;
      }
      const index = state.panes.findIndex((pane) => pane.id === focusedPaneID);
      const next = index >= 0 && focusedField
        ? editorHost.querySelector<HTMLInputElement | HTMLTextAreaElement>(`.pane-wrap[data-pane-index="${index}"] .${focusedField}`)
        : null;
      if (next) {
        next.focus({ preventScroll: true });
        if (selection && selection[0] !== null && selection[1] !== null) {
          next.setSelectionRange(Math.min(selection[0], next.value.length), Math.min(selection[1], next.value.length));
        }
      } else {
        focusPendingTitle(editorHost);
      }
    }
    syncActivePane(editorHost);
    applySizes(shell);
    if (state.panes.length > 1 && previousPane !== editorHost.querySelector('.pane-wrap.active')) {
      revealActivePane(editorHost);
    }
    panelHost.replaceChildren(renderFunctionPanel());
    const pane = activePane();
    const selection = `${pane?.promptID ?? ''}:${pane?.revisionID ?? ''}:${state.right.detached.has('versionTree')}`;
    if (selection !== lastSelection) {
      lastSelection = selection;
      void Events.Emit('editor:selection', {
        promptID: pane?.promptID ?? null, revisionID: pane?.revisionID ?? null,
      });
    }
  };

  new ResizeObserver(() => {
    if (state.panes.length > 1) revealActivePane(editorHost);
  }).observe(editorHost);
  window.addEventListener('resize', () => {
    const wasCollapsed = panelCollapsed();
    applySizes(shell);
    if (state.ready && wasCollapsed !== panelCollapsed()) {
      panelHost.replaceChildren(renderFunctionPanel());
    }
  });
  observeTreeWidth(panelHost, () => panelHost.replaceChildren(renderFunctionPanel()));
  installResizers(shell, sidebarHandle, panelHandle);
  installShortcuts();
  onChange(render);
  // macOS autosaves every five minutes and on every navigation; typing alone
  // leaves the explicit 暂存 state visible to the user.
  window.setInterval(() => {
    for (const pane of state.panes) {
      if (paneHasChanges(pane)) void saveDraft(pane);
    }
  }, 300_000);

  void (async () => {
    try {
      const bootstrap = await api.bootstrap();
      applyBootstrap(bootstrap);
      state.ready = true;
      if (bootstrap.storageWarning) toast(bootstrap.storageWarning, 'error', 6000);
      if (bootstrap.hotkeyError) toast(t('快捷键不可用：%@', bootstrap.hotkeyError), 'error', 6000);
      subscribeEvents(render);
      render();
      void autoSyncTick();
      window.setInterval(() => { void autoSyncTick(); }, 1_000);
      window.addEventListener('promptshelf:sync-retry', () => {
        nextSyncAttempt = 0;
        if (syncRunning) { syncRetryPending = true; return; }
        void autoSyncTick();
      });
      window.addEventListener('promptshelf:sync-full-begin', () => { syncFullRunning = true; });
      window.addEventListener('promptshelf:sync-full-end', () => {
        syncFullRunning = false;
        void autoSyncTick();
      });
      window.addEventListener('storage', (event) => {
        if (event.key !== 'PromptShelf.syncEnabled') return;
        state.syncEnabled = event.newValue === 'true';
        state.syncHealth = null;
        state.syncAttention = false;
        state.syncError = null;
        notify();
        if (state.syncEnabled) void autoSyncTick();
      });
      // Reopen pages that were detached when the app last exited.
      if (!bootstrap.selfTest) {
        for (const page of bootstrap.preferences.preferredWindowPages) {
          if (!['versionTree', 'workbench', 'quickBall', 'sync'].includes(page)) continue;
          state.right.detached.add(page as FunctionPage);
          void api.openPanel(page).catch(() => state.right.detached.delete(page as FunctionPage));
        }
        if (state.right.detached.size > 0) render();
      }
      window.setTimeout(() => {
        const shell = document.querySelector<HTMLElement>('.shell');
        const rows = document.querySelectorAll('.tree-row').length;
        const cards = document.querySelectorAll('.wb-card').length;
        const panes = document.querySelectorAll('.pane').length;
        api.logClient(`render shell=${shell ? `${shell.clientWidth}x${shell.clientHeight}` : 'none'} rows=${rows} panes=${panes} cards=${cards} page=${state.right.page ?? 'none'} prompts=${state.library.prompts.length}`);
      }, 600);
    } catch (error) {
      root.replaceChildren(renderFatal(errorMessage(error)));
    }
  })();

  window.addEventListener('beforeunload', () => { void flushAll(); });
}

let syncRunning = false;
let syncFullRunning = false;
let syncRetryPending = false;
let syncRefreshPending = false;
let syncFailures = 0;
let nextSyncAttempt = 0;
const pendingDraftPanes = new Set<string>();

function editingDraftPanes(): Set<string> {
  return new Set(state.panes.filter((pane) => isPaneEditing(pane) && !pane.comparing).map((pane) => pane.id));
}

async function refreshSyncedPanes(draftPanes: Set<string>): Promise<void> {
  const library = await api.getLibrary();
  let changed = JSON.stringify(state.library) !== JSON.stringify(library);
  const cleanPanes = new Set(state.panes.filter((pane) =>
    !paneHasChanges(pane) && !paneMetadataChanged(pane) && pane.saveState !== 'saving').map((pane) => pane.id));
  state.library = library;
  for (const pane of state.panes) {
    const prompt = promptByID(pane.promptID);
    if (!prompt) continue;
    if (cleanPanes.has(pane.id)) {
      const before = [pane.title, pane.body, pane.tags, pane.summary, pane.author, pane.revisionID];
      hydratePaneIfNeeded(pane);
      if (draftPanes.has(pane.id)) pane.revisionID = prompt.baseID;
      if (before.some((value, index) => value !==
        [pane.title, pane.body, pane.tags, pane.summary, pane.author, pane.revisionID][index])) changed = true;
    }
    try {
      const graph = await api.loadGraph(pane.promptID);
      if (JSON.stringify(pane.graph) !== JSON.stringify(graph)) changed = true;
      pane.graph = graph;
    }
    catch (error) { api.logClient(`sync graph refresh: ${errorMessage(error)}`); }
    if (cleanPanes.has(pane.id) && pane.revisionID && !revisionInPane(pane, pane.revisionID)) {
      pane.revisionID = prompt.baseID;
      changed = true;
    }
  }
  if (changed) {
    state.editorContentVersion++;
    notify();
  }
}

function updateSyncIndicator(status: SyncStatus | null, failed = false): void {
  const health = state.syncEnabled
    ? status?.active ? (status.pendingSnapshot || failed && status.health !== 'red' ? 'yellow' : status.health || 'yellow') : failed ? 'red' : null
    : null;
  const attention = state.syncEnabled && (status?.incoming.some((item) => item.status === 'conflict' || item.status === 'error') ?? false);
  if (state.syncHealth !== health || state.syncAttention !== attention) {
    state.syncHealth = health;
    state.syncAttention = attention;
    notify();
  }
}

async function autoSyncTick(): Promise<void> {
  if (syncRunning || syncFullRunning || !state.ready || Date.now() < nextSyncAttempt) return;
  syncRunning = true;
  let current: SyncStatus | null = null;
  const slowTimer = window.setTimeout(() => {
    if (!syncRunning || !state.syncEnabled) return;
    state.syncError = t('同步文件夹响应缓慢，正在等待本次检查结束');
    updateSyncIndicator(current, true);
  }, 10_000);
  let applied = false;
  let draftPanes = new Set<string>();
  try {
    if (!state.panes.some((pane) => paneHasChanges(pane) || paneMetadataChanged(pane) || pane.saveState === 'saving')) {
      const editingPanes = editingDraftPanes();
      if (await api.pollExternalChanges()) await refreshSyncedPanes(editingPanes);
    }
    if (!state.syncEnabled) return;
    current = await api.syncStatus();
    if (!state.syncEnabled) return;
    updateSyncIndicator(current, state.syncError !== null);
    if (!current.active) { state.syncError = null; syncFailures = 0; nextSyncAttempt = 0; return; }
    if (current.pendingSnapshot) { state.syncError = null; syncFailures = 0; nextSyncAttempt = 0; return; }
    if (state.panes.some((pane) => paneHasChanges(pane) || paneMetadataChanged(pane) || pane.saveState === 'saving')) return;
    const scan = await api.syncScan();
    if (!state.syncEnabled) return;
    applied = scan.received > 0;
    state.syncError = null;
    syncFailures = 0;
    nextSyncAttempt = 0;
    current = await api.syncStatus();
    updateSyncIndicator(current);
    if (state.panes.some((pane) => paneHasChanges(pane) || paneMetadataChanged(pane) || pane.saveState === 'saving')) return;
    draftPanes = editingDraftPanes();
    for (let attempt = 0; attempt < 100; attempt++) {
      if (!state.syncEnabled) break;
      const item = current.incoming.find((entry) => entry.status === 'ready');
      if (!item) break;
      current = await api.syncApply(item.id, []);
      applied = true;
    }
  } catch (error) {
    if (!state.syncEnabled) return;
    syncFailures++;
    nextSyncAttempt = Date.now() + [15_000, 30_000, 60_000, 120_000, 300_000][Math.min(syncFailures - 1, 4)];
    state.syncError = errorMessage(error);
    updateSyncIndicator(current, true);
    api.logClient(`auto sync: ${state.syncError}`);
  } finally {
    window.clearTimeout(slowTimer);
    if (applied || syncRefreshPending) {
      for (const id of pendingDraftPanes) draftPanes.add(id);
      syncRefreshPending = false;
      pendingDraftPanes.clear();
      try { await refreshSyncedPanes(draftPanes); }
      catch (error) { api.logClient(`sync refresh: ${errorMessage(error)}`); }
    }
    syncRunning = false;
    window.dispatchEvent(new Event('promptshelf:sync-updated'));
    if (syncRetryPending) {
      syncRetryPending = false;
      void autoSyncTick();
    }
  }
}

function focusPendingTitle(host: HTMLElement): void {
  const pane = state.panes.find((item) => item.focusTitle);
  if (!pane) return;
  const index = state.panes.indexOf(pane);
  const input = host.querySelector<HTMLInputElement>(
    `.pane-wrap[data-pane-index="${index}"] .title-input`);
  if (!input) return;
  pane.focusTitle = false;
  input.focus();
  input.select();
}

function syncActivePane(host: HTMLElement): void {
  const wrappers = host.querySelectorAll<HTMLElement>('.pane-wrap');
  wrappers.forEach((wrapper, index) => {
    wrapper.classList.toggle('active', state.panes[index]?.id === state.activePaneID);
  });
}

function revealActivePane(host: HTMLElement): void {
  host.querySelector('.pane-wrap.active')?.scrollIntoView({ block: 'nearest', inline: 'nearest' });
}

function applySizes(shell: HTMLElement) {
  const width = window.innerWidth;
  const compact = width <= Math.max(980, window.screen.availWidth / 2 + 12);
  if (compact !== (state.right.compactCollapsed !== null)) {
    state.right.compactCollapsed = compact ? true : null;
  }
  const collapsed = panelCollapsed();
  const workbench = state.right.page === 'workbench';
  const minimum = workbench ? 320 : 240;
  const preferred = workbench ? state.right.workbenchWidth : state.right.width;
  // Reserve the editor and drag handles before allocating either resizable column.
  const reserved = compact || collapsed ? 48 + 4 : minimum + 8;
  const sidebarLimit = Math.max(170, Math.min(430, width - 384 - reserved));
  const sidebar = Math.min(state.prefs?.layout.sidebarWidth ?? 240, sidebarLimit);
  const panelLimit = compact ? Math.min(420, width - sidebar - 4) : width - sidebar - 384 - 8;
  const panel = collapsed ? 48 : Math.min(panelLimit, Math.max(minimum, preferred));
  shell.style.setProperty('--sidebar-width', `${sidebar}px`);
  shell.style.setProperty('--panel-width', `${panel}px`);
  shell.classList.toggle('panel-collapsed', collapsed);
  shell.classList.toggle('panel-overlay', compact && !collapsed);
  return { sidebar, panel };
}

function installResizers(
  shell: HTMLElement, sidebarHandle: HTMLElement, panelHandle: HTMLElement,
): void {
  const drag = (
    handle: HTMLElement, onMove: (event: PointerEvent) => void, onEnd: () => void,
  ) => {
    handle.addEventListener('pointerdown', (event) => {
      event.preventDefault();
      handle.setPointerCapture(event.pointerId);
      handle.classList.add('dragging');
      const move = (moveEvent: PointerEvent) => onMove(moveEvent);
      const up = () => {
        handle.classList.remove('dragging');
        handle.removeEventListener('pointermove', move);
        handle.removeEventListener('pointerup', up);
        onEnd();
      };
      handle.addEventListener('pointermove', move);
      handle.addEventListener('pointerup', up);
    });
  };

  drag(sidebarHandle, (event) => {
    state.prefs!.layout.sidebarWidth = Math.max(170, Math.min(430, event.clientX));
    state.prefs!.layout.sidebarWidth = applySizes(shell).sidebar;
  }, () => {
    void saveLayout({ sidebarWidth: state.prefs!.layout.sidebarWidth });
  });

  drag(panelHandle, (event) => {
    const width = Math.max(240, Math.min(900, window.innerWidth - event.clientX));
    if (state.right.page === 'workbench') {
      state.right.workbenchWidth = Math.max(320, width);
      state.right.workbenchWidth = applySizes(shell).panel;
    } else {
      state.right.width = width;
      state.right.width = applySizes(shell).panel;
    }
  }, () => {
    void saveLayout(state.right.page === 'workbench'
      ? { workbenchPanelWidth: state.right.workbenchWidth }
      : { historyWidth: state.right.width });
  });
}

function installShortcuts(): void {
  document.addEventListener('keydown', (event) => {
    if (document.querySelector('.modal-overlay.visible')) return;
    const target = event.target as HTMLElement | null;
    const inField = target?.matches?.('input, textarea, [contenteditable="true"]') ?? false;
    if ((event.ctrlKey || event.metaKey) && event.key.toLowerCase() === 's') {
      event.preventDefault();
      const pane = activePane();
      if (pane) void flushPane(pane);
      return;
    }
    if ((event.ctrlKey || event.metaKey) && event.shiftKey && event.key.toLowerCase() === 'c') {
      event.preventDefault();
      const pane = activePane();
      if (pane) void copyPaneBody(pane);
      return;
    }
    if ((event.ctrlKey || event.metaKey) && event.key === 'Enter') {
      event.preventDefault();
      const pane = activePane();
      if (pane) void openCommitDialog(pane);
      return;
    }
    if ((event.ctrlKey || event.metaKey) && event.key.toLowerCase() === 'f') {
      event.preventDefault();
      const input = document.querySelector<HTMLInputElement>('.search-box input');
      input?.focus();
      input?.select();
      return;
    }
    if ((event.ctrlKey || event.metaKey) && event.key === ',') {
      event.preventDefault();
      openSettings();
      return;
    }
    if (event.key === 'Escape' && !inField) {
      // Let the modal helper handle open dialogs first.
    }
  });
}

function editorSignature(): string {
  const panes = state.panes.map((pane) => {
    const prompt = promptByID(pane.promptID);
    const graph = pane.graph;
    return [
      pane.id, pane.promptID, pane.revisionID, prompt?.baseID, prompt?.deletedAt, prompt?.version,
      prompt?.tags, prompt?.summary, prompt?.author, pane.tags, state.prefs?.language ?? '',
      graph ? graph.revisions.map((revision) =>
        `${revision.id}:${revision.versionName}:${revision.archived}:${revision.locked}:${revision.pending}:${revision.mergedFromID}`).join('') : '',
      graph ? graph.branches.map((branch) =>
        `${branch.id}:${branch.tipID}:${branch.originID}:${branch.name}`).join('') : '',
      graph ? graph.foldGroups.map((group) => `${group.id}:${group.firstID}:${group.lastID}`).join('') : '',
      [...pane.foldSelection].sort().join(','),
      String(pane.comparing), String(pane.compareFor), String(pane.compareLoading),
      String(pane.showTags), String(pane.showSummary), String(pane.showAuthor),
    ].join('|');
  }).join('||');
  return `${state.paletteVersion}:${state.editorContentVersion}#${panes}`;
}

function subscribeEvents(render: () => void): void {
  Events.On('editor:request-selection', async (event: { data?: { promptID: string; revisionID: string } }) => {
    const requested = event.data;
    if (!requested) return;
    const request = ++selectionRequest;
    if (activePane()?.promptID !== requested.promptID) await choosePrompt(requested.promptID);
    if (request !== selectionRequest) return;
    const pane = activePane();
    const revision = pane?.promptID === requested.promptID
      ? revisionInPane(pane, requested.revisionID) : undefined;
    if (pane && revision) await selectRevision(pane, revision, false);
  });
  Events.On('quickball:open-settings', () => {
    state.right.page = 'quickBall';
    setPanelCollapsed(false);
    render();
  });
  Events.On('library:changed', async (event: { data?: string }) => {
    try {
      if (event.data === 'sync') {
        if (syncRunning) {
          syncRefreshPending = true;
          for (const id of editingDraftPanes()) pendingDraftPanes.add(id);
          return;
        }
        await refreshSyncedPanes(editingDraftPanes());
        return;
      }
      state.library = await api.getLibrary();
      render();
      queueSyncAfterLocalChange();
    } catch {
      // A background refresh failure must not break the current draft.
    }
  });
  Events.On('workbench:changed', async () => {
    try {
      state.workbench = await api.getWorkbench();
      render();
    } catch {
      // Ignore refresh errors.
    }
  });
  Events.On('preferences:changed', async () => {
    try {
      state.prefs = await api.getPreferences();
      applyPreferences(state.prefs);
      render();
    } catch {
      // Ignore refresh errors.
    }
  });
  Events.On('app:before-quit', async () => {
    api.logClient('quit flush start');
    try {
      await flushAll();
    } catch (error) {
      console.error(error);
    } finally {
      api.logClient('quit flush done');
      try {
        await api.quitApp();
      } catch (error) {
        console.error(error);
      }
    }
  });
  Events.On('panel:closed', (event: { data?: string }) => {
    const page = event.data as FunctionPage | undefined;
    if (page) {
      state.right.detached.delete(page);
      if (state.right.page === page) state.right.page = null;
      if (state.prefs) {
        state.prefs.preferredWindowPages = state.prefs.preferredWindowPages.filter((item) => item !== page);
        void api.updatePreferences(state.prefs);
      }
      render();
    }
  });
}

function renderFatal(message: string): HTMLElement {
  return h('div', { class: 'fatal' },
    h('div', { class: 'fatal-card' },
      icon('sparkle', 32),
      h('h1', {}, t('PromptShelf 无法启动')),
      h('p', { class: 'muted' }, message),
      h('p', { class: 'muted small' }, t('请检查数据库文件是否被其他程序占用，或重启应用再试。'))));
}

export function showWorkspacePage(page: FunctionPage): void {
  state.right.page = page;
  setPanelCollapsed(false);
  notify();
}

void flushAll;
