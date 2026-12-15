import { api, errorMessage } from './api';
import {
  openCommitDialog, openMergeDialog, openNewBranchDialog, openPlaceholderSettings,
  renderCompareContent,
} from './dialogs';
import { contrastColor, tagColor, t } from './i18n';
import { createPlaceholderEditor, renderPlaceholderContent, type PlaceholderEditor } from './placeholder';
import {
  activatePane, baseRevision, branchDisplayName, branchOf, checkoutRevision, closePane,
  copyPaneBody, createPromptNow, discardCurrentChanges, editableRevision, movePane, notify,
  paneCanDiscardChanges, paneDiffersFromBase, paneHasChanges, paneIsReadOnlyPreview,
  prepareDraftForNavigation, promptByID,
  purgePromptCompletely, revisionInPane, setPaneRefreshHandler,
  runGraphAction, saveDraft, scheduleMetadataSave, splitPrompt, state, tagList,
  toggleFoldSelection, versionLabel, openPrompt,
} from './state';
import type { Revision } from './types';
import type { PaneState } from './state';
import {
  button, confirmDialog, formatTime, h, icon, mount, toast,
} from './ui';

const selectionSequence = new WeakMap<PaneState, number>();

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
      dataset: { paneIndex: String(index), paneId: pane.id },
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
        void splitPrompt(payload.slice(7), index);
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
          class: 'recent-item', onclick: () => void openPrompt(prompt.id),
        }, icon('file', 14), h('span', {}, prompt.title || t('未命名提示词')),
        h('span', { class: 'muted small' }, formatTime(prompt.updatedAt))))) : null));
}

function iconAction(
  name: string, title: string, disabled: boolean, onClick: () => void,
  label: string, active = false,
): HTMLButtonElement {
  return h('button', {
    class: `icon-btn text-action${active ? ' active' : ''}`, title, 'aria-label': label, type: 'button', disabled,
    onclick: onClick,
  }, icon(name, 16), h('span', {}, label));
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
  const actions = h('div', { class: 'pane-head-actions' });
  let saveBtn: HTMLButtonElement | null = null;
  let discardBtn: HTMLButtonElement | null = null;
  let commitBtn: HTMLButtonElement | null = null;
  let copyBtn: HTMLButtonElement | null = null;
  let status: HTMLElement | null = null;

  if (prompt.deletedAt === null && selected) {
    const compareButton = iconAction(
      'history',
      compareParent ? (pane.comparing ? t('退出对照') : t('与上一版对照')) : t('首个版本没有上一版'),
      !compareParent,
      () => toggleCompare(pane, selected),
      pane.comparing ? t('退出对照') : t('对照'),
      pane.comparing,
    );
    compareButton.dataset.action = 'compare';
    actions.appendChild(compareButton);
  }
  if (prompt.deletedAt === null) {
    copyBtn = iconAction('copy', t('复制正文'), (readOnly ? selected?.body : pane.body)?.length === 0,
      () => void copyPaneBody(pane), t('复制'));
    actions.appendChild(copyBtn);
  }
  if (prompt.deletedAt === null && !readOnly) {
    saveBtn = iconAction('save', t('暂存（Ctrl+S）'), !paneHasChanges(pane),
      () => void persist(), t('暂存'));
    saveBtn.dataset.action = 'stage';
    actions.appendChild(saveBtn);
    discardBtn = iconAction('restore', t('放弃修改'), false, () => {
      const message = !base
        ? '放弃修改会清空当前尚未提交的草稿，是否继续？'
        : base.pending
          ? '放弃修改会删除当前虚节点并回到来源提交，是否继续？'
          : '放弃修改会回到当前节点最后一次提交的状态，是否继续？';
      void confirmDialog(t('放弃修改'),
        t(message),
        t('放弃修改'), true).then((confirmed) => {
        if (confirmed) void discardCurrentChanges(pane);
      });
    }, t('放弃修改'));
    discardBtn.classList.add('destructive');
    commitBtn = iconAction('commit', commitTitle(pane), Boolean(commitBlockedReason(pane)), () => {
      openCommitDialog(pane);
    }, t('提交'));
    if (paneCanDiscardChanges(pane)) actions.appendChild(discardBtn);
    actions.appendChild(commitBtn);
  }
  if (prompt.deletedAt === null && readOnly && selected && !pane.comparing) {
    if (selected.archived) {
      actions.appendChild(iconAction('restore', t('恢复灰色节点'), false,
        () => { void runGraphAction(pane, api.unarchiveRevision, selected.id); }, t('恢复灰色节点')));
    } else if (selected.locked) {
      actions.appendChild(iconAction('unlock', t('解锁节点'), false,
        () => { void runGraphAction(pane, api.unlockRevision, selected.id); }, t('解锁节点')));
    } else {
      actions.appendChild(iconAction('branch', t('新建分支'), false,
        () => openNewBranchDialog(pane, selected), t('新建分支')));
      actions.appendChild(iconAction('merge', t('合并分支'), false,
        () => { void openMergeDialog(pane, selected); }, t('合并分支')));
    }
  }

  const head = h('header', { class: 'pane-head' },
    h('div', { class: 'pane-head-main' },
    h('div', { class: 'pane-head-left' },
      h('button', {
        class: 'icon-btn', title: t('关闭此提示词窗格'),
        onclick: () => void closePane(pane),
      }, icon('close', 14)),
      handle),
    actions));
  if (prompt.deletedAt === null) {
    head.appendChild(h('div', { class: 'metadata-bar' },
      metadataButton('tag', t('标签'), pane.showTags, () => { pane.showTags = !pane.showTags; notify(); }),
      metadataButton('quote', t('简介'), pane.showSummary, () => { pane.showSummary = !pane.showSummary; notify(); }),
      metadataButton('person', t('作者'), pane.showAuthor, () => { pane.showAuthor = !pane.showAuthor; notify(); })));
  }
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
      const hadDraft = paneDiffersFromBase(pane);
      pane.title = (event.target as HTMLInputElement).value;
      refreshActions();
      if (hadDraft !== paneDiffersFromBase(pane)) notify();
    },
    onfocus: () => { if (state.activePaneID !== pane.id) void activatePane(pane); },
  });
  content.appendChild(titleInput);

  content.appendChild(renderSharedMetadata(pane, editableRevision(pane, base)));
  content.appendChild(h('hr', { class: 'editor-divider' }));

  // Body editor
  const editorHost = h('div', { class: 'editor-host' });
  const editor: PlaceholderEditor = createPlaceholderEditor({
    value: pane.body,
    styles: pane.styles,
    palette: state.prefs?.placeholderPalette ?? [],
    placeholder: t('在这里写提示词。用【名称】标出需要填写的位置。'),
    label: t('提示词正文'),
    onChange: (value, styles) => {
      const hadDraft = paneDiffersFromBase(pane);
      pane.body = value;
      pane.styles = styles;
      refreshActions();
      if (hadDraft !== paneDiffersFromBase(pane)) notify();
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
    const dirty = paneHasChanges(pane);
    const label = pane.saveState === 'saving' ? t('正在保存…')
      : selected?.pending ? (dirty ? t('虚节点有未暂存修改') : t('虚节点已暂存'))
        : dirty ? t('有未暂存修改') : t('已暂存');
    mount(status, h('span', {}, label));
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
    if (discardBtn) {
      if (paneCanDiscardChanges(pane)) {
        if (discardBtn.parentElement !== actions) actions.insertBefore(discardBtn, commitBtn);
      } else {
        discardBtn.remove();
      }
    }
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
    class: `meta-btn${active ? ' active' : ''}`, title: label,
    'aria-label': label, onclick: onClick,
  }, icon(name, 14));
}

function renderSharedMetadata(pane: PaneState, editable: boolean): HTMLElement {
  const prompt = promptByID(pane.promptID);
  const fields = h('div', { class: 'shared-metadata' });
  if (pane.showTags) {
    fields.appendChild(editable ? renderTagEditor(pane) : h('div', { class: 'tag-editor' },
      ...tagList(prompt?.tags ?? pane.tags).map((tag) =>
        h('span', { class: 'tag-pill', style: tagStyle(tag) }, tag))));
  }
  if (pane.showSummary) {
    fields.appendChild(h('div', { class: 'metadata-summary' }, editable
      ? h('textarea', {
        class: 'summary-input', value: pane.summary,
        placeholder: t('【简要介绍一下提示词】'),
        oninput: (event: Event) => {
          pane.summary = (event.target as HTMLTextAreaElement).value;
          scheduleMetadataSave(pane);
        },
      })
      : h('p', {}, prompt?.summary || t('【简要介绍一下提示词】'))));
  }
  if (pane.showAuthor) {
    fields.appendChild(h('div', { class: 'metadata-author' },
      icon('person', 14), editable
        ? h('input', {
          class: 'text-input metadata-author-input', value: pane.author, placeholder: t('作者'),
          oninput: (event: Event) => {
            pane.author = (event.target as HTMLInputElement).value;
            scheduleMetadataSave(pane);
          },
        })
        : h('span', {}, prompt?.author || t('作者'))));
  }
  return fields;
}

function renderTagEditor(pane: PaneState): HTMLElement {
  const tags = tagList(promptByID(pane.promptID)?.tags ?? pane.tags);
  const update = (next: string) => {
    pane.tags = next;
    void api.saveTags(pane.promptID, next).then((library) => {
      state.library = library;
      for (const other of state.panes) {
        if (other.promptID === pane.promptID) other.tags = promptByID(pane.promptID)?.tags ?? next;
      }
      notify();
    }).catch((error) => {
      pane.tags = promptByID(pane.promptID)?.tags ?? '';
      toast(errorMessage(error), 'error');
      notify();
    });
  };
  const input = h('input', {
    class: 'tag-input', placeholder: t('输入标签后按回车'),
    onkeydown: (event: KeyboardEvent) => {
      if (event.key !== 'Enter') return;
      event.preventDefault();
      const value = input.value.trim().replaceAll(',', '，');
      if (!value || tags.includes(value)) { input.value = ''; return; }
      input.value = '';
      update([...tags, value].join(', '));
    },
  });
  return h('div', { class: 'tag-editor' },
    ...tags.map((tag) => h('span', { class: 'tag-pill', style: tagStyle(tag) },
      tag,
      h('button', {
        class: 'tag-remove', title: t('移除'), onclick: () => {
          update(tags.filter((item) => item !== tag).join(', '));
        },
      }, icon('close', 10)))),
    h('label', { class: 'tag-add' }, icon('plus', 12), input));
}

function tagStyle(tag: string): string {
  const color = tagColor(tag);
  return `--tag-color:${color};--tag-ink:${contrastColor(color)}`;
}

function renderComparePane(pane: PaneState, revision: Revision): HTMLElement {
  const parent = revisionInPane(pane, revision.parentID);
  if (!parent) return h('div', { class: 'pane-content' }, t('首个版本没有上一版'));
  const compareKey = JSON.stringify([revision.id, parent.body, revision.body]);
  if (pane.compareFor !== compareKey) {
    pane.compare = null;
    pane.compareFor = compareKey;
    pane.compareLoading = false;
  }
  if (!pane.compare) {
    if (!pane.compareLoading) {
      pane.compareLoading = true;
      void loadPaneCompare(pane, parent.body, revision.body, compareKey);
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
    renderSharedMetadata(pane, false),
    renderCompareContent(pane.compare,
      t('旧 #%lld%@', parent.number, parent.versionName ? ` · ${parent.versionName}` : ''),
      t('新 #%lld%@', revision.number, revision.versionName ? ` · ${revision.versionName}` : '')));
}

async function loadPaneCompare(pane: PaneState, oldBody: string, newBody: string, compareKey: string): Promise<void> {
  try {
    const result = await api.compare(oldBody, newBody);
    if (pane.comparing && pane.compareFor === compareKey) pane.compare = result;
  } catch (error) {
    if (pane.compareFor === compareKey) {
      toast(errorMessage(error), 'error');
      pane.comparing = false;
    }
  } finally {
    if (pane.compareFor === compareKey) {
      pane.compareLoading = false;
      notify();
    }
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
  const editing = baseRevision(pane);
  const returnID = promptByID(pane.promptID)?.baseID ?? null;
  const draftNotice = editing && paneDiffersFromBase(pane)
    ? t('正在编辑「%@」的末节点；如需更改当前节点，需先提交「%@」的末节点',
      branchDisplayName(branchOf(pane, editing.branchID)),
      branchDisplayName(branchOf(pane, editing.branchID)))
    : '';
  const content = h('div', { class: 'pane-content preview-content' },
    returnID && returnID !== revision.id ? h('div', { class: 'preview-banner' },
      icon(draftNotice ? 'pencil' : 'eye', 15),
      draftNotice ? h('span', {}, draftNotice) : null,
      h('span', { class: 'spacer' }),
      h('button', {
        class: 'link-btn', onclick: () => {
          selectionSequence.set(pane, (selectionSequence.get(pane) ?? 0) + 1);
          pane.revisionID = returnID;
          notify();
        },
      }, t('返回正在编辑的节点'))) : null,
    h('h1', { class: 'preview-title' }, revision.title || t('未命名提示词')),
    renderSharedMetadata(pane, false),
    h('div', { class: 'preview-meta' },
      h('span', {}, versionLabel(revision)),
      h('span', {}, branchDisplayName(branchOf(pane, revision.branchID))),
      h('span', {}, formatTime(revision.createdAt))),
    h('div', { class: 'preview-readonly' }, icon('lock', 13),
      t(revision.locked ? '已上锁 · 只读' : '过去节点只读；要修改请先新建分支')),
    revision.summary ? h('div', { class: 'preview-note' }, h('strong', {}, t('简要备注')), revision.summary) : null,
    revision.details ? h('div', { class: 'preview-note' }, h('strong', {}, t('详细修改记录')), revision.details) : null,
    h('hr', { class: 'editor-divider' }),
    h('div', { class: 'preview-body' }, renderPlaceholderContent(revision.body, revision.placeholderStyles,
      state.prefs?.placeholderPalette ?? [])));
  return content;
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
// previews it read-only; a saved draft stays on its original base when
// browsing another branch tip.
export async function selectRevision(
  pane: PaneState, revision: Revision, extend: boolean,
): Promise<void> {
  if (extend) {
    await toggleFoldSelection(pane, revision.id, true);
    return;
  }
  const sequence = (selectionSequence.get(pane) ?? 0) + 1;
  selectionSequence.set(pane, sequence);
  let prompt = promptByID(pane.promptID);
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
  if (selectionSequence.get(pane) !== sequence) return;
  prompt = promptByID(pane.promptID);
  if (!prompt) return;
  if (revision.id === prompt.baseID) {
    pane.revisionID = revision.id;
    notify();
    return;
  }
  if (!editableRevision(pane, revision) || paneDiffersFromBase(pane)) {
    pane.revisionID = revision.id;
    notify();
    return;
  }
  await checkoutRevision(pane, revision.id);
}
