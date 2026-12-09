import { t } from './i18n';

// Small DOM helpers and shared widgets. No UI framework: the app ships plain
// TypeScript/CSS/SVG so the WebView2 bundle stays small.

export type Child = Node | string | null | undefined | false;
export const EXPLANATION_DELAY_MS = 500;

type Attrs = Record<string, unknown> & {
  class?: string;
  dataset?: Record<string, string>;
  style?: string;
  text?: string;
  html?: string;
};

export function h<K extends keyof HTMLElementTagNameMap>(
  tag: K,
  attrs: Attrs = {},
  ...children: Child[]
): HTMLElementTagNameMap[K] {
  const element = document.createElement(tag);
  for (const [key, value] of Object.entries(attrs)) {
    if (value === undefined || value === null || value === false) continue;
    if (key === 'class') element.className = String(value);
    else if (tag === 'button' && key === 'title') {
      element.dataset.tooltip = String(value);
    }
    else if (key === 'text') element.textContent = String(value);
    else if (key === 'html') element.innerHTML = String(value);
    else if (key === 'style') element.setAttribute('style', String(value));
    else if (key === 'dataset') {
      for (const [dataKey, dataValue] of Object.entries(value as Record<string, string>)) {
        element.dataset[dataKey] = dataValue;
      }
    } else if (key.startsWith('on') && typeof value === 'function') {
      element.addEventListener(key.slice(2).toLowerCase(), value as EventListener);
    } else if (key in element) {
      (element as unknown as Record<string, unknown>)[key] = value;
    } else {
      element.setAttribute(key, String(value));
    }
  }
  append(element, children);
  if (tag === 'button' && element.dataset.tooltip && !element.getAttribute('aria-label')) {
    if (!element.textContent?.trim()) element.setAttribute('aria-label', element.dataset.tooltip);
    else element.setAttribute('aria-description', element.dataset.tooltip);
  }
  return element;
}

export function installTooltips(): void {
  const tip = h('div', { class: 'app-tooltip', role: 'tooltip' });
  document.body.appendChild(tip);
  let timer: number | undefined;
  let active: HTMLElement | null = null;

  const hide = () => {
    window.clearTimeout(timer);
    active = null;
    tip.classList.remove('visible');
  };
  const show = (target: HTMLElement) => {
    if (!target.isConnected || !target.dataset.tooltip) return;
    tip.textContent = target.dataset.tooltip;
    tip.classList.add('visible');
    const rect = target.getBoundingClientRect();
    const top = rect.bottom + tip.offsetHeight + 8 > window.innerHeight
      ? rect.top - tip.offsetHeight - 8 : rect.bottom + 8;
    tip.style.top = `${Math.max(8, top)}px`;
    tip.style.left = `${Math.max(8, Math.min(rect.left + rect.width / 2 - tip.offsetWidth / 2,
      window.innerWidth - tip.offsetWidth - 8))}px`;
  };
  const buttonAt = (target: EventTarget | null) =>
    target instanceof Element ? target.closest<HTMLElement>('button[data-tooltip]') : null;
  document.addEventListener('mouseover', (event) => {
    const target = buttonAt(event.target);
    if (!target || target === active) return;
    hide();
    active = target;
    timer = window.setTimeout(() => show(target), EXPLANATION_DELAY_MS);
  });
  document.addEventListener('mouseout', (event) => {
    const target = buttonAt(event.target);
    if (target && target === active && !target.contains(event.relatedTarget as Node)) hide();
  });
  document.addEventListener('focusin', (event) => {
    const target = buttonAt(event.target);
    if (target) { hide(); active = target; show(target); }
  });
  document.addEventListener('focusout', hide);
  document.addEventListener('click', hide, true);
  document.addEventListener('scroll', hide, true);
}

export function append(parent: Node, children: Child[]): void {
  for (const child of children) {
    if (child === null || child === undefined || child === false) continue;
    parent.appendChild(typeof child === 'string' ? document.createTextNode(child) : child);
  }
}

export function clear(element: Element): void {
  while (element.firstChild) element.removeChild(element.firstChild);
}

export function mount(element: Element, ...children: Child[]): void {
  clear(element);
  append(element, children);
}

const ICONS: Record<string, string> = {
  search: '<circle cx="11" cy="11" r="7"/><path d="m20 20-3.5-3.5"/>',
  plus: '<path d="M12 5v14M5 12h14"/>',
  'doc-plus': '<path d="M6 3h8l4 4v14H6z"/><path d="M14 3v4h4"/><path d="M12 11v6M9 14h6"/>',
  folder: '<path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/>',
  'folder-plus': '<path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/><path d="M12 10.5v5M9.5 13h5"/>',
  'folder-open': '<path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v1H3z"/><path d="M3 10h18l-2 8H5z"/>',
  file: '<path d="M6 3h7l5 5v13H6z"/><path d="M13 3v5h5"/>',
  trash: '<path d="M4 7h16M9 7V4h6v3M7 7l1 14h8l1-14"/><path d="M10 11v6M14 11v6"/>',
  gear: '<circle cx="12" cy="12" r="3"/><path d="M19 12a7 7 0 0 0-.1-1l2-1.5-2-3.4-2.3 1a7 7 0 0 0-1.7-1L14.5 3h-4l-.4 2.6a7 7 0 0 0-1.7 1l-2.3-1-2 3.4L6 11a7 7 0 0 0 0 2l-2 1.5 2 3.4 2.3-1a7 7 0 0 0 1.7 1l.4 2.6h4l.4-2.6a7 7 0 0 0 1.7-1l2.3 1 2-3.4-2-1.5c.1-.3.1-.7.1-1z"/>',
  drive: '<rect x="3" y="4" width="18" height="16" rx="2"/><path d="M3 14h18"/><circle cx="17.5" cy="17.25" r="0.9" fill="currentColor" stroke="none"/>',
  contrast: '<circle cx="12" cy="12" r="8"/><path d="M12 4a8 8 0 0 0 0 16z" fill="currentColor" stroke="none"/>',
  sun: '<circle cx="12" cy="12" r="3.6"/><path d="M12 2v2M12 20v2M4.9 4.9l1.4 1.4M17.7 17.7l1.4 1.4M2 12h2M20 12h2M4.9 19.1l1.4-1.4M17.7 6.3l1.4-1.4"/>',
  moon: '<path d="M20 14.5A8.5 8.5 0 0 1 9.5 4 8.5 8.5 0 1 0 20 14.5z"/>',
  close: '<path d="M6 6l12 12M18 6 6 18"/>',
  chevron: '<path d="m9 6 6 6-6 6"/>',
  copy: '<rect x="9" y="9" width="11" height="11" rx="2"/><path d="M5 15V5a2 2 0 0 1 2-2h8"/>',
  save: '<path d="M5 3h11l3 3v15H5z"/><path d="M8 3v6h8V3M8 21v-7h8v7"/>',
  commit: '<circle cx="12" cy="12" r="3.5"/><path d="M3 12h5.5M15.5 12H21"/>',
  tag: '<path d="M3 12V4h8l10 10-8 8z"/><circle cx="7.5" cy="7.5" r="1.2"/>',
  quote: '<path d="M9 7H5v6h4v4H5M19 7h-4v6h4v4h-4"/>',
  person: '<circle cx="12" cy="8" r="3.5"/><path d="M5 21c.6-4 3.4-6 7-6s6.4 2 7 6"/>',
  history: '<path d="M4 12a8 8 0 1 0 2.3-5.7L4 8.5"/><path d="M4 4v4.5h4.5M12 7v5l3.5 2"/>',
  grid: '<rect x="4" y="4" width="7" height="7" rx="1.5"/><rect x="13" y="4" width="7" height="7" rx="1.5"/><rect x="4" y="13" width="7" height="7" rx="1.5"/><rect x="13" y="13" width="7" height="7" rx="1.5"/>',
  ring: '<circle cx="12" cy="12" r="8"/><circle cx="12" cy="4.5" r="1.4" fill="currentColor" stroke="none"/><circle cx="19" cy="9" r="1.4" fill="currentColor" stroke="none"/><circle cx="17.5" cy="18" r="1.4" fill="currentColor" stroke="none"/><circle cx="6.5" cy="18" r="1.4" fill="currentColor" stroke="none"/><circle cx="5" cy="9" r="1.4" fill="currentColor" stroke="none"/>',
  wifi: '<path d="M2 9a15 15 0 0 1 20 0M5 12a10.5 10.5 0 0 1 14 0M8.5 15a5.3 5.3 0 0 1 7 0"/><circle cx="12" cy="19" r="1" fill="currentColor" stroke="none"/>',
  detach: '<path d="M14 4h6v6M20 4l-8 8"/><path d="M18 14v5a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h5"/>',
  collapse: '<path d="M15 6l-6 6 6 6"/>',
  expand: '<path d="M9 6l6 6-6 6"/>',
  lock: '<rect x="5" y="11" width="14" height="9" rx="2"/><path d="M8 11V8a4 4 0 0 1 8 0v3"/>',
  unlock: '<rect x="5" y="11" width="14" height="9" rx="2"/><path d="M8 11V8a4 4 0 0 1 7.5-2"/>',
  eye: '<path d="M2 12s3.8-6 10-6 10 6 10 6-3.8 6-10 6S2 12 2 12z"/><circle cx="12" cy="12" r="2.6"/>',
  branch: '<circle cx="6" cy="5" r="2"/><circle cx="18" cy="7" r="2"/><circle cx="18" cy="18" r="2"/><path d="M6 7v7a4 4 0 0 0 4 4h6M12 9h4"/>',
  merge: '<circle cx="6" cy="18" r="2"/><circle cx="6" cy="6" r="2"/><circle cx="18" cy="12" r="2"/><path d="M6 8v8M8 12h8"/>',
  archive: '<path d="M3 5h18v4H3zM5 9v11h14V9M10 13h4"/>',
  restore: '<path d="M4 12a8 8 0 1 0 2.3-5.7L4 8.5"/><path d="M4 4v4.5h4.5"/>',
  pencil: '<path d="M4 20l4-1 10-10-3-3L5 16z"/><path d="M14 6l3 3"/>',
  check: '<path d="m5 12 4.5 4.5L19 7"/>',
  down: '<path d="m6 9 6 6 6-6"/>',
  right: '<path d="m9 6 6 6-6 6"/>',
  more: '<circle cx="5" cy="12" r="1.5" fill="currentColor" stroke="none"/><circle cx="12" cy="12" r="1.5" fill="currentColor" stroke="none"/><circle cx="19" cy="12" r="1.5" fill="currentColor" stroke="none"/>',
  drag: '<path d="M8 6h.01M8 12h.01M8 18h.01M16 6h.01M16 12h.01M16 18h.01"/>',
  download: '<path d="M12 3v12M7 10l5 5 5-5M4 20h16"/>',
  upload: '<path d="M12 21V9M7 14l5-5 5 5M4 4h16"/>',
  keyboard: '<rect x="3" y="6" width="18" height="12" rx="2"/><path d="M7 10h.01M11 10h.01M15 10h.01M7 14h.01M11 14h6"/>',
  sparkle: '<path d="M12 3l1.8 5.2L19 10l-5.2 1.8L12 17l-1.8-5.2L5 10l5.2-1.8z"/>',
};

export function icon(name: string, size = 16): SVGSVGElement {
  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  svg.setAttribute('viewBox', '0 0 24 24');
  svg.setAttribute('width', String(size));
  svg.setAttribute('height', String(size));
  svg.setAttribute('fill', 'none');
  svg.setAttribute('stroke', 'currentColor');
  svg.setAttribute('stroke-width', '1.7');
  svg.setAttribute('stroke-linecap', 'round');
  svg.setAttribute('stroke-linejoin', 'round');
  svg.classList.add('icon');
  svg.innerHTML = ICONS[name] ?? ICONS.file;
  return svg;
}

export function button(
  label: string, options: {
    icon?: string; variant?: 'primary' | 'ghost' | 'soft' | 'danger';
    title?: string; disabled?: boolean; onClick?: (event: MouseEvent) => void;
  } = {},
): HTMLButtonElement {
  const element = h('button', {
    class: `btn ${options.variant ?? 'soft'}`,
    title: options.title ?? label,
    type: 'button',
    disabled: options.disabled ?? false,
    onclick: options.onClick ?? (() => {}),
  });
  if (options.icon) element.appendChild(icon(options.icon, 15));
  if (label) element.appendChild(h('span', {}, label));
  return element;
}

export function iconButton(
  name: string, title: string, onClick: (event: MouseEvent) => void, active = false,
): HTMLButtonElement {
  return h('button', {
    class: `icon-btn${active ? ' active' : ''}`, title, type: 'button', onclick: onClick,
  }, icon(name, 16));
}

export function debounce<A extends unknown[]>(fn: (...args: A) => void, delay: number) {
  let handle: number | undefined;
  return (...args: A) => {
    window.clearTimeout(handle);
    handle = window.setTimeout(() => fn(...args), delay);
  };
}

// MARK: - Toasts

let toastContainer: HTMLElement | null = null;

export function toast(message: string, kind: 'info' | 'error' | 'success' = 'info', ms = 3200): void {
  if (!toastContainer) {
    toastContainer = h('div', { class: 'toast-stack' });
    document.body.appendChild(toastContainer);
  }
  const element = h('div', { class: `toast toast-${kind}`, text: message });
  toastContainer.appendChild(element);
  requestAnimationFrame(() => element.classList.add('visible'));
  window.setTimeout(() => {
    element.classList.remove('visible');
    window.setTimeout(() => element.remove(), 220);
  }, ms);
}

// MARK: - Modal

export interface ModalAction {
  label: string;
  variant?: 'primary' | 'ghost' | 'soft' | 'danger';
  onClick?: (close: () => void) => unknown;
  defaultAction?: boolean;
  /** A disabled confirm matches macOS sheets that grey out 确认提交. */
  disabled?: boolean | (() => boolean);
}

export interface ModalOptions {
  title: string;
  subtitle?: string;
  body: Child | Child[];
  actions?: ModalAction[];
  width?: number;
  /** Extra class on the dialog, used by pages with a custom chrome. */
  className?: string;
  onClose?: () => void;
  dismissable?: boolean;
}

const modalStack: Array<() => void> = [];

export function showModal(options: ModalOptions): { close: () => void; element: HTMLElement } {
  const previous = document.activeElement as HTMLElement | null;
  const overlay = h('div', { class: 'modal-overlay' });
  let closed = false;
  const close = () => {
    if (closed) return;
    closed = true;
    overlay.classList.remove('visible');
    window.setTimeout(() => overlay.remove(), 160);
    document.removeEventListener('keydown', onKey, true);
    const index = modalStack.indexOf(close);
    if (index >= 0) modalStack.splice(index, 1);
    options.onClose?.();
    previous?.focus?.();
  };
  const isTop = () => modalStack[modalStack.length - 1] === close;
  const onKey = (event: KeyboardEvent) => {
    if (!isTop()) return;
    if (event.key === 'Escape' && options.dismissable !== false) {
      event.preventDefault();
      event.stopPropagation();
      close();
      return;
    }
    if (event.key !== 'Enter' || event.isComposing || event.ctrlKey || event.metaKey || event.altKey) return;
    const target = event.target;
    if (target instanceof Element && target.closest('button, textarea, select, [contenteditable="true"]')) return;
    if (target instanceof HTMLInputElement && !['text', 'search', 'number', 'url', 'email', 'password'].includes(target.type)) return;
    const defaultButton = actionButtons.find(({ action }) => action.defaultAction)?.element
      ?? actionButtons.find(({ action }) => action.variant === 'primary')?.element
      ?? (actionButtons.length === 1 ? actionButtons[0].element : null);
    if (!defaultButton || defaultButton.disabled) return;
    event.preventDefault();
    event.stopPropagation();
    defaultButton.click();
  };
  modalStack.push(close);
  document.addEventListener('keydown', onKey, true);
  overlay.addEventListener('mousedown', (event) => {
    // macOS sheets do not dismiss on an outside click; only Escape or an
    // explicit action closes them, so a stray click cannot drop form input.
    if (event.target === overlay && options.dismissable === true && isTop()) close();
  });

  const actionButtons: Array<{ action: ModalAction; element: HTMLButtonElement }> = [];
  const actions = (options.actions ?? []).map((action) => {
    const element = button(action.label, {
      variant: action.variant,
      disabled: typeof action.disabled === 'boolean' ? action.disabled : false,
      onClick: async () => {
        if (!action.onClick) {
          close();
          return;
        }
        const result = await action.onClick(close);
        if (result !== false) close();
      },
    });
    actionButtons.push({ action, element });
    return element;
  });
  const refreshActionStates = () => {
    for (const { action, element } of actionButtons) {
      if (action.disabled === undefined) continue;
      element.disabled = typeof action.disabled === 'function' ? action.disabled() : action.disabled;
    }
  };
  const dialog = h('div', {
    class: `modal${options.className ? ` ${options.className}` : ''}`,
    style: `width:${options.width ?? 460}px`,
  },
    h('header', { class: 'modal-head' },
      h('div', {},
        h('h2', {}, options.title),
        options.subtitle ? h('p', { class: 'muted' }, options.subtitle) : null),
      h('button', { class: 'icon-btn', title: '关闭', onclick: close }, icon('close', 16))),
    h('div', { class: 'modal-body' }, ...(Array.isArray(options.body) ? options.body : [options.body])),
    actions.length ? h('footer', { class: 'modal-foot' }, ...actions) : null);
  overlay.appendChild(dialog);
  document.body.appendChild(overlay);
  dialog.addEventListener('input', refreshActionStates);
  dialog.addEventListener('change', refreshActionStates);
  refreshActionStates();
  requestAnimationFrame(() => overlay.classList.add('visible'));
  const firstInput = dialog.querySelector<HTMLElement>('input, textarea, select')
    ?? actionButtons.find(({ action }) => action.defaultAction)?.element
    ?? actionButtons.find(({ action }) => action.variant === 'primary')?.element
    ?? (actionButtons.length === 1 ? actionButtons[0].element : null);
  firstInput?.focus();
  return { close, element: dialog };
}

export function confirmDialog(
  title: string, message: string, confirmLabel = t('确定'), danger = false,
): Promise<boolean> {
  return new Promise((resolve) => {
    let settled = false;
    const finish = (value: boolean) => {
      if (settled) return;
      settled = true;
      resolve(value);
    };
    showModal({
      title,
      body: h('p', { class: 'dialog-message' }, message),
      actions: [
        { label: t('取消'), variant: 'ghost', onClick: () => finish(false) },
        { label: confirmLabel, variant: danger ? 'danger' : 'primary', defaultAction: true,
          onClick: () => finish(true) },
      ],
      onClose: () => finish(false),
    });
  });
}

// MARK: - Context menu

export interface ContextItem {
  label: string;
  icon?: string;
  disabled?: boolean;
  danger?: boolean;
  separator?: boolean;
  onClick?: () => void;
}

let openMenu: HTMLElement | null = null;

export function closeContextMenu(): void {
  openMenu?.remove();
  openMenu = null;
}

export function contextMenu(x: number, y: number, items: ContextItem[]): void {
  closeContextMenu();
  const menu = h('div', { class: 'context-menu' });
  for (const item of items) {
    if (item.separator) {
      menu.appendChild(h('div', { class: 'context-sep' }));
      continue;
    }
    const entry = h('button', {
      class: `context-item${item.danger ? ' danger' : ''}`, type: 'button',
      disabled: item.disabled ?? false,
      onclick: () => {
        closeContextMenu();
        item.onClick?.();
      },
    });
    if (item.icon) entry.appendChild(icon(item.icon, 14));
    entry.appendChild(h('span', {}, item.label));
    menu.appendChild(entry);
  }
  document.body.appendChild(menu);
  const rect = menu.getBoundingClientRect();
  menu.style.left = `${Math.min(x, window.innerWidth - rect.width - 8)}px`;
  menu.style.top = `${Math.min(y, window.innerHeight - rect.height - 8)}px`;
  openMenu = menu;
  window.setTimeout(() => {
    const dismiss = (event: Event) => {
      if (event.type === 'mousedown' && menu.contains(event.target as Node)) return;
      closeContextMenu();
      document.removeEventListener('mousedown', dismiss, true);
      document.removeEventListener('keydown', onKey, true);
      window.removeEventListener('blur', dismiss);
      window.removeEventListener('resize', dismiss);
    };
    const onKey = (event: KeyboardEvent) => {
      if (event.key !== 'Escape') return;
      event.preventDefault();
      dismiss(event);
    };
    document.addEventListener('mousedown', dismiss, true);
    document.addEventListener('keydown', onKey, true);
    window.addEventListener('blur', dismiss, { once: true });
    window.addEventListener('resize', dismiss, { once: true });
  }, 0);
}

// MARK: - Formatting

export function formatTime(seconds: number | null): string {
  if (seconds === null || seconds === undefined) return '';
  const date = new Date(seconds * 1000);
  if (Number.isNaN(date.getTime())) return '';
  const now = new Date();
  const sameYear = date.getFullYear() === now.getFullYear();
  const pad = (value: number) => String(value).padStart(2, '0');
  const time = `${pad(date.getHours())}:${pad(date.getMinutes())}`;
  return sameYear
    ? `${date.getMonth() + 1}/${date.getDate()} ${time}`
    : `${date.getFullYear()}/${date.getMonth() + 1}/${date.getDate()}`;
}

export function escapeHtml(value: string): string {
  return value
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');
}

export function clamp(value: number, min: number, max: number): number {
  return Math.min(max, Math.max(min, value));
}

export function wait(ms: number): Promise<void> {
  return new Promise((resolve) => window.setTimeout(resolve, ms));
}
