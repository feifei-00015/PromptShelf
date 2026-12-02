import { api, errorMessage } from './api';
import {
  openMergeDialog, openNewBranchDialog, openRenameRevisionDialog,
} from './dialogs';
import { branchColor, t } from './i18n';
import {
  branchDisplayName, branchOf, discardPending, loadPaneGraph, notify, promptByID,
  revisionInPane, runGraphAction, toggleExpandedGroup, toggleFoldSelection,
  versionLabel,
} from './state';
import type { Branch, FoldGroup, Revision } from './types';
import type { PaneState } from './state';
import { confirmDialog, contextMenu, formatTime, h, icon, toast, type ContextItem } from './ui';
import { selectRevision } from './editor';

// Version graph: branch decides the horizontal lane, depth decides the row.
// Folding only changes what is drawn; the database keeps every node.

const SVG_NS = 'http://www.w3.org/2000/svg';
const ROW_HEIGHT = 46;
const TOP_INSET = 18;
const START_X = 26;
const LANE_GAP = 88;

export function renderVersionTree(pane: PaneState): HTMLElement {
  // Hover cards live outside the SVG; drop any card from the previous render.
  document.querySelectorAll('.graph-hover').forEach((element) => element.remove());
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
  const branches = orderedBranches(graph.branches, graph.revisions);
  const laneOf = new Map<string, number>();
  branches.forEach((branch, index) => laneOf.set(branch.id, index));
  const maxLane = Math.max(0, branches.length - 1);
  const width = Math.max(280, START_X + maxLane * LANE_GAP + 130);

  const depths = computeDepths(graph.revisions);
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
    visible.set(revision.id, depths.get(revision.id) ?? 0);
  }
  // Hidden parents map to the first visible member of their fold group.
  const resolveVisible = (id: string | null): string | null => {
    if (!id) return null;
    if (visible.has(id)) return id;
    const direct = representative.get(id);
    if (direct && visible.has(direct)) return direct;
    return null;
  };

  const headerHeight = 30;
  const contentHeight = Math.max(...[...visible.values()].map((depth) => depth)) * ROW_HEIGHT +
    TOP_INSET * 2 + headerHeight;

  if (pane.foldSelection.size >= 2) container.appendChild(renderFoldSelectionBar(pane));

  const scroller = h('div', { class: 'graph-scroll' });
  const surface = h('div', { class: 'graph-surface', style: `width:${width}px;height:${contentHeight}px` });

  // Branch headers
  branches.forEach((branch, index) => {
    const main = branch.originID === null;
    surface.appendChild(h('div', {
      class: 'branch-header',
      style: `left:${START_X + index * LANE_GAP - 10}px;width:${LANE_GAP - 6}px;color:${branchColor(branch.id, main)}`,
      title: branchDisplayName(branch),
    }, branchDisplayName(branch)));
  });

  const svg = document.createElementNS(SVG_NS, 'svg');
  svg.setAttribute('class', 'graph-svg');
  svg.setAttribute('width', String(width));
  svg.setAttribute('height', String(contentHeight));
  surface.appendChild(svg);

  const position = (id: string): { x: number; y: number } | null => {
    const revision = graph.revisions.find((item) => item.id === id);
    if (!revision || !visible.has(id)) return null;
    const lane = laneOf.get(revision.branchID ?? '') ?? 0;
    return { x: START_X + lane * LANE_GAP, y: TOP_INSET + headerHeight + (visible.get(id) ?? 0) * ROW_HEIGHT };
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
        svg.appendChild(connectionPath(source, target, color, false));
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
      showLabel: branches.length === 1 || LANE_GAP >= 70,
      laneless: branches.length === 1,
    }, pane, graph.branches);
    svg.appendChild(node);
  }

  scroller.appendChild(surface);
  container.appendChild(scroller);

  // Bottom detail strip
  const selected = revisionInPane(pane, pane.revisionID);
  if (selected) container.appendChild(renderNodeInspector(pane, selected));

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
): SVGPathElement {
  const path = document.createElementNS(SVG_NS, 'path');
  const midY = (from.y + to.y) / 2;
  const d = from.x === to.x
    ? `M ${from.x} ${from.y} L ${to.x} ${to.y}`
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
    label.textContent = versionLabel(revision);
    group.appendChild(label);
  }

  group.addEventListener('click', (event) => {
    event.stopPropagation();
    // Command-click multi-selects on macOS; Ctrl-click is its Windows spelling.
    if (event.ctrlKey) {
      void toggleFoldSelection(pane, revision.id, true);
      return;
    }
    void selectRevision(pane, revision, false);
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
      document.querySelectorAll('.graph-hover').forEach((element) => element.remove());
      const card = renderGraphHover(pane, revision);
      document.body.appendChild(card);
      const left = Math.min(rect.right + 12, window.innerWidth - card.offsetWidth - 10);
      const top = Math.min(Math.max(8, rect.top - 8), window.innerHeight - card.offsetHeight - 10);
      card.style.left = `${Math.max(8, left)}px`;
      card.style.top = `${top}px`;
      requestAnimationFrame(() => card.classList.add('visible'));
    }, 200);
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
      h('span', { class: 'section-label' }, t('简介')),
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

function renderNodeInspector(pane: PaneState, revision: Revision): HTMLElement {
  const branch = pane.graph?.branches.find((item) => item.id === revision.branchID);
  const group = foldGroupFor(pane, revision);
  return h('div', { class: 'node-inspector' },
    h('div', { class: 'inspector-title' },
      h('span', { class: 'inspector-dot', style: `background:${branchColor(revision.branchID, branch?.originID === null)}` }),
      h('strong', {}, revision.title || t('未命名提示词')),
      h('span', { class: 'muted' }, versionLabel(revision))),
    h('div', { class: 'inspector-meta' },
      h('span', {}, branchDisplayName(branch)),
      h('span', {}, t('第 %lld 版', revision.number)),
      revision.pending ? h('span', { class: 'chip tip' }, t('暂存')) : null,
      revision.archived ? h('span', { class: 'chip' }, t('灰色')) : null,
      revision.locked ? h('span', { class: 'chip' }, t('已上锁')) : null,
      revision.mergedFromID ? h('span', { class: 'chip merge' }, t('合并')) : null,
      group ? h('span', { class: 'chip' }, t('折叠组 %lld 个', group.count)) : null),
    revision.summary ? h('div', { class: 'inspector-summary' }, revision.summary) : null,
    h('div', { class: 'inspector-actions' },
      group
        ? h('button', {
          class: 'link-btn', onclick: async () => {
            try {
              pane.graph = await api.unfold(pane.promptID, group.id);
              pane.foldSelection.clear();
              notify();
            } catch (error) {
              toast(errorMessage(error), 'error');
            }
          },
        }, t('解除折叠组'))
        : null));
}
