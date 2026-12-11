import { Events } from '@wailsio/runtime';
import { api, errorMessage } from './api';
import {
  openMergeDialog, openNewBranchDialog, openRenameRevisionDialog,
} from './dialogs';
import { branchColor, t } from './i18n';
import {
  branchDisplayName, branchOf, discardPending, loadPaneGraph, notify, paneDiffersFromBase, promptByID,
  revisionInPane, runGraphAction, toggleExpandedGroup, toggleFoldSelection,
  state, versionLabel,
} from './state';
import type { Branch, FoldGroup, Revision } from './types';
import type { PaneState } from './state';
import { EXPLANATION_DELAY_MS, confirmDialog, contextMenu, formatTime, h, icon, toast, type ContextItem } from './ui';
import { selectRevision } from './editor';

// Version graph: branch decides the horizontal lane, depth decides the row.
// Folding only changes what is drawn; the database keeps every node.

const SVG_NS = 'http://www.w3.org/2000/svg';
const ROW_HEIGHT = 40;
const TOP_INSET = 24;
const START_X = 20;

export function renderVersionTree(pane: PaneState): HTMLElement {
  // Hover cards live outside the SVG; drop any card from the previous render.
  removeGraphHover();
  const container = h('div', { class: 'version-tree' });
  if (!pane.graph) {
    container.appendChild(h('div', { class: 'panel-empty' }, t('正在载入版本树…')));
    void loadPaneGraph(pane);
    return container;
  }
  const graph = pane.graph;
  if (graph.revisions.length === 0) {
    return h('div', { class: 'version-tree' },
      h('div', { class: 'panel-empty' }, icon('history', 30),
        h('p', {}, t('还没有版本')),
        h('p', { class: 'muted small' }, t('首次提交后会在这里显示版本树。'))));
  }
  const selectedRevision = revisionInPane(pane, pane.revisionID);
  if (selectedRevision) {
    const group = foldGroupFor(pane, selectedRevision);
    if (group && group.firstID !== selectedRevision.id) pane.expandedGroups.add(group.id);
  }
  const branches = orderedBranches(graph.branches, graph.revisions);
  const laneOf = new Map<string, number>();
  branches.forEach((branch, index) => laneOf.set(branch.id, index));
  const width = Math.max(240, Math.floor(document.querySelector<HTMLElement>(
    pane.id === 'detached' ? '.detached-body' : '.function-panel')?.clientWidth ??
    (pane.id === 'detached' ? window.innerWidth : state.right.width)) - 1);
  const laneGap = branches.length < 2 ? 0 : Math.min(72,
    Math.max(12, (width - START_X - 44) / (branches.length - 1)));

  const visible = new Map<string, number>(); // revision id -> row depth
  const representative = new Map<string, string>(); // hidden id -> visible id
  const ordered = [...graph.revisions].sort((a, b) => a.number - b.number || a.id.localeCompare(b.id));
  for (const revision of ordered) {
    const group = foldGroupFor(pane, revision);
    const collapsed = group && !pane.expandedGroups.has(group.id);
    if (collapsed && revision.id !== group.firstID) {
      if (!representative.has(revision.id)) representative.set(revision.id, group.firstID);
      continue;
    }
    visible.set(revision.id, 0);
  }
  // Hidden parents map to the first visible member of their fold group.
  const resolveVisible = (id: string | null): string | null => {
    if (!id) return null;
    if (visible.has(id)) return id;
    const direct = representative.get(id);
    if (direct && visible.has(direct)) return direct;
    return null;
  };
  const rows = computeVisibleRows(graph.revisions, new Set(visible.keys()));
  for (const [id, row] of rows) visible.set(id, row);

  const contentHeight = Math.max(...[...visible.values()].map((depth) => depth)) * ROW_HEIGHT +
    TOP_INSET * 2 + 20;

  if (pane.foldSelection.size >= 2) container.appendChild(renderFoldSelectionBar(pane));

  const scroller = h('div', { class: 'graph-scroll' });
  const surface = h('div', { class: 'graph-surface', style: `width:${width}px;height:${contentHeight}px` });
  const header = h('div', { class: 'graph-branch-header' });

  // Branch headers
  branches.forEach((branch, index) => {
    const main = branch.originID === null;
    header.appendChild(h('div', {
      class: 'branch-header',
      style: `left:${START_X + index * laneGap - 8}px;width:${Math.max(28, laneGap - 8)}px;color:${branchColor(branch.id, main)}`,
      title: branchDisplayName(branch),
    }, branchDisplayName(branch)));
  });
  container.appendChild(header);

  const svg = document.createElementNS(SVG_NS, 'svg');
  svg.setAttribute('class', 'graph-svg');
  svg.setAttribute('width', String(width));
  svg.setAttribute('height', String(contentHeight));
  surface.appendChild(svg);

  const position = (id: string): { x: number; y: number } | null => {
    const revision = graph.revisions.find((item) => item.id === id);
    if (!revision || !visible.has(id)) return null;
    const lane = laneOf.get(revision.branchID ?? '') ?? 0;
    return { x: START_X + lane * laneGap, y: TOP_INSET + (visible.get(id) ?? 0) * ROW_HEIGHT };
  };

  // Connections first so nodes sit on top.
  for (const revision of graph.revisions) {
    if (!visible.has(revision.id)) continue;
    const target = position(revision.id);
    if (!target) continue;
    const parentID = resolveVisible(revision.parentID);
    if (parentID) {
      const source = position(parentID);
      if (source) {
        const color = branchColor(revision.branchID,
          branches.find((branch) => branch.id === revision.branchID)?.originID === null);
        const crossesNode = source.x === target.x && [...visible.keys()].some((id) => {
          if (id === revision.id || id === parentID) return false;
          const between = position(id);
          return between?.x === target.x && between.y > source.y && between.y < target.y;
        });
        svg.appendChild(connectionPath(source, target, color, false, crossesNode));
      }
    }
    if (revision.mergedFromID) {
      const mergedSourceID = resolveVisible(revision.mergedFromID);
      if (mergedSourceID) {
        const source = position(mergedSourceID);
        if (source) {
          const sourceNode = graph.revisions.find((item) => item.id === mergedSourceID);
          const color = branchColor(sourceNode?.branchID ?? null,
            branches.find((branch) => branch.id === sourceNode?.branchID)?.originID === null);
          svg.appendChild(connectionPath(source, target, color, true));
        }
      }
    }
  }

  // Fold group boxes (expanded groups only) drawn behind nodes.
  for (const group of graph.foldGroups) {
    if (!pane.expandedGroups.has(group.id)) continue;
    const members = graph.revisions.filter((revision) =>
      revision.branchID === group.branchID && visible.has(revision.id) &&
      revision.number >= numberInGraph(graph, group.firstID) && revision.number <= numberInGraph(graph, group.lastID));
    if (members.length < 2) continue;
    const positions = members.map((revision) => position(revision.id)).filter(Boolean) as { x: number; y: number }[];
    if (positions.length < 2) continue;
    const minX = Math.min(...positions.map((item) => item.x)) - 14;
    const maxX = Math.max(...positions.map((item) => item.x)) + 14;
    const minY = Math.min(...positions.map((item) => item.y)) - 16;
    const maxY = Math.max(...positions.map((item) => item.y)) + 16;
    const rect = document.createElementNS(SVG_NS, 'rect');
    rect.setAttribute('x', String(minX));
    rect.setAttribute('y', String(minY));
    rect.setAttribute('width', String(maxX - minX));
    rect.setAttribute('height', String(maxY - minY));
    rect.setAttribute('rx', '10');
    rect.setAttribute('class', 'fold-box');
    svg.appendChild(rect);
  }

  // Nodes
  for (const revision of graph.revisions) {
    const point = position(revision.id);
    if (!point) continue;
    const branch = branches.find((item) => item.id === revision.branchID);
    const color = branchColor(revision.branchID, branch?.originID === null);
    const group = foldGroupFor(pane, revision);
    const isRepresentative = group?.firstID === revision.id;
    const node = renderNode(revision, point, color, {
      selected: revision.id === pane.revisionID,
      foldSelected: pane.foldSelection.has(revision.id),
      group: isRepresentative ? group : undefined,
      showLabel: branches.length === 1 || laneGap >= 58,
      laneless: branches.length === 1,
    }, pane, graph.branches);
    svg.appendChild(node);
  }

  scroller.appendChild(surface);
  container.appendChild(scroller);

  requestAnimationFrame(() => {
    const selectedNode = surface.querySelector('.graph-node.selected') as Element | null;
    selectedNode?.scrollIntoView({ block: 'nearest' });
  });
  return container;
}

function orderedBranches(branches: Branch[], revisions: Revision[]): Branch[] {
  const withNodes = branches.filter((branch) =>
    revisions.some((revision) => revision.branchID === branch.id));
  const source = withNodes.length ? withNodes : branches;
  return [...source].sort((a, b) => {
    if ((a.originID === null) !== (b.originID === null)) return a.originID === null ? -1 : 1;
    return Number(a.id) - Number(b.id);
  });
}

function computeDepths(revisions: Revision[]): Map<string, number> {
  const byID = new Map(revisions.map((revision) => [revision.id, revision]));
  const cache = new Map<string, number>();
  const depth = (revision: Revision, guard = new Set<string>()): number => {
    const cached = cache.get(revision.id);
    if (cached !== undefined) return cached;
    if (!revision.parentID || guard.has(revision.id)) {
      cache.set(revision.id, 0);
      return 0;
    }
    const parent = byID.get(revision.parentID);
    if (!parent) {
      cache.set(revision.id, 0);
      return 0;
    }
    guard.add(revision.id);
    const value = depth(parent, guard) + 1;
    cache.set(revision.id, value);
    return value;
  };
  for (const revision of revisions) depth(revision);
  return cache;
}

export function computeVisibleRows(revisions: Revision[], visibleIDs: Set<string>): Map<string, number> {
  const byID = new Map(revisions.map((revision) => [revision.id, revision]));
  const depths = computeDepths(revisions);
  const ordered = revisions.filter((revision) => visibleIDs.has(revision.id)).sort((a, b) =>
    (depths.get(a.id) ?? 0) - (depths.get(b.id) ?? 0) || a.number - b.number || a.id.localeCompare(b.id));
  const rows = new Map<string, number>();
  const lastLaneRow = new Map<string, number>();
  for (const revision of ordered) {
    let parentID = revision.parentID;
    while (parentID && !visibleIDs.has(parentID)) parentID = byID.get(parentID)?.parentID ?? null;
    const lane = revision.branchID ?? '';
    const row = Math.max(depths.get(revision.id) ?? 0, (parentID ? rows.get(parentID) ?? -1 : -1) + 1,
      (lastLaneRow.get(lane) ?? -1) + 1);
    rows.set(revision.id, row);
    lastLaneRow.set(lane, row);
  }
  return rows;
}

function foldGroupFor(pane: PaneState, revision: Revision): FoldGroup | undefined {
  return pane.graph?.foldGroups.find((group) => {
    if (group.branchID !== revision.branchID) return false;
    const first = revisionInPane(pane, group.firstID);
    const last = revisionInPane(pane, group.lastID);
    if (!first || !last) return false;
    return first.number <= revision.number && revision.number <= last.number;
  });
}

function numberInGraph(graph: NonNullable<PaneState['graph']>, id: string): number {
  return graph.revisions.find((revision) => revision.id === id)?.number ?? 0;
}

function connectionPath(
  from: { x: number; y: number }, to: { x: number; y: number }, color: string, dashed: boolean,
  bypass = false,
): SVGPathElement {
  const path = document.createElementNS(SVG_NS, 'path');
  const midY = (from.y + to.y) / 2;
  const d = from.x === to.x
    ? bypass
      ? `M ${from.x} ${from.y} L ${from.x - 13} ${from.y + 10} L ${to.x - 13} ${to.y - 10} L ${to.x} ${to.y}`
      : `M ${from.x} ${from.y} L ${to.x} ${to.y}`
    : `M ${from.x} ${from.y} C ${from.x} ${midY}, ${to.x} ${midY}, ${to.x} ${to.y}`;
  path.setAttribute('d', d);
  path.setAttribute('fill', 'none');
  path.setAttribute('stroke', color);
  path.setAttribute('stroke-opacity', dashed ? '0.65' : '0.55');
  path.setAttribute('stroke-width', dashed ? '1.8' : '2');
  if (dashed) path.setAttribute('stroke-dasharray', '5 5');
  return path;
}

interface NodeOptions {
  selected: boolean;
  foldSelected: boolean;
  group?: FoldGroup;
  showLabel: boolean;
  laneless: boolean;
}

function renderNode(
  revision: Revision, point: { x: number; y: number }, color: string,
  options: NodeOptions, pane: PaneState, branches: Branch[],
): SVGGElement {
  const group = document.createElementNS(SVG_NS, 'g');
  group.setAttribute('class', `graph-node${options.selected ? ' selected' : ''}` +
    `${revision.archived ? ' archived' : ''}${revision.pending ? ' pending' : ''}` +
    `${revision.locked ? ' locked' : ''}${options.foldSelected ? ' fold-selected' : ''}`);
  group.setAttribute('transform', `translate(${point.x} ${point.y})`);
  group.dataset.revisionID = revision.id;

  if (options.selected || options.foldSelected) {
    const halo = document.createElementNS(SVG_NS, 'circle');
    halo.setAttribute('r', '15');
    halo.setAttribute('class', options.foldSelected ? 'node-halo fold' : 'node-halo');
    group.appendChild(halo);
  }

  const circle = document.createElementNS(SVG_NS, 'circle');
  circle.setAttribute('r', revision.pending ? '8' : '7');
  circle.setAttribute('fill', revision.archived ? 'var(--graph-gray)' : color);
  circle.setAttribute('stroke', revision.archived ? 'var(--graph-gray)' : color);
  circle.setAttribute('stroke-width', revision.mergedFromID ? '4' : '1.5');
  circle.setAttribute('stroke-dasharray', revision.pending ? '3 2' : 'none');
  group.appendChild(circle);

  if (revision.mergedFromID) {
    const sourceBranch = revisionInPane(pane, revision.mergedFromID)?.branchID ?? null;
    const sourceColor = branchColor(sourceBranch,
      branches.find((branch) => branch.id === sourceBranch)?.originID === null);
    const half = document.createElementNS(SVG_NS, 'path');
    half.setAttribute('d', 'M 0 -7 A 7 7 0 0 1 0 7 Z');
    half.setAttribute('fill', sourceColor);
    half.setAttribute('opacity', '0.85');
    group.appendChild(half);
  }

  if (revision.locked) {
    const lock = document.createElementNS(SVG_NS, 'rect');
    lock.setAttribute('x', '-3');
    lock.setAttribute('y', '-2.5');
    lock.setAttribute('width', '6');
    lock.setAttribute('height', '5');
    lock.setAttribute('rx', '1.2');
    lock.setAttribute('fill', '#fff');
    lock.setAttribute('opacity', '0.9');
    group.appendChild(lock);
  }

  if (!revision.locked && (revision.pending ||
      (revision.id === promptByID(pane.promptID)?.baseID && paneDiffersFromBase(pane)))) {
    const badge = document.createElementNS(SVG_NS, 'g');
    badge.setAttribute('class', 'draft-badge');
    badge.setAttribute('transform', 'translate(-11 -11)');
    badge.setAttribute('pointer-events', 'none');
    const background = document.createElementNS(SVG_NS, 'circle');
    background.setAttribute('r', '8');
    background.setAttribute('fill', 'var(--accent)');
    background.setAttribute('stroke', 'var(--bg)');
    background.setAttribute('stroke-width', '1.5');
    const pencil = icon('pencil', 12);
    pencil.setAttribute('x', '-6');
    pencil.setAttribute('y', '-6');
    pencil.setAttribute('stroke', '#fff');
    badge.append(background, pencil);
    group.appendChild(badge);
  }

  if (options.group) {
    const fold = document.createElementNS(SVG_NS, 'g');
    fold.setAttribute('class', 'fold-toggle');
    fold.setAttribute('transform', 'translate(20 0)');
    fold.setAttribute('role', 'button');
    fold.setAttribute('aria-label', t(pane.expandedGroups.has(options.group.id) ? '收起版本组' : '展开版本组'));
    fold.setAttribute('tabindex', '0');
    const title = document.createElementNS(SVG_NS, 'title');
    title.textContent = t('折叠了 %lld 个版本', options.group.count);
    fold.appendChild(title);
    const background = document.createElementNS(SVG_NS, 'rect');
    background.setAttribute('x', '-8');
    background.setAttribute('y', '-8');
    background.setAttribute('width', '16');
    background.setAttribute('height', '16');
    background.setAttribute('rx', '4');
    background.setAttribute('fill', options.selected ? 'var(--accent)' : color);
    fold.appendChild(background);
    const stack = document.createElementNS(SVG_NS, 'path');
    stack.setAttribute('d', 'M -4 -2.5 L 0 -5 L 4 -2.5 M -4 0 L 0 -2.5 L 4 0 M -4 2.5 L 0 0 L 4 2.5 L 0 5 Z');
    stack.setAttribute('fill', 'none');
    stack.setAttribute('stroke', '#fff');
    stack.setAttribute('stroke-width', '1.2');
    stack.setAttribute('stroke-linejoin', 'round');
    fold.appendChild(stack);
    fold.addEventListener('click', (event) => {
      event.stopPropagation();
      removeGraphHover();
      toggleExpandedGroup(pane, options.group!.id);
    });
    fold.addEventListener('keydown', (event) => {
      if (event.key !== 'Enter' && event.key !== ' ') return;
      event.preventDefault();
      event.stopPropagation();
      toggleExpandedGroup(pane, options.group!.id);
    });
    group.appendChild(fold);
  }

  if (options.showLabel) {
    const label = document.createElementNS(SVG_NS, 'text');
    label.setAttribute('x', options.group ? '34' : '14');
    label.setAttribute('y', '4');
    label.setAttribute('class', 'node-label');
    label.textContent = revision.versionName.trim() || `v${revision.number}`;
    group.appendChild(label);
  }

  group.addEventListener('click', (event) => {
    event.stopPropagation();
    // Command-click multi-selects on macOS; Ctrl-click is its Windows spelling.
    if (event.ctrlKey) {
      void toggleFoldSelection(pane, revision.id, true);
      return;
    }
    if (pane.id === 'detached') {
      void Events.Emit('editor:request-selection', { promptID: pane.promptID, revisionID: revision.id });
    } else {
      void selectRevision(pane, revision, false);
    }
  });
  group.addEventListener('contextmenu', (event) => {
    event.preventDefault();
    event.stopPropagation();
    removeGraphHover();
    void showNodeMenu(event, pane, revision);
  });

  let hoverTimer = 0;
  group.addEventListener('mouseenter', (event) => {
    const rect = (event.currentTarget as SVGGElement).getBoundingClientRect();
    hoverTimer = window.setTimeout(() => {
      removeGraphHover();
      const card = renderGraphHover(pane, revision);
      document.body.appendChild(card);
      const left = Math.min(rect.right + 12, window.innerWidth - card.offsetWidth - 10);
      const top = Math.min(Math.max(8, rect.top - 8), window.innerHeight - card.offsetHeight - 10);
      card.style.left = `${Math.max(8, left)}px`;
      card.style.top = `${top}px`;
      requestAnimationFrame(() => card.classList.add('visible'));
    }, EXPLANATION_DELAY_MS);
  });
  group.addEventListener('mouseleave', () => {
    window.clearTimeout(hoverTimer);
    removeGraphHover();
  });
  group.addEventListener('click', () => removeGraphHover());
  return group;
}

function removeGraphHover(): void {
  document.querySelectorAll('.graph-hover').forEach((element) => element.remove());
}

function renderGraphHover(pane: PaneState, revision: Revision): HTMLElement {
  const branch = pane.graph?.branches.find((item) => item.id === revision.branchID);
  const source = revision.mergedFromID ? revisionInPane(pane, revision.mergedFromID) : undefined;
  return h('div', { class: 'hover-card graph-hover' },
    h('div', { class: 'hover-title' }, revision.summary || t('无备注')),
    h('div', { class: 'hover-meta gh-meta' },
        h('span', {}, versionLabel(revision)),
        h('span', {}, branchDisplayName(branch)),
        h('span', {}, formatTime(revision.createdAt))),
    h('div', { class: 'gh-flags' },
        revision.id === promptByID(pane.promptID)?.baseID
          ? h('span', { class: 'chip muted' }, t('当前')) : null,
        revision.archived ? h('span', { class: 'chip' }, t('灰色')) : null,
        revision.locked ? h('span', { class: 'chip' }, t('已上锁')) : null,
        revision.pending ? h('span', { class: 'chip tip' }, t('暂存')) : null),
    source
      ? h('div', { class: 'gh-merge' }, icon('merge', 11),
        t('并入自 %@ · %@', branchDisplayName(branchOf(pane, source.branchID)), versionLabel(source)))
      : null,
    h('div', { class: 'gh-detail' },
      h('span', { class: 'section-label' }, t('详细修改记录')),
      h('div', {}, revision.details || t('暂无简介'))));
}

async function showNodeMenu(event: MouseEvent, pane: PaneState, revision: Revision): Promise<void> {
  const group = foldGroupFor(pane, revision);
  const collapsedGroup = Boolean(group && !pane.expandedGroups.has(group.id));
  const items: ContextItem[] = [];

  if (pane.foldSelection.size >= 2 && pane.foldSelection.has(revision.id) && !group && !revision.pending) {
    items.push({
      label: t('折叠所选 %lld 个节点', pane.foldSelection.size),
      icon: 'collapse',
      onClick: () => void foldSelected(pane),
    });
    items.push({ separator: true, label: '' });
  }

  if (revision.pending) {
    items.push({
      label: t('放弃暂存'), icon: 'close', danger: true,
      onClick: () => void requestDiscardPending(pane, revision),
    });
  } else if (group) {
    items.push({
      label: collapsedGroup ? t('展开版本组') : t('收起版本组'),
      icon: collapsedGroup ? 'expand' : 'collapse',
      onClick: () => toggleExpandedGroup(pane, group.id),
    });
    items.push({
      label: t('解除折叠'), icon: 'close',
      onClick: () => void unfoldGroup(pane, group.id),
    });
  } else if (revision.archived) {
    items.push({
      label: t('恢复灰色节点'), icon: 'restore',
      onClick: () => void runGraphAction(pane, api.unarchiveRevision, revision.id),
    });
    items.push({ separator: true, label: '' });
    items.push({
      label: t('彻底删除'), icon: 'trash', danger: true,
      onClick: () => void purgeArchived(pane, revision),
    });
  } else if (revision.locked) {
    items.push({
      label: t('解锁节点'), icon: 'unlock',
      onClick: () => void runGraphAction(pane, api.unlockRevision, revision.id),
    });
  } else {
    const [archiveReason, branchReason, lockReason] = await Promise.all([
      api.versionEligibility(pane.promptID, revision.id, 'archive').catch((error) => errorMessage(error)),
      api.versionEligibility(pane.promptID, revision.id, 'newBranch').catch((error) => errorMessage(error)),
      api.versionEligibility(pane.promptID, revision.id, 'lock').catch((error) => errorMessage(error)),
    ]);
    items.push({
      label: t('重命名节点版本'), icon: 'pencil',
      onClick: () => openRenameRevisionDialog(pane, revision),
    });
    items.push({
      label: t('变为灰色节点'), icon: 'archive',
      onClick: () => {
        if (archiveReason) { toast(archiveReason, 'error'); return; }
        void runGraphAction(pane, api.archiveRevision, revision.id);
      },
    });
    items.push({ separator: true, label: '' });
    items.push({
      label: t('新建分支'), icon: 'branch',
      onClick: () => {
        if (branchReason) { toast(branchReason, 'error'); return; }
        openNewBranchDialog(pane, revision);
      },
    });
    items.push({
      label: t('合并分支'), icon: 'merge',
      onClick: () => { void openMergeDialog(pane, revision); },
    });
    items.push({ separator: true, label: '' });
    items.push({
      label: t('节点上锁'), icon: 'lock',
      onClick: () => {
        if (lockReason) { toast(lockReason, 'error'); return; }
        void runGraphAction(pane, api.lockRevision, revision.id);
      },
    });
  }
  contextMenu(event.clientX, event.clientY, items);
}

async function requestDiscardPending(pane: PaneState, revision: Revision): Promise<void> {
  if (!await confirmDialog(
    t('放弃这个暂存节点？'),
    t('这个虚节点和它暂存的内容会被删除，只属于它的空分支也会一起移除。'),
    t('放弃暂存'), true,
  )) return;
  await discardPending(pane, revision.id);
}

async function purgeArchived(pane: PaneState, revision: Revision): Promise<void> {
  if (!await confirmDialog(
    t('彻底删除这个灰色节点？'),
    t('子版本和分支起点会接回父节点，删除后无法恢复。'),
    t('彻底删除'), true,
  )) return;
  try {
    pane.graph = await api.purgeArchivedRevision(pane.promptID, revision.id);
    if (!revisionInPane(pane, pane.revisionID)) {
      pane.revisionID = promptByID(pane.promptID)?.baseID ?? null;
    }
    notify();
  } catch (error) {
    toast(errorMessage(error), 'error');
  }
}

async function unfoldGroup(pane: PaneState, groupID: string): Promise<void> {
  try {
    pane.graph = await api.unfold(pane.promptID, groupID);
    pane.foldSelection.clear();
    notify();
  } catch (error) {
    toast(errorMessage(error), 'error');
  }
}

function renderFoldSelectionBar(pane: PaneState): HTMLElement {
  return h('div', { class: 'fold-selection-bar' },
    h('span', {}, t('已选 %lld 个版本', pane.foldSelection.size)),
    h('span', { class: 'spacer' }),
    h('button', {
      class: 'link-btn', title: t('起点、分叉点、末端和当前版本要保留，只折叠中间连续的版本'),
      onclick: () => void foldSelected(pane),
    }, t('折叠节点')),
    h('button', {
      class: 'icon-btn subtle', title: t('取消选择'),
      onclick: () => { pane.foldSelection.clear(); notify(); },
    }, icon('close', 12)));
}

/**
 * macOS folds the longest eligible contiguous selection and falls back to the
 * middle nodes when the whole selection contains a start/tip/fork. Try the
 * same candidates here; eligibility itself stays in Go.
 */
async function foldSelected(pane: PaneState): Promise<void> {
  const candidates = foldCandidates(pane);
  if (candidates.length === 0) {
    toast(t('所选版本不能折叠'), 'error');
    return;
  }
  let lastReason = '';
  for (const ids of candidates) {
    lastReason = await api.foldEligibility(pane.promptID, ids);
    if (lastReason) continue;
    try {
      pane.graph = await api.fold(pane.promptID, ids);
      pane.foldSelection.clear();
      notify();
    } catch (error) {
      toast(errorMessage(error), 'error');
    }
    return;
  }
  toast(lastReason || t('所选版本不能折叠'), 'error');
}

function foldCandidates(pane: PaneState): string[][] {
  if (!pane.graph) return [];
  const branches = [...pane.graph.branches].sort((a, b) => {
    if ((a.originID === null) !== (b.originID === null)) return a.originID === null ? -1 : 1;
    return Number(a.id) - Number(b.id);
  });
  const candidates: string[][] = [];
  for (const branch of branches) {
    const nodes = pane.graph.revisions
      .filter((revision) => revision.branchID === branch.id && pane.foldSelection.has(revision.id))
      .sort((a, b) => a.number - b.number);
    const runs: Revision[][] = [];
    let run: Revision[] = [];
    for (const node of nodes) {
      if (run.length > 0 && node.parentID !== run[run.length - 1].id) {
        if (run.length >= 2) runs.push(run);
        run = [];
      }
      run.push(node);
    }
    if (run.length >= 2) runs.push(run);
    for (const current of runs) {
      for (let length = current.length; length >= 2; length -= 1) {
        for (let start = 0; start + length <= current.length; start += 1) {
          candidates.push(current.slice(start, start + length).map((node) => node.id));
        }
      }
    }
  }
  return candidates;
}

export async function selectMainTip(pane: PaneState): Promise<void> {
  const main = pane.graph?.branches.find((branch) => branch.originID === null);
  if (!main?.tipID) return;
  const tip = revisionInPane(pane, main.tipID);
  if (!tip) return;
  await selectRevision(pane, tip, false);
}
