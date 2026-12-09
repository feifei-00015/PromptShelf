import { api, errorMessage } from './api';
import { tagColor, t } from './i18n';
import {
  choosePrompt, folderByID, promptTagsPresent, saveLayout, splitPrompt, state, tagList, notify,
  trashFolderWithPanes, trashPromptWithPanes,
} from './state';
import {
  confirmDialog, contextMenu, formatTime, h, icon, iconButton, toast,
} from './ui';
import type { Folder, Prompt } from './types';
import { addPromptToFirstEmptyModule } from './workbench';

export interface ExplorerCallbacks {
  onCreatePrompt: (folderID: string | null) => void;
  onCreateFolder: (parentID: string | null) => void;
  onRenameFolder: (folder: Folder) => void;
  onSettings: () => void;
  onSearch: (value: string) => void;
}

let scrollTop = 0;
const collapsedTrashFolders = new Set<string>();

export function renderExplorer(callbacks: ExplorerCallbacks): HTMLElement {
  document.querySelectorAll('.hover-card:not(.graph-hover)').forEach((card) => card.remove());
  const element = h('aside', { class: 'explorer' });
  if (state.explorer.selectedFolderID &&
      !state.library.folders.some((folder) => folder.id === state.explorer.selectedFolderID)) {
    state.explorer.selectedFolderID = null;
  }

  // Top chrome
  element.append(
    h('div', { class: 'brand' },
      h('div', { class: 'brand-mark' }, logoMark()),
      h('div', { class: 'brand-text' },
        h('strong', {}, 'PromptShelf'),
        h('span', {}, t('本地提示词库')))),
    h('div', { class: 'search-row' },
      h('label', { class: 'search-box' },
        icon('search', 15),
        h('input', {
          type: 'search', value: state.explorer.search, placeholder: t('搜索提示词'),
          oninput: (event: Event) => callbacks.onSearch((event.target as HTMLInputElement).value),
        }),
        state.explorer.search
          ? h('button', {
            class: 'icon-btn subtle', title: t('清除'),
            onclick: () => callbacks.onSearch(''),
          }, icon('close', 13))
          : null)),
    h('div', { class: 'explorer-actions' },
      actionButton('doc-plus', t('新建提示词'), () => {
        callbacks.onCreatePrompt(state.explorer.selectedFolderID);
      }),
      actionButton('folder-plus', t('新建文件夹'), () => {
        callbacks.onCreateFolder(state.explorer.selectedFolderID);
      }),
      actionButton('tag', t('标签筛选'), () => {
        state.explorer.tagsVisible = !state.explorer.tagsVisible;
        notify();
      }, state.explorer.tagsVisible),
      h('span', { class: 'explorer-action-spacer' }),
      iconButton('gear', t('设置'), () => callbacks.onSettings())),
  );

  // Tree
  const tree = h('div', { class: 'explorer-tree', onscroll: (event: Event) => {
    scrollTop = (event.target as HTMLElement).scrollTop;
  } });
  tree.addEventListener('contextmenu', (event) => {
    event.preventDefault();
    contextMenu(event.clientX, event.clientY, [
      { label: t('新建文件夹…'), icon: 'folder-plus', onClick: () => callbacks.onCreateFolder(null) },
      { label: t('新建提示词'), icon: 'doc-plus', onClick: () => callbacks.onCreatePrompt(null) },
    ]);
  });
  const filtering = isFiltering();
  const rootSection = h('div', { class: 'tree-root', dataset: { dropTarget: 'root' } });
  const folders = childFolders(null).filter((folder) => !filtering || folderMatches(folder.id));
  for (const folder of folders) {
    rootSection.appendChild(renderFolderRow(folder, 0, callbacks, filtering));
  }
  const rootPrompts = livePrompts()
    .filter((prompt) => prompt.folderID === null && (!filtering || matchesFilter(prompt)));
  for (const prompt of rootPrompts) rootSection.appendChild(renderPromptRow(prompt, 0));
  if (folders.length === 0 && rootPrompts.length === 0) {
    rootSection.appendChild(h('div', { class: 'empty-hint' },
      filtering ? t('没有匹配的提示词') : t('还没有提示词'), filtering ? null : h('br'),
      filtering ? null : h('span', {}, t('点击上面的新建提示词按钮'))));
  }
  enableRootDrop(rootSection);
  tree.appendChild(rootSection);
  element.appendChild(tree);

  // Bottom: tags and trash
  const bottom = h('div', { class: 'explorer-bottom' });
  if (state.explorer.trashExpanded) bottom.appendChild(renderTrashList(callbacks));
  bottom.appendChild(renderTrashRow());
  if (state.explorer.tagsVisible) {
    const tags = renderTagPanel();
    const height = Math.max(90, Math.min(state.prefs?.layout.tagPanelHeight ?? 150,
      Math.max(90, window.innerHeight - 300)));
    tags.style.height = `${height}px`;
    const handle = h('div', { class: 'tag-resize-handle', title: t('拖动调整高度') });
    handle.addEventListener('pointerdown', (event) => {
      event.preventDefault();
      handle.setPointerCapture(event.pointerId);
      const startY = event.clientY;
      const startHeight = tags.clientHeight;
      const move = (next: PointerEvent) => {
        const value = Math.max(90, Math.min(element.clientHeight - 300,
          startHeight + startY - next.clientY));
        tags.style.height = `${value}px`;
      };
      const end = () => {
        handle.removeEventListener('pointermove', move);
        handle.removeEventListener('pointerup', end);
        void saveLayout({ tagPanelHeight: tags.clientHeight });
      };
      handle.addEventListener('pointermove', move);
      handle.addEventListener('pointerup', end);
    });
    bottom.append(handle, tags);
  }
  element.appendChild(bottom);

  requestAnimationFrame(() => { tree.scrollTop = scrollTop; });
  return element;
}

function logoMark(): SVGSVGElement {
  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  svg.setAttribute('viewBox', '0 0 32 32');
  svg.setAttribute('width', '22');
  svg.setAttribute('height', '22');
  svg.innerHTML = `
    <rect x="4" y="6" width="24" height="20" rx="5" fill="currentColor" opacity=".16"/>
    <path d="M9 11h14M9 16h11M9 21h7" stroke="currentColor" stroke-width="2.2" stroke-linecap="round"/>
    <circle cx="23.5" cy="20.5" r="3.5" fill="currentColor"/>`;
  return svg;
}

function actionButton(name: string, label: string, onClick: () => void, active = false): HTMLElement {
  const element = h('button', {
    class: `explorer-action${active ? ' active' : ''}`, title: label, type: 'button',
    'aria-label': label, onclick: onClick,
  }, icon(name, 17));
  return element;
}

function livePrompts(): Prompt[] {
  return state.library.prompts.filter((prompt) => prompt.deletedAt === null);
}

function childFolders(parentID: string | null): Folder[] {
  return state.library.folders
    .filter((folder) => folder.parentID === parentID)
    .sort((a, b) => a.name.localeCompare(b.name, 'zh-Hans'));
}

function promptsIn(folderID: string): Prompt[] {
  return livePrompts()
    .filter((prompt) => prompt.folderID === folderID)
    .sort((a, b) => a.title.localeCompare(b.title, 'zh-Hans'));
}

function isFiltering(): boolean {
  return state.explorer.search.trim().length > 0 || state.explorer.selectedTags.size > 0;
}

function matchesFilter(prompt: Prompt): boolean {
  if (prompt.deletedAt !== null) return false;
  if (state.explorer.selectedTags.size > 0) {
    const tags = tagList(prompt.tags);
    if (!tags.some((tag) => state.explorer.selectedTags.has(tag))) return false;
  }
  const query = state.explorer.search.trim().toLowerCase();
  if (!query) return true;
  // macOS searches title, body and tags; summary is not part of the filter.
  return [prompt.title, prompt.body, prompt.tags]
    .some((value) => value.toLowerCase().includes(query));
}

function folderMatches(folderID: string): boolean {
  if (promptsIn(folderID).some(matchesFilter)) return true;
  return childFolders(folderID).some((child) => folderMatches(child.id));
}

function renderFolderRow(
  folder: Folder, depth: number, callbacks: ExplorerCallbacks, forceExpanded = false,
): HTMLElement {
  const expanded = forceExpanded || state.explorer.expanded.has(folder.id);
  const selected = state.explorer.selectedFolderID === folder.id &&
    state.explorer.selectedPromptID === null;
  const container = h('div', { class: 'tree-folder' });
  const row = h('div', {
    class: `tree-row folder-row${selected ? ' selected' : ''}`,
    style: `padding-left:${8 + depth * 14}px`,
    draggable: 'true',
    dataset: { dropTarget: `folder:${folder.id}` },
    onclick: (event: Event) => {
      event.stopPropagation();
      state.explorer.selectedFolderID = folder.id;
      state.explorer.selectedPromptID = null;
      if (state.explorer.expanded.has(folder.id)) state.explorer.expanded.delete(folder.id);
      else state.explorer.expanded.add(folder.id);
      notify();
    },
    oncontextmenu: (event: MouseEvent) => {
      event.preventDefault();
      event.stopPropagation();
      showFolderMenu(event, folder, callbacks);
    },
    ondragstart: (event: DragEvent) => {
      event.dataTransfer?.setData('text/plain', `folder:${folder.id}`);
      event.dataTransfer?.setData('application/x-promptshelf', `folder:${folder.id}`);
      if (event.dataTransfer) event.dataTransfer.effectAllowed = 'move';
    },
  },
  h('span', { class: 'chevron' }, icon(expanded ? 'down' : 'right', 12)),
  icon(expanded ? 'folder-open' : 'folder', 15),
  h('span', { class: 'row-title' }, folder.name),
  h('span', { class: 'row-count' }, String(promptsIn(folder.id).length + childFolders(folder.id).length)));
  enableDrop(row, async (payload) => {
    await handleDrop(payload, folder.id);
  });
  container.appendChild(row);
  if (expanded) {
    const children = childFolders(folder.id)
      .filter((child) => !forceExpanded || folderMatches(child.id));
    for (const child of children) {
      container.appendChild(renderFolderRow(child, depth + 1, callbacks, forceExpanded));
    }
    const prompts = promptsIn(folder.id)
      .filter((prompt) => !forceExpanded || matchesFilter(prompt));
    for (const prompt of prompts) {
      container.appendChild(renderPromptRow(prompt, depth + 1));
    }
  }
  return container;
}

function renderPromptRow(prompt: Prompt, depth: number): HTMLElement {
  const active = state.explorer.selectedPromptID === prompt.id;
  const row = h('div', {
    class: `tree-row prompt-row${active ? ' active' : ''}`,
    style: `padding-left:${8 + depth * 14 + 16}px`,
    draggable: 'true',
    dataset: { promptID: prompt.id },
    onclick: (event: Event) => {
      event.stopPropagation();
      state.explorer.selectedPromptID = prompt.id;
      state.explorer.selectedFolderID = prompt.folderID;
      void choosePrompt(prompt.id);
    },
    ondragstart: (event: DragEvent) => {
      event.dataTransfer?.setData('text/plain', `prompt:${prompt.id}`);
      event.dataTransfer?.setData('application/x-promptshelf', `prompt:${prompt.id}`);
      if (event.dataTransfer) event.dataTransfer.effectAllowed = 'copyMove';
    },
    oncontextmenu: (event: MouseEvent) => {
      event.preventDefault();
      event.stopPropagation();
      showPromptMenu(event, prompt);
    },
  },
  icon('file', 14),
  h('span', { class: 'row-title' }, prompt.title || t('未命名提示词')),
  prompt.version > 0 ? h('span', { class: 'row-badge' }, `v${prompt.version}`) : null);
  // Dropping onto a prompt moves the payload into that prompt's folder.
  enableDrop(row, async (payload) => handleDrop(payload, prompt.folderID));
  attachHoverPreview(row, prompt);
  return row;
}

function renderTagPanel(): HTMLElement {
  const tags = promptTagsPresent();
  const counts = new Map<string, number>();
  for (const prompt of livePrompts()) {
    for (const tag of tagList(prompt.tags)) counts.set(tag, (counts.get(tag) ?? 0) + 1);
  }
  const panel = h('div', { class: 'tag-panel' },
    h('div', { class: 'tag-panel-head' },
      h('span', {}, t('标签筛选')),
      state.explorer.selectedTags.size
        ? h('button', {
          class: 'link-btn', onclick: () => {
            state.explorer.selectedTags.clear();
            notify();
          },
        }, t('清除'))
        : null),
    h('div', { class: 'tag-cloud' },
      ...(tags.length ? tags.map((tag) => {
        const selected = state.explorer.selectedTags.has(tag);
        return h('button', {
          class: `tag-chip${selected ? ' selected' : ''}`,
          style: `--tag-color:${tagColor(tag)}`,
          onclick: () => {
            if (selected) state.explorer.selectedTags.delete(tag);
            else state.explorer.selectedTags.add(tag);
            notify();
          },
        }, tag, h('span', {}, String(counts.get(tag) ?? 0)));
      }) : [h('span', { class: 'muted small' }, t('还没有标签'))])));
  return panel;
}

function renderTrashRow(): HTMLElement {
  const total = state.library.trashedFolders.length +
    state.library.prompts.filter((prompt) => prompt.deletedAt !== null).length;
  const rootCount = state.library.trashedFolders.filter((folder) =>
    folder.trashRootID === folder.id).length +
    state.library.prompts.filter((prompt) =>
      prompt.deletedAt !== null && prompt.trashFolderID === null).length;
  return h('button', {
    class: `trash-row${state.explorer.trashExpanded ? ' open' : ''}`,
    onclick: () => {
      state.explorer.trashExpanded = !state.explorer.trashExpanded;
      notify();
    },
    oncontextmenu: (event: MouseEvent) => {
      event.preventDefault();
      contextMenu(event.clientX, event.clientY, [
        {
          label: t('清空垃圾桶'), icon: 'trash', danger: true, disabled: total === 0,
          onClick: async () => {
            if (!await confirmDialog(t('清空垃圾桶？'),
              t('垃圾桶中的 %lld 个条目会被永久删除，无法恢复。', total),
              t('全部永久删除'), true)) return;
            try {
              state.library = await api.purgeAllTrash();
              notify();
            } catch (error) {
              toast(errorMessage(error), 'error');
            }
          },
        },
      ]);
    },
  }, icon('trash', 15), h('span', {}, t('垃圾桶')), h('span', { class: 'row-count' }, String(rootCount)));
}

function renderTrashList(callbacks: ExplorerCallbacks): HTMLElement {
  const list = h('div', { class: 'trash-list' });
  const roots = state.library.trashedFolders
    .filter((folder) => folder.trashRootID === folder.id)
    .sort((a, b) => a.name.localeCompare(b.name, 'zh-Hans'));
  if (roots.length === 0 && state.library.prompts.every((prompt) => prompt.deletedAt === null)) {
    list.appendChild(h('div', { class: 'empty-hint small' }, t('垃圾桶是空的')));
    return list;
  }
  for (const root of roots) {
    list.appendChild(trashFolderNode(root, 0, callbacks));
  }
  for (const prompt of state.library.prompts.filter((item) =>
    item.deletedAt !== null && item.trashFolderID === null)) {
    list.appendChild(trashPromptRow(prompt, 0));
  }
  return list;
}

function trashFolderNode(folder: Folder, depth: number, callbacks: ExplorerCallbacks): HTMLElement {
  const expanded = !collapsedTrashFolders.has(folder.id);
  const hasChildren = state.library.trashedFolders.some((item) => item.parentID === folder.id) ||
    state.library.prompts.some((item) => item.deletedAt !== null && item.folderID === folder.id);
  const node = h('div', {},
    h('div', {
      class: 'tree-row trash-row-item',
      style: `padding-left:${8 + depth * 12}px`,
      onclick: () => {
        if (!hasChildren) return;
        if (collapsedTrashFolders.has(folder.id)) collapsedTrashFolders.delete(folder.id);
        else collapsedTrashFolders.add(folder.id);
        notify();
      },
      oncontextmenu: (event: MouseEvent) => {
        event.preventDefault();
        event.stopPropagation();
        const isRoot = folder.trashRootID === folder.id;
        if (!isRoot) {
          contextMenu(event.clientX, event.clientY, [
            { label: t('随顶层文件夹一起恢复或删除'), disabled: true },
          ]);
          return;
        }
        contextMenu(event.clientX, event.clientY, [
          {
            label: t('恢复文件夹'), icon: 'restore',
            onClick: async () => {
              try {
                state.library = await api.restoreFolder(folder.id);
                notify();
              } catch (error) {
                toast(errorMessage(error), 'error');
              }
            },
          },
          {
            label: t('永久删除文件夹'), icon: 'trash', danger: true,
            onClick: async () => {
              if (!await confirmDialog(t('永久删除这个文件夹？'),
                t('文件夹及其中的提示词会被永久删除，无法恢复。'),
                t('永久删除'), true)) return;
              try {
                state.library = await api.purgeFolder(folder.id);
                notify();
              } catch (error) {
                toast(errorMessage(error), 'error');
              }
            },
          },
        ]);
      },
    },
    h('span', { class: 'chevron', style: hasChildren ? '' : 'opacity:0' },
      icon(expanded ? 'down' : 'right', 11)),
    icon('folder', 14), h('span', { class: 'row-title' }, folder.name)));
  if (expanded) {
    for (const child of state.library.trashedFolders.filter((item) => item.parentID === folder.id)) {
      node.appendChild(trashFolderNode(child, depth + 1, callbacks));
    }
    for (const prompt of state.library.prompts.filter((item) =>
      item.deletedAt !== null && item.folderID === folder.id)) {
      node.appendChild(trashPromptRow(prompt, depth + 1));
    }
  }
  void callbacks;
  return node;
}

function trashPromptRow(prompt: Prompt, depth: number): HTMLElement {
  return h('div', {
    class: 'tree-row trash-row-item',
    style: `padding-left:${8 + depth * 12 + 16}px`,
    oncontextmenu: (event: MouseEvent) => {
      event.preventDefault();
      const inFolder = prompt.trashFolderID !== null;
      contextMenu(event.clientX, event.clientY, [
        {
          label: inFolder ? t('恢复需还原所属文件夹') : t('恢复提示词'),
          icon: 'restore', disabled: inFolder,
          onClick: async () => {
            try {
              state.library = await api.restorePrompt(prompt.id);
              notify();
            } catch (error) {
              toast(errorMessage(error), 'error');
            }
          },
        },
        {
          label: t('永久删除'), icon: 'trash', danger: true,
          onClick: async () => {
            if (!await confirmDialog(t('永久删除这个提示词及全部版本？'),
              t('此操作无法恢复。'), t('永久删除'), true)) return;
            try {
              state.library = await api.deletePrompt(prompt.id);
              notify();
            } catch (error) {
              toast(errorMessage(error), 'error');
            }
          },
        },
      ]);
    },
  }, icon('file', 13), h('span', { class: 'row-title' }, prompt.title || t('未命名提示词')));
}

function showFolderMenu(event: MouseEvent, folder: Folder, callbacks: ExplorerCallbacks): void {
  contextMenu(event.clientX, event.clientY, [
    { label: t('新建提示词'), icon: 'doc-plus', onClick: () => callbacks.onCreatePrompt(folder.id) },
    { label: t('新建子文件夹…'), icon: 'folder-plus', onClick: () => callbacks.onCreateFolder(folder.id) },
    { separator: true, label: '' },
    { label: t('重命名…'), icon: 'pencil', onClick: () => callbacks.onRenameFolder(folder) },
    { label: t('删除文件夹'), icon: 'trash', danger: true, onClick: async () => {
      if (!await confirmDialog(t('将文件夹移入垃圾桶？'),
        t('文件夹、子文件夹和其中的提示词会一起进入垃圾桶，可从垃圾桶整体恢复。'),
        t('移入垃圾桶'), true)) return;
      try {
        await trashFolderWithPanes(folder.id);
        if (state.explorer.selectedFolderID === folder.id) state.explorer.selectedFolderID = null;
        notify();
      } catch (error) {
        toast(errorMessage(error), 'error');
      }
    } },
  ]);
}

function showPromptMenu(event: MouseEvent, prompt: Prompt): void {
  const workbenchOpen = state.right.page === 'workbench' || state.right.detached.has('workbench');
  const items: Parameters<typeof contextMenu>[2] = [
    { label: t('复制提示词'), icon: 'copy', onClick: async () => {
      try {
        await api.copyPrompt(prompt.id);
        toast(t('已复制到剪贴板'), 'success', 1600);
      } catch (error) {
        toast(errorMessage(error), 'error');
      }
    } },
    workbenchOpen
      ? { label: t('加入第一个空模块'), icon: 'grid', onClick: () => {
        void addPromptToFirstEmptyModule(prompt);
      } }
      : null,
    { label: t('在右侧新窗格打开'), icon: 'grid', onClick: () => void splitPrompt(prompt.id) },
    { separator: true, label: '' },
    {
      label: t('删除整个提示词'), icon: 'trash', danger: true,
      onClick: async () => {
        try {
          await trashPromptWithPanes(prompt.id);
          if (state.explorer.selectedPromptID === prompt.id) state.explorer.selectedPromptID = null;
          notify();
        } catch (error) {
          toast(errorMessage(error), 'error');
        }
      },
    },
  ].filter(Boolean) as Parameters<typeof contextMenu>[2];
  contextMenu(event.clientX, event.clientY, items);
}

function attachHoverPreview(row: HTMLElement, prompt: Prompt): void {
  let timer: number | undefined;
  const tags = tagList(prompt.tags);
  const card = h('div', { class: 'hover-card' },
    h('div', { class: 'hover-title' }, prompt.title || t('未命名提示词')),
    tags.length
      ? h('div', { class: 'hover-tags' }, ...tags.map((tag) =>
        h('span', { class: 'mini-tag', style: `--tag-color:${tagColor(tag)}` }, tag)))
      : h('div', { class: 'hover-summary muted' }, t('暂无标签')),
    h('div', { class: 'hover-summary' }, prompt.summary || t('暂无简介')),
    h('div', { class: 'hover-meta' },
      prompt.author ? h('span', {}, t('作者：%@', prompt.author)) : null,
      h('span', {}, formatTime(prompt.updatedAt))));
  row.addEventListener('mouseenter', () => {
    timer = window.setTimeout(() => {
      if (!row.isConnected) return;
      document.body.appendChild(card);
      const rect = row.getBoundingClientRect();
      let left = rect.right + 10;
      if (left + card.offsetWidth > window.innerWidth - 8) {
        left = rect.left - card.offsetWidth - 10;
      }
      card.style.left = `${Math.max(8, left)}px`;
      card.style.top = `${Math.max(8, Math.min(rect.top, window.innerHeight - card.offsetHeight - 12))}px`;
      requestAnimationFrame(() => card.classList.add('visible'));
    }, 420);
  });
  row.addEventListener('mouseleave', () => {
    window.clearTimeout(timer);
    card.remove();
  });
}

function enableRootDrop(element: HTMLElement): void {
  element.addEventListener('dragover', (event) => {
    event.preventDefault();
    element.classList.add('drop-active');
  });
  element.addEventListener('dragleave', (event) => {
    if (event.target === element) element.classList.remove('drop-active');
  });
  element.addEventListener('drop', async (event) => {
    event.preventDefault();
    element.classList.remove('drop-active');
    const payload = event.dataTransfer?.getData('application/x-promptshelf') ||
      event.dataTransfer?.getData('text/plain') || '';
    if (!payload) return;
    await handleDrop(payload, null);
  });
}

function enableDrop(element: HTMLElement, handler: (payload: string) => Promise<void>): void {
  element.addEventListener('dragover', (event) => {
    event.preventDefault();
    event.stopPropagation();
    element.classList.add('drop-target');
  });
  element.addEventListener('dragleave', () => element.classList.remove('drop-target'));
  element.addEventListener('drop', async (event) => {
    event.preventDefault();
    event.stopPropagation();
    element.classList.remove('drop-target');
    const payload = event.dataTransfer?.getData('application/x-promptshelf') ||
      event.dataTransfer?.getData('text/plain') || '';
    if (payload) await handler(payload);
  });
}

async function handleDrop(payload: string, targetFolderID: string | null): Promise<void> {
  try {
    if (payload.startsWith('folder:')) {
      const folderID = payload.slice('folder:'.length);
      if (folderID === targetFolderID) return;
      state.library = await api.moveFolder(folderID, targetFolderID);
    } else if (payload.startsWith('prompt:')) {
      const promptID = payload.slice('prompt:'.length);
      state.library = await api.movePrompt(promptID, targetFolderID);
    }
    if (targetFolderID) state.explorer.expanded.add(targetFolderID);
    notify();
  } catch (error) {
    toast(errorMessage(error), 'error');
  }
}
