import { api, errorMessage } from './api';
import { t } from './i18n';
import type { SyncIncoming, SyncStatus } from './types';
import { notify, state } from './state';
import { h, icon } from './ui';

let draftKind = 'cloud';
let draftPath = '';

export function renderSyncSettings(): HTMLElement {
  const root = h('div', { class: 'sync-page' });
  let status: SyncStatus | null = null;
  let message = '';
  let initial = true;
  const choices = new Map<string, Set<string>>();

  const refresh = async () => {
    try {
      status = await api.syncStatus();
      if (initial && status.active) { draftKind = status.active.kind; draftPath = status.active.path; }
      initial = false;
      draw();
    } catch (error) { message = errorMessage(error); draw(); }
  };

  const run = async (action: () => Promise<unknown>) => {
    try { message = ''; await action(); await refresh(); }
    catch (error) { message = errorMessage(error); draw(); }
  };

  const draw = () => {
    const kind = h('select', { onchange: (event: Event) => { draftKind = (event.target as HTMLSelectElement).value; } },
      h('option', { value: 'cloud', selected: draftKind === 'cloud' }, t('第三方同步软件')),
      h('option', { value: 'tailscale', selected: draftKind === 'tailscale' }, 'Tailscale'));
    const path = h('input', {
      value: draftPath, placeholder: t('选择本地目录'),
      oninput: (event: Event) => { draftPath = (event.target as HTMLInputElement).value; },
    });
    const form = h('div', { class: 'sync-card' },
      h('h3', {}, t('同步通道')),
      h('label', {}, t('方式'), kind),
      h('div', { class: 'sync-path' }, path,
        h('button', { onclick: () => void (async () => {
          try {
            const chosen = await api.syncChooseDirectory();
            if (chosen) { draftPath = chosen; draw(); }
          } catch (error) { message = errorMessage(error); draw(); }
        })() }, t('选择'))),
      h('div', { class: 'sync-actions' },
        h('button', { onclick: () => void run(() => api.syncConfigure(draftKind, draftPath)) }, t('启用此目录')),
        status?.active ? h('button', { onclick: () => void run(() => api.syncDeactivate()) }, t('暂停')) : null),
      h('p', { class: 'muted small' }, status?.active
        ? `${t('当前')}：${status.active.kind === 'tailscale' ? 'Tailscale' : t('第三方同步软件')} · ${status.active.path}`
        : t('当前未启用同步')),
      ...(status?.channels ?? []).filter((channel) => channel.id !== status?.active?.id).map((channel) =>
        h('button', { class: 'sync-channel', onclick: () => void run(() => {
          draftKind = channel.kind; draftPath = channel.path;
          return api.syncConfigure(channel.kind, channel.path);
        }) },
          `${t('切换到')} ${channel.kind === 'tailscale' ? 'Tailscale' : t('网盘')}：${channel.path}`)));

    root.replaceChildren(
      h('h2', {}, icon('wifi', 21), t('同步')),
      h('p', { class: 'muted small' }, t('两台设备选择同一个共享目录。Tailscale 需要提供目录的设备在线；百度网盘、坚果云等需要本地双向同步文件夹。启用后会自动检查并发布本地改动；只读取已启用的通道。')),
      form,
      h('div', { class: 'sync-actions' },
        h('button', { disabled: !status?.active, onclick: () => void run(async () => {
          const result = await api.syncScan();
          message = `${t('已发布')} ${result.sent} ${t('项，收到')} ${result.received} ${t('项')}`;
        }) }, t('立即检查')),
        h('button', { onclick: () => void refresh() }, t('刷新列表'))),
      ...(message ? [h('p', { class: 'sync-message' }, message)] : []),
      h('h3', {}, t('待处理与异常')),
      ...(status?.incoming.length ? status.incoming.map((item) => renderIncoming(item, choices, run))
        : [h('p', { class: 'muted small' }, t('没有待处理的远端变更'))]),
      h('p', { class: 'muted small' }, t('沿同一修改链的变更会自动接收；双方都修改时需确认，包含不同字段或不同版本节点。工作台和快捷球仍只保存在本机。')),
    );
  };

  void refresh();
  const timer = window.setInterval(() => {
    if (!root.isConnected) { window.clearInterval(timer); return; }
    void refresh();
  }, 5_000);
  return root;
}

function renderIncoming(item: SyncIncoming, choices: Map<string, Set<string>>,
  run: (action: () => Promise<unknown>) => Promise<void>): HTMLElement {
  const card = h('div', { class: 'sync-card' },
    h('div', { class: 'sync-card-head' }, icon(item.status === 'error' ? 'trash' : 'download', 16),
      h('strong', {}, item.title),
      h('span', { class: 'muted small' }, item.status === 'error' ? t('异常') : item.status === 'waiting' ? t('等待前置变更') : item.status === 'conflict' ? t('冲突') : t('待确认'))));
  if (item.status === 'error' || item.status === 'waiting') {
    card.appendChild(h('p', { class: 'sync-error' }, item.reason));
    return card;
  }
  if (item.status === 'conflict' && item.reason) {
    card.appendChild(h('p', { class: 'sync-error' }, item.reason));
  }
  if (item.conflicts.length) {
    const selected = choices.get(item.id) ?? new Set<string>();
    choices.set(item.id, selected);
    for (const field of item.conflicts) {
      const select = h('select', { onchange: (event: Event) => {
        if ((event.target as HTMLSelectElement).value === 'remote') selected.add(field);
        else selected.delete(field);
      } }, h('option', { value: 'local', selected: !selected.has(field) }, t('保留本地')),
      h('option', { value: 'remote', selected: selected.has(field) }, t('采用远端')));
      card.append(h('div', { class: 'sync-diff' },
        h('strong', {}, item.kind === 'graph' ? `${t('版本对象')} ${field.slice(0, 8)}` : field),
        h('p', {}, `${t('共同起点')}：${preview(item.base?.[field])}`),
        h('p', {}, `${t('本地')}：${preview(item.local?.[field])}`),
        h('p', {}, `${t('远端')}：${preview(item.remote?.[field])}`), select));
    }
  } else {
    if (item.status === 'conflict') {
      card.appendChild(h('p', { class: 'muted small' }, `${t('本地')}：${preview(item.local?.body ?? item.local?.name ?? item.local?.title)}`));
    }
    card.appendChild(h('p', { class: 'muted small' }, `${t('远端')}：${preview(item.remote?.body ?? item.remote?.name ?? item.remote?.title)}`));
  }
  card.appendChild(h('div', { class: 'sync-actions' },
        h('button', { onclick: () => void run(async () => {
          if (item.kind === 'prompt') {
            if (item.remote === null && state.panes.length) throw new Error(t('请先关闭编辑窗格，再应用远端删除'));
            const dirty = state.panes.some((pane) => {
              const prompt = state.library.prompts.find((value) => value.id === pane.promptID);
              return !prompt || pane.saveState === 'saving' || pane.title !== prompt.title || pane.body !== prompt.body ||
                pane.tags !== prompt.tags || pane.summary !== prompt.summary || pane.author !== prompt.author ||
                JSON.stringify(pane.styles) !== JSON.stringify(prompt.placeholderStyles);
            });
            if (dirty) throw new Error(t('请先暂存或关闭正在编辑的提示词，再应用远端变更'));
          }
          await api.syncApply(item.id, [...(choices.get(item.id) ?? [])]);
          state.library = await api.getLibrary();
          for (const pane of state.panes) {
            const prompt = state.library.prompts.find((value) => value.id === pane.promptID);
            if (!prompt) continue;
            pane.title = prompt.title; pane.body = prompt.body; pane.tags = prompt.tags;
            pane.summary = prompt.summary; pane.author = prompt.author; pane.styles = prompt.placeholderStyles;
            if (item.kind === 'graph') pane.graph = await api.loadGraph(pane.promptID);
          }
          notify();
        }) }, t('应用结果')),
    h('button', { onclick: () => void run(() => api.syncReject(item.id)) }, t('拒绝整项'))));
  return card;
}

function preview(value: string | undefined): string { return value || '（空）'; }
