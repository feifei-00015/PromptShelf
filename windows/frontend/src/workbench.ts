import { api, errorMessage } from './api';
import { t } from './i18n';
import { renderPlaceholderContent } from './placeholder';
import { createPlaceholderEditor } from './placeholder';
import {
  choosePrompt, notify, persistWorkbenchQuietly, promptByID, setWorkbench, state,
} from './state';
import type { Prompt, WorkbenchModule, WorkbenchPreview, WorkbenchState } from './types';
import { confirmDialog, contextMenu, h, icon, mount, showModal, toast } from './ui';

// Workbench: cards are copies. Editing a card never writes back to its source
// prompt. Structural operations go through Go so group/order invariants live in
// one implementation.

const undoStack: WorkbenchState[] = [];
let previewEdits: Record<string, string> = {};

export function renderWorkbenchPanel(): HTMLElement {
  const panel = h('div', { class: 'workbench-panel' });
  panel.appendChild(h('div', { class: 'workbench-toolbar' },
    h('button', {
      class: 'btn ghost small', title: t('生成预览'), dataset: { action: 'preview' },
      disabled: combinedBody().length === 0,
      onclick: () => openWorkbenchPreview(),
    }, icon('eye', 14), t('生成预览')),
    h('span', { class: 'spacer' }),
    state.workbench.cards.length
      ? h('span', { class: 'muted small' }, t('%lld 张', state.workbench.cards.length))
      : null,
    h('button', { class: 'btn ghost small', title: t('新建空模块'), onclick: () => void addCard() }, icon('plus', 14)),
    h('button', {
      class: 'btn ghost small', title: t('撤销上一次结构调整'),
      disabled: undoStack.length === 0,
      onclick: () => void undo(),
    }, icon('restore', 14)),
    h('button', {
      class: 'btn ghost small', title: t('更多操作'),
      onclick: (event: MouseEvent) => contextMenu(event.clientX, event.clientY, [
        { label: t('复制纯文本'), icon: 'copy', disabled: !combinedBody(), onClick: () => void copyCombined() },
        { label: t('另存为新提示词…'), icon: 'save', disabled: !combinedBody(), onClick: () => openWorkbenchSaveDialog() },
        { label: t('从提示词添加'), icon: 'file', onClick: () => openPromptPicker() },
        { label: t('全部展开'), icon: 'expand', onClick: () => void runAction(api.workbenchSetCollapsed(false)) },
        { label: t('全部收起'), icon: 'collapse', onClick: () => void runAction(api.workbenchSetCollapsed(true)) },
      ]),
    }, icon('more', 14)),
    h('button', {
      class: 'btn ghost small', title: t('清空工作台'),
      disabled: state.workbench.cards.length === 0,
      onclick: () => void clearWorkbench(),
    }, icon('trash', 14))));

  const list = h('div', { class: 'workbench-list' });
  list.addEventListener('dragover', (event: DragEvent) => {
    const types = event.dataTransfer?.types ?? [];
    if (!types.includes('application/x-promptshelf') && !types.includes('text/plain')) return;
    if ((event.target as HTMLElement).closest('.wb-card, .wb-group')) return;
    event.preventDefault();
    list.classList.add('drop-active');
  });
  list.addEventListener('dragleave', (event: DragEvent) => {
    if (event.target === list) list.classList.remove('drop-active');
  });
  list.addEventListener('drop', (event: DragEvent) => {
    if ((event.target as HTMLElement).closest('.wb-card, .wb-group')) return;
    list.classList.remove('drop-active');
    const payload = event.dataTransfer?.getData('application/x-promptshelf') ||
      event.dataTransfer?.getData('text/plain') || '';
    if (!payload.startsWith('prompt:')) return;
    event.preventDefault();
    const prompt = promptByID(payload.slice(7));
    if (prompt) void addPromptCard(prompt.id);
  });
  if (state.workbench.cards.length === 0) {
    list.appendChild(h('div', { class: 'panel-empty' },
      icon('grid', 30),
      h('p', {}, t('工作台还是空的')),
      h('p', { class: 'muted small' }, t('新建空模块，或把左侧的提示词拖进来。')),
      h('button', { class: 'btn soft small', onclick: () => void addCard() }, t('新建空模块'))));
  } else {
    renderCards(list);
  }
  panel.appendChild(list);
  return panel;
}

function combinedBody(): string {
  return state.workbench.cards.map((card) => card.body).filter(Boolean).join('\n\n');
}

async function clearWorkbench(): Promise<void> {
  if (!await confirmDialog(t('清空工作台？'),
    t('所有模块和编组都会被清空，提示词本身不会受影响。'), t('清空'), true)) return;
  await runAction(api.saveWorkbench({ cards: [] }));
}

function renderCards(container: HTMLElement): void {
  const cards = state.workbench.cards;
  let index = 0;
  while (index < cards.length) {
    const card = cards[index];
    if (card.groupID && groupRun(cards, index).length > 1) {
      const run = groupRun(cards, index);
      container.appendChild(renderGroup(card.groupID, run));
      index += run.length;
    } else {
      container.appendChild(renderCard(card, index));
      index += 1;
    }
  }
}

function groupRun(cards: WorkbenchModule[], start: number): WorkbenchModule[] {
  const groupID = cards[start].groupID;
  if (!groupID) return [cards[start]];
  const run: WorkbenchModule[] = [];
  for (let index = start; index < cards.length && cards[index].groupID === groupID; index++) {
    run.push(cards[index]);
  }
  return run;
}

function renderGroup(groupID: string, cards: WorkbenchModule[]): HTMLElement {
  const first = cards[0];
  const selected = cards.every((card) => state.workbenchSelection.has(card.id));
  const box = h('div', {
    class: `wb-group${selected ? ' selected' : ''}`, dataset: { groupID },
    oncontextmenu: (event: MouseEvent) => {
      event.preventDefault();
      event.stopPropagation();
      showGroupMenu(event, groupID, cards);
    },
  },
    h('div', {
      class: 'wb-group-head', draggable: true,
      onclick: (event: MouseEvent) => {
        if ((event.target as HTMLElement).closest('button')) return;
        selectGroupCards(cards, event.ctrlKey || event.metaKey);
      },
      ondragstart: (event: DragEvent) => {
        event.dataTransfer?.setData('application/x-wb-group', groupID);
        if (event.dataTransfer) event.dataTransfer.effectAllowed = 'move';
        setWorkbenchDragImage(event, t('编组 · %lld 张', cards.length), first.color);
      },
      ondragover: (event: DragEvent) => {
        if (event.dataTransfer?.types.includes('application/x-wb-group')) event.preventDefault();
      },
      ondrop: (event: DragEvent) => {
        const source = event.dataTransfer?.getData('application/x-wb-group');
        if (!source || source === groupID) return;
        event.preventDefault();
        void runAction(api.workbenchMoveGroup(source, first.id, false));
      },
    },
    icon('drag', 12),
    icon('grid', 14),
    h('span', { class: 'wb-group-name' }, `${t('编组')} · ${cards.length}`),
    h('span', { class: 'spacer' }),
    h('button', {
      class: 'icon-btn subtle', title: t('解散编组'),
      onclick: () => void runAction(api.workbenchUngroup(groupID)),
    }, icon('close', 12)),
    h('button', {
      class: 'icon-btn subtle', title: t('删除整组'),
      onclick: () => void runAction(api.workbenchDeleteGroup(groupID)),
    }, icon('trash', 12))));
  box.addEventListener('dragover', (event: DragEvent) => {
    const types = event.dataTransfer?.types ?? [];
    if (!types.includes('application/x-promptshelf') && !types.includes('text/plain')) return;
    if ((event.target as HTMLElement).closest('.wb-card')) return;
    event.preventDefault();
    box.classList.add('drop-active');
  });
  box.addEventListener('dragleave', (event: DragEvent) => {
    if (event.target === box) box.classList.remove('drop-active');
  });
  box.addEventListener('drop', (event: DragEvent) => {
    if ((event.target as HTMLElement).closest('.wb-card')) return;
    box.classList.remove('drop-active');
    const payload = event.dataTransfer?.getData('application/x-promptshelf') ||
      event.dataTransfer?.getData('text/plain') || '';
    if (!payload.startsWith('prompt:')) return;
    event.preventDefault();
    event.stopPropagation();
    const prompt = promptByID(payload.slice(7));
    if (!prompt) return;
    const lastIndex = state.workbench.cards.reduce((last, card, index) =>
      card.groupID === groupID ? index : last, -1);
    void addPromptCardAt(prompt.id, lastIndex + 1);
  });
  for (const card of cards) box.appendChild(renderCard(card, state.workbench.cards.indexOf(card)));
  return box;
}

function renderCard(card: WorkbenchModule, index: number): HTMLElement {
  const collapsed = card.collapsed;
  const selected = state.workbenchSelection.has(card.id);
  const editing = state.workbenchEditing.has(card.id);
  const element = h('div', {
    class: `wb-card${collapsed ? ' collapsed' : ''}${selected ? ' selected' : ''}` +
      `${editing ? ' editing' : ''}`,
    style: `--card-color:${card.color}`,
    draggable: !editing,
    dataset: { cardID: card.id, index: String(index) },
    onclick: (event: MouseEvent) => {
      if (editing) return;
      if ((event.target as HTMLElement).closest('button, input, textarea, .pe')) return;
      if (event.ctrlKey || event.metaKey) {
        if (selected) state.workbenchSelection.delete(card.id);
        else state.workbenchSelection.add(card.id);
      } else {
        state.workbenchSelection = new Set([card.id]);
      }
      notify();
    },
    ondragstart: (event: DragEvent) => {
      event.dataTransfer?.setData('application/x-wb-card', card.id);
      event.dataTransfer?.setData('text/plain', `workbench:${card.id}`);
      if (event.dataTransfer) event.dataTransfer.effectAllowed = 'move';
      setWorkbenchDragImage(event, card.name || t('空模块'), card.color);
    },
    oncontextmenu: (event: MouseEvent) => {
      event.preventDefault();
      event.stopPropagation();
      showCardMenu(event, card);
    },
  });

  // Drag/drop placement: top/bottom quarter reorders, the middle dwells 1 second
  // and then groups, matching the "hover to group" interaction.
  let dwell: number | undefined;
  element.addEventListener('dragover', (event: DragEvent) => {
    const types = event.dataTransfer?.types ?? [];
    const hasCard = types.includes('application/x-wb-card');
    const hasGroup = types.includes('application/x-wb-group');
    const hasPrompt = types.includes('text/plain');
    if (!hasCard && !hasGroup && !hasPrompt) return;
    event.preventDefault();
    const rect = element.getBoundingClientRect();
    const ratio = (event.clientY - rect.top) / rect.height;
    element.classList.toggle('drop-before', ratio < 0.25);
    element.classList.toggle('drop-after', ratio > 0.75);
    if (ratio >= 0.25 && ratio <= 0.75) {
      if (!element.classList.contains('drop-group')) {
        if (dwell === undefined) {
          dwell = window.setTimeout(() => element.classList.add('drop-group'), 1000);
        }
      }
    } else {
      window.clearTimeout(dwell);
      dwell = undefined;
      element.classList.remove('drop-group');
    }
  });
  element.addEventListener('dragleave', () => {
    window.clearTimeout(dwell);
    dwell = undefined;
    element.classList.remove('drop-before', 'drop-after', 'drop-group');
  });
  element.addEventListener('drop', (event: DragEvent) => {
    event.preventDefault();
    window.clearTimeout(dwell);
    dwell = undefined;
    const grouped = element.classList.contains('drop-group');
    element.classList.remove('drop-before', 'drop-after', 'drop-group');
    const cardID = event.dataTransfer?.getData('application/x-wb-card');
    const groupID = event.dataTransfer?.getData('application/x-wb-group');
    if (groupID) {
      void runAction(api.workbenchMoveGroup(groupID, card.id, false));
      return;
    }
    const promptPayload = event.dataTransfer?.getData('text/plain');
    if (!cardID && promptPayload?.startsWith('prompt:')) {
      const prompt = promptByID(promptPayload.slice(7));
      if (!prompt) return;
      if (!card.body && card.sourceID === null) {
        void runAction(api.workbenchFillCard(card.id, prompt.id));
      } else {
        const dropRect = element.getBoundingClientRect();
        const before = (event.clientY - dropRect.top) / dropRect.height < 0.5;
        void runAction(api.workbenchAddPrompt(prompt.id, before ? index : index + 1));
      }
      return;
    }
    if (!cardID) return;
    if (grouped) {
      void runAction(api.workbenchGroup(cardID, card.id, true));
      return;
    }
    const rect = element.getBoundingClientRect();
    const after = (event.clientY - rect.top) / rect.height > 0.5;
    void runAction(api.workbenchMove(cardID, card.id, after, false));
  });

  // Header
  const header = h('div', { class: 'wb-head' },
    h('span', { class: 'wb-dot' }),
    h('span', { class: 'wb-title' }, card.name || t('空模块')),
    card.sourceID ? h('span', { class: 'wb-source', title: t('内容来自提示词副本') }, icon('file', 11)) : null,
    h('span', { class: 'spacer' }),
    h('button', {
      class: 'icon-btn subtle', title: collapsed ? t('展开') : t('收起'),
      onclick: (event: MouseEvent) => { event.stopPropagation(); void runAction(api.workbenchToggleCollapse(card.id)); },
    }, icon(collapsed ? 'expand' : 'collapse', 12)),
    h('button', {
      class: 'icon-btn subtle', title: editing ? t('完成') : t('编辑'),
      onclick: (event: MouseEvent) => {
        event.stopPropagation();
        if (editing) state.workbenchEditing.delete(card.id);
        else state.workbenchEditing.add(card.id);
        if (editing) persistWorkbenchQuietly();
        notify();
      },
    }, icon(editing ? 'check' : 'pencil', 12)),
    h('button', {
      class: 'icon-btn subtle', title: t('更多'),
      onclick: (event: MouseEvent) => {
        event.stopPropagation();
        const rect = (event.currentTarget as HTMLElement).getBoundingClientRect();
        showCardMenu({ clientX: rect.left, clientY: rect.bottom } as MouseEvent, card);
      },
    }, icon('more', 12)));
  element.appendChild(header);

  if (editing) {
    const body = h('div', { class: 'wb-edit' });
    const editor = createPlaceholderEditor({
      value: card.body, styles: card.styles,
      palette: state.prefs?.placeholderPalette ?? [],
      placeholder: t('卡片正文'),
      minHeight: 100,
      onChange: (value, styles) => {
        const target = state.workbench.cards.find((item) => item.id === card.id);
        if (!target) return;
        target.body = value;
        target.styles = styles;
        persistWorkbenchQuietly();
      },
    });
    body.appendChild(editor.element);
    element.appendChild(body);
  } else {
    const body = h('div', { class: 'wb-body' });
    if (card.body) {
      body.appendChild(renderPlaceholderContent(card.body, card.styles,
        state.prefs?.placeholderPalette ?? []));
    } else {
      body.appendChild(h('span', { class: 'muted' }, t('把提示词拖到这里即可填入')));
    }
    element.appendChild(body);
    if (card.body) {
      element.appendChild(h('div', { class: 'wb-meta' },
        h('span', {}, t('%lld 字', [...card.body].length)),
        h('span', {}, t('%lld 个占位符', (card.body.match(/【[^】]+】/gu) ?? []).length))));
    }
  }
  return element;
}

function setWorkbenchDragImage(event: DragEvent, title: string, color: string): void {
  if (!event.dataTransfer) return;
  const preview = h('div', { class: 'wb-drag-preview', style: `--card-color:${color}` },
    h('span', { class: 'wb-dot' }),
    h('span', { class: 'wb-drag-title' }, title),
    icon('drag', 12));
  preview.style.left = `${Math.max(0, Math.min(event.clientX - 72, window.innerWidth - 144))}px`;
  preview.style.top = `${Math.max(0, Math.min(event.clientY - 14, window.innerHeight - 28))}px`;
  document.body.appendChild(preview);
  event.dataTransfer.setDragImage(preview, 72, 14);
  requestAnimationFrame(() => preview.remove());
}

function showCardMenu(event: MouseEvent, card: WorkbenchModule): void {
  const selected = [...state.workbenchSelection];
  const editing = state.workbenchEditing.has(card.id);
  const grouped = Boolean(card.groupID);
  const items: Parameters<typeof contextMenu>[2] = [
    selected.length >= 2
      ? {
        label: t('编组所选 %lld 张', selected.length), icon: 'grid',
        onClick: () => void runAction(api.workbenchGroupCards(selected)),
      }
      : null,
    selected.length >= 2 ? { separator: true, label: '' } : null,
    {
      label: editing ? t('完成编辑') : t('编辑'), icon: editing ? 'check' : 'pencil',
      onClick: () => {
        if (editing) state.workbenchEditing.delete(card.id);
        else state.workbenchEditing.add(card.id);
        notify();
      },
    },
    editing ? null : {
      label: card.collapsed ? t('展开') : t('收起'), icon: card.collapsed ? 'expand' : 'collapse',
      onClick: () => void runAction(api.workbenchToggleCollapse(card.id)),
    },
    { label: t('复制正文'), icon: 'copy', onClick: () => void copyPlain(card.body) },
    { label: t('复制一张卡片'), icon: 'copy', onClick: () => void runAction(api.workbenchDuplicate(card.id)) },
    grouped
      ? { label: t('移出编组'), icon: 'close', onClick: () => void runAction(api.workbenchUngroupCard(card.id)) }
      : null,
    { separator: true, label: '' },
    {
      label: t('删除'), icon: 'trash', danger: true,
      onClick: () => void runAction(api.workbenchDeleteCard(card.id)),
    },
  ].filter(Boolean) as Parameters<typeof contextMenu>[2];
  contextMenu(event.clientX, event.clientY, items);
}

function showGroupMenu(event: MouseEvent, groupID: string, cards: WorkbenchModule[]): void {
  const selected = cards.every((card) => state.workbenchSelection.has(card.id));
  contextMenu(event.clientX, event.clientY, [
    selected ? null : { label: t('选中整组'), icon: 'check', onClick: () => selectGroupCards(cards, false) },
    { label: t('复制整组'), icon: 'copy', onClick: () => void copyPlain(cards.map((card) => card.body).join('\n\n')) },
    { separator: true, label: '' },
    { label: t('解散编组'), icon: 'close', onClick: () => void runAction(api.workbenchUngroup(groupID)) },
    { label: t('删除整组'), icon: 'trash', danger: true, onClick: () => void runAction(api.workbenchDeleteGroup(groupID)) },
  ].filter(Boolean) as Parameters<typeof contextMenu>[2]);
}

function selectGroupCards(cards: WorkbenchModule[], extend: boolean): void {
  const ids = cards.map((card) => card.id);
  if (extend && ids.every((id) => state.workbenchSelection.has(id))) {
    for (const id of ids) state.workbenchSelection.delete(id);
  } else if (extend) {
    for (const id of ids) state.workbenchSelection.add(id);
  } else {
    state.workbenchSelection = new Set(ids);
  }
  notify();
}

async function copyPlain(text: string): Promise<void> {
  if (!text) return;
  try {
    const analysis = await api.analyzeText(text, [], state.prefs?.placeholderPalette ?? []);
    await api.copyText(analysis.plainText);
    toast(t('已复制到剪贴板'), 'success', 1600);
  } catch (error) {
    toast(errorMessage(error), 'error');
  }
}

async function runAction(promise: Promise<WorkbenchState>): Promise<void> {
  undoStack.push(structuredClone(state.workbench));
  if (undoStack.length > 40) undoStack.shift();
  try {
    await apply(promise);
  } catch (error) {
    undoStack.pop();
    toast(errorMessage(error), 'error');
  }
}

async function apply(promise: Promise<WorkbenchState>): Promise<void> {
  const next = await promise;
  state.workbenchSelection = new Set();
  state.workbenchEditing = new Set();
  setWorkbench(next);
}

async function undo(): Promise<void> {
  const previous = undoStack.pop();
  if (!previous) return;
  state.workbench = previous;
  try {
    await api.saveWorkbench(previous);
  } catch (error) {
    toast(errorMessage(error), 'error');
  }
  notify();
}

async function addPromptCard(promptID: string): Promise<void> {
  await addPromptCardAt(promptID, null);
}

async function addPromptCardAt(promptID: string, index: number | null): Promise<void> {
  try {
    undoStack.push(structuredClone(state.workbench));
    const before = new Set(state.workbench.cards.map((card) => card.id));
    state.workbench = await api.workbenchAddPrompt(promptID, index);
    const added = state.workbench.cards.find((card) => !before.has(card.id));
    state.workbenchSelection = new Set(added ? [added.id] : []);
    notify();
  } catch (error) {
    toast(errorMessage(error), 'error');
  }
}

async function addCard(): Promise<void> {
  try {
    undoStack.push(structuredClone(state.workbench));
    const before = new Set(state.workbench.cards.map((card) => card.id));
    state.workbench = await api.addWorkbenchCard('空模块');
    const added = state.workbench.cards.find((card) => !before.has(card.id));
    state.workbenchSelection = new Set(added ? [added.id] : []);
    notify();
  } catch (error) {
    toast(errorMessage(error), 'error');
  }
}

function openPromptPicker(): void {
  const search = h('input', { class: 'text-input', placeholder: t('搜索提示词') });
  const list = h('div', { class: 'picker-list' });
  const candidates = state.library.prompts.filter((prompt) => prompt.deletedAt === null);
  const renderList = () => {
    const query = search.value.trim().toLowerCase();
    const filtered = candidates.filter((prompt) =>
      !query || prompt.title.toLowerCase().includes(query) || prompt.tags.toLowerCase().includes(query));
    mount(list, ...(filtered.length ? filtered.map((prompt) => h('button', {
      class: 'picker-row',
      onclick: () => {
        (async () => {
          try {
            undoStack.push(structuredClone(state.workbench));
            state.workbench = await api.workbenchAddPrompt(prompt.id);
            notify();
            close();
          } catch (error) {
            toast(errorMessage(error), 'error');
          }
        })();
      },
    }, icon('file', 14), h('span', {}, prompt.title || t('未命名提示词')),
    h('span', { class: 'muted small' }, prompt.tags))) : [h('div', { class: 'empty-hint' }, t('没有匹配的提示词'))]));
  };
  search.addEventListener('input', renderList);
  renderList();
  const { close } = showModal({
    title: t('从提示词添加卡片'),
    subtitle: t('卡片会保存一份副本，之后修改不会影响原提示词。'),
    width: 480,
    body: [search, list],
    actions: [{ label: t('关闭'), variant: 'ghost' }],
  });
}

async function copyCombined(): Promise<void> {
  try {
    const body = state.workbench.cards
      .filter((card) => card.body !== '')
      .map((card) => card.body)
      .join('\n\n');
    const analysis = await api.analyzeText(body, [], state.prefs?.placeholderPalette ?? []);
    await api.copyText(analysis.plainText);
    toast(t('已复制到剪贴板'), 'success', 1600);
  } catch (error) {
    toast(errorMessage(error), 'error');
  }
}

function openWorkbenchSaveDialog(): void {
  const titleInput = h('input', { class: 'text-input', placeholder: t('标题'), maxlength: '100' });
  const tagsInput = h('input', { class: 'text-input', placeholder: t('标签，用逗号分隔') });
  const folderSelect = renderFolderSelect(null);
  const body = state.workbench.cards.filter((card) => card.body !== '')
    .map((card) => card.body).join('\n\n');
  const styles = shiftStyles();
  const error = h('p', { class: 'form-error hidden' });
  showModal({
    title: t('另存为提示词'),
    subtitle: t('生成一条新的草稿，不会提交版本，也不会修改工作台里的卡片。'),
    body: [
      h('label', { class: 'field' }, h('span', {}, t('标题')), titleInput),
      h('label', { class: 'field' }, h('span', {}, t('标签')), tagsInput),
      h('label', { class: 'field' }, h('span', {}, t('文件夹')), folderSelect),
      error,
    ],
    actions: [
      { label: t('取消'), variant: 'ghost' },
      {
        label: t('保存草稿'), variant: 'primary',
        onClick: async () => {
          if (!titleInput.value.trim()) {
            error.textContent = t('请填写标题');
            error.classList.remove('hidden');
            return false;
          }
          try {
            const result = await api.saveWorkbenchAsPrompt(
              titleInput.value.trim(), tagsInput.value, folderSelect.value || null, body, styles,
            );
            state.library = result.library;
            notify();
            window.setTimeout(() => showSavedDraftAlert(result.promptID), 80);
          } catch (saveError) {
            error.textContent = errorMessage(saveError);
            error.classList.remove('hidden');
            return false;
          }
        },
      },
    ],
  });
  requestAnimationFrame(() => titleInput.focus());
}

function shiftStyles() {
  // Offset must count UTF-16 units, not code points, to match the database.
  let utf16 = 0;
  const shifted: { location: number; length: number; color: string }[] = [];
  for (const card of state.workbench.cards) {
    if (!card.body) continue;
    if (utf16 > 0) utf16 += 2;
    for (const style of card.styles) {
      shifted.push({ location: style.location + utf16, length: style.length, color: style.color });
    }
    utf16 += card.body.length;
  }
  return shifted;
}

function renderFolderSelect(selected: string | null): HTMLSelectElement {
  const select = h('select', { class: 'text-input' });
  select.appendChild(h('option', { value: '' }, t('根目录')));
  const walk = (parentID: string | null, depth: number) => {
    const folders = state.library.folders
      .filter((folder) => folder.parentID === parentID)
      .sort((a, b) => a.name.localeCompare(b.name, 'zh-Hans'));
    for (const folder of folders) {
      select.appendChild(h('option', { value: folder.id }, `${'　'.repeat(depth)}${folder.name}`));
      walk(folder.id, depth + 1);
    }
  };
  walk(null, 0);
  if (selected) select.value = selected;
  return select;
}

// MARK: - Preview

function openWorkbenchPreview(): void {
  previewEdits = {};
  let plain = false;
  const body = h('div', { class: 'preview-layout' });
  let current: WorkbenchPreview | null = null;
  const textPanel = h('div', { class: 'preview-paper' });
  const editPanel = h('div', { class: 'preview-edits' });
  const footer = h('div', { class: 'preview-foot' });

  const refresh = async () => {
    try {
      current = await api.previewWorkbench(state.workbench, previewEdits);
      renderPreviewText(textPanel, current, plain);
      renderPreviewEdits(editPanel, current, (name, value) => {
        previewEdits[name] = value;
        void refresh();
      });
      mount(footer,
        h('span', { class: 'muted' }, t('%lld 个模块 · %lld 处占位符',
          current.segments.length, current.placeholders.length)),
        h('span', { class: 'spacer' }),
        h('button', {
          class: 'btn soft small', title: t('只显示纯文本，不显示模块背景色'),
          onclick: () => { plain = !plain; void refresh(); },
        }, icon('eye', 14), plain ? t('显示颜色') : t('纯文本')),
        h('button', {
          class: 'btn soft small', onclick: async () => {
            try {
              const analysis = await api.analyzeText(current?.text ?? '', [], []);
              await api.copyText(analysis.plainText);
              toast(t('已复制到剪贴板'), 'success', 1600);
            } catch (error) {
              toast(errorMessage(error), 'error');
            }
          },
        }, icon('copy', 14), t('复制成品')),
        h('button', {
          class: 'btn primary small', onclick: () => {
            if (!current) return;
            openPreviewSaveDialog(current);
          },
        }, icon('save', 14), t('另存为提示词')));
    } catch (error) {
      textPanel.replaceChildren(h('p', { class: 'form-error' }, errorMessage(error)));
    }
  };

  body.append(textPanel, editPanel);
  showModal({
    title: t('生成预览'),
    subtitle: t('模块之间空一行；占位符后缀会被去掉，替换内容只改【】里的文字。'),
    width: 980,
    body: [body, footer],
    actions: [{ label: t('关闭'), variant: 'primary' }],
  });
  void refresh();
}

function renderPreviewText(container: HTMLElement, preview: WorkbenchPreview, plain = false): void {
  container.classList.toggle('plain', plain);
  if (plain) {
    container.replaceChildren(document.createTextNode(preview.text));
    return;
  }
  const fragment = document.createDocumentFragment();
  let cursor = 0;
  const placeholders = [...preview.placeholders].sort((a, b) => a.range.location - b.range.location);
  for (const segment of preview.segments) {
    const start = segment.range.location;
    const end = start + segment.range.length;
    if (start > cursor) fragment.appendChild(document.createTextNode(preview.text.slice(cursor, start)));
    const wrapper = h('span', { class: 'preview-segment', style: `--segment-color:${segment.color}` });
    let localCursor = start;
    for (const placeholder of placeholders.filter((item) =>
      item.range.location >= start && item.range.location < end)) {
      const pStart = placeholder.range.location;
      const pEnd = pStart + placeholder.range.length;
      if (pStart > localCursor) wrapper.appendChild(document.createTextNode(preview.text.slice(localCursor, pStart)));
      wrapper.appendChild(h('span', {
        class: 'preview-placeholder', style: `color:${placeholder.color}`, title: placeholder.name,
      }, preview.text.slice(pStart, pEnd)));
      localCursor = pEnd;
    }
    if (localCursor < end) wrapper.appendChild(document.createTextNode(preview.text.slice(localCursor, end)));
    fragment.appendChild(wrapper);
    cursor = end;
  }
  if (cursor < preview.text.length) fragment.appendChild(document.createTextNode(preview.text.slice(cursor)));
  container.replaceChildren(fragment);
}

function renderPreviewEdits(
  container: HTMLElement, preview: WorkbenchPreview,
  onChange: (name: string, value: string) => void,
): void {
  const names = new Map<string, number>();
  for (const placeholder of preview.placeholders) {
    names.set(placeholder.name, (names.get(placeholder.name) ?? 0) + 1);
  }
  if (names.size === 0) {
    container.replaceChildren(h('div', { class: 'empty-hint small' }, t('这次拼接没有占位符')));
    return;
  }
  const rows: HTMLElement[] = [h('div', { class: 'section-label' }, t('占位符替换'))];
  for (const [name, count] of names) {
    const input = h('input', {
      class: 'text-input', value: previewEdits[name] ?? '', placeholder: name,
      oninput: () => onChange(name, input.value),
    });
    rows.push(h('div', { class: 'replace-row' },
      h('span', { class: 'replace-name' }, name),
      h('span', { class: 'muted small' }, t('%lld 处', count)),
      input));
  }
  container.replaceChildren(...rows);
}

function openPreviewSaveDialog(preview: WorkbenchPreview): void {
  const titleInput = h('input', { class: 'text-input', placeholder: t('标题'), maxlength: '100' });
  const tagsInput = h('input', { class: 'text-input', placeholder: t('标签，用逗号分隔') });
  const folderSelect = renderFolderSelect(null);
  const error = h('p', { class: 'form-error hidden' });
  showModal({
    title: t('另存为提示词'),
    subtitle: t('成品会保留占位符和颜色，作为新的草稿保存。'),
    body: [
      h('label', { class: 'field' }, h('span', {}, t('标题')), titleInput),
      h('label', { class: 'field' }, h('span', {}, t('标签')), tagsInput),
      h('label', { class: 'field' }, h('span', {}, t('文件夹')), folderSelect),
      error,
    ],
    actions: [
      { label: t('取消'), variant: 'ghost' },
      {
        label: t('保存草稿'), variant: 'primary',
        onClick: async () => {
          if (!titleInput.value.trim()) {
            error.textContent = t('请填写标题');
            error.classList.remove('hidden');
            return false;
          }
          try {
            const result = await api.saveWorkbenchAsPrompt(
              titleInput.value.trim(), tagsInput.value, folderSelect.value || null,
              preview.text, preview.styles,
            );
            state.library = result.library;
            notify();
            window.setTimeout(() => showSavedDraftAlert(result.promptID), 80);
          } catch (saveError) {
            error.textContent = errorMessage(saveError);
            error.classList.remove('hidden');
            return false;
          }
        },
      },
    ],
  });
}

function showSavedDraftAlert(promptID: string): void {
  showModal({
    title: t('已保存为新提示词草稿'),
    body: h('p', { class: 'dialog-message' }, t('工作台内容已另存为一条新的提示词草稿。')),
    actions: [
      {
        label: t('查看新提示词'), variant: 'primary',
        onClick: () => { void choosePrompt(promptID); },
      },
      { label: t('继续编辑工作台'), variant: 'ghost' },
    ],
  });
}

/** macOS fills the first empty module; only add a card when none is empty. */
export function addPromptToFirstEmptyModule(prompt: Prompt): void {
  void (async () => {
    try {
      undoStack.push(structuredClone(state.workbench));
      const empty = state.workbench.cards.find((card) =>
        card.body === '' && card.sourceID === null);
      const before = new Set(state.workbench.cards.map((card) => card.id));
      state.workbench = empty
        ? await api.workbenchFillCard(empty.id, prompt.id)
        : await api.workbenchAddPrompt(prompt.id);
      const target = empty?.id ?? state.workbench.cards.find((card) => !before.has(card.id))?.id;
      state.workbenchSelection = new Set(target ? [target] : []);
      notify();
    } catch (error) {
      toast(errorMessage(error), 'error');
    }
  })();
}
