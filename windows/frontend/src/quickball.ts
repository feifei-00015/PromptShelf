import { Events } from '@wailsio/runtime';
import { api, errorMessage } from './api';
import { applyTheme, contrastColor, t } from './i18n';
import { notify, promptByID, saveQuickBall, state } from './state';
import type { Prompt, QuickBallItem, QuickBallItemsResult } from './types';
import { h, icon, mount, showModal, toast } from './ui';

// MARK: - Quick ball window

let ringState: QuickBallItemsResult | null = null;
let selectedIndex = 0;
let ringCenter: { x: number; y: number } | null = null;

// The slot number determines its color, including when earlier slots are empty.
export const QUICK_BALL_COLORS = [
  '#E8A23A', '#DE8B3F', '#CF7548', '#BC6151', '#A7525C',
  '#8F4866', '#75436B', '#5B4269', '#434262', '#2F4258',
];

function slotColor(slot: number): string {
  return QUICK_BALL_COLORS[((slot % QUICK_BALL_COLORS.length) + QUICK_BALL_COLORS.length) % QUICK_BALL_COLORS.length];
}

export function mountQuickBallWindow(): void {
  document.documentElement.classList.add('quickball-window');
  const root = document.getElementById('app')!;
  const stage = h('div', { class: 'qb-stage' });
  const pill = h('div', { class: 'qb-pill' });
  root.replaceChildren(stage);
  let closing = false;
  let generation = 0;
  const close = async () => {
    if (closing) return;
    closing = true;
    const current = ++generation;
    ringState = null;
    stage.replaceChildren();
    stage.style.visibility = 'hidden';
    await new Promise<void>((resolve) => {
      requestAnimationFrame(() => requestAnimationFrame(() => resolve()));
    });
    if (current !== generation) return;
    await api.hideQuickBall();
  };

  const load = async (current: number) => {
    try {
      const [result, preferences] = await Promise.all([api.quickBallItems(), api.getPreferences()]);
      if (current !== generation) return;
      applyTheme(preferences.theme);
      ringState = result;
      if (!ringState.enabled) {
        await close();
        return;
      }
      renderRing(stage, pill, close);
      stage.style.visibility = 'visible';
    } catch (error) {
      toast(errorMessage(error), 'error');
    }
  };

  document.addEventListener('keydown', (event) => {
    if (event.key === 'Escape') {
      event.preventDefault();
      void close();
      return;
    }
    if (!ringState) return;
    if (['Tab', 'ArrowRight', 'ArrowDown', 'ArrowLeft', 'ArrowUp'].includes(event.key)) {
      event.preventDefault();
      if (ringState.items.length === 0) return;
      const backwards = event.shiftKey || event.key === 'ArrowLeft' || event.key === 'ArrowUp';
      const delta = backwards ? -1 : 1;
      selectedIndex = (selectedIndex + delta + ringState.items.length) % ringState.items.length;
      updateSelection(stage, selectedIndex);
      updatePill(pill, ringState.items[selectedIndex]);
      return;
    }
    if (event.key === 'Enter') {
      event.preventDefault();
      const item = ringState.items[selectedIndex];
      if (item) void copySlot(item.slot, close);
      return;
    }
    if (/^[0-9]$/.test(event.key)) {
      event.preventDefault();
      const number = event.key === '0' ? 10 : Number(event.key);
      const item = ringState.items.find((entry) => entry.displayNumber === number);
      if (item) void copySlot(item.slot, close);
    }
  });

  window.addEventListener('blur', () => { void close(); });
  document.addEventListener('mousedown', (event) => {
    if ((event.target as HTMLElement).closest('.qb-card, .qb-empty')) return;
    void close();
  });
  Events.On('quickball:close-requested', () => { void close(); });
  Events.On('quickball:opened', (event: { data?: { x: number; y: number } }) => {
    closing = false;
    const current = ++generation;
    selectedIndex = 0;
    ringCenter = event.data ?? null;
    ringState = null;
    stage.replaceChildren();
    stage.style.visibility = 'hidden';
    void load(current);
  });
  window.addEventListener('resize', () => {
    if (ringState?.items.length) positionRingStage(stage, stage.offsetWidth);
  });
}

async function copySlot(slot: number, close: () => Promise<void>): Promise<void> {
  try {
    await api.copyQuickBallSlot(slot);
    await close();
  } catch (error) {
    toast(errorMessage(error), 'error');
  }
}

function renderRing(stage: HTMLElement, pill: HTMLElement, close: () => Promise<void>): void {
  if (!ringState) return;
  const items = ringState.items;
  const count = items.length;
  if (count === 0) {
    stage.classList.add('empty');
    stage.style.cssText = 'left:0;top:0;width:100vw;height:100vh;transform:none';
    stage.replaceChildren(h('div', { class: 'qb-empty' },
      h('div', { class: 'qb-empty-icon' }, icon('ring', 34)),
      h('h2', {}, t('快捷球还没有设置提示词')),
      h('p', { class: 'muted' }, t('在右侧功能区的「快捷球」页面里挑选栏位，或把左侧提示词拖进栏位。')),
      h('button', {
        class: 'btn primary', onclick: async () => {
          await close();
          await api.openPanel('quickBall');
        },
      }, t('去设置'))));
    pill.classList.remove('visible');
    return;
  }

  stage.classList.remove('empty');
  stage.style.cssText = '';
  const cardWidth = 128;
  const radius = count > 2 ? Math.max(170, (cardWidth / 2 + 3) / Math.sin(Math.PI / count)) : 170;
  const size = (radius + 112) * 2 + 40;
  stage.style.width = `${size}px`;
  stage.style.height = `${size}px`;
  positionRingStage(stage, size);
  stage.replaceChildren();
  const centerX = size / 2;
  const centerY = size / 2;
  const selectedItem = items[selectedIndex];
  items.forEach((item, index) => {
    const angle = (360 / count) * index;
    const card = renderRingCard(item, selectedIndex === index);
    const orbit = h('div', {
      class: 'qb-orbit',
      style: `left:${centerX}px;top:${centerY}px;--qb-angle:${angle}deg;` +
        `--qb-counter-angle:${-angle}deg;--qb-offset:${-radius}px;` +
        `--qb-delay:${20 + index * 30}ms;--qb-start-opacity:${index === 0 ? 1 : 0}`,
    }, card);
    orbit.style.zIndex = String(selectedIndex === index ? 1000 : count - index);
    card.addEventListener('mouseenter', () => {
      selectedIndex = index;
      updateSelection(stage, selectedIndex);
      updatePill(pill, items[selectedIndex]);
    });
    card.addEventListener('click', (event) => {
      event.stopPropagation();
      void copySlot(item.slot, close);
    });
    stage.appendChild(orbit);
  });
  stage.appendChild(pill);
  updatePill(pill, selectedItem);
}

function positionRingStage(stage: HTMLElement, size: number): void {
  const scale = Math.min(1, (window.innerWidth - 16) / size, (window.innerHeight - 16) / size);
  const half = size * scale / 2;
  const x = ringCenter?.x ?? window.innerWidth / 2;
  const y = ringCenter?.y ?? window.innerHeight / 2;
  stage.style.left = `${Math.max(half + 8, Math.min(x, window.innerWidth - half - 8))}px`;
  stage.style.top = `${Math.max(half + 8, Math.min(y, window.innerHeight - half - 8))}px`;
  stage.style.setProperty('--qb-scale', String(scale));
}

function renderRingCard(item: QuickBallItem, selected: boolean): HTMLElement {
  const initials = [...item.title.trim()].slice(0, 2).join('').toUpperCase();
  const color = slotColor(item.slot);
  const shape = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  shape.setAttribute('class', 'qb-shape');
  shape.setAttribute('viewBox', '0 0 128 112');
  const defs = document.createElementNS('http://www.w3.org/2000/svg', 'defs');
  const gradient = document.createElementNS('http://www.w3.org/2000/svg', 'linearGradient');
  gradient.setAttribute('id', `qb-gradient-${item.slot}`);
  gradient.setAttribute('x2', '1');
  gradient.setAttribute('y2', '1');
  for (const [offset, opacity] of [['0%', '1'], ['100%', '0.66']]) {
    const stop = document.createElementNS('http://www.w3.org/2000/svg', 'stop');
    stop.setAttribute('offset', offset);
    stop.setAttribute('stop-color', color);
    stop.setAttribute('stop-opacity', opacity);
    gradient.appendChild(stop);
  }
  defs.appendChild(gradient);
  shape.appendChild(defs);
  const path = document.createElementNS('http://www.w3.org/2000/svg', 'path');
  path.setAttribute('d', 'M14 1 H114 Q128 1 125.5 15 L108 101 Q106 111 96 111 H32 Q22 111 20 101 L2.5 15 Q0 1 14 1 Z');
  shape.appendChild(path);
  const content = document.createElementNS('http://www.w3.org/2000/svg', 'g');
  content.setAttribute('class', 'qb-content');
  const iconBackground = document.createElementNS('http://www.w3.org/2000/svg', 'rect');
  iconBackground.setAttribute('x', '35');
  iconBackground.setAttribute('y', '18');
  iconBackground.setAttribute('width', '58');
  iconBackground.setAttribute('height', '58');
  iconBackground.setAttribute('rx', '15');
  iconBackground.setAttribute('fill', `url(#qb-gradient-${item.slot})`);
  const iconLabel = document.createElementNS('http://www.w3.org/2000/svg', 'text');
  iconLabel.setAttribute('class', 'qb-icon-label');
  iconLabel.setAttribute('x', '64');
  iconLabel.setAttribute('y', '49');
  iconLabel.setAttribute('fill', contrastColor(color));
  iconLabel.textContent = initials || '?';
  const number = document.createElementNS('http://www.w3.org/2000/svg', 'text');
  number.setAttribute('class', 'qb-index');
  number.setAttribute('x', '64');
  number.setAttribute('y', '94');
  number.textContent = String(item.displayNumber);
  content.append(iconBackground, iconLabel, number);
  shape.appendChild(content);
  return h('div', {
    class: `qb-card${selected ? ' selected' : ''}`,
  }, shape);
}

function updateSelection(stage: HTMLElement, index: number): void {
  stage.querySelectorAll('.qb-card').forEach((card, cardIndex) => {
    card.classList.toggle('selected', cardIndex === index);
    (card.parentElement as HTMLElement).style.zIndex = String(cardIndex === index ? 1000 :
      (ringState?.items.length ?? 0) - cardIndex);
  });
}

function updatePill(pill: HTMLElement, item: QuickBallItem | undefined): void {
  if (!item) {
    pill.classList.remove('visible');
    return;
  }
  pill.classList.add('visible');
  pill.replaceChildren(
    h('span', { class: 'qb-pill-title' }, item.title),
    h('span', { class: 'qb-pill-hint' }, t('点击复制 · %lld 号', item.displayNumber)));
}

// MARK: - Settings page

export function renderQuickBallSettings(): HTMLElement {
  const panel = h('div', { class: 'quickball-settings' });
  const enabledInput = h('input', {
    type: 'checkbox', checked: state.quickBall.enabled,
    onchange: () => void saveQuickBall(enabledInput.checked, state.quickBall.slots),
  });
  const hotkeyValue = state.prefs?.windowsHotkey ?? 'Ctrl+Alt+Q';
  const hotkeyButton = h('button', {
    class: 'hotkey-button', title: t('点击后按下新的组合键'),
    disabled: !state.quickBall.enabled,
    onclick: () => recordHotkey(hotkeyButton),
  }, icon('keyboard', 15), h('span', {}, hotkeyValue));

  panel.appendChild(h('div', { class: 'settings-section' },
    h('label', { class: 'toggle-row' },
      h('div', {}, h('strong', {}, t('启用快捷球')), h('p', { class: 'muted small' }, t('关闭后全局快捷键不再弹出悬浮球。'))),
      enabledInput)));
  const resetHotkey = h('button', {
    class: 'link-btn', title: t('恢复默认快捷键'),
    disabled: !state.quickBall.enabled || hotkeyValue === 'Ctrl+Alt+Q',
    onclick: async () => {
      try {
        state.prefs = await api.setWindowsHotkey('Ctrl+Alt+Q');
        notify();
      } catch (error) {
        toast(errorMessage(error), 'error', 4000);
      }
    },
  }, t('恢复默认'));
  panel.appendChild(h('div', { class: 'settings-section' },
    h('div', { class: 'section-label' }, t('全局快捷键')),
    h('div', { class: 'inline-group' }, hotkeyButton, resetHotkey),
    state.bootstrap?.hotkeyError
      ? h('p', { class: 'inline-warning' }, icon('lock', 13), state.bootstrap.hotkeyError)
      : h('p', { class: 'muted small' }, t('按这个组合键在鼠标旁唤出；再按一次或 Esc 关闭。'))));

  const slots = h('div', { class: 'slot-grid' });
  for (let index = 0; index < 10; index += 1) {
    const promptID = state.quickBall.slots[index] ?? null;
    const candidate = promptByID(promptID === null ? null : String(promptID));
    const prompt = candidate?.deletedAt === null ? candidate : undefined;
    const color = slotColor(index);
    const cell = h('div', {
      class: `slot${prompt ? ' filled' : ''}`, dataset: { slot: String(index) },
      style: `--slot-color:${color};--slot-contrast:${contrastColor(color)}`,
      ondragover: (event: DragEvent) => {
        if (event.dataTransfer?.types.includes('application/x-promptshelf')) {
          event.preventDefault();
          cell.classList.add('drop');
        }
      },
      ondragleave: () => cell.classList.remove('drop'),
      ondrop: (event: DragEvent) => {
        event.preventDefault();
        cell.classList.remove('drop');
        const payload = event.dataTransfer?.getData('application/x-promptshelf') || '';
        if (!payload.startsWith('prompt:')) return;
        assignSlot(index, payload.slice(7));
      },
      onclick: () => openSlotPicker(index),
    },
    h('span', { class: 'slot-number' }, String(index + 1)),
    h('span', { class: 'slot-text' },
      h('span', { class: 'slot-title' }, prompt?.title || t('未设置')),
      prompt?.body ? h('span', { class: 'slot-subtitle' }, prompt.body.split('\n')[0]) : null),
    prompt
      ? h('button', {
        class: 'slot-clear icon-btn subtle', title: t('清空'),
        onclick: (event: MouseEvent) => {
          event.stopPropagation();
          const slots = [...state.quickBall.slots];
          slots[index] = null;
          void saveQuickBall(state.quickBall.enabled, slots);
        },
      }, icon('close', 11))
      : null,
    icon('right', 12));
    slots.appendChild(cell);
  }
  panel.appendChild(h('div', { class: 'settings-section' },
    h('div', { class: 'slot-section-head' },
      h('strong', {}, t('快捷栏位')),
      h('span', { class: 'muted small' }, t('%lld/10 已设置', state.quickBall.slots.filter((value, index) =>
        value !== null && promptByID(String(value))?.deletedAt === null).length))),
    h('p', { class: 'muted small' }, t('点击选择，或拖动提示词到对应位置完成选择。')),
    slots,
  ));
  panel.appendChild(h('div', { class: 'quickball-help muted small' },
    h('p', {}, t('召唤后：悬停选中，点卡片复制；Tab / Shift+Tab 切换，Enter 复制，数字键直接复制对应栏位。')),
    h('p', {}, t('Esc 或点空白处关闭；复制后切回原来的应用，直接粘贴。'))));
  return panel;
}

function assignSlot(index: number, promptID: string): void {
  const slots = [...state.quickBall.slots];
  slots[index] = promptID ? Number(promptID) : null;
  void saveQuickBall(state.quickBall.enabled, slots);
}

function openSlotPicker(index: number): void {
  const search = h('input', { class: 'text-input', placeholder: t('搜索提示词') });
  const list = h('div', { class: 'picker-list' });
  const candidates = state.library.prompts.filter((prompt) => prompt.deletedAt === null);
  const choose = h('button', {
    class: 'btn danger small', onclick: () => {
      const slots = [...state.quickBall.slots];
      slots[index] = null;
      void saveQuickBall(state.quickBall.enabled, slots);
      close();
    },
  }, t('清空此栏位'));
  const renderList = () => {
    const query = search.value.trim().toLowerCase();
    const filtered = candidates.filter((prompt) =>
      !query || prompt.title.toLowerCase().includes(query) ||
      prompt.body.toLowerCase().includes(query) || prompt.tags.toLowerCase().includes(query));
    mount(list, ...(filtered.length ? filtered.map((prompt) => h('button', {
      class: 'picker-row', onclick: () => {
        assignSlot(index, prompt.id);
        close();
      },
    }, icon('file', 14), h('span', {}, prompt.title || t('未命名提示词')),
    h('span', { class: 'muted small' }, prompt.body.split('\n')[0] || t('（正文为空）')))) :
      [h('div', { class: 'empty-hint' }, t('没有匹配的提示词'))]));
  };
  search.addEventListener('input', renderList);
  renderList();
  const { close } = showModal({
    title: t('选择栏位 %lld 的提示词', index + 1),
    width: 460,
    body: [search, list],
    actions: [{ label: t('关闭'), variant: 'ghost' }, {
      label: t('清空此栏位'), variant: 'danger', onClick: () => {
        const slots = [...state.quickBall.slots];
        slots[index] = null;
        void saveQuickBall(state.quickBall.enabled, slots);
      },
    }],
  });
  void choose;
  requestAnimationFrame(() => search.focus());
}

function recordHotkey(display: HTMLElement): void {
  display.classList.add('recording');
  mount(display, icon('keyboard', 15), h('span', {}, t('请按下新的组合键…')));
  const handler = async (event: KeyboardEvent) => {
    event.preventDefault();
    event.stopPropagation();
    if (event.key === 'Escape') {
      cleanup();
      return;
    }
    if (['Control', 'Alt', 'Shift', 'Meta'].includes(event.key)) return;
    const parts: string[] = [];
    if (event.ctrlKey) parts.push('Ctrl');
    if (event.altKey) parts.push('Alt');
    if (event.shiftKey) parts.push('Shift');
    if (event.metaKey) parts.push('Super');
    if (parts.length === 0) return;
    const key = normalizedKey(event);
    if (!key) return;
    const accelerator = [...parts, key].join('+');
    try {
      const prefs = await api.setWindowsHotkey(accelerator);
      state.prefs = prefs;
      cleanup(accelerator);
      notify();
      toast(t('快捷键已更新'), 'success', 1600);
    } catch (error) {
      cleanup();
      toast(errorMessage(error), 'error', 4000);
    }
  };
  const cleanup = (value?: string) => {
    document.removeEventListener('keydown', handler, true);
    display.classList.remove('recording');
    mount(display, icon('keyboard', 15), h('span', {}, value ?? state.prefs?.windowsHotkey ?? 'Ctrl+Alt+Q'));
  };
  document.addEventListener('keydown', handler, true);
}

function normalizedKey(event: KeyboardEvent): string {
  const key = event.key;
  if (key === ' ') return 'Space';
  if (key.length === 1) return key.toUpperCase();
  if (key.startsWith('Arrow')) return key;
  if (/^F\d{1,2}$/.test(key)) return key;
  if (['Enter', 'Tab', 'Backspace', 'Delete', 'Home', 'End', 'PageUp', 'PageDown'].includes(key)) return key;
  return '';
}

// The explorer's quick ball page needs a prompt list for the drop target hint.
export function quickBallPrompts(): Prompt[] {
  return state.library.prompts.filter((prompt) => prompt.deletedAt === null);
}

