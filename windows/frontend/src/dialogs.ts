import { api, errorMessage } from './api';
import { contrastColor, hsvToHex, t } from './i18n';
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
              promptID: pane.promptID, title: pane.title, body: pane.body,
              tags: promptByID(pane.promptID)?.tags ?? pane.tags,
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

export function renderCompareContent(result: CompareResult, oldLabel = 'A', newLabel = 'B'): HTMLElement {
  const head = h('div', { class: 'compare-head' },
    h('span', {}, t('%lld 个对照行 · A %lld/%lld · B %lld/%lld',
      result.rows.length, result.rows.reduce((count, row) => count + row.old.length, 0),
      result.oldLineCount, result.rows.reduce((count, row) => count + row.new.length, 0),
      result.newLineCount)),
    result.complete ? h('span', { class: 'badge ok' }, t('完整覆盖')) : h('span', { class: 'badge warn' }, t('部分覆盖')));
  const legend = h('div', { class: 'compare-legend' },
    ...([['~', '小改'], ['±', '标题/格式'], ['⇄', '改写'], ['+', '新增']] as const)
      .map(([symbol, label]) => h('span', {}, h('b', {}, symbol), t(label))),
    h('span', { class: 'compare-scroll-hint' }, t('向下滚动查看全部')));
  const columns = h('div', { class: 'compare-columns' }, h('span'), h('span', {}, oldLabel), h('span', {}, newLabel));
  const table = h('div', { class: 'compare-table' });
  for (const row of result.rows) {
    const status = h('div', { class: `compare-status status-${statusClass(row.status)}` },
      h('b', {}, row.status), h('span', {}, statusLabel(row.status)),
      h('small', {}, lineIDs(row.old)), h('small', {}, lineIDs(row.new)));
    table.appendChild(h('div', { class: `compare-row row-${statusClass(row.status)}` },
      status,
      h('div', { class: 'compare-lines old' }, ...(row.old.length ? row.old.map(renderCompareLine) : [h('span', { class: 'compare-empty' }, t('（无）'))])),
      h('div', { class: 'compare-lines new' }, ...(row.new.length ? row.new.map(renderCompareLine) : [h('span', { class: 'compare-empty' }, t('（无）'))]))));
  }
  return h('div', { class: 'compare-content' }, head, legend, columns,
    result.rows.length ? table : h('div', { class: 'compare-no-difference' }, t('正文相同'), h('span', {}, t('两版正文没有差异'))));
}

function lineIDs(lines: CompareResult['rows'][number]['old']): string {
  if (!lines.length) return '—';
  return lines.length === 1 ? lines[0].id : `${lines[0].id}–${lines[lines.length - 1].id}`;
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
  const colorEditor = h('div', { class: 'palette-editor hidden' });
  let activeIndex = 0;
  let editingIndex: number | null = null;
  let applyTimer: number | null = null;

  // Apply changes immediately, as in the Mac settings sheet.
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
    preview.style.setProperty('--preview-color', palette[activeIndex]);
    preview.replaceChildren(
      h('span', { class: 'palette-preview-label' }, t('预览：')),
      h('span', { class: 'palette-preview-token' }, t('【占位符预览】')),
      h('span', { class: 'palette-preview-code' }, t('【占位符预览（c%lld）】', activeIndex + 1)),
    );
  };

  const renderColorEditor = () => {
    if (editingIndex === null) {
      colorEditor.classList.add('hidden');
      return;
    }
    const index = editingIndex;
    const input = h('input', {
      type: 'color', value: palette[index],
      'aria-label': t('颜色 c%lld', index + 1),
      oninput: () => {
        palette[index] = input.value.toUpperCase();
        renderGrid();
        renderPreview();
        scheduleApply();
      },
      onchange: () => scheduleApply(),
    });
    colorEditor.replaceChildren(h('span', {}, t('颜色 c%lld', index + 1)), input);
    colorEditor.classList.remove('hidden');
  };

  const renderGrid = () => {
    const cells: HTMLElement[] = [];
    palette.forEach((color, index) => {
      const cell = h('button', {
        class: `palette-cell${activeIndex === index ? ' selected' : ''}`,
        style: `--swatch:${color};--swatch-contrast:${contrastColor(color)}`,
        title: t('颜色 c%lld', index + 1),
        type: 'button',
        onclick: () => {
          activeIndex = index;
          editingIndex = index;
          renderGrid();
          renderColorEditor();
          renderPreview();
        },
      }, String(index + 1));
      cells.push(cell);
    });
    if (palette.length < 20) {
      cells.push(h('button', {
        class: 'palette-add', title: t('添加一种颜色'), type: 'button', onclick: () => {
          palette.push(hsvToHex(palette.length / 20 * 360, 0.55, 0.85));
          activeIndex = palette.length - 1;
          editingIndex = activeIndex;
          renderGrid();
          renderColorEditor();
          renderPreview();
          scheduleApply();
        },
      }, icon('plus', 16)));
    }
    grid.replaceChildren(...cells);
  };

  renderGrid();
  renderPreview();

  showModal({
    title: t('占位符设置'),
    width: 420,
    className: 'placeholder-settings',
    body: [
      h('p', { class: 'palette-description' },
        t('在正文中输入【名称】或【名称（cN）】即可创建占位符，颜色由 c 后面的序号决定，全局生效。点色块修改该序号的颜色。')),
      grid,
      colorEditor,
      preview,
    ],
    actions: [{ label: t('关闭'), variant: 'soft' }],
    onClose: () => {
      if (applyTimer !== null) {
        window.clearTimeout(applyTimer);
        applyTimer = null;
        void applyNow();
      }
    },
  });
}
