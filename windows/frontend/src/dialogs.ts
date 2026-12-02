import { api, errorMessage } from './api';
import { t } from './i18n';
import {
  hydratePaneIfNeeded, loadPaneGraph, notify, paneDiffersFromBase,
  prepareDraftForNavigation, promptByID, revisionInPane, saveMetadata, state, versionLabel,
} from './state';
import type { Branch, CompareResult, Revision } from './types';
import type { PaneState } from './state';
import { h, icon, showModal, toast } from './ui';

export function openCommitDialog(pane: PaneState, afterCommit?: () => void): void {
  const summaryInput = h('input', {
    class: 'text-input', placeholder: t('简要说明这次修改（必填）'), maxlength: '120',
  });
  const detailsInput = h('textarea', {
    class: 'text-area', rows: '4', placeholder: t('详细修改记录（可选）'),
  });
  const nameInput = h('input', {
    class: 'text-input', placeholder: t('版本名（可选，例如：定稿）'), maxlength: '60',
  });
  const error = h('p', { class: 'form-error hidden' });

  const dialog = showModal({
    title: t('提交版本'),
    subtitle: t('提交会保存当前草稿并生成一个不可变的版本快照。'),
    width: 520,
    body: [
      h('label', { class: 'field' }, h('span', {}, t('简要备注')), summaryInput),
      h('label', { class: 'field' }, h('span', {}, t('详细修改记录')), detailsInput),
      h('label', { class: 'field' }, h('span', {}, t('版本名')), nameInput),
      error,
    ],
    actions: [
      { label: t('取消'), variant: 'ghost', onClick: (close) => close() },
      {
        label: t('确认提交'), variant: 'primary',
        disabled: () => summaryInput.value.trim().length === 0,
        onClick: async (close) => {
          const summary = summaryInput.value.trim();
          if (!summary) {
            error.textContent = t('提交前请填写简要备注');
            error.classList.remove('hidden');
            summaryInput.focus();
            return false;
          }
          try {
            await saveMetadata(pane);
            const result = await api.commit({
              promptID: pane.promptID, title: pane.title, body: pane.body, tags: pane.tags,
              styles: pane.styles, versionName: nameInput.value.trim(),
              summary, details: detailsInput.value,
            });
            pane.graph = result.graph;
            state.library = result.library;
            pane.revisionID = result.revisionID;
            pane.comparing = false;
            pane.compare = null;
            pane.compareFor = null;
            pane.compareLoading = false;
            const prompt = promptByID(pane.promptID);
            if (prompt) {
              pane.title = prompt.title;
              pane.body = prompt.body;
              pane.tags = prompt.tags;
              pane.styles = prompt.placeholderStyles.map((style) => ({ ...style }));
            }
            notify();
            toast(t('版本已提交'), 'success', 1800);
            afterCommit?.();
          } catch (submitError) {
            error.textContent = errorMessage(submitError);
            error.classList.remove('hidden');
            return false;
          }
        },
      },
    ],
  });
  requestAnimationFrame(() => summaryInput.focus());
  void dialog;
}

export function openNewBranchDialog(pane: PaneState, revision: Revision): void {
  const nameInput = h('input', { class: 'text-input', placeholder: t('分支名称'), maxlength: '60' });
  const error = h('p', { class: 'form-error hidden' });
  showModal({
    title: t('新建分支'),
    subtitle: t('会立即在分支末端生成一个未提交的虚节点，暂存只更新这个节点。'),
    body: [
      h('div', { class: 'source-chip' }, icon('branch', 14),
        h('span', {}, t('从 %@ 分出', versionLabel(revision)))),
      h('label', { class: 'field' }, h('span', {}, t('分支名称')), nameInput),
      error,
    ],
    actions: [
      { label: t('取消'), variant: 'ghost' },
      {
        label: t('创建分支'), variant: 'primary',
        disabled: () => nameInput.value.trim().length === 0,
        onClick: async (close) => {
          const name = nameInput.value.trim();
          if (!name) {
            error.textContent = t('分支名称不能为空');
            error.classList.remove('hidden');
            return false;
          }
          if (!await prepareDraftForNavigation(pane)) return false;
          const create = async () => {
            try {
              const result = await api.newBranch(pane.promptID, revision.id, name);
              pane.graph = result.graph;
              state.library = result.library;
              const prompt = promptByID(pane.promptID);
              pane.revisionID = prompt?.baseID ?? null;
              pane.comparing = false;
              pane.compare = null;
              pane.compareFor = null;
              pane.compareLoading = false;
              hydratePaneIfNeeded(pane);
              notify();
            } catch (error) {
              toast(errorMessage(error), 'error');
            }
          };
          if (paneDiffersFromBase(pane)) {
            close();
            openRouteChoice(pane, {
              onCommit: create,
              onDiscard: create,
            });
            return false;
          }
          try {
            await create();
          } catch (branchError) {
            error.textContent = errorMessage(branchError);
            error.classList.remove('hidden');
            return false;
          }
        },
      },
    ],
  });
  requestAnimationFrame(() => nameInput.focus());
}

export function openRenameRevisionDialog(pane: PaneState, revision: Revision): void {
  const nameInput = h('input', {
    class: 'text-input', placeholder: t('版本名'), value: revision.versionName, maxlength: '60',
  });
  const error = h('p', { class: 'form-error hidden' });
  showModal({
    title: t('重命名节点版本'),
    body: [h('label', { class: 'field' }, h('span', {}, t('版本名')), nameInput), error],
    actions: [
      { label: t('取消'), variant: 'ghost' },
      {
        label: t('保存'), variant: 'primary',
        onClick: async () => {
          try {
            pane.graph = await api.renameRevision(pane.promptID, revision.id, nameInput.value.trim());
            await loadPaneGraph(pane, true);
            notify();
          } catch (renameError) {
            error.textContent = errorMessage(renameError);
            error.classList.remove('hidden');
            return false;
          }
        },
      },
    ],
  });
  requestAnimationFrame(() => nameInput.focus());
}

export async function openMergeDialog(pane: PaneState, revision: Revision): Promise<void> {
  let targets: Branch[] = [];
  try {
    targets = await api.mergeTargets(pane.promptID, revision.id);
  } catch (error) {
    toast(errorMessage(error), 'error');
    return;
  }
  if (targets.length === 0) {
    toast(t('没有可合并的目标分支。目标分支末端必须存在且未上锁。'), 'error');
    return;
  }
  let selected = targets[0].id;
  const options = h('div', { class: 'choice-list' });
  for (const branch of targets) {
    const isMain = branch.originID === null;
    const label = isMain && (branch.name === 'main' || branch.name === '') ? t('主线') : branch.name;
    const item = h('label', { class: 'choice' },
      h('input', {
        type: 'radio', name: 'merge-target', checked: branch.id === selected,
        onchange: () => { selected = branch.id; },
      }),
      h('span', {}, label),
      h('span', { class: 'muted small' }, t('末端 %@', tipLabel(pane, branch))));
    options.appendChild(item);
  }
  showModal({
    title: t('合并分支'),
    subtitle: t('合并会在目标分支末端复制来源内容，并保留一条指向来源的虚线。'),
    body: [
      h('div', { class: 'source-chip' }, icon('merge', 14),
        h('span', {}, t('来源：%@', versionLabel(revision)))),
      options,
      paneDiffersFromBase(pane)
        ? h('p', { class: 'inline-warning' }, icon('lock', 13),
          t('当前草稿有未提交修改，合并后工作起点会切到新节点，当前草稿会被替换。'))
        : null,
    ],
    actions: [
      { label: t('取消'), variant: 'ghost' },
      {
        label: t('合并'), variant: 'primary',
        onClick: async () => {
          if (!await prepareDraftForNavigation(pane)) return false;
          try {
            const result = await api.merge(pane.promptID, revision.id, selected);
            pane.graph = result.graph;
            state.library = result.library;
            pane.revisionID = result.revisionID;
            pane.comparing = false;
            pane.compare = null;
            pane.compareFor = null;
            pane.compareLoading = false;
            hydratePaneIfNeeded(pane);
            notify();
            toast(t('已合并到目标分支'), 'success', 1800);
          } catch (error) {
            toast(errorMessage(error), 'error');
            return false;
          }
        },
      },
    ],
  });
}

function tipLabel(pane: PaneState, branch: Branch): string {
  const tip = revisionInPane(pane, branch.tipID);
  return tip ? versionLabel(tip) : t('无版本');
}

export function openCompareDialog(title: string, oldText: string, newText: string): void {
  const container = h('div', { class: 'compare-body' }, h('div', { class: 'compare-loading' }, t('正在对照…')));
  showModal({
    title: t('版本对照'),
    subtitle: title,
    width: 900,
    body: container,
    actions: [{ label: t('关闭'), variant: 'primary' }],
  });
  void (async () => {
    try {
      const result = await api.compare(oldText, newText);
      renderCompareResult(container, result);
    } catch (error) {
      container.replaceChildren(h('p', { class: 'form-error' }, errorMessage(error)));
    }
  })();
}

export function renderCompareContent(result: CompareResult): HTMLElement {
  const head = h('div', { class: 'compare-head' },
    h('span', {}, t('%lld 个对照行 · A %lld/%lld · B %lld/%lld',
      result.rows.length, result.rows.filter((row) => row.old.length > 0).length,
      result.oldLineCount, result.rows.filter((row) => row.new.length > 0).length,
      result.newLineCount)),
    result.complete ? h('span', { class: 'badge ok' }, t('完整覆盖')) : h('span', { class: 'badge warn' }, t('部分覆盖')));
  const table = h('div', { class: 'compare-table' });
  for (const row of result.rows) {
    const status = h('div', { class: `compare-status status-${statusClass(row.status)}`, title: statusLabel(row.status) }, row.status);
    table.appendChild(h('div', { class: 'compare-row' },
      status,
      h('div', { class: 'compare-lines old' }, ...row.old.map(renderCompareLine)),
      h('div', { class: 'compare-lines new' }, ...row.new.map(renderCompareLine))));
  }
  return h('div', { class: 'compare-content' }, head, table);
}

function renderCompareResult(container: HTMLElement, result: CompareResult): void {
  container.replaceChildren(renderCompareContent(result));
}

function renderCompareLine(line: CompareResult['rows'][number]['old'][number]): HTMLElement {
  const element = h('div', { class: `compare-line kind-${line.kind}` });
  if (line.marker) element.appendChild(h('span', { class: 'compare-marker' }, line.marker));
  for (const segment of line.segments) {
    const span = h('span', { class: `seg seg-${segment.kind}` });
    span.textContent = segment.text;
    element.appendChild(span);
  }
  if (line.trailing) element.appendChild(document.createTextNode(line.trailing));
  return element;
}

function statusClass(status: string): string {
  switch (status) {
    case '=': return 'same';
    case '~': return 'modified';
    case '±': return 'format';
    case '⇄': return 'rewrite';
    case '−': return 'deleted';
    default: return 'inserted';
  }
}

function statusLabel(status: string): string {
  switch (status) {
    case '=': return t('相同');
    case '~': return t('小改');
    case '±': return t('标题');
    case '⇄': return t('改写');
    case '−': return t('删除');
    default: return t('新增');
  }
}

export interface RouteChoiceHandlers {
  /** Runs after a successful commit, or immediately when the draft is saved. */
  onCommit: () => void | Promise<void>;
  /** Runs when the user chooses to drop the current draft and continue. */
  onDiscard: () => void | Promise<void>;
}

export function openRouteChoice(pane: PaneState, handlers: RouteChoiceHandlers): void {
  showModal({
    title: t('草稿尚未正式提交'),
    subtitle: t('切换工作起点会替换当前草稿。'),
    body: h('p', { class: 'dialog-message' }, t('切换前可以提交当前修改，也可以放弃后切换。')),
    actions: [
      {
        label: t('提交后切换'), variant: 'primary',
        onClick: (close) => {
          close();
          openCommitDialog(pane, () => { void handlers.onCommit(); });
        },
      },
      {
        label: t('放弃修改并切换'), variant: 'danger',
        onClick: async () => {
          await handlers.onDiscard();
        },
      },
      { label: t('取消'), variant: 'ghost' },
    ],
  });
}

export function openPlaceholderSettings(): void {
  if (!state.prefs) return;
  let palette = [...state.prefs.placeholderPalette];
  const preview = h('div', { class: 'palette-preview' });
  const grid = h('div', { class: 'palette-grid' });
  let applyTimer: number | null = null;

  // macOS applies placeholder colours immediately in the popover; do the same
  // here instead of making the user press a save button.
  const applyNow = async () => {
    try {
      const next = await api.updatePreferences({ ...state.prefs!, placeholderPalette: palette });
      state.prefs = next;
      state.paletteVersion = (state.paletteVersion ?? 0) + 1;
      notify();
    } catch (error) {
      toast(errorMessage(error), 'error');
    }
  };
  const scheduleApply = () => {
    if (applyTimer !== null) window.clearTimeout(applyTimer);
    applyTimer = window.setTimeout(() => {
      applyTimer = null;
      void applyNow();
    }, 150);
  };

  const renderPreview = () => {
    const fragment = document.createDocumentFragment();
    const sample = t('颜色预览：') + ' ';
    fragment.appendChild(document.createTextNode(sample));
    palette.slice(0, 7).forEach((color, index) => {
      const span = h('span', { style: `color:${color}` }, `【示例${index + 1}】`);
      fragment.appendChild(span);
      fragment.appendChild(document.createTextNode(' '));
    });
    preview.replaceChildren(fragment);
  };

  const renderGrid = () => {
    const cells: HTMLElement[] = [];
    palette.forEach((color, index) => {
      const input = h('input', {
        type: 'color', value: color, class: 'palette-color',
        oninput: () => {
          palette[index] = input.value.toUpperCase();
          cell.style.setProperty('--swatch', palette[index]);
          renderPreview();
          scheduleApply();
        },
        onchange: () => scheduleApply(),
      });
      const cell = h('label', { class: 'palette-cell', style: `--swatch:${color}`, title: t('第 %lld 色', index + 1) },
        input, h('span', { class: 'palette-index' }, String(index + 1)));
      cells.push(cell);
    });
    if (palette.length < 20) {
      cells.push(h('button', {
        class: 'palette-add', title: t('添加颜色'), onclick: () => {
          palette.push('#8E8E93');
          renderGrid();
          renderPreview();
        },
      }, icon('plus', 16)));
    }
    grid.replaceChildren(...cells);
  };

  renderGrid();
  renderPreview();

  showModal({
    title: t('占位符设置'),
    subtitle: t('所有提示词共用这套颜色；（cN）序号对应这里的第 N 个颜色，最多 20 色。'),
    width: 560,
    body: [
      preview,
      h('div', { class: 'section-label' }, t('调色板')),
      grid,
    ],
    actions: [{ label: t('关闭'), variant: 'primary' }],
    onClose: () => {
      if (applyTimer !== null) {
        window.clearTimeout(applyTimer);
        applyTimer = null;
        void applyNow();
      }
    },
  });
}
