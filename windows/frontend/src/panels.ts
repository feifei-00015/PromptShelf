import { Events } from '@wailsio/runtime';
import { api, errorMessage } from './api';
import { notify, panelCollapsed, promptByID, setPanelCollapsed, state } from './state';
import { t } from './i18n';
import type { FunctionPage } from './types';
import type { PaneState } from './state';
import { h, icon, toast } from './ui';
import { renderVersionTree, selectMainTip } from './graph';
import { renderWorkbenchPanel } from './workbench';
import { renderQuickBallSettings } from './quickball';
import { renderSyncSettings, resetSyncDraft } from './sync';

const PAGE_META: Record<FunctionPage, { icon: string; label: string; hint: string }> = {
  versionTree: {
    icon: 'history', label: '版本树',
    hint: '查看分支、节点与版本历史',
  },
  workbench: {
    icon: 'grid', label: '工作台',
    hint: '把多个提示词模块拼接起来',
  },
  quickBall: {
    icon: 'ring', label: '快捷球',
    hint: '设置快捷键，在鼠标旁快速复制提示词',
  },
  sync: {
    icon: 'wifi', label: '同步',
    hint: '设置同步目录并处理远端变更',
  },
};

// The SVG uses pixel coordinates. Reflow it once dragging settles, including detached trees.
export function observeTreeWidth(host: HTMLElement, render: () => void): void {
  let timer = 0;
  let width = host.clientWidth;
  new ResizeObserver(() => {
    if (width === host.clientWidth) return;
    width = host.clientWidth;
    window.clearTimeout(timer);
    if (!host.querySelector('.graph-svg')) return;
    timer = window.setTimeout(() => {
      if (host.querySelector('.graph-svg')) render();
    }, 100);
  }).observe(host);
}

export function renderFunctionPanel(): HTMLElement {
  const collapsed = panelCollapsed();
  const panel = h('aside', { class: `function-panel${collapsed ? ' collapsed' : ''}` });
  if (collapsed) {
    const rail = h('div', { class: 'panel-rail' });
    rail.appendChild(h('button', {
      class: 'rail-button', title: t('展开功能区'),
      onclick: () => {
        setPanelCollapsed(false);
        notify();
      },
    }, icon('expand', 18)));
    rail.appendChild(h('div', { class: 'rail-divider' }));
    for (const page of ['versionTree', 'workbench', 'quickBall', 'sync'] as FunctionPage[]) {
      rail.appendChild(h('button', {
        class: `rail-button${isPageActive(page) ? ' active' : ''}`,
        dataset: { tooltip: tLabel(page) }, 'aria-label': tLabel(page), draggable: 'true',
        onclick: () => togglePage(page),
        ondragstart: (event: DragEvent) => event.dataTransfer?.setData('text/plain', page),
        ondragend: (event: DragEvent) => detachOnDragEnd(event, page, panel),
      }, pageIcon(page, 18)));
    }
    panel.appendChild(rail);
    return panel;
  }

  // Header tabs
  const head = h('div', { class: 'panel-head' });
  const tabs = h('div', { class: 'panel-tabs' });
  for (const page of ['versionTree', 'workbench', 'quickBall', 'sync'] as FunctionPage[]) {
    tabs.appendChild(h('button', {
      class: `panel-tab${isPageActive(page) ? ' active' : ''}`,
      dataset: { tooltip: tLabel(page) }, 'aria-label': tLabel(page), draggable: 'true',
      onclick: () => togglePage(page),
      ondragstart: (event: DragEvent) => event.dataTransfer?.setData('text/plain', page),
      ondragend: (event: DragEvent) => detachOnDragEnd(event, page, panel),
    }, pageIcon(page, 17)));
  }
  head.append(tabs,
    h('button', {
      class: 'icon-btn subtle', title: t('折叠功能区'),
      onclick: () => {
        setPanelCollapsed(true);
        notify();
      },
    }, icon('collapse', 15)));
  panel.appendChild(head);

  const content = h('div', { class: 'panel-content' });
  if (!state.right.page) {
    content.appendChild(renderWorkspaceChooser());
  } else if (state.right.detached.has(state.right.page)) {
    content.appendChild(h('div', { class: 'panel-detached' },
      icon('detach', 30),
      h('p', {}, t('这个页面已独立成窗口')),
      h('button', {
        class: 'btn soft', onclick: () => {
          const page = state.right.page;
          if (!page) return;
          state.right.detached.delete(page);
          api.hidePanel(page);
          if (state.prefs) {
            state.prefs.preferredWindowPages = state.prefs.preferredWindowPages.filter((item) => item !== page);
            void api.updatePreferences(state.prefs);
          }
          notify();
        },
      }, t('嵌回右侧'))));
  } else {
    content.appendChild(renderPage(state.right.page));
  }
  panel.appendChild(content);
  if (state.right.page === 'versionTree') {
    const pane = state.panes.find((item) => item.id === state.activePaneID);
    if (pane && promptByID(pane.promptID)?.deletedAt === null &&
        pane.graph?.branches.some((branch) => branch.originID === null && branch.tipID)) {
      panel.appendChild(h('button', {
        class: 'btn soft small main-tip-button', onclick: () => void selectMainTip(pane),
      }, icon('branch', 14), t('回到主线')));
    }
  }
  return panel;
}

function tLabel(page: FunctionPage): string {
  return t(PAGE_META[page].label);
}

function pageIcon(page: FunctionPage, size: number): Node {
  if (page !== 'sync') return icon(PAGE_META[page].icon, size);
  return h('span', { class: `sync-wifi ${state.syncHealth ?? ''}` }, icon('wifi', size),
    state.syncAttention ? h('span', { class: 'sync-attention', 'aria-label': t('有待处理的同步异常') }, '!') : null);
}

function isPageActive(page: FunctionPage): boolean {
  return state.right.page === page || state.right.detached.has(page);
}

function togglePage(page: FunctionPage): void {
  if (state.right.detached.has(page)) {
    // The button hides an already detached window; the native X closes it.
    // Keep any embedded page on the right untouched, like macOS.
    api.hidePanel(page);
    state.right.detached.delete(page);
    notify();
    return;
  }
  if (state.right.page === page && !panelCollapsed()) {
    state.right.page = null;
    notify();
    return;
  }
  // macOS remembers pages that were dragged out; a tab click reopens the
  // window instead of silently embedding it again.
  if (state.prefs?.preferredWindowPages.includes(page)) {
    void openDetachedPage(page);
    return;
  }
  state.right.page = page;
  setPanelCollapsed(false);
  if (page === 'sync') resetSyncDraft();
  if (page === 'quickBall') {
    void api.setActivePrompt(state.panes.find((pane) =>
      pane.id === state.activePaneID)?.promptID ?? '');
  }
  notify();
}

async function openDetachedPage(page: FunctionPage): Promise<void> {
  try {
    if (page === 'sync') resetSyncDraft();
    await api.openPanel(page);
    state.right.detached.add(page);
    if (state.right.page === page) state.right.page = null;
    notify();
  } catch (error) {
    toast(errorMessage(error), 'error');
  }
}

function detachOnDragEnd(event: DragEvent, page: FunctionPage, panel: HTMLElement): void {
  const bounds = panel.getBoundingClientRect();
  if (event.clientX >= bounds.left && event.clientX <= bounds.right &&
      event.clientY >= bounds.top && event.clientY <= bounds.bottom) return;
  if (state.right.detached.has(page)) return;
  if (state.prefs && !state.prefs.preferredWindowPages.includes(page)) {
    state.prefs.preferredWindowPages = [...state.prefs.preferredWindowPages, page];
    void api.updatePreferences(state.prefs);
  }
  void openDetachedPage(page);
}

function renderWorkspaceChooser(): HTMLElement {
  const chooser = h('div', { class: 'workspace-chooser' },
    h('h2', {}, t('选择工作区')),
    h('p', { class: 'muted' }, t('右侧功能区可以放版本树、工作台、快捷球或同步设置。')));
  for (const page of ['versionTree', 'workbench', 'quickBall', 'sync'] as FunctionPage[]) {
    chooser.appendChild(h('button', {
      class: 'workspace-card',
      onclick: () => togglePage(page),
    }, h('span', { class: 'workspace-icon' }, pageIcon(page, 20)),
    h('span', { class: 'workspace-text' },
      h('strong', {}, tLabel(page)), h('span', { class: 'muted small' }, t(PAGE_META[page].hint)))));
  }
  return chooser;
}

function renderPage(page: FunctionPage): HTMLElement {
  if (page === 'workbench') return renderWorkbenchPanel();
  if (page === 'quickBall') return renderQuickBallSettings();
  if (page === 'sync') return renderSyncSettings();
  const pane = state.panes.find((item) => item.id === state.activePaneID);
  if (!pane) {
    return h('div', { class: 'panel-empty' }, icon('history', 28),
      h('p', {}, t('选择一条提示词查看版本树')));
  }
  return renderVersionTree(pane);
}

// MARK: - Detached windows

export function mountDetachedWindow(page: string): void {
  document.documentElement.classList.add('detached-window');
  const root = document.getElementById('app')!;
  const shell = h('div', { class: 'detached-shell' });
  const title = page === 'versionTree' ? '版本树' : page === 'workbench' ? '工作台' : page === 'quickBall' ? '快捷球' : '同步';
  shell.appendChild(h('header', { class: 'detached-head' },
    h('div', { class: 'brand-mini' }, pageIcon(page as FunctionPage, 16),
      h('strong', {}, title)),
    h('span', { class: 'spacer' }),
    h('span', { class: 'muted small' }, t('关闭此窗口会把页面恢复为嵌入右侧'))));
  const body = h('div', { class: 'detached-body' });
  shell.appendChild(body);
  root.replaceChildren(shell);

  let pane: PaneState | null = null;

  const render = () => {
    if (page === 'workbench') {
      body.replaceChildren(renderWorkbenchPanel());
      return;
    }
    if (page === 'quickBall') {
      body.replaceChildren(renderQuickBallSettings());
      return;
    }
    if (page === 'sync') {
      body.replaceChildren(renderSyncSettings());
      return;
    }
    if (!pane) {
      const list = h('div', { class: 'detached-picker' },
        h('h2', {}, t('选择提示词')),
        ...state.library.prompts.filter((prompt) => prompt.deletedAt === null).map((prompt) =>
          h('button', {
            class: 'picker-row',
            onclick: () => void Events.Emit('editor:request-selection', {
              promptID: prompt.id, revisionID: prompt.baseID,
            }),
          }, icon('file', 14), h('span', {}, prompt.title || t('未命名提示词')))));
      body.replaceChildren(list);
      return;
    }
    body.replaceChildren(renderVersionTree(pane));
  };

  if (page === 'versionTree') observeTreeWidth(body, render);
  let selectionSerial = 0;
  let selectionSeen = false;
  let selectedPromptID: string | null = null;
  let selectedRevisionID: string | null = null;
  const followSelection = async (promptID: string | null, revisionID: string | null) => {
    const serial = ++selectionSerial;
    try {
      state.library = await api.getLibrary();
      if (serial !== selectionSerial) return;
      const prompt = promptByID(promptID);
      if (!prompt || prompt.deletedAt !== null) { pane = null; render(); return; }
      const next = pane?.promptID === prompt.id ? pane : emptyPane(prompt.id);
      next.graph = await api.loadGraph(prompt.id);
      if (serial !== selectionSerial) return;
      next.revisionID = next.graph.revisions.some((revision) => revision.id === revisionID)
        ? revisionID : prompt.baseID;
      pane = next;
      render();
    } catch (error) {
      toast(errorMessage(error), 'error');
    }
  };
  const sync = async () => {
    try {
      state.library = await api.getLibrary();
      if (page === 'versionTree') {
        if (!selectionSeen) {
          const active = await api.activePrompt();
          if (!selectionSeen) await followSelection(active, null);
        } else {
          await followSelection(selectedPromptID, selectedRevisionID);
        }
      }
      if (page === 'workbench') state.workbench = await api.getWorkbench();
      if (page === 'quickBall') state.quickBall = await api.getQuickBall();
      render();
    } catch (error) {
      toast(errorMessage(error), 'error');
    }
  };

  Events.On('editor:selection', (event: { data?: { promptID: string | null; revisionID: string | null } }) => {
    if (page !== 'versionTree' || !event.data) return;
    selectionSeen = true;
    selectedPromptID = event.data.promptID;
    selectedRevisionID = event.data.revisionID;
    void followSelection(selectedPromptID, selectedRevisionID);
  });
  Events.On('library:changed', () => void sync());
  Events.On('workbench:changed', async () => {
    state.workbench = await api.getWorkbench();
    render();
  });
  Events.On('preferences:changed', () => void sync());
  render();
  void sync();
}

function emptyPane(promptID: string): PaneState {
  return {
    id: 'detached', promptID, title: '', body: '', tags: '', summary: '', author: '',
    styles: [], revisionID: null, graph: null, analysis: null,
    foldSelection: new Set(), expandedGroups: new Set(),
    showTags: false, showSummary: false, showAuthor: false,
    saveState: 'idle', savedAt: 0, metadataTimer: null, scrollTop: 0,
    comparing: false, compare: null, compareFor: null, compareLoading: false,
    focusTitle: false,
  };
}
