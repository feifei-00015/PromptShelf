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
  const choices = new Map<string, Set<string>>();

  const refresh = async () => {
    if (refreshing) return;
    refreshing = true;
    try {
      status = await api.syncStatus();
      snapshots = await api.syncFullSnapshots() ?? [];
      if (initial) draftPath = status.active?.path ?? '';
      initial = false;
      draw();
      const health = status.active ? (state.syncError && status.health !== 'red' ? 'yellow' : status.health || 'yellow') : null;
      const attention = status.incoming.some((item) => item.status === 'conflict' || item.status === 'error');
      if (state.syncHealth !== health || state.syncAttention !== attention) {
        state.syncHealth = health;
        state.syncAttention = attention;
        notify();
      }
    } catch (error) { message = errorMessage(error); draw(); }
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
    const actionable = status?.incoming.filter((item) => item.status === 'conflict' || item.status === 'error') ?? [];
    const waiting = status?.incoming.filter((item) => item.status === 'waiting') ?? [];
    const ready = status?.incoming.filter((item) => item.status === 'ready') ?? [];
    const selectedHealth = !draftPath ? '' : failedPath ? 'red'
      : status?.active?.path === draftPath
        ? (state.syncError && status.health !== 'red' ? 'yellow' : status.health)
        : 'yellow';
    const healthText = selectedHealth === 'green' ? t('本机目录可读写，同步检查正常；未验证远端状态')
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
          h('div', { class: 'sync-path-actions' },
            h('button', { type: 'button', onclick: () => void (async () => {
              try {
                const chosen = await api.syncChooseDirectory();
                if (chosen) {
                  draftPath = chosen;
                  await run(() => api.syncConfigure(status?.active?.kind ?? 'cloud', chosen), true);
                }
              } catch (error) { message = errorMessage(error); draw(); }
            })() }, t('选择文件夹…')),
            h('button', { type: 'button', disabled: !status?.active,
              title: t('检查已保存的本机变更和已到达共享目录的远端变更；传输由同步软件负责'),
              onclick: () => {
                window.addEventListener('promptshelf:sync-updated', () => { void refresh(); }, { once: true });
                window.dispatchEvent(new Event('promptshelf:sync-retry'));
              } }, t('立即检查'))),
          h('div', { class: 'sync-path-value' },
            h('span', { class: 'sync-selected-path', title: draftPath }, draftPath || t('尚未选择目录')),
            h('span', { class: `sync-light ${selectedHealth}`, title: healthText, role: 'img', 'aria-label': healthText })),
          h('div', { class: 'sync-path-actions' },
            h('button', { type: 'button', disabled: !snapshots.length || fullBusy,
              onclick: () => void (async () => {
                const item = snapshots[0];
                if (!item) return;
                if (state.panes.length) { message = t('请先关闭所有编辑窗格，再覆盖本机内容'); draw(); return; }
                const detail = `${snapshotLabel(item)}。${t('将以 %@ 上传的 %lld 条提示词和 %lld 个版本覆盖本机全部内容。本机独有内容会删除，应用内无法撤销。',
                  item.name || item.device.slice(0, 8), item.prompts, item.revisions)}`;
                if (!await confirmDialog(t('用完整快照覆盖本机？'), detail, t('覆盖本机'), true)) return;
                await runFull(() => api.syncApplyFull(item.id), () => t('本机已与最新完整快照对齐。'));
              })() }, t('全量同步到本机')),
            h('button', { type: 'button', disabled: !status?.active || fullBusy,
              onclick: () => void (async () => {
                if (state.panes.some((pane) => paneHasChanges(pane) || paneMetadataChanged(pane) || pane.saveState === 'saving')) {
                  message = t('请先暂存正在编辑的提示词'); draw(); return;
                }
                if (!await confirmDialog(t('上传全部提示词？'),
                  t('将以本机全部提示词和版本树生成完整快照。另一台设备需要确认后才会覆盖。'), t('上传完整快照'))) return;
                await runFull(() => api.syncPublishFull(),
                  (item) => t('已上传 %lld 条提示词到本机共享文件夹；请在另一台设备确认覆盖。', item.prompts));
              })() }, t('上传全部提示词'))),
          ...(snapshots.length ? [h('p', { class: 'muted small' }, snapshotLabel(snapshots[0]))] : []),
          ...(status?.pendingSnapshot ? [h('p', { class: 'sync-snapshot-notice' },
            t('有可用完整快照，请确认是否覆盖本机。'))] : []),
          ...(notice ? [h('p', { class: 'muted small' }, notice)] : []))));
    const pending = h('section', { class: 'sync-section' },
      h('h2', {}, t('待处理与异常')),
      h('div', { class: 'sync-card sync-incoming-list' },
        ...(message ? [h('p', { class: 'sync-message' }, message)] : []),
        ...(state.syncError ? [h('div', { class: 'sync-error' },
          h('p', {}, state.syncError),
          h('button', { type: 'button', onclick: () => window.dispatchEvent(new Event('promptshelf:sync-retry')) }, t('重新检查')))] : []),
        ...(!actionable.length && !message && !state.syncError
          ? [h('p', { class: 'muted' }, t('暂无需要处理'))] : []),
        ...actionable.map((item) => renderIncoming(item, choices, run)),
        ...(waiting.length ? [passiveGroup(t('等待传输：%lld 项', waiting.length), waiting)] : []),
        ...(ready.length ? [passiveGroup(t('等待自动接收：%lld 项', ready.length), ready)] : [])));
    root.replaceChildren(folder, pending);
  };

  void refresh();
  const timer = window.setInterval(() => {
    if (!root.isConnected) { window.clearInterval(timer); return; }
    void refresh();
  }, 5_000);
  return root;
}

function snapshotLabel(item: FullSnapshot): string {
  const name = item.name || item.device.slice(0, 8);
  return `${name} · ${new Date(item.createdAt).toLocaleString()} · ${t('%lld 条提示词', item.prompts)}`;
}

function passiveGroup(label: string, items: SyncIncoming[]): HTMLElement {
  return h('details', { class: 'sync-passive' }, h('summary', {}, label),
    ...items.map((item) => h('p', { class: 'muted small' }, `${cardLocation(item)}：${t(cardExplanation(item))}`)));
}

function renderIncoming(item: SyncIncoming, choices: Map<string, Set<string>>,
  run: (action: () => Promise<unknown>) => Promise<void>): HTMLElement {
  const card = h('div', { class: 'sync-item' },
    h('strong', { class: `sync-item-heading ${item.status}` }, t(cardHeading(item))),
    h('p', { class: 'muted small sync-location' }, `${t('位置')}：${cardLocation(item)}`),
    h('p', {}, t(cardExplanation(item))));
  if (item.status === 'error') {
    card.appendChild(h('button', { onclick: () => window.dispatchEvent(new Event('promptshelf:sync-retry')) }, t('重新检查')));
  } else if (item.status !== 'waiting') {
    const selected = choices.get(item.id) ?? new Set<string>();
    choices.set(item.id, selected);
    for (const field of item.conflicts) {
      const local = h('button', { type: 'button', class: selected.has(field) ? '' : 'selected', 'aria-pressed': !selected.has(field),
        onclick: () => choose(false) }, t('本机'));
      const remote = h('button', { type: 'button', class: selected.has(field) ? 'selected' : '', 'aria-pressed': selected.has(field),
        onclick: () => choose(true) }, t('另一台设备'));
      const choose = (useRemote: boolean) => {
        if (useRemote) selected.add(field); else selected.delete(field);
        local.classList.toggle('selected', !useRemote); remote.classList.toggle('selected', useRemote);
        local.setAttribute('aria-pressed', String(!useRemote)); remote.setAttribute('aria-pressed', String(useRemote));
      };
      const comparison = h('div', { class: 'sync-diff' },
        h('strong', {}, fieldName(item, field)),
        h('p', {}, `${t('本机')}：${fieldValue(item, item.local, field)}`),
        h('p', {}, `${t('另一台设备')}：${fieldValue(item, item.remote, field)}`));
      if ((item.local?.[field]?.length ?? 0) > 160 || (item.remote?.[field]?.length ?? 0) > 160) {
        comparison.appendChild(details(t('查看完整内容'),
          `${t('本机')}：${fieldValue(item, item.local, field)}\n${t('另一台设备')}：${fieldValue(item, item.remote, field)}`));
      }
      comparison.append(h('div', { class: 'sync-choice' }, local, remote),
        details(t('修改前'), fieldValue(item, item.base, field)));
      card.appendChild(comparison);
    }
    if (!item.conflicts.length) {
      card.appendChild(details(t('查看完整内容'),
        `${t('本机')}：${summary(item.local, item.kind)}\n${t('另一台设备')}：${summary(item.remote, item.kind)}`));
    }
    card.appendChild(h('div', { class: 'sync-decision' },
      h('button', { onclick: () => void run(async () => {
        if (item.kind === 'prompt' && item.remote === null && state.panes.length) {
          throw new Error(t('请先关闭编辑窗格，再确认另一台设备的删除'));
        }
        const dirty = state.panes.some((pane) => {
          const prompt = state.library.prompts.find((value) => value.id === pane.promptID);
          return !prompt || pane.saveState === 'saving' || pane.title !== prompt.title || pane.body !== prompt.body ||
            pane.tags !== prompt.tags || pane.summary !== prompt.summary || pane.author !== prompt.author ||
            JSON.stringify(pane.styles) !== JSON.stringify(prompt.placeholderStyles);
        });
        if (dirty) throw new Error(t('请先暂存或关闭正在编辑的提示词，再确认另一台设备的变更'));
        await api.syncApply(item.id, [...(choices.get(item.id) ?? [])]);
      }) }, t(item.status === 'conflict' ? item.conflicts.length ? '确认所选内容' : '确认合并结果' : '接收此变更')),
      h('button', { onclick: () => void run(() => api.syncReject(item.id)) }, t('保留本机，忽略这次变更'))));
  }
  if (item.status === 'error' || item.status === 'conflict') {
    card.appendChild(details(t('技术详情'), item.reason || t('无附加信息')));
  }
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
  return item.kind === 'graph' ? t('提示词') : item.title;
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
  if (item.status === 'error') return t('同步文件夹 → 变更文件');
  if (item.kind === 'graph' && !item.localID) return t('对应提示词尚未同步 → 版本树');
  const name = displayName(item);
  if (item.kind === 'folder') return item.localID ? folderPath(item.localID) : name;
  if (!item.localID && item.remote?.folder && !item.folderID) return `${t('所属文件夹尚未同步')} → ${name}`;
  return `${folderPath(item.folderID)} → ${name}${item.kind === 'graph' ? ` → ${t('版本树')}` : ''}`;
}

function fieldName(item: SyncIncoming, field: string): string {
  if (item.kind === 'graph') return item.labels?.[field] ?? t('版本节点');
  return t(({ name: '名称', title: '标题', body: '正文', tags: '标签', summary: '简介', author: '作者',
    folder: '所在文件夹', parent: '所在文件夹', styles: '占位符样式', deleted: '删除状态',
    '删除': '删除状态', trashFolder: '原文件夹', trashRoot: '原文件夹' } as Record<string, string>)[field] ?? '其他设置');
}

function fieldValue(item: SyncIncoming, value: Record<string, string> | null, field: string): string {
  if (field === '删除') return value === null ? t('已删除') : t('保留');
  if (field === 'deleted') return value?.[field] ? t('已移入垃圾桶') : t('未移入垃圾桶');
  if (['folder', 'parent', 'trashFolder', 'trashRoot'].includes(field) && value?.[field]) {
    return item.labels?.[value[field]] ?? t('尚未同步的文件夹');
  }
  return value?.[field] || t('（空）');
}

function summary(value: Record<string, string> | null, kind: string): string {
  if (!value) return t('已删除');
  if (kind === 'graph') return value.body || t('版本树已修改');
  if (kind === 'folder') return value.name || t('文件夹已修改');
  return [value.title, value.body].filter(Boolean).join(' · ') || t('（空）');
}

function cardHeading(item: SyncIncoming): string {
  if (item.status === 'error') return '同步文件无法处理';
  const name = displayName(item);
  if (item.status === 'waiting') return `《${name}》正在等待前置变更`;
  if (item.status === 'ready') return `《${name}》有待接收的变更`;
  if (item.conflicts.length === 1) return `《${name}》的${fieldName(item, item.conflicts[0])}需要选择`;
  return `《${name}》的${item.kind === 'graph' ? '版本树' : '修改'}需要确认`;
}

function changedFields(value: Record<string, string> | null, base: Record<string, string> | null, item: SyncIncoming): string {
  if (!value || !base) return '';
  return [...new Set([...Object.keys(value), ...Object.keys(base)])].sort()
    .filter((field) => value[field] !== base[field]).map((field) => fieldName(item, field)).join('、');
}

function cardExplanation(item: SyncIncoming): string {
  if (item.status === 'error') {
    if (item.reason.includes('校验')) return '收到的同步文件未通过校验。请确认另一台设备或网盘已完成同步，再重新检查。';
    if (item.reason.includes('协议') || item.reason.includes('通道')) return '同步文件与当前连接不匹配。请确认两台设备选择了同一个同步文件夹。';
    return '共享目录中的一项变更无法读取。请重新检查；具体原因见技术详情。';
  }
  if (item.status === 'waiting') return item.kind === 'graph'
    ? '对应的提示词或前一条版本变更尚未到达，完成后会自动继续。'
    : '所属文件夹或更早的变更尚未到达，完成后会自动继续。';
  if (item.status === 'ready') return '另一台设备有一项新变更，确认后会写入本机。';
  if (item.conflicts.includes('删除')) return item.remote === null
    ? '另一台设备删除了此项，本机仍保留或修改了它。请选择保留还是删除。'
    : '本机删除了此项，另一台设备仍保留或修改了它。请选择保留哪一边。';
  if (item.conflicts.length) return `本机和另一台设备都修改了${item.conflicts.map((field) => fieldName(item, field)).join('、')}。请比较后选择保留的内容。`;
  if (item.kind === 'graph') return item.reason.includes('草稿')
    ? '本机草稿与另一台设备的版本树不是从同一内容开始修改，请核对后确认合并结果。'
    : '两台设备从不同的版本修改了版本树，请核对后确认合并结果。';
  if (item.reason.includes('版本树')) return '本机版本树与另一台设备这次修改的起点不同，请核对后确认合并结果。';
  const local = changedFields(item.local, item.base, item);
  const remote = changedFields(item.remote, item.base, item);
  if (local && remote) return `本机修改了${local}，另一台设备修改了${remote}。请确认合并结果。`;
  return '两台设备的修改起点不同，请核对后确认合并结果。';
}
