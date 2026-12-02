import { Events } from '@wailsio/runtime';
import { api, errorMessage } from './api';
import {
  applyPreferences, notify, onChange, promptByID, saveLayout, state, flushAll, flushPane, activePane,
  paneHasChanges, paneMetadataChanged, saveDraft, copyPaneBody, createPromptNow,
} from './state';
import { t } from './i18n';
import { h, icon, toast } from './ui';
import { renderExplorer } from './explorer';
import { renderEditors } from './editor';
import { renderFunctionPanel } from './panels';
import { openSettings } from './settings';
import { openFolderDialog, openRenameFolderDialog } from './forms';
import type { FunctionPage } from './types';

let lastSignature = '';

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
    const signature = editorSignature();
    if (signature !== lastSignature || !editorHost.firstChild) {
      lastSignature = signature;
      editorHost.replaceChildren(renderEditors());
      focusPendingTitle(editorHost);
    }
    syncActivePane(editorHost);

    panelHost.replaceChildren(renderFunctionPanel());
    applySizes(shell);
  };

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
      const { applyBootstrap } = await import('./state');
      applyBootstrap(bootstrap);
      state.ready = true;
      if (bootstrap.storageWarning) toast(bootstrap.storageWarning, 'error', 6000);
      if (bootstrap.hotkeyError) toast(t('快捷键不可用：%@', bootstrap.hotkeyError), 'error', 6000);
      subscribeEvents(render);
      render();
      void autoSyncTick();
      window.setInterval(() => { void autoSyncTick(); }, 5_000);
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

async function autoSyncTick(): Promise<void> {
  if (syncRunning || !state.ready) return;
  syncRunning = true;
  try {
    const current = await api.syncStatus();
    if (!current.active) return;
    await api.syncScan();
    if (state.panes.some((pane) => paneHasChanges(pane) || paneMetadataChanged(pane) || pane.saveState === 'saving')) return;
    let applied = false;
    for (let attempt = 0; attempt < 100; attempt++) {
      const status = await api.syncStatus();
      const item = status.incoming.find((entry) => entry.status === 'ready');
      if (!item) break;
      await api.syncApply(item.id, []);
      applied = true;
    }
    if (applied) {
      state.library = await api.getLibrary();
      for (const pane of state.panes) {
        const prompt = promptByID(pane.promptID);
        if (!prompt) continue;
        pane.title = prompt.title;
        pane.body = prompt.body;
        pane.tags = prompt.tags;
        pane.summary = prompt.summary;
        pane.author = prompt.author;
        pane.styles = prompt.placeholderStyles;
        pane.graph = await api.loadGraph(pane.promptID);
      }
      notify();
    }
    window.dispatchEvent(new Event('promptshelf:sync-updated'));
  } catch (error) {
    api.logClient(`auto sync: ${errorMessage(error)}`);
  } finally {
    syncRunning = false;
  }
}

function focusPendingTitle(host: HTMLElement): void {
  const pane = state.panes.find((item) => item.focusTitle);
  if (!pane) return;
  const index = state.panes.indexOf(pane);
  // Focus after the host has been swapped in; an editor built inside a
  // discarded render still schedules its own frame.
  requestAnimationFrame(() => {
    if (!pane.focusTitle) return;
    const input = host.querySelector<HTMLInputElement>(
      `.pane-wrap[data-pane-index="${index}"] .title-input`);
    if (!input) {
      pane.focusTitle = false;
      return;
    }
    pane.focusTitle = false;
    input.focus();
    input.select();
  });
}

function syncActivePane(host: HTMLElement): void {
  const wrappers = host.querySelectorAll<HTMLElement>('.pane-wrap');
  wrappers.forEach((wrapper, index) => {
    wrapper.classList.toggle('active', state.panes[index]?.id === state.activePaneID);
  });
}

function applySizes(shell: HTMLElement): void {
  const prefs = state.prefs;
  const sidebar = prefs?.layout.sidebarWidth ?? 240;
  const page = state.right.page;
  const width = state.right.collapsed
    ? 48
    : page === 'workbench' ? state.right.workbenchWidth : state.right.width;
  shell.style.setProperty('--sidebar-width', `${sidebar}px`);
  shell.style.setProperty('--panel-width', `${width}px`);
  shell.classList.toggle('panel-collapsed', state.right.collapsed);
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
    shell.style.setProperty('--sidebar-width', `${state.prefs!.layout.sidebarWidth}px`);
  }, () => {
    void saveLayout({ sidebarWidth: state.prefs!.layout.sidebarWidth });
  });

  drag(panelHandle, (event) => {
    const width = Math.max(240, Math.min(900, window.innerWidth - event.clientX));
    if (state.right.page === 'workbench') {
      state.right.workbenchWidth = Math.max(320, width);
      shell.style.setProperty('--panel-width', `${state.right.workbenchWidth}px`);
    } else {
      state.right.width = width;
      shell.style.setProperty('--panel-width', `${width}px`);
    }
  }, () => {
    void saveLayout(state.right.page === 'workbench'
      ? { workbenchPanelWidth: state.right.workbenchWidth }
      : { historyWidth: state.right.width });
  });
}

function installShortcuts(): void {
  document.addEventListener('keydown', (event) => {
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
      if (pane) void import('./dialogs').then(({ openCommitDialog }) => openCommitDialog(pane));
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
      pane.tags, state.prefs?.language ?? '',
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
  return `${state.paletteVersion}#${panes}`;
}

function subscribeEvents(render: () => void): void {
  Events.On('quickball:open-settings', () => {
    state.right.page = 'quickBall';
    state.right.collapsed = false;
    render();
  });
  Events.On('library:changed', async () => {
    try {
      state.library = await api.getLibrary();
      render();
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
  state.right.collapsed = false;
  notify();
}

void flushAll;
