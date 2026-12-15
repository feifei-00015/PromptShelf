import { api, errorMessage } from './api';
import { t } from './i18n';
import type { FullSnapshot, SyncIncoming, SyncStatus } from './types';
import { notify, paneHasChanges, paneMetadataChanged, state } from './state';
import { confirmDialog, h } from './ui';

let draftPath = '';

export function resetSyncDraft(): void {
  draftPath = '';
}

export function renderSyncSettings(): HTMLElement {
  const root = h('div', { class: 'sync-page' });
  let status: SyncStatus | null = null;
  let message = '';
  let failedPath = false;
  let initial = true;
  let refreshing = false;
  let fullBusy = false;
  let snapshots: FullSnapshot[] = [];
  let notice = '';
  let pendingExpanded = false;

  const refresh = async () => {
    if (refreshing) return;
    refreshing = true;
    try {
      status = await api.syncStatus();
      snapshots = state.syncEnabled ? await api.syncFullSnapshots() ?? [] : [];
      if (initial) draftPath = status.active?.path ?? '';
      initial = false;
      draw();
      const health = state.syncEnabled && status.active ? (state.syncError && status.health !== 'red' ? 'yellow' : status.health || 'yellow') : null;
      const attention = state.syncEnabled && status.incoming.some((item) => item.status === 'conflict' || item.status === 'error');
      if (state.syncHealth !== health || state.syncAttention !== attention) {
        state.syncHealth = health;
        state.syncAttention = attention;
        notify();
      }
    } catch (error) { message = state.syncEnabled ? errorMessage(error) : ''; draw(); }
    finally { refreshing = false; }
  };

  const run = async (action: () => Promise<unknown>, pathAction = false) => {
    try {
      message = '';
      await action();
      failedPath = false;
      state.syncError = null;
      await refresh();
    } catch (error) {
      message = errorMessage(error);
      if (pathAction) failedPath = true;
      draw();
    }
  };

  const runFull = async (action: () => Promise<FullSnapshot>, success: (item: FullSnapshot) => string) => {
    if (fullBusy) return;
    fullBusy = true;
    message = '';
    notice = '';
    window.dispatchEvent(new Event('promptshelf:sync-full-begin'));
    draw();
    try {
      const item = await action();
      notice = success(item);
      state.library = await api.getLibrary();
      state.workbench = await api.getWorkbench();
      state.quickBall = await api.getQuickBall();
      notify();
      await refresh();
    } catch (error) { message = errorMessage(error); }
    finally {
      fullBusy = false;
      window.dispatchEvent(new Event('promptshelf:sync-full-end'));
      draw();
    }
  };

  const draw = () => {
    const actionable = state.syncEnabled ? status?.incoming.filter((item) => item.status === 'conflict' || item.status === 'error') ?? [] : [];
    const remoteSnapshot = snapshots.find((item) => item.device !== status?.device);
    const selectedHealth = !state.syncEnabled || !draftPath ? '' : failedPath ? 'red'
      : status?.active?.path === draftPath
        ? (state.syncError && status.health !== 'red' ? 'yellow' : status.health)
        : 'yellow';
    const healthText = !state.syncEnabled ? t('同步已关闭') : selectedHealth === 'green' ? t('本机目录可读写，同步检查正常；未验证远端状态')
      : selectedHealth === 'yellow' ? t('目录可访问，同步尚未就绪')
        : selectedHealth === 'red' ? t('同步目录或协议无效') : t('尚未选择目录');
    const logos = h('div', { class: 'sync-logos', 'aria-label': t('同步文件夹') },
      ...[
        ['百度网盘', 'SyncBaidu'], ['坚果云', 'SyncJianguoyun'],
        ['OneDrive', 'SyncOneDrive'], ['Dropbox', 'SyncDropbox'],
        ['Google Drive', 'SyncGoogleDrive'], ['iCloud Drive', 'SyncICloud'],
        ['Syncthing', 'SyncSyncthing'],
      ].map(([name, file]) => h('img', { src: `/sync/${file}.png`, alt: name, title: name, draggable: false })));
    const folder = h('section', { class: 'sync-section' },
      h('h2', {}, t('同步文件夹')),
      h('div', { class: 'sync-card' }, logos,
        h('div', { class: 'sync-path' },
          h('label', { class: 'sync-toggle-row' },
            h('strong', {}, t('启动同步')),
            h('input', { type: 'checkbox', role: 'switch', checked: state.syncEnabled, disabled: fullBusy,
              onchange: (event: Event) => {
                state.syncEnabled = (event.target as HTMLInputElement).checked;
                localStorage.setItem('PromptShelf.syncEnabled', String(state.syncEnabled));
                state.syncHealth = null;
                state.syncAttention = false;
                state.syncError = null;
                message = '';
                notice = '';
                snapshots = [];
                notify();
                if (state.syncEnabled) {
                  window.dispatchEvent(new Event('promptshelf:sync-retry'));
                }
                void refresh();
              } })),
          h('div', { class: 'sync-path-actions' },
            h('button', { type: 'button', disabled: !state.syncEnabled, onclick: () => void (async () => {
              try {
                const chosen = await api.syncChooseDirectory();
                if (chosen) {
                  draftPath = chosen;
                  await run(() => api.syncConfigure(status?.active?.kind ?? 'cloud', chosen), true);
                }
              } catch (error) { message = errorMessage(error); draw(); }
            })() }, t('选择文件夹…')),
            h('button', { type: 'button', disabled: !state.syncEnabled || !status?.active,
              title: t('检查已保存的本机变更和已到达共享目录的远端变更；传输由同步软件负责'),
              onclick: () => {
                window.addEventListener('promptshelf:sync-updated', () => { void refresh(); }, { once: true });
                window.dispatchEvent(new Event('promptshelf:sync-retry'));
              } }, t('立即检查'))),
          h('div', { class: 'sync-path-value' },
            h('span', { class: 'sync-selected-path', title: draftPath }, draftPath || t('尚未选择目录')),
            h('span', { class: `sync-light ${selectedHealth}`, title: healthText, role: 'img', 'aria-label': healthText })),
          h('div', { class: 'sync-path-actions' },
            h('button', { type: 'button', disabled: !state.syncEnabled || !status?.active || fullBusy,
              onclick: () => void (async () => {
                if (state.panes.some((pane) => paneHasChanges(pane) || paneMetadataChanged(pane) || pane.saveState === 'saving')) {
                  message = t('请先暂存正在编辑的提示词'); draw(); return;
                }
                if (!await confirmDialog(t('上传全部提示词？'),
                  t('将以本机全部提示词和版本树生成完整快照。另一台设备需要确认后才会覆盖。'), t('上传完整快照'))) return;
                await runFull(() => api.syncPublishFull(),
                  (item) => t('已上传 %lld 条提示词到本机共享文件夹；请在另一台设备确认覆盖。', item.prompts));
              })() }, t('上传提示词')),
            h('button', { type: 'button', disabled: !state.syncEnabled || !remoteSnapshot || fullBusy,
              onclick: () => void (async () => {
                const item = remoteSnapshot;
                if (!item) return;
                if (state.panes.length) { message = t('请先关闭所有编辑窗格，再覆盖本机内容'); draw(); return; }
                const detail = `${snapshotLabel(item)}。${t('将以 %@ 上传的 %lld 条提示词和 %lld 个版本覆盖本机全部内容。本机独有内容会删除，应用内无法撤销。',
                  item.name || item.device.slice(0, 8), item.prompts, item.revisions)}`;
                if (!await confirmDialog(t('用完整快照覆盖本机？'), detail, t('覆盖本机'), true)) return;
                await runFull(() => api.syncApplyFull(item.id), () => t('本机已与最新完整快照对齐。'));
              })() }, t('抓取远端提示词'))),
          h('p', { class: 'sync-latest muted small' },
            snapshots.length ? `${t('最近完整快照')}：${snapshotLabel(snapshots[0])}` : `${t('最近完整快照')}：${t('暂无')}`),
          ...(state.syncEnabled && status?.pendingSnapshot ? [h('p', { class: 'sync-snapshot-notice' },
            t('有可用完整快照，请确认是否覆盖本机。'))] : []),
          ...(notice ? [h('p', { class: 'muted small' }, notice)] : []))));
    const existingPending = root.querySelector<HTMLDetailsElement>('.sync-pending');
    if (existingPending) pendingExpanded = existingPending.open;
    const hasIssues = actionable.length > 0 || !!message || !!state.syncError;
    const pending = h('details', { class: 'sync-pending', open: pendingExpanded },
      h('summary', {}, h('span', {}, t('待处理与异常')),
        hasIssues ? h('span', { class: 'sync-pending-alert', role: 'img', 'aria-label': t('有待处理的同步异常') }, '!') : null),
      h('div', { class: 'sync-card sync-incoming-list' },
        ...(message ? [h('p', { class: 'sync-message' }, message)] : []),
        ...(state.syncError ? [h('div', { class: 'sync-error' },
          h('p', {}, state.syncError),
          h('button', { type: 'button', onclick: () => window.dispatchEvent(new Event('promptshelf:sync-retry')) }, t('重新检查')))] : []),
        ...(!actionable.length && !message && !state.syncError
          ? [h('p', { class: 'muted' }, t('暂无需要处理'))] : []),
        ...actionable.map((item) => renderMailboxIncoming(item, run))));
    root.replaceChildren(folder, pending);
  };

  draw();
  void refresh();
  const onPreferenceChanged = (event: StorageEvent) => {
    if (event.key !== 'PromptShelf.syncEnabled') return;
    state.syncEnabled = event.newValue === 'true';
    snapshots = [];
    message = '';
    draw();
    if (state.syncEnabled) void refresh();
  };
  window.addEventListener('storage', onPreferenceChanged);
  const timer = window.setInterval(() => {
    if (!root.isConnected) {
      window.clearInterval(timer);
      window.removeEventListener('storage', onPreferenceChanged);
      return;
    }
    if (state.syncEnabled) void refresh();
  }, 5_000);
  return root;
}

function snapshotLabel(item: FullSnapshot): string {
  const name = item.name || item.device.slice(0, 8);
  return `${name} · ${new Date(item.createdAt).toLocaleString()} · ${t('%lld 条提示词', item.prompts)}`;
}

function renderMailboxIncoming(item: SyncIncoming,
  run: (action: () => Promise<unknown>) => Promise<void>): HTMLElement {
  const card = h('div', { class: 'sync-item' },
    h('strong', { class: `sync-item-heading ${item.status}` },
      item.status === 'error' ? t('同步快照无法处理') : `《${displayName(item)}》${t('需要选择完整版本')}`),
    h('p', { class: 'muted small sync-location' }, `${t('位置')}：${cardLocation(item)}`));
  if (item.status === 'error') {
    card.append(h('p', { class: 'sync-message' }, item.reason),
      h('button', { onclick: () => window.dispatchEvent(new Event('promptshelf:sync-retry')) }, t('重新检查')));
    return card;
  }
  if (item.status !== 'conflict') return card;
  const source = item.labels?.deviceName || item.labels?.device?.slice(0, 8) || t('另一台设备');
  const date = Number(item.labels?.savedAt || 0);
  card.appendChild(h('p', { class: 'muted small' }, `${t('另一台设备')}：${source} · ${new Date(date).toLocaleString()}`));
  const version = (label: string, fields: Record<string, string> | null, count: string, preview: string) =>
    h('div', { class: 'sync-diff' },
      h('strong', {}, label),
      h('p', {}, fields?.title || fields?.name || t('已删除')),
      h('p', {}, (fields?.body || '').slice(0, 220)),
      h('p', { class: 'muted small' }, `${count || 0} ${t('个版本节点')}`),
      details(t('查看完整内容与版本'), `${fields?.body || t('已删除')}\n\n${preview}`));
  card.appendChild(h('div', { class: 'sync-mailbox-versions' },
    version(t('本机'), item.local, item.labels?.localVersions || '0', item.labels?.localPreview || ''),
    version(t('另一台设备'), item.remote, item.labels?.remoteVersions || '0', item.labels?.remotePreview || '')));
  const ensureSaved = () => {
    if (state.panes.some((pane) => paneHasChanges(pane) || paneMetadataChanged(pane) || pane.saveState === 'saving')) {
      throw new Error(t('请先暂存或关闭正在编辑的提示词，再选择完整版本'));
    }
  };
  card.appendChild(h('div', { class: 'sync-decision' },
    h('button', { onclick: () => void run(async () => { ensureSaved(); await api.syncReject(item.id); }) },
      t('保留本机整份内容')),
    h('button', { class: 'danger', onclick: () => void run(async () => {
      ensureSaved();
      if (item.kind === 'prompt' && item.remote === null && state.panes.length) {
        throw new Error(t('请先关闭编辑窗格，再确认另一台设备的删除'));
      }
      if (!await confirmDialog(t('使用另一台设备整份内容？'),
        t('本机此提示词的当前内容和版本树将被另一台设备的完整版本替换。'), t('使用另一台设备整份内容'), true)) return;
      await api.syncApply(item.id, ['snapshot']);
    }) }, t('使用另一台设备整份内容'))));
  return card;
}

function details(label: string, content: string): HTMLElement {
  return h('details', { class: 'sync-details' }, h('summary', {}, label), h('p', {}, content));
}

function displayName(item: SyncIncoming): string {
  if (item.localID) {
    if (item.kind === 'folder') return state.library.folders.find((folder) => folder.id === item.localID)?.name ?? item.title;
    return state.library.prompts.find((prompt) => prompt.id === item.localID)?.title ?? item.title;
  }
  return item.title;
}

function folderPath(id?: string): string {
  const names: string[] = [];
  const seen = new Set<string>();
  while (id && !seen.has(id)) {
    seen.add(id);
    const folder = state.library.folders.find((value) => value.id === id);
    if (!folder) break;
    names.unshift(folder.name);
    id = folder.parentID ?? undefined;
  }
  return names.length ? names.join(' → ') : t('根目录');
}

function cardLocation(item: SyncIncoming): string {
  if (item.status === 'error') return t('同步文件夹 → 快照文件');
  const name = displayName(item);
  if (item.kind === 'folder') return item.localID ? folderPath(item.localID) : name;
  return `${folderPath(item.folderID)} → ${name}`;
}
