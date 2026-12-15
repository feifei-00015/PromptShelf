import { api, errorMessage } from './api';
import {
  activatePane, activePane, closePane, notify, openPrompt, splitPrompt, state, toggleFoldSelection,
  saveDraft, flushPane, panelCollapsed, setPanelCollapsed, updatePreferences,
} from './state';
import { openSettings } from './settings';
import { QUICK_BALL_COLORS } from './quickball';
import { computeVisibleRows, renderVersionTree } from './graph';
import { selectRevision } from './editor';
import { t } from './i18n';
import { confirmDialog, h, showModal, wait, toast } from './ui';
import { openCommitDialog, openCompareDialog, renderCompareContent } from './dialogs';
import { addPromptToFirstEmptyModule } from './workbench';

// A scripted smoke test of the real WebView UI. It runs only when the binary is
// started with PROMPTSHELF_SELFTEST=1 and an isolated data directory, so it
// never touches user data. Results go to client.log.
export async function runSelfTest(): Promise<void> {
  const results: string[] = [];
  const check = (name: string, condition: boolean, detail = '') => {
    results.push(`${condition ? 'PASS' : 'FAIL'} ${name}${detail ? ` (${detail})` : ''}`);
    if (!condition) api.logClient(`SELFTEST FAIL ${name} ${detail}`);
  };
  const waitFor = async (ms = 400) => wait(ms);

  try {
    check('bootstrap prompts', state.library.prompts.length >= 2, String(state.library.prompts.length));
    const weekly = state.library.prompts.find((prompt) => prompt.title === '周报生成') ?? state.library.prompts[0];
    if (!weekly) throw new Error('no seed prompt');
    if (panelCollapsed()) setPanelCollapsed(false);
    await openPrompt(weekly.id);
    await waitFor(500);
    const pane = activePane();
    check('pane opened', Boolean(pane));
    check('graph loaded', (pane?.graph?.revisions.length ?? 0) === 15, String(pane?.graph?.revisions.length));
    check('pane DOM', document.querySelectorAll('.pane').length === 1);
    const rectOf = (selector: string) => document.querySelector(selector)?.getBoundingClientRect();
    const explorerRect = rectOf('.explorer');
    const editorRect = rectOf('.pane');
    const panelRect = rectOf('.function-panel');
    const bodyRect = rectOf('.pe');
    check('layout widths', (explorerRect?.width ?? 0) > 150 && (editorRect?.width ?? 0) > 320 &&
      (panelRect?.width ?? 0) > 240, `${explorerRect?.width}/${editorRect?.width}/${panelRect?.width}`);
    check('editor has height', (bodyRect?.height ?? 0) > 180, String(bodyRect?.height));
    check('no horizontal overflow', document.documentElement.scrollWidth <= window.innerWidth + 1,
      `${document.documentElement.scrollWidth}/${window.innerWidth}`);
    document.querySelector<HTMLButtonElement>('.panel-head .icon-btn')?.click();
    const rail = rectOf('.function-panel.collapsed');
    const collapsedEditor = rectOf('.editor-host-shell');
    check('collapsed rail gives space back to editor', rail?.width === 48 &&
      collapsedEditor?.right === window.innerWidth - 48);
    document.querySelector<HTMLButtonElement>('.rail-button')?.click();
    check('expanded panel restores layout', rectOf('.function-panel')?.width === panelRect?.width);
    const previewRow = document.querySelector<HTMLElement>('.prompt-row');
    previewRow?.dispatchEvent(new MouseEvent('mouseenter'));
    await waitFor(500);
    check('prompt hover preview appears', document.querySelectorAll('.hover-card:not(.graph-hover)').length === 1);
    notify();
    check('prompt hover preview closes on sidebar refresh',
      document.querySelectorAll('.hover-card:not(.graph-hover)').length === 0);
    const staleRow = document.querySelector<HTMLElement>('.prompt-row');
    staleRow?.dispatchEvent(new MouseEvent('mouseenter'));
    notify();
    await waitFor(500);
    check('removed prompt row cannot reopen hover preview',
      document.querySelectorAll('.hover-card:not(.graph-hover)').length === 0);
    check('graph rendered', document.querySelectorAll('.graph-node').length > 0,
      String(document.querySelectorAll('.graph-node').length));
    const rowChild = pane?.graph?.revisions.find((revision) => revision.parentID &&
      pane.graph?.revisions.some((parent) => parent.id === revision.parentID && parent.branchID === revision.branchID));
    const rowParent = pane?.graph?.revisions.find((revision) => revision.id === rowChild?.parentID);
    if (rowChild && rowParent) {
      const rowSibling = { ...rowChild, id: 'same-lane-sibling', number: rowChild.number + 100 };
      const rows = computeVisibleRows([rowParent, rowChild, rowSibling],
        new Set([rowParent.id, rowChild.id, rowSibling.id]));
      check('same-lane sibling nodes occupy distinct rows', rows.get(rowChild.id) !== rows.get(rowSibling.id));
      check('sibling follows its parent', (rows.get(rowSibling.id) ?? 0) > (rows.get(rowParent.id) ?? 0));
    }
    const graphScroller = document.querySelector<HTMLElement>('.graph-scroll');
    check('version tree fits panel without fixed inspector',
      !document.querySelector('.node-inspector') &&
      (graphScroller?.scrollWidth ?? 0) <= (graphScroller?.clientWidth ?? 0) + 1);
    const namedNode = [...document.querySelectorAll<SVGGElement>('.graph-node')]
      .find((node) => node.querySelector('.node-label') && pane?.graph?.revisions.some((revision) =>
        revision.id === node.dataset.revisionID && revision.versionName.trim()));
    const namedRevision = pane?.graph?.revisions.find((revision) => revision.id === namedNode?.dataset.revisionID);
    if (namedRevision && namedNode) {
      check('named graph node omits numeric suffix',
        namedNode?.querySelector('.node-label')?.textContent === namedRevision.versionName.trim());
    }
    check('placeholder editor', document.querySelectorAll('.pe-input').length >= 1);
    check('placeholder colours', document.querySelectorAll('.pe-token').length >= 3,
      String(document.querySelectorAll('.pe-token').length));
    check('editor actions have Chinese labels', [...document.querySelectorAll<HTMLButtonElement>('.pane-head-actions button')]
      .every((button) => Boolean(button.querySelector('span')?.textContent)));
    if (pane) {
      const committedBody = pane.body;
      check('clean tip hides discard action',
        ![...document.querySelectorAll<HTMLButtonElement>('.pane-head-actions button')]
          .some((button) => button.textContent?.includes(t('放弃修改'))));
      const discardInput = document.querySelector<HTMLTextAreaElement>('.pe-input');
      if (discardInput) {
        discardInput.value = `${committedBody}\n误输入`;
        discardInput.dispatchEvent(new Event('input', { bubbles: true }));
      }
      await waitFor(80);
      const discard = [...document.querySelectorAll<HTMLButtonElement>('.pane-head-actions button')]
        .find((button) => button.textContent?.includes(t('放弃修改')));
      check('discard action available while editing', Boolean(discard && !discard.disabled));
      const dangerSample = document.createElement('span');
      dangerSample.style.backgroundColor = 'var(--danger)';
      document.body.appendChild(dangerSample);
      check('discard action is red', Boolean(discard &&
        getComputedStyle(discard).backgroundColor === getComputedStyle(dangerSample).backgroundColor));
      dangerSample.remove();
      discard?.click();
      await waitFor(80);
      check('discard asks for confirmation',
        document.querySelector('.modal-body')?.textContent?.includes(t('放弃修改会回到当前节点最后一次提交的状态，是否继续？')) === true);
      [...document.querySelectorAll<HTMLButtonElement>('.modal-foot button')]
        .find((button) => button.textContent === t('取消'))?.click();
      await waitFor(180);
      check('cancel discard keeps edits', pane.body.endsWith('误输入'));
      discard?.click();
      await waitFor(80);
      const confirm = [...document.querySelectorAll<HTMLButtonElement>('.modal-foot button')]
        .find((button) => button.textContent === t('放弃修改'));
      confirm?.click();
      await waitFor(400);
      check('discard restores committed draft', pane.body === committedBody &&
        state.library.prompts.find((prompt) => prompt.id === pane.promptID)?.body === committedBody &&
        document.querySelector<HTMLTextAreaElement>('.pe-input')?.value === committedBody);
      check('discard action disappears after restore',
        ![...document.querySelectorAll<HTMLButtonElement>('.pane-head-actions button')]
          .some((button) => button.textContent?.includes(t('放弃修改'))));
    }

    // Suffixes collapse when idle and become visible while editing so the
    // textarea caret and coloured mirror use the same character widths.
    const tokenSuffix = document.querySelector<HTMLElement>('.pe-suffix');
    const suffixDisplay = () => document.querySelector<HTMLElement>('.pe-suffix')?.style.display;
    const tokenInput = document.querySelector<HTMLTextAreaElement>('.pe-input');
    if (tokenSuffix && tokenInput && pane?.analysis?.tokens.length) {
      const token = [...pane.analysis.tokens].sort((a, b) => a.range.location - b.range.location)[0];
      tokenInput.focus();
      tokenInput.setSelectionRange(token.range.location + 1, token.range.location + 1);
      tokenInput.dispatchEvent(new Event('select', { bubbles: true }));
      await waitFor(80);
      check('suffix visible while editing', suffixDisplay() === 'inline', suffixDisplay());
      tokenInput.setSelectionRange(0, 0);
      tokenInput.dispatchEvent(new Event('select', { bubbles: true }));
      await waitFor(80);
      check('suffix stays visible for caret alignment', suffixDisplay() === 'inline', suffixDisplay());
      tokenInput.blur();
      check('suffix leaves no idle gap', suffixDisplay() === 'none', suffixDisplay());
      // IME composition must not be swallowed by the highlight mirror.
      tokenInput.dispatchEvent(new CompositionEvent('compositionstart', { bubbles: true }));
      const composing = tokenInput.closest('.pe')?.classList.contains('composing') ?? false;
      tokenInput.dispatchEvent(new CompositionEvent('compositionend', { bubbles: true }));
      const composingEnded = !(tokenInput.closest('.pe')?.classList.contains('composing') ?? true);
      check('composition state toggles', composing && composingEnded);
    }

    if (pane) {
      const before = pane.graph?.revisions.length ?? 0;
      const baseBody = pane.body;
      const textarea = document.querySelector<HTMLTextAreaElement>('.pe-input');
      if (textarea) {
        textarea.value = `${baseBody}\n自检追加一行。`;
        textarea.dispatchEvent(new Event('input', { bubbles: true }));
        await waitFor(1600);
        let library = await api.getLibrary();
        let saved = library.prompts.find((prompt) => prompt.id === weekly.id);
        check('typing stays unstaged', !(saved?.body.endsWith('自检追加一行。') ?? true));
        const stageButton = document.querySelector<HTMLButtonElement>('[data-action="stage"]');
        check('stage button enabled while dirty', Boolean(stageButton && !stageButton.disabled));
        const draftNode = () => [...document.querySelectorAll<SVGGElement>('.graph-node')]
          .find((node) => node.dataset.revisionID === saved?.baseID);
        check('dirty base shows edit badge', Boolean(draftNode()?.querySelector('.draft-badge')));
        const staged = await saveDraft(pane);
        library = await api.getLibrary();
        saved = library.prompts.find((prompt) => prompt.id === weekly.id);
        check('explicit stage saves draft', staged && (saved?.body.endsWith('自检追加一行。') ?? false));
        check('staged node shows edit badge', Boolean(draftNode()?.querySelector('.draft-badge')));
        const older = pane.graph?.revisions.find((revision) =>
          revision.id !== saved?.baseID && !revision.pending);
        if (older && saved?.baseID) {
          await selectRevision(pane, older, false);
          await waitFor(120);
          pane.showTags = true;
          pane.showSummary = true;
          pane.showAuthor = true;
          notify();
          await waitFor(120);
          check('metadata controls remain on old versions',
            document.querySelectorAll('.pane-head .metadata-bar .meta-btn').length === 3 &&
            Boolean(document.querySelector('.preview-content .metadata-summary')) &&
            Boolean(document.querySelector('.preview-content .metadata-author')));
          check('old version metadata is read only',
            !document.querySelector('.preview-content .shared-metadata input, .preview-content .shared-metadata textarea'));
          check('old version read-only reason is visible',
            document.querySelector('.preview-readonly')?.textContent?.includes(t('过去节点只读；要修改请先新建分支')) ?? false);
          check('old version actions stay in header',
            Boolean([...document.querySelectorAll<HTMLButtonElement>('.pane-head-actions button')]
              .find((action) => action.dataset.tooltip === t('复制正文'))) &&
            !document.querySelector('.preview-content .preview-actions'));
          check('old version has no discard action',
            ![...document.querySelectorAll<HTMLButtonElement>('.pane-head-actions button')]
              .some((action) => action.textContent?.includes(t('放弃修改'))));
          const previousMetadata = state.library.prompts.find((prompt) => prompt.id === pane.promptID);
          if (previousMetadata) {
            state.library = await api.saveMetadata(pane.promptID, '跨版本简介', previousMetadata.author);
            state.library = await api.saveTags(pane.promptID, '跨版本标签');
            notify();
            await waitFor(120);
            check('old version shows current prompt metadata',
              document.querySelector('.preview-content .metadata-summary')?.textContent === '跨版本简介' &&
              document.querySelector('.preview-content .tag-pill')?.textContent === '跨版本标签');
            state.library = await api.saveMetadata(pane.promptID, previousMetadata.summary, previousMetadata.author);
            state.library = await api.saveTags(pane.promptID, previousMetadata.tags);
            pane.tags = previousMetadata.tags;
            notify();
          }
          check('preview shows draft notice', Boolean(document.querySelector('.preview-banner')?.textContent
            ?.includes('如需更改当前节点，需先提交')));
          check('preview selects exactly its node', document.querySelectorAll('.graph-node.selected').length === 1 &&
            document.querySelector<SVGGElement>('.graph-node.selected')?.dataset.revisionID === older.id);
          check('preview omits old label', !document.querySelector('.pane')?.textContent?.includes('只读预览'));
          document.querySelector<HTMLButtonElement>('.preview-banner button')?.click();
          await waitFor(120);
          check('return selects editing node', pane.revisionID === saved.baseID &&
            document.querySelectorAll('.graph-node.selected').length === 1);
          check('editing node has no notice', !document.querySelector('.pane-content > .banner.neutral'));
        }
        await flushPane(pane);
        const compareButton = document.querySelector<HTMLButtonElement>('[data-action="compare"]');
        compareButton?.click();
        await waitFor(500);
        check('inline compare rows', document.querySelectorAll('.pane .compare-row').length > 0,
          String(document.querySelectorAll('.pane .compare-row').length));
        const compareColumns = document.querySelector('.pane .compare-columns');
        check('inline compare labels', Boolean(compareColumns?.children[1]?.textContent?.includes('#') &&
          compareColumns.children[2]?.textContent?.includes('#')));
        check('inline compare row IDs', Boolean(document.querySelector('.pane .compare-status small')?.textContent));
        const compared = pane.graph?.revisions.find((revision) => revision.id === pane.revisionID);
        if (compared && pane.comparing) {
          const body = compared.body;
          const key = pane.compareFor;
          compared.body = `${body} 自检比对更新`;
          state.editorContentVersion++;
          notify();
          await waitFor(500);
          check('compare refreshes after version body changes', pane.compareFor !== key &&
            (document.querySelector('.pane .compare-table')?.textContent?.includes('自检比对更新') ?? false));
          compared.body = body;
          state.editorContentVersion++;
          notify();
          await waitFor(500);
        }
        const exitCompare = document.querySelector<HTMLButtonElement>('[data-action="compare"]');
        exitCompare?.click();
        await waitFor(250);
        const commit = await api.commit({
          promptID: pane.promptID, title: pane.title, body: pane.body, tags: pane.tags,
          styles: pane.styles, versionName: '', summary: '自检提交', details: '脚本检查',
        });
        pane.graph = commit.graph;
        state.library = commit.library;
        pane.revisionID = commit.revisionID;
        check('commit creates revision', commit.graph.revisions.length === before + 1,
          `${before} -> ${commit.graph.revisions.length}`);
        check('commit selection', commit.revisionID !== '');
        notify();
        check('committed node clears edit badge', !document.querySelector('.graph-node .draft-badge'));
        const other = state.library.prompts.find((prompt) => prompt.id !== pane.promptID && prompt.baseID);
        if (other) {
          await splitPrompt(other.id);
          check('split pane selects its graph', activePane()?.promptID === other.id &&
            document.querySelectorAll('.graph-node.selected').length === 1 &&
            document.querySelector<SVGGElement>('.graph-node.selected')?.dataset.revisionID === other.baseID);
          document.querySelector<HTMLElement>(`.pane-wrap[data-pane-id="${pane.id}"] .pe-input`)
            ?.dispatchEvent(new MouseEvent('mousedown', { bubbles: true }));
          await waitFor(100);
          check('clicking first editor follows its version tree', activePane()?.id === pane.id &&
            document.querySelector<SVGGElement>('.graph-node.selected')?.dataset.revisionID === pane.revisionID);
          const otherPane = state.panes.find((item) => item.promptID === other.id);
          if (otherPane) {
            document.querySelector<HTMLElement>(`.pane-wrap[data-pane-id="${otherPane.id}"] .pe-input`)
              ?.dispatchEvent(new MouseEvent('mousedown', { bubbles: true }));
            await waitFor(100);
            check('clicking second editor follows its version tree', activePane()?.id === otherPane.id &&
              document.querySelector<SVGGElement>('.graph-node.selected')?.dataset.revisionID === other.baseID);
          }
          const switching = activatePane(pane);
          check('pane switch selects graph immediately', activePane()?.id === pane.id &&
            document.querySelectorAll('.graph-node.selected').length === 1 &&
            document.querySelector<SVGGElement>('.graph-node.selected')?.dataset.revisionID === pane.revisionID);
          await switching;
          if (otherPane) await closePane(otherPane);
        }
      }
    }

    // Fold selection is computed by Go.
    if (pane?.graph) {
      const revisions = [...pane.graph.revisions].sort((a, b) => a.number - b.number);
      if (revisions.length >= 3) {
        await toggleFoldSelection(pane, revisions[2].id, true);
        await toggleFoldSelection(pane, revisions[3].id, true);
        const reason = await api.foldEligibility(pane.promptID, [...pane.foldSelection]);
        check('fold eligibility callable', typeof reason === 'string', reason);
      }
    }

    // Version operations: branch + discard, lock + unlock, fold + unfold.
    if (pane?.graph) {
      const revisions = [...pane.graph.revisions].sort((a, b) => a.number - b.number);
      const source = revisions.find((revision) => !revision.archived && !revision.locked && !revision.pending);
      if (source) {
        try {
          const branchResult = await api.newBranch(pane.promptID, source.id, '自检分支');
          pane.graph = branchResult.graph;
          state.library = branchResult.library;
          const pending = branchResult.graph.revisions.find((revision) => revision.pending);
          check('new branch makes ghost node', Boolean(pending));
          if (pending) {
            const discarded = await api.discardPending(pane.promptID, pending.id);
            pane.graph = discarded.graph;
            state.library = discarded.library;
            check('discard ghost node', !discarded.graph.revisions.some((revision) => revision.pending));
          }
        } catch (error) {
          check('new branch makes ghost node', false, errorMessage(error));
        }
      }
      const lockable = pane.graph.revisions.find((revision) =>
        !revision.archived && !revision.locked && !revision.pending);
      if (lockable) {
        try {
          pane.graph = await api.lockRevision(pane.promptID, lockable.id);
          check('lock revision', pane.graph.revisions.some((revision) => revision.id === lockable.id && revision.locked));
          pane.graph = await api.unlockRevision(pane.promptID, lockable.id);
          check('unlock revision', pane.graph.revisions.some((revision) => revision.id === lockable.id && !revision.locked));
        } catch (error) {
          check('lock revision', false, errorMessage(error));
        }
      }
      // Find a foldable pair on one branch and round-trip it.
      const byBranch = new Map<string, typeof revisions>();
      for (const revision of pane.graph.revisions) {
        if (revision.archived || revision.locked || revision.pending || !revision.branchID) continue;
        const list = byBranch.get(revision.branchID) ?? [];
        list.push(revision);
        byBranch.set(revision.branchID, list);
      }
      let folded = false;
      for (const list of byBranch.values()) {
        const ordered = [...list].sort((a, b) => a.number - b.number);
        for (let index = 0; index + 1 < ordered.length && !folded; index++) {
          const pair = [ordered[index].id, ordered[index + 1].id];
          const reason = await api.foldEligibility(pane.promptID, pair);
          if (reason) continue;
          pane.graph = await api.fold(pane.promptID, pair);
          const group = pane.graph.foldGroups[pane.graph.foldGroups.length - 1];
          check('fold versions', Boolean(group));
          if (group) {
            const tree = renderVersionTree(pane);
            const firstNode = [...tree.querySelectorAll<SVGGElement>('.graph-node')]
              .find((node) => node.dataset.revisionID === group.firstID);
            const foldToggle = firstNode?.querySelector<SVGGElement>('.fold-toggle');
            check('fold keeps first revision node', Boolean(firstNode?.querySelector('circle') && foldToggle));
            const prompt = state.library.prompts.find((item) => item.id === pane.promptID);
            const previousBaseID = prompt?.baseID;
            const previousRevisionID = pane.revisionID;
            if (prompt) prompt.baseID = group.firstID;
            firstNode?.querySelector('circle')?.dispatchEvent(new MouseEvent('click', { bubbles: true }));
            await waitFor(50);
            check('fold first node opens revision', pane.revisionID === group.firstID &&
              !pane.expandedGroups.has(group.id));
            pane.revisionID = group.lastID;
            pane.expandedGroups.delete(group.id);
            const selectedFold = renderVersionTree(pane);
            check('selected folded node stays visible', pane.expandedGroups.has(group.id) &&
              selectedFold.querySelectorAll('.graph-node.selected').length === 1 &&
              selectedFold.querySelector<SVGGElement>('.graph-node.selected')?.dataset.revisionID === group.lastID);
            if (prompt) prompt.baseID = previousBaseID ?? null;
            pane.revisionID = previousRevisionID;
            pane.expandedGroups.delete(group.id);
            foldToggle?.dispatchEvent(new MouseEvent('click', { bubbles: true }));
            check('fold toggle expands separately', pane.expandedGroups.has(group.id));
            pane.expandedGroups.delete(group.id);
            pane.graph = await api.unfold(pane.promptID, group.id);
            check('unfold versions', !pane.graph.foldGroups.some((item) => item.id === group.id));
          }
          folded = true;
        }
        if (folded) break;
      }
      if (!folded) check('fold versions', false, 'no foldable pair in seed data');
    }

    // Compare view renders through the Go diff.
    openCompareDialog('自检对照', '第一行\n第二行', '第一行\n改过的第二行');
    await waitFor(500);
    check('compare dialog rows', document.querySelectorAll('.compare-row').length > 0,
      String(document.querySelectorAll('.compare-row').length));
    const compareLine = (id: string) => ({ id, block: 1, kind: 'text', marker: '',
      segments: [{ text: id, kind: 'equal' as const }], trailing: '' });
    const grouped = renderCompareContent({
      rows: [{ id: 1, status: '⇄', old: [compareLine('A01'), compareLine('A02')], new: [compareLine('B01')] }],
      oldLineCount: 2, newLineCount: 1, complete: true,
    });
    check('grouped compare counts lines', Boolean(grouped.querySelector('.compare-head')?.textContent?.includes('A 2/2') &&
      grouped.querySelector('.compare-head')?.textContent?.includes('B 1/1')));
    document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
    await waitFor(250);

    // Workbench renders and structural actions round-trip through Go.
    state.right.page = 'workbench';
    setPanelCollapsed(false);
    notify();
    await waitFor(400);
    const initialCards = state.workbench.cards.length;
    check('workbench rendered', document.querySelectorAll('.wb-card').length === initialCards,
      `${document.querySelectorAll('.wb-card').length}/${initialCards}`);
    check('workbench source badges', document.querySelectorAll('.wb-source').length === initialCards,
      String(document.querySelectorAll('.wb-source').length));
    const plainCard = state.workbench.cards.find((card) => card.body && !card.styles.length);
    if (plainCard) {
      const renderedCard = [...document.querySelectorAll<HTMLElement>('.wb-card')]
        .find((card) => card.querySelector('.wb-title')?.textContent === plainCard.name);
      check('workbench placeholder count follows body',
        renderedCard?.querySelector('.wb-meta')?.textContent?.includes(
          t('%lld 个占位符', (plainCard.body.match(/【[^】]+】/gu) ?? []).length)) ?? false);
    }
    const added = await api.addWorkbenchCard('自检卡片');
    state.workbench = added;
    notify();
    await waitFor(300);
    check('workbench add card', state.workbench.cards.length === initialCards + 1);
    const created = state.workbench.cards[state.workbench.cards.length - 1];
    state.workbench = await api.workbenchDeleteCard(created.id);
    notify();
    check('workbench delete card', state.workbench.cards.length === initialCards);

    state.workbench = await api.addWorkbenchCard('自检空模块');
    notify();
    const emptyCard = state.workbench.cards[state.workbench.cards.length - 1];
    addPromptToFirstEmptyModule(weekly);
    await waitFor(500);
    const filledCard = state.workbench.cards.find((card) => card.id === emptyCard.id);
    check('workbench fills first empty module', filledCard?.sourceID !== null &&
      filledCard?.sourceID !== undefined);
    state.workbench = await api.workbenchDeleteCard(emptyCard.id);
    notify();

    // Generated preview joins cards and exposes placeholder replacement rows.
    const previewButton = document.querySelector<HTMLButtonElement>('[data-action="preview"]');
    previewButton?.click();
    await waitFor(700);
    check('preview opens', document.querySelectorAll('.preview-paper').length === 1);
    check('preview placeholders', (document.querySelectorAll('.preview-placeholder').length ?? 0) > 0,
      String(document.querySelectorAll('.preview-placeholder').length));
    check('preview edit rows', document.querySelectorAll('.replace-row').length > 0);
    document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
    await waitFor(250);

    // Quick ball settings page.
    state.right.page = 'quickBall';
    notify();
    await waitFor(300);
    check('quick ball slots', document.querySelectorAll('.slot').length === 10);
    check('quick ball filled slots', document.querySelectorAll('.slot.filled').length === 2,
      String(document.querySelectorAll('.slot.filled').length));
    check('quick ball slot palette', [...document.querySelectorAll<HTMLElement>('.slot')].every((slot, index) =>
      slot.style.getPropertyValue('--slot-color').toUpperCase() === QUICK_BALL_COLORS[index]));
    const items = await api.quickBallItems();
    check('quick ball items', items.assigned === 2, String(items.assigned));

    // Settings modal opens and closes with Escape.
    openSettings();
    await waitFor(300);
    check('settings modal', document.querySelectorAll('.modal').length === 1);
    document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
    await waitFor(300);
    check('settings closes', document.querySelectorAll('.modal').length === 0);

    const confirmWithEnter = confirmDialog('键盘确认', '按 Enter 确认', '确定', true);
    document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }));
    check('danger confirmation accepts Enter', await confirmWithEnter);
    await waitFor(250);
    const cancelWithEscape = confirmDialog('键盘取消', '按 Escape 取消');
    document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
    check('confirmation cancels with Escape', !(await cancelWithEscape));
    await waitFor(250);
    let submittedFromTextarea = false;
    const textarea = h('textarea');
    showModal({ title: '多行输入', body: textarea,
      actions: [{ label: '确定', variant: 'primary', onClick: () => { submittedFromTextarea = true; } }] });
    textarea.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }));
    check('Enter in multiline input stays in the field', !submittedFromTextarea);
    document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
    await waitFor(250);
    const editablePane = activePane();
    if (editablePane?.title.trim()) {
      openCommitDialog(editablePane);
      check('commit note is optional',
        document.querySelector<HTMLButtonElement>('.modal-foot .btn.primary')?.disabled === false);
      document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
      await waitFor(250);
    }

    // Multiple panes: splitting must keep independent state and close cleanly.
    const second = state.library.prompts.find((prompt) => prompt.id !== weekly.id);
    if (second) {
      await splitPrompt(second.id, state.panes.length);
      await waitFor(400);
      check('split pane', state.panes.length === 2 && document.querySelectorAll('.pane').length === 2,
        `${state.panes.length}/${document.querySelectorAll('.pane').length}`);
      const extra = state.panes.find((item) => item.promptID === second.id);
      if (extra) {
        await closePane(extra);
        await waitFor(200);
        check('close pane', state.panes.length === 1);
      }
    }

    // "New prompt" opens an editor immediately (no title modal) and focuses
    // the title, matching the macOS + button.
    const panesBeforeCreate = state.panes.length;
    state.explorer.selectedTags.add('工作');
    document.querySelector<HTMLButtonElement>('.explorer-actions button')?.click();
    await waitFor(800);
    check('new prompt opens immediately', state.panes.length === panesBeforeCreate &&
      document.querySelectorAll('.modal').length === 0,
      `${panesBeforeCreate} -> ${state.panes.length} modals=${document.querySelectorAll('.modal').length}`);
    const focusClass = document.activeElement?.className ?? 'none';
    check('new prompt title focused', document.activeElement?.classList.contains('title-input') ?? false,
      focusClass);
    check('new prompt preserves tag filter', state.explorer.selectedTags.has('工作'));
    state.explorer.selectedTags.clear();
    notify();
    await waitFor(200);

    // Typing in the search box must keep focus while results re-render.
    const searchInput = document.querySelector<HTMLInputElement>('.search-box input');
    if (searchInput) {
      searchInput.focus();
      searchInput.value = '周报';
      searchInput.dispatchEvent(new Event('input', { bubbles: true }));
      await waitFor(250);
      const focused = document.activeElement as HTMLInputElement | null;
      check('search keeps focus', Boolean(focused?.matches('.search-box input')) && focused?.value === '周报');
      check('search filters', (document.querySelectorAll('.explorer-tree .prompt-row').length ?? 0) >= 1,
        String(document.querySelectorAll('.explorer-tree .prompt-row').length));
      searchInput.value = '';
      searchInput.dispatchEvent(new Event('input', { bubbles: true }));
      await waitFor(200);
    }

    // Explorer folder lifecycle.
    const folderLibrary = await api.createFolder('自检文件夹', null);
    state.library = folderLibrary;
    notify();
    await waitFor(300);
    const createdFolder = state.library.folders.find((folder) => folder.name === '自检文件夹');
    check('folder created', Boolean(createdFolder) &&
      document.body.textContent?.includes('自检文件夹') === true);
    if (createdFolder) {
      const nested = await api.createPrompt(createdFolder.id, '自检子提示词');
      state.library = nested.library;
      state.explorer.expanded.add(createdFolder.id);
      notify();
      await waitFor(300);
      const visible = [...document.querySelectorAll('.explorer-tree .prompt-row')]
        .some((row) => row.textContent?.includes('自检子提示词') ?? false);
      check('nested prompt visible', visible);
      state.library = await api.trashFolder(createdFolder.id);
      notify();
      state.library = await api.purgeFolder(createdFolder.id);
      check('folder purge', !state.library.folders.some((folder) => folder.id === createdFolder.id));
    }

    const compare = await api.compare('第一行\n第二行', '第一行\n改过的第二行');
    check('compare works', compare.rows.length > 0 && compare.complete);

    // Language and theme apply without restarting the app.
    if (state.prefs) {
      const original = state.prefs;
      await updatePreferences({ ...original, language: 'en', theme: 'dark' });
      await waitFor(350);
      check('language switch', document.body.textContent?.includes('Trash') ?? false);
      check('theme switch', document.documentElement.dataset.theme === 'dark');
      await updatePreferences({ ...original });
      await waitFor(250);
      check('language restore', state.prefs?.language === original.language);
    }

    const failures = results.filter((line) => line.startsWith('FAIL'));
    api.logClient(`SELFTEST SUMMARY ${results.length - failures.length}/${results.length} passed`);
    for (const line of results) api.logClient(`SELFTEST ${line}`);
    if (failures.length > 0) toast('自检存在失败项，请查看 client.log', 'error', 6000);
  } catch (error) {
    api.logClient(`SELFTEST EXCEPTION ${errorMessage(error)}`);
    api.logClient(`SELFTEST STACK ${(error as Error)?.stack ?? ''}`);
    toast('自检异常，请查看 client.log', 'error', 6000);
  }
}

void saveDraft;
