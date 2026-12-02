import { api, errorMessage } from './api';
import {
  openCommitDialog, openMergeDialog, openNewBranchDialog, openPlaceholderSettings,
  openRouteChoice, renderCompareContent,
} from './dialogs';
import { tagColor, t } from './i18n';
import { createPlaceholderEditor, renderPlaceholderContent, type PlaceholderEditor } from './placeholder';
import {
  activatePane, baseRevision, branchDisplayName, branchOf, checkoutRevision, closePane,
  copyPaneBody, createPromptNow, editableRevision, movePane, notify, paneDiffersFromBase,
  paneHasChanges, paneIsReadOnlyPreview, prepareDraftForNavigation, promptByID,
  purgePromptCompletely, revisionInPane, setPaneRefreshHandler,
  runGraphAction, saveDraft, scheduleMetadataSave, state, tagList, versionLabel,
} from './state';
import type { Revision } from './types';
import type { PaneState } from './state';
import {
  button, confirmDialog, formatTime, h, icon, mount, toast,
} from './ui';

// Editor behaviour mirrors the macOS EditorPane: a read-only revision preview
// keeps its own actions, compare replaces the pane in place, and a dirty draft
// is always saved (or explicitly discarded) before the working base moves.

export function renderEditors(): HTMLElement {
  const area = h('main', { class: 'editors' });
  if (state.panes.length === 0) {
    area.appendChild(renderEmptyState());
    return area;
  }
  state.panes.forEach((pane, index) => {
    const wrapper = h('div', {
      class: `pane-wrap${pane.id === state.activePaneID ? ' active' : ''}`,
      dataset: { paneIndex: String(index) },
      ondragover: (event: DragEvent) => {
        if (event.dataTransfer?.types.includes('application/x-promptshelf-pane')) {
          event.preventDefault();
          wrapper.classList.add('drop-pane');
        }
      },
      ondragleave: () => wrapper.classList.remove('drop-pane'),
      ondrop: (event: DragEvent) => {
        wrapper.classList.remove('drop-pane');
        const raw = event.dataTransfer?.getData('application/x-promptshelf-pane');
        if (!raw) return;
        event.preventDefault();
        movePane(Number(raw), index);
      },
    });
    wrapper.appendChild(renderPane(pane, index));
    area.appendChild(wrapper);
    area.appendChild(renderGutter(index + 1, index === state.panes.length - 1));
  });
  return area;
}

function renderGutter(index: number, trailing = false): HTMLElement {
  return h('div', {
    class: `pane-gutter${trailing ? ' trailing' : ''}`,
    title: t('把提示词拖到这里可以拆出新窗格'),
    ondragover: (event: DragEvent) => {
      event.preventDefault();
      (event.currentTarget as HTMLElement).classList.add('hot');
    },
    ondragleave: (event: DragEvent) => (event.currentTarget as HTMLElement).classList.remove('hot'),
    ondrop: (event: DragEvent) => {
      event.preventDefault();
      (event.currentTarget as HTMLElement).classList.remove('hot');
      const payload = event.dataTransfer?.getData('application/x-promptshelf') ||
        event.dataTransfer?.getData('text/plain') || '';
      if (payload.startsWith('prompt:')) {
        void import('./state').then(({ splitPrompt }) => splitPrompt(payload.slice(7), index));
      }
    },
  }, h('span', { class: 'gutter-handle' }));
}

function renderEmptyState(): HTMLElement {
  const recent = state.library.prompts
    .filter((prompt) => prompt.deletedAt === null)
    .slice(0, 6);
  return h('div', { class: 'empty-state' },
    h('div', { class: 'empty-card' },
      h('div', { class: 'empty-icon' }, icon('sparkle', 34)),
      h('h1', {}, t('选择一条提示词开始')),
      h('p', { class: 'muted' }, t('也可以新建一条，或者把左侧的提示词拖到窗格分隔条上并排打开。')),
      h('div', { class: 'empty-actions' },
        button(t('新建提示词'), { icon: 'doc-plus', variant: 'primary', onClick: () => {
          void createPromptNow(state.explorer.selectedFolderID);
        } }),
        button(t('打开工作台'), { icon: 'grid', onClick: () => {
          state.right.page = 'workbench';
          notify();
        } })),
      recent.length ? h('div', { class: 'recent-list' },
        h('div', { class: 'section-label' }, t('最近编辑')),
        ...recent.map((prompt) => h('button', {
          class: 'recent-item', onclick: () => void import('./state').then(({ openPrompt }) => openPrompt(prompt.id)),
        }, icon('file', 14), h('span', {}, prompt.title || t('未命名提示词')),
        h('span', { class: 'muted small' }, formatTime(prompt.updatedAt))))) : null));
}

function iconAction(
  name: string, title: string, disabled: boolean, onClick: () => void, active = false,
): HTMLButtonElement {
  return h('button', {
    class: `icon-btn${active ? ' active' : ''}`, title, type: 'button', disabled,
    onclick: onClick,
  }, icon(name, 16));
}

function renderPane(pane: PaneState, index: number): HTMLElement {
  const prompt = promptByID(pane.promptID);
  const paneElement = h('section', {
    class: 'pane',
    onmousedown: () => {
      if (state.activePaneID !== pane.id) void activatePane(pane);
    },
  });
  if (!prompt) {
    paneElement.appendChild(h('div', { class: 'pane-missing' }, t('提示词已不存在')));
    return paneElement;
  }

  const readOnly = paneIsReadOnlyPreview(pane);
  const selected = revisionInPane(pane, pane.revisionID);
  const base = baseRevision(pane);
  const compareParent = selected?.parentID ? revisionInPane(pane, selected.parentID) : undefined;

  const handle = h('span', {
    class: 'pane-handle', title: t('拖动调整窗格顺序'), draggable: 'true',
    ondragstart: (event: DragEvent) => {
      event.dataTransfer?.setData('application/x-promptshelf-pane', String(index));
      event.dataTransfer?.setData('text/plain', `pane:${index}`);
      if (event.dataTransfer) event.dataTransfer.effectAllowed = 'move';
    },
  }, icon('drag', 14));
  const headTitle = h('div', { class: 'pane-title' }, pane.title || prompt.title || t('未命名提示词'));

  const actions = h('div', { class: 'pane-head-actions' });
  let saveBtn: HTMLButtonElement | null = null;
  let commitBtn: HTMLButtonElement | null = null;
  let copyBtn: HTMLButtonElement | null = null;
  let status: HTMLElement | null = null;

  if (prompt.deletedAt === null && selected) {
    const compareButton = iconAction(
      'history',
      compareParent ? (pane.comparing ? t('退出对照') : t('与上一版对照')) : t('首个版本没有上一版'),
      !compareParent,
      () => toggleCompare(pane, selected),
      pane.comparing,
    );
    compareButton.dataset.action = 'compare';
    actions.appendChild(compareButton);
  }
  if (prompt.deletedAt === null) {
    copyBtn = iconAction('copy', t('复制正文'), pane.body.length === 0, () => void copyPaneBody(pane));
    actions.appendChild(copyBtn);
  }
  if (prompt.deletedAt === null && !readOnly) {
    saveBtn = iconAction('save', t('暂存（Ctrl+S）'), !paneHasChanges(pane), () => void persist());
    saveBtn.dataset.action = 'stage';
    actions.appendChild(saveBtn);
    commitBtn = iconAction('commit', commitTitle(pane), Boolean(commitBlockedReason(pane)), () => {
      openCommitDialog(pane);
    });
    actions.appendChild(commitBtn);
  }

  const head = h('header', { class: 'pane-head' },
    h('div', { class: 'pane-head-left' },
      h('button', {
        class: 'icon-btn', title: t('关闭此提示词窗格'),
        onclick: () => void closePane(pane),
      }, icon('close', 14)),
      handle,
      h('div', { class: 'pane-title-block' },
        headTitle,
        h('div', { class: 'pane-subtitle' },
          selected && !readOnly
            ? h('span', { class: 'chip tip' }, icon(selected.pending ? 'sparkle' : 'pencil', 11),
              selected.pending ? t('虚节点 · 暂存中') :
                t('正在编辑「%@」的末节点', branchDisplayName(branchOf(pane, selected.branchID))))
            : readOnly && selected
              ? h('span', { class: 'chip preview' }, icon('eye', 11), t('只读预览 · %@', versionLabel(selected)))
              : h('span', { class: 'chip' }, t('草稿')),
          prompt.version > 0 ? h('span', { class: 'chip muted' }, `v${prompt.version}`) : null))),
    actions);
  paneElement.appendChild(head);

  if (prompt.deletedAt !== null) {
    paneElement.appendChild(renderTrashPreview(pane, prompt));
    return paneElement;
  }

  if (selected && pane.comparing) {
    paneElement.appendChild(renderComparePane(pane, selected));
    return paneElement;
  }

  if (readOnly && selected) {
    paneElement.appendChild(renderRevisionPreview(pane, selected));
    return paneElement;
  }

  // Draft editor
  const content = h('div', { class: 'pane-content' });
  if (selected?.pending) {
    content.appendChild(banner('sparkle', t('虚节点 · 暂存中；提交后才会变为正式节点'), 'info'));
  } else if (selected) {
    content.appendChild(banner('pencil', t('正在编辑「%@」的末节点；提交后会新增一个正式节点',
      branchDisplayName(branchOf(pane, selected.branchID))), 'neutral'));
  }
  if (base && !editableRevision(pane, base) && !base.locked) {
    content.appendChild(banner('lock', t('当前工作起点不是分支末端。过去节点只能只读查看，请点击末节点或新建分支再修改。'), 'warn'));
  }
  if (base?.locked) {
    content.appendChild(banner('lock', t('当前工作起点已上锁，草稿可以查看和保存，但不能提交新版本。'), 'warn'));
  }

  const titleInput = h('input', {
    class: 'title-input', value: pane.title, placeholder: t('标题'),
    oninput: (event: Event) => {
      pane.title = (event.target as HTMLInputElement).value;
      headTitle.textContent = pane.title || t('未命名提示词');
      refreshActions();
    },
    onfocus: () => { if (state.activePaneID !== pane.id) void activatePane(pane); },
  });
  content.appendChild(titleInput);

  content.appendChild(h('div', { class: 'metadata-bar' },
    metadataButton('tag', t('标签'), pane.showTags, () => { pane.showTags = !pane.showTags; notify(); }),
    metadataButton('quote', t('简介'), pane.showSummary, () => { pane.showSummary = !pane.showSummary; notify(); }),
    metadataButton('person', t('作者'), pane.showAuthor, () => { pane.showAuthor = !pane.showAuthor; notify(); })));

  if (pane.showTags) content.appendChild(renderTagEditor(pane, () => refreshActions()));
  if (pane.showSummary) {
    content.appendChild(h('label', { class: 'field inline' },
      h('span', {}, t('简介')),
      h('textarea', {
        class: 'text-area summary-input', rows: '2', value: pane.summary,
        placeholder: t('【简要介绍一下提示词】'),
        oninput: (event: Event) => {
          pane.summary = (event.target as HTMLTextAreaElement).value;
          scheduleMetadataSave(pane);
        },
      })));
  }
  if (pane.showAuthor) {
    content.appendChild(h('label', { class: 'field inline' },
      h('span', {}, t('作者')),
      h('input', {
        class: 'text-input', value: pane.author, placeholder: t('未填写作者'),
        oninput: (event: Event) => {
          pane.author = (event.target as HTMLInputElement).value;
          scheduleMetadataSave(pane);
        },
      })));
  }

  // Body editor
  const editorHost = h('div', { class: 'editor-host' });
  const editor: PlaceholderEditor = createPlaceholderEditor({
    value: pane.body,
    styles: pane.styles,
    palette: state.prefs?.placeholderPalette ?? [],
    placeholder: t('在这里写提示词。用【名称】标出需要填写的位置。'),
    label: t('提示词正文'),
    onChange: (value, styles) => {
      pane.body = value;
      pane.styles = styles;
      refreshActions();
    },
    onFocus: () => { if (state.activePaneID !== pane.id) void activatePane(pane); },
  });
  editorHost.appendChild(editor.element);
  content.appendChild(editorHost);
  requestAnimationFrame(() => {
    if (pane.scrollTop) editor.textarea.scrollTop = pane.scrollTop;
    editor.textarea.addEventListener('scroll', () => { pane.scrollTop = editor.textarea.scrollTop; });
  });

  status = h('div', { class: 'editor-status' });
  function updateStatus(): void {
    if (!status) return;
    const parent = branchOf(pane, base?.branchID ?? null);
    const dirty = paneHasChanges(pane);
    const label = pane.saveState === 'saving' ? t('正在保存…')
      : selected?.pending ? (dirty ? t('虚节点有未暂存修改') : t('虚节点已暂存'))
        : dirty ? t('有未暂存修改') : t('已暂存');
    mount(status,
      h('span', { class: `status-dot ${dirty || pane.saveState === 'saving' ? 'dirty' : 'clean'}` }),
      h('span', {}, label),
      h('span', { class: 'spacer' }),
      h('span', { class: 'muted' }, t('分支：%@', branchDisplayName(parent))),
      h('span', { class: 'muted' }, t('%lld 字 · %lld 行',
        [...pane.body].length, pane.body.split('\n').length)));
  }

  async function persist(): Promise<void> {
    const ok = await saveDraft(pane);
    if (ok) toast(t('草稿已保存'), 'success', 1400);
    refreshActions();
    notify();
  }

  function refreshActions(): void {
    if (!status?.isConnected) return;
    updateStatus();
    if (saveBtn) saveBtn.disabled = !paneHasChanges(pane);
    const blocked = commitBlockedReason(pane);
    if (commitBtn) {
      commitBtn.disabled = Boolean(blocked);
      commitBtn.title = commitTitle(pane);
    }
    if (copyBtn) copyBtn.disabled = pane.body.length === 0;
  }
  paneElement.appendChild(content);
  paneElement.appendChild(h('footer', { class: 'pane-foot' },
    h('button', {
      class: 'btn soft small', onclick: () => openPlaceholderSettings(),
    }, icon('sparkle', 14), t('占位符设置')),
    status));
  setPaneRefreshHandler(pane.id, refreshActions);
  refreshActions();

  void selected;
  return paneElement;
}

function commitBlockedReason(pane: PaneState): string {
  const base = baseRevision(pane);
  if (!base) return '';
  if (base.locked) return t('当前工作起点已上锁，请先解锁或从其他节点新建分支');
  if (!editableRevision(pane, base)) return t('当前工作起点不是分支末端，请先选择末节点或新建分支');
  return '';
}

function commitTitle(pane: PaneState): string {
  const reason = commitBlockedReason(pane);
  if (reason) return reason;
  const selected = revisionInPane(pane, pane.revisionID);
  return selected?.pending ? t('提交后这个虚节点会变为正式节点') : t('提交后会新增一个正式节点');
}

function metadataButton(name: string, label: string, active: boolean, onClick: () => void): HTMLElement {
  return h('button', {
    class: `meta-btn${active ? ' active' : ''}`, title: label, onclick: onClick,
  }, icon(name, 14), h('span', {}, label));
}

function renderTagEditor(pane: PaneState, onChange: () => void): HTMLElement {
  const tags = tagList(pane.tags);
  const input = h('input', {
    class: 'tag-input', placeholder: t('输入标签后按回车'),
    onkeydown: (event: KeyboardEvent) => {
      if (event.key !== 'Enter') return;
      event.preventDefault();
      const value = input.value.trim().replaceAll(',', '，');
      if (!value || tags.includes(value)) { input.value = ''; return; }
      pane.tags = [...tags, value].join(', ');
      input.value = '';
      void saveDraft(pane).then(() => { onChange(); notify(); });
    },
  });
  return h('div', { class: 'tag-editor' },
    ...tags.map((tag) => h('span', { class: 'tag-pill', style: `--tag-color:${tagColor(tag)}` },
      tag,
      h('button', {
        class: 'tag-remove', title: t('移除'), onclick: () => {
          pane.tags = tags.filter((item) => item !== tag).join(', ');
          void saveDraft(pane).then(() => { onChange(); notify(); });
        },
      }, icon('close', 10)))),
    h('label', { class: 'tag-add' }, icon('plus', 12), input));
}

function renderComparePane(pane: PaneState, revision: Revision): HTMLElement {
  const parent = revisionInPane(pane, revision.parentID);
  if (!parent) return h('div', { class: 'pane-content' }, t('首个版本没有上一版'));
  if (!pane.compare || pane.compareFor !== revision.id) {
    if (!pane.compareLoading) {
      pane.compareLoading = true;
      pane.compareFor = revision.id;
      void loadPaneCompare(pane, revision, parent.body);
    }
    return h('div', { class: 'pane-content' }, h('div', { class: 'compare-loading' }, t('正在对照…')));
  }
  return h('div', { class: 'pane-content compare-pane' },
    h('div', { class: 'compare-inline-head' },
      h('strong', {}, t('对照')),
      h('span', { class: 'muted' }, `#${parent.number} → #${revision.number}`),
      h('span', { class: 'spacer' }),
      h('button', {
        class: 'link-btn', onclick: () => { pane.comparing = false; notify(); },
      }, t('退出对照'))),
    renderCompareContent(pane.compare));
}

async function loadPaneCompare(pane: PaneState, revision: Revision, oldBody: string): Promise<void> {
  try {
    const result = await api.compare(oldBody, revision.body);
    if (pane.compareFor === revision.id) pane.compare = result;
  } catch (error) {
    toast(errorMessage(error), 'error');
    pane.comparing = false;
  } finally {
    pane.compareLoading = false;
    notify();
  }
}

function toggleCompare(pane: PaneState, revision: Revision): void {
  if (!revision.parentID) return;
  pane.comparing = !pane.comparing;
  if (pane.comparing) {
    pane.compare = null;
    pane.compareFor = null;
  }
  notify();
}

function renderRevisionPreview(pane: PaneState, revision: Revision): HTMLElement {
  const content = h('div', { class: 'pane-content preview-content' },
    h('div', { class: 'preview-banner' },
      icon('eye', 15),
      h('span', {}, revision.archived ? t('灰色节点') : revision.locked ? t('已上锁的节点') : t('只读预览')),
      h('span', { class: 'spacer' }),
      h('button', {
        class: 'link-btn', onclick: () => {
          pane.revisionID = null;
          notify();
        },
      }, t('返回草稿'))),
    h('h1', { class: 'preview-title' }, revision.title || t('未命名提示词')),
    h('div', { class: 'preview-meta' },
      h('span', {}, versionLabel(revision)),
      h('span', {}, branchDisplayName(branchOf(pane, revision.branchID))),
      h('span', {}, formatTime(revision.createdAt))),
    h('div', { class: 'preview-body' }, renderPlaceholderContent(revision.body, revision.placeholderStyles,
      state.prefs?.placeholderPalette ?? [])),
    revision.summary ? h('div', { class: 'preview-note' }, h('strong', {}, t('简介')), revision.summary) : null,
    revision.details ? h('div', { class: 'preview-note' }, h('strong', {}, t('详细修改记录')), revision.details) : null,
    h('div', { class: 'preview-actions' },
      button(t('复制正文'), { icon: 'copy', disabled: revision.body.length === 0, onClick: () => {
        void api.analyzeText(revision.body, revision.placeholderStyles, state.prefs?.placeholderPalette ?? [])
          .then((analysis) => api.copyText(analysis.plainText))
          .then(() => toast(t('已复制到剪贴板'), 'success', 1600))
          .catch((error) => toast(errorMessage(error), 'error'));
      } }),
      revision.archived
        ? button(t('恢复灰色节点'), { icon: 'restore', onClick: () => {
          void runGraphAction(pane, api.unarchiveRevision, revision.id);
        } })
        : null,
      revision.locked
        ? button(t('解锁节点'), { icon: 'unlock', variant: 'soft', onClick: () => {
          void runGraphAction(pane, api.unlockRevision, revision.id);
        } })
        : null,
      !revision.archived && !revision.locked
        ? button(t('在此新建分支'), { icon: 'branch', onClick: () => openNewBranchDialog(pane, revision) })
        : null,
      !revision.archived && !revision.locked
        ? button(t('合并分支'), { icon: 'merge', onClick: () => { void openMergeDialog(pane, revision); } })
        : null,
      revision.archived
        ? button(t('彻底删除'), { icon: 'trash', variant: 'danger', onClick: () => {
          void (async () => {
            if (!await confirmDialog(t('彻底删除这个灰色节点？'),
              t('子版本和分支起点会接回父节点，删除后无法恢复。'), t('彻底删除'), true)) return;
            try {
              pane.graph = await api.purgeArchivedRevision(pane.promptID, revision.id);
              await loadGraphPreservingSelection(pane);
              notify();
            } catch (error) {
              toast(errorMessage(error), 'error');
            }
          })();
        } })
        : null));
  return content;
}

async function loadGraphPreservingSelection(pane: PaneState): Promise<void> {
  pane.graph = await api.loadGraph(pane.promptID);
  if (!revisionInPane(pane, pane.revisionID)) {
    pane.revisionID = promptByID(pane.promptID)?.baseID ?? null;
  }
}

function renderTrashPreview(pane: PaneState, prompt: NonNullable<ReturnType<typeof promptByID>>): HTMLElement {
  return h('div', { class: 'pane-content trash-preview' },
    h('div', { class: 'preview-banner danger' }, icon('trash', 15), h('span', {}, t('这条提示词在垃圾桶里'))),
    h('h1', { class: 'preview-title' }, prompt.title || t('未命名提示词')),
    h('p', { class: 'muted' }, t('恢复后才能继续编辑。可以在左侧垃圾桶里恢复它。')),
    h('div', { class: 'preview-actions' },
      button(t('恢复提示词'), {
        icon: 'restore', disabled: prompt.trashFolderID !== null,
        title: prompt.trashFolderID !== null ? t('请先在垃圾桶中恢复它所在的文件夹') : t('恢复提示词'),
        onClick: () => {
          void (async () => {
            try {
              state.library = await api.restorePrompt(prompt.id);
              pane.revisionID = promptByID(prompt.id)?.baseID ?? null;
              notify();
            } catch (error) {
              toast(errorMessage(error), 'error');
            }
          })();
        },
      }),
      button(t('永久删除'), {
        icon: 'trash', variant: 'danger', onClick: () => {
          void (async () => {
            if (!await confirmDialog(t('永久删除这个提示词及全部版本？'), t('此操作无法恢复。'), t('永久删除'), true)) return;
            try {
              await purgePromptCompletely(prompt.id);
            } catch (error) {
              toast(errorMessage(error), 'error');
            }
          })();
        },
      })));
}

function banner(name: string, text: string, kind: 'info' | 'warn' | 'neutral'): HTMLElement {
  return h('div', { class: `banner ${kind}` }, icon(name, 14), h('span', {}, text));
}

// Called by the version graph when a node is clicked. Clicking an older node
// previews it read-only; clicking a branch tip previews it or moves the working
// base after saving / discarding the current draft.
export async function selectRevision(
  pane: PaneState, revision: Revision, extend: boolean,
): Promise<void> {
  if (extend) {
    await import('./state').then(({ toggleFoldSelection }) =>
      toggleFoldSelection(pane, revision.id, true));
    return;
  }
  const prompt = promptByID(pane.promptID);
  if (!prompt) return;
  pane.foldSelection.clear();
  pane.comparing = false;
  pane.compare = null;
  pane.compareFor = null;
  pane.compareLoading = false;
  // macOS stages the current draft before it shows any node, including the
  // current base and read-only past revisions.
  if (!await prepareDraftForNavigation(pane)) {
    notify();
    return;
  }
  if (revision.id === prompt.baseID) {
    pane.revisionID = revision.id;
    notify();
    return;
  }
  if (!editableRevision(pane, revision)) {
    pane.revisionID = revision.id;
    notify();
    return;
  }
  if (paneDiffersFromBase(pane)) {
    openRouteChoice(pane, {
      onCommit: () => checkoutRevision(pane, revision.id),
      onDiscard: () => checkoutRevision(pane, revision.id),
    });
    return;
  }
  await checkoutRevision(pane, revision.id);
}
