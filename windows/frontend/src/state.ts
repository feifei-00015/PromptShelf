import { api, errorMessage } from './api';
import { applyAccent, applyTheme, normalizeHex, setLanguage, t } from './i18n';
import { toast } from './ui';
import type {
  Bootstrap, Branch, FoldGroup, FunctionPage, GraphSnapshot, LibrarySnapshot,
  PlaceholderAnalysis, PlaceholderStyle, Preferences, Prompt, QuickBallSettings,
  Revision, WorkbenchState,
} from './types';

export type PaneSaveState = 'idle' | 'saving' | 'saved' | 'error';

export interface PaneState {
  id: string;
  promptID: string;
  title: string;
  body: string;
  tags: string;
  summary: string;
  author: string;
  styles: PlaceholderStyle[];
  revisionID: string | null;
  graph: GraphSnapshot | null;
  analysis: PlaceholderAnalysis | null;
  foldSelection: Set<string>;
  expandedGroups: Set<string>;
  showTags: boolean;
  showSummary: boolean;
  showAuthor: boolean;
  saveState: PaneSaveState;
  savedAt: number;
  metadataTimer: number | null;
  scrollTop: number;
  /** Read-only revision compare replaces the editor like macOS's 对照 view. */
  comparing: boolean;
  compare: import('./types').CompareResult | null;
  compareFor: string | null;
  compareLoading: boolean;
  /** New prompts start with the title focused, matching the macOS editor. */
  focusTitle: boolean;
}

export interface ExplorerState {
  search: string;
  expanded: Set<string>;
  tagsVisible: boolean;
  trashExpanded: boolean;
  selectedTags: Set<string>;
  selectedFolderID: string | null;
  selectedPromptID: string | null;
}

export interface RightState {
  page: FunctionPage | null;
  collapsed: boolean;
  compactCollapsed: boolean | null;
  width: number;
  workbenchWidth: number;
  detached: Set<FunctionPage>;
}

export interface AppState {
  bootstrap: Bootstrap | null;
  library: LibrarySnapshot;
  prefs: Preferences | null;
  panes: PaneState[];
  activePaneID: string | null;
  explorer: ExplorerState;
  right: RightState;
  workbench: WorkbenchState;
  quickBall: QuickBallSettings;
  ready: boolean;
  fatalError: string;
  workbenchSelection: Set<string>;
  workbenchEditing: Set<string>;
  paletteVersion: number;
  editorContentVersion: number;
  syncError: string | null;
  syncEnabled: boolean;
  syncHealth: 'green' | 'yellow' | 'red' | null;
  syncAttention: boolean;
}

export const state: AppState = {
  bootstrap: null,
  library: { folders: [], trashedFolders: [], prompts: [] },
  prefs: null,
  panes: [],
  activePaneID: null,
  explorer: {
    search: '', expanded: new Set(), tagsVisible: false, trashExpanded: false,
    selectedTags: new Set(), selectedFolderID: null, selectedPromptID: null,
  },
  right: {
    page: null, collapsed: false, compactCollapsed: null, width: 320, workbenchWidth: 320,
    detached: new Set(),
  },
  workbench: { cards: [] },
  quickBall: { enabled: true, hotkey: { keyCode: 12, key: 'Q', modifiers: 6 }, slots: [] },
  ready: false,
  fatalError: '',
  workbenchSelection: new Set(),
  workbenchEditing: new Set(),
  paletteVersion: 0,
  editorContentVersion: 0,
  syncError: null,
  syncEnabled: localStorage.getItem('PromptShelf.syncEnabled') === 'true',
  syncHealth: null,
  syncAttention: false,
};

const listeners = new Set<() => void>();

export function onChange(listener: () => void): () => void {
  listeners.add(listener);
  return () => listeners.delete(listener);
}

export function notify(): void {
  for (const listener of [...listeners]) listener();
}

// A live draft pane registers a cheap status refresher so autosave (the
// five-minute tick or Ctrl+S) updates its footer without rebuilding the editor
// and stealing focus from the textarea.
const paneRefreshHandlers = new Map<string, () => void>();

export function setPaneRefreshHandler(paneID: string, handler: (() => void) | null): void {
  if (handler) paneRefreshHandlers.set(paneID, handler);
  else paneRefreshHandlers.delete(paneID);
}

function refreshPaneUI(paneID: string): void {
  paneRefreshHandlers.get(paneID)?.();
}

// MARK: - Queries

/** Expand a folder and its ancestors so the active prompt stays visible. */
export function revealFolder(folderID: string | null): void {
  let cursor = folderID;
  const guard = new Set<string>();
  while (cursor && !guard.has(cursor)) {
    guard.add(cursor);
    state.explorer.expanded.add(cursor);
    cursor = folderByID(cursor)?.parentID ?? null;
  }
  state.explorer.selectedFolderID = folderID;
}

export function promptByID(id: string | null): Prompt | undefined {
  if (!id) return undefined;
  return state.library.prompts.find((prompt) => prompt.id === id);
}

export function folderByID(id: string | null) {
  if (!id) return undefined;
  return [...state.library.folders, ...state.library.trashedFolders].find((folder) => folder.id === id);
}

export function activePane(): PaneState | undefined {
  return state.panes.find((pane) => pane.id === state.activePaneID);
}

export function paneForPrompt(promptID: string): PaneState | undefined {
  return state.panes.find((pane) => pane.promptID === promptID);
}

export function revisionInPane(pane: PaneState, id: string | null): Revision | undefined {
  if (!id || !pane.graph) return undefined;
  return pane.graph.revisions.find((revision) => revision.id === id);
}

export function baseRevision(pane: PaneState): Revision | undefined {
  const prompt = promptByID(pane.promptID);
  return prompt?.baseID ? revisionInPane(pane, prompt.baseID) : undefined;
}

export function editableRevision(pane: PaneState, revision: Revision | undefined): boolean {
  if (!revision) return true;
  if (revision.archived || revision.locked) return false;
  if (revision.pending) return true;
  const branch = pane.graph?.branches.find((item) => item.id === revision.branchID);
  return branch?.tipID === revision.id;
}

export function isPaneEditing(pane: PaneState): boolean {
  const selected = revisionInPane(pane, pane.revisionID);
  return !selected || (selected.id === promptByID(pane.promptID)?.baseID && editableRevision(pane, selected));
}

export function paneIsReadOnlyPreview(pane: PaneState): boolean {
  const selected = revisionInPane(pane, pane.revisionID);
  return Boolean(selected && !isPaneEditing(pane));
}

export function branchOf(pane: PaneState, branchID: string | null): Branch | undefined {
  return pane.graph?.branches.find((branch) => branch.id === branchID);
}

export function branchDisplayName(branch: Branch | undefined): string {
  if (!branch) return t('分支');
  if (branch.originID === null && (branch.name === 'main' || branch.name === '')) return t('主线');
  return branch.name;
}

export function versionLabel(revision: Revision): string {
  const name = revision.versionName.trim();
  return name ? `${name} · v${revision.number}` : `v${revision.number}`;
}

export function tagList(value: string): string[] {
  return value.split(',').map((tag) => tag.trim()).filter(Boolean);
}

export function sameStyles(a: PlaceholderStyle[], b: PlaceholderStyle[]): boolean {
  if (a.length !== b.length) return false;
  return a.every((style, index) =>
    style.location === b[index].location && style.length === b[index].length &&
    style.color.toLowerCase() === b[index].color.toLowerCase());
}

export function paneHasChanges(pane: PaneState): boolean {
  const prompt = promptByID(pane.promptID);
  if (!prompt) return false;
  return prompt.title !== pane.title || prompt.body !== pane.body ||
    !sameStyles(prompt.placeholderStyles, pane.styles);
}

export function paneMetadataChanged(pane: PaneState): boolean {
  const prompt = promptByID(pane.promptID);
  if (!prompt) return false;
  return prompt.summary !== pane.summary || prompt.author !== pane.author;
}

export function paneDiffersFromBase(pane: PaneState): boolean {
  const prompt = promptByID(pane.promptID);
  if (!prompt) return false;
  const base = baseRevision(pane);
  if (!base) {
    return pane.title !== t('未命名提示词') || pane.body !== '' ||
      pane.styles.length > 0;
  }
  return base.title !== pane.title || base.body !== pane.body ||
    !sameStyles(base.placeholderStyles, pane.styles);
}

export function paneCanDiscardChanges(pane: PaneState): boolean {
  const base = baseRevision(pane);
  const parent = base?.pending ? revisionInPane(pane, base.parentID) : undefined;
  const pendingEdited = Boolean(base && parent && (base.title !== parent.title ||
    base.body !== parent.body || !sameStyles(base.placeholderStyles, parent.placeholderStyles)));
  return isPaneEditing(pane) && (paneHasChanges(pane) || paneDiffersFromBase(pane) || pendingEdited);
}

export function promptTagsPresent(): string[] {
  const tags = new Set<string>();
  for (const prompt of state.library.prompts) {
    if (prompt.deletedAt !== null) continue;
    for (const tag of tagList(prompt.tags)) tags.add(tag);
  }
  return [...tags].sort((a, b) => a.localeCompare(b, 'zh-Hans'));
}

// MARK: - Bootstrap and preferences

export function applyBootstrap(bootstrap: Bootstrap): void {
  state.bootstrap = bootstrap;
  state.library = bootstrap.library;
  state.workbench = bootstrap.workbench ?? { cards: [] };
  state.quickBall = bootstrap.quickBall;
  applyPreferences(bootstrap.preferences);
  if (state.explorer.expanded.size === 0) {
    state.explorer.expanded = new Set(bootstrap.library.folders.map((folder) => folder.id));
  }
}

export function applyPreferences(preferences: Preferences): void {
  state.prefs = preferences;
  setLanguage(preferences.language);
  applyTheme(preferences.theme);
  applyAccent(preferences.accentHex);
  state.right.width = preferences.layout.historyWidth;
  state.right.workbenchWidth = preferences.layout.workbenchPanelWidth;
  state.right.collapsed = preferences.layout.functionPanelCollapsed;
  document.documentElement.lang = preferences.language;
}

/**
 * Switching the database invalidates every prompt ID held by open panes.
 * Drop the sessions without flushing (they belong to the previous database)
 * so a stale editor can never write into the newly opened library.
 */
export function resetSessionsAfterStorageChange(): void {
  for (const pane of state.panes) setPaneRefreshHandler(pane.id, null);
  state.panes = [];
  state.activePaneID = null;
  state.explorer.selectedPromptID = null;
  state.explorer.selectedFolderID = null;
  state.explorer.selectedTags.clear();
  state.explorer.search = '';
  state.explorer.trashExpanded = false;
  state.explorer.expanded = new Set(state.library.folders.map((folder) => folder.id));
  state.workbenchSelection = new Set();
  state.workbenchEditing = new Set();
  state.right.page = null;
  notify();
}

export async function refreshLibrary(snapshot?: LibrarySnapshot): Promise<void> {
  state.library = snapshot ?? await api.getLibrary();
  notify();
}

export async function refreshAll(): Promise<void> {
  const [library, workbench, quickBall] = await Promise.all([
    api.getLibrary(), api.getWorkbench(), api.getQuickBall(),
  ]);
  state.library = library;
  state.workbench = workbench;
  state.quickBall = quickBall;
  for (const pane of state.panes) {
    if (!promptByID(pane.promptID)) continue;
    if (pane.revisionID) await loadPaneGraph(pane, true);
  }
  notify();
}

export async function updatePreferences(patch: Partial<Preferences>): Promise<void> {
  if (!state.prefs) return;
  const merged: Preferences = {
    ...state.prefs,
    ...patch,
    layout: { ...state.prefs.layout, ...(patch.layout ?? {}) },
  };
  if (patch.accentHex) {
    const normalized = normalizeHex(patch.accentHex);
    if (!normalized) {
      toast(t('高亮色格式不正确'), 'error');
      return;
    }
    merged.accentHex = normalized;
  }
  try {
    state.prefs = await api.updatePreferences(merged);
    applyPreferences(state.prefs);
    notify();
  } catch (error) {
    toast(errorMessage(error), 'error');
  }
}

// Compact windows have a temporary rail state, independent of the saved desktop layout.
export function panelCollapsed(): boolean {
  return state.right.compactCollapsed ?? state.right.collapsed;
}

export function setPanelCollapsed(collapsed: boolean): void {
  if (panelCollapsed() === collapsed) return;
  if (state.right.compactCollapsed !== null) {
    state.right.compactCollapsed = collapsed;
  } else {
    state.right.collapsed = collapsed;
    void saveLayout({ functionPanelCollapsed: collapsed });
  }
}

export async function saveLayout(partial: Partial<Preferences['layout']>): Promise<void> {
  if (!state.prefs) return;
  const layout = { ...state.prefs.layout, ...partial };
  state.prefs = { ...state.prefs, layout };
  try {
    await api.updatePreferences(state.prefs);
  } catch {
    // Layout persistence is best-effort; the UI keeps the dragged size.
  }
}

// MARK: - Panes

let paneCounter = 0;
let promptChoiceSequence = 0;

function createPane(promptID: string): PaneState {
  paneCounter += 1;
  const pane: PaneState = {
    id: `pane-${paneCounter}-${Date.now()}`,
    promptID,
    title: '', body: '', tags: '', summary: '', author: '', styles: [],
    revisionID: null, graph: null, analysis: null,
    foldSelection: new Set(), expandedGroups: new Set(),
    showTags: false, showSummary: false, showAuthor: false,
    saveState: 'idle', savedAt: 0,
    metadataTimer: null, scrollTop: 0,
    comparing: false, compare: null, compareFor: null, compareLoading: false,
    focusTitle: promptByID(promptID)?.version === 0,
  };
  hydratePaneIfNeeded(pane);
  hydateRevisionID(pane);
  return pane;
}

export function hydratePaneIfNeeded(pane: PaneState): void {
  const prompt = promptByID(pane.promptID);
  if (!prompt) return;
  pane.title = prompt.title;
  pane.body = prompt.body;
  pane.tags = prompt.tags;
  pane.summary = prompt.summary;
  pane.author = prompt.author;
  pane.styles = prompt.placeholderStyles.map((style) => ({ ...style }));
}

function hydateRevisionID(pane: PaneState): void {
  const prompt = promptByID(pane.promptID);
  pane.revisionID = prompt?.baseID ?? null;
}

export async function loadPaneGraph(pane: PaneState, preserveDraft = false): Promise<void> {
  try {
    pane.graph = await api.loadGraph(pane.promptID);
    const prompt = promptByID(pane.promptID);
    if (prompt) {
      if (preserveDraft) {
        if (!revisionInPane(pane, pane.revisionID)) pane.revisionID = prompt.baseID;
      } else {
        pane.revisionID = prompt.baseID;
      }
    }
    notify();
  } catch (error) {
    toast(errorMessage(error), 'error');
  }
}

export async function openPrompt(promptID: string): Promise<PaneState | undefined> {
  const existing = paneForPrompt(promptID);
  if (existing) {
    await activatePane(existing);
    return existing;
  }
  const prompt = promptByID(promptID);
  if (!prompt || prompt.deletedAt !== null) return undefined;
  const pane = createPane(promptID);
  state.panes.push(pane);
  state.activePaneID = pane.id;
  state.explorer.selectedPromptID = promptID;
  revealFolder(prompt.folderID);
  await loadPaneGraph(pane);
  if (pane.graph && state.right.page === null && !panelCollapsed() &&
      !state.right.detached.has('versionTree') &&
      !(state.prefs?.preferredWindowPages.includes('versionTree') ?? false)) {
    state.right.page = 'versionTree';
  }
  await api.setActivePrompt(promptID);
  notify();
  return pane;
}

/**
 * Create and open a prompt in one gesture. macOS focuses the title field of a
 * brand-new prompt instead of asking for a name in a modal first.
 */
export async function createPromptNow(folderID: string | null): Promise<void> {
  try {
    const result = await api.createPrompt(folderID, t('未命名提示词'));
    state.library = result.library;
    state.explorer.search = '';
    if (folderID) state.explorer.expanded.add(folderID);
    // macOS replaces the active pane rather than stacking another one.
    await choosePrompt(result.promptID);
    notify();
  } catch (error) {
    toast(errorMessage(error), 'error');
  }
}

export async function choosePrompt(promptID: string): Promise<void> {
  const choice = ++promptChoiceSequence;
  const existing = paneForPrompt(promptID);
  if (existing) {
    await activatePane(existing);
    return;
  }
  const active = activePane();
  if (!active) {
    await openPrompt(promptID);
    return;
  }
  await flushPane(active);
  if (choice !== promptChoiceSequence) return;
  const prompt = promptByID(promptID);
  if (!prompt || prompt.deletedAt !== null) return;
  const replacement = createPane(promptID);
  const index = state.panes.findIndex((pane) => pane.id === active.id);
  if (index < 0) return;
  state.panes[index] = replacement;
  state.activePaneID = replacement.id;
  state.explorer.selectedPromptID = promptID;
  revealFolder(prompt.folderID);
  await loadPaneGraph(replacement);
  await api.setActivePrompt(promptID);
  notify();
}

export async function splitPrompt(promptID: string, index?: number): Promise<void> {
  const existing = paneForPrompt(promptID);
  if (existing) {
    // Dropping an already-open prompt on a gutter moves that pane, like macOS.
    const currentIndex = state.panes.findIndex((pane) => pane.id === existing.id);
    if (index !== undefined && currentIndex >= 0) movePane(currentIndex, index);
    await activatePane(existing);
    return;
  }
  const prompt = promptByID(promptID);
  if (!prompt || prompt.deletedAt !== null) return;
  const pane = createPane(promptID);
  const position = index === undefined ? state.panes.length : Math.min(index, state.panes.length);
  state.panes.splice(position, 0, pane);
  state.activePaneID = pane.id;
  state.explorer.selectedPromptID = promptID;
  revealFolder(prompt.folderID);
  await loadPaneGraph(pane);
  await api.setActivePrompt(promptID);
  notify();
}

export async function activatePane(pane: PaneState): Promise<void> {
  if (state.activePaneID === pane.id) return;
  const previous = activePane();
  state.activePaneID = pane.id;
  state.explorer.selectedPromptID = pane.promptID;
  revealFolder(promptByID(pane.promptID)?.folderID ?? null);
  if (!paneHasChanges(pane)) hydratePaneIfNeeded(pane);
  notify();
  if (previous) await flushPane(previous);
  if (!pane.graph) await loadPaneGraph(pane);
  if (state.activePaneID !== pane.id) return;
  await api.setActivePrompt(pane.promptID);
  notify();
}

export async function closePane(pane: PaneState): Promise<void> {
  await flushPane(pane);
  setPaneRefreshHandler(pane.id, null);
  const index = state.panes.findIndex((item) => item.id === pane.id);
  if (index < 0) return;
  state.panes.splice(index, 1);
  if (state.activePaneID === pane.id) {
    const next = state.panes[state.panes.length - 1];
    state.activePaneID = next?.id ?? null;
    if (next) {
      await api.setActivePrompt(next.promptID);
      state.explorer.selectedPromptID = next.promptID;
    } else {
      if (state.right.page === 'versionTree') state.right.page = null;
      state.explorer.selectedPromptID = null;
      void api.setActivePrompt('');
    }
  }
  notify();
}

export function movePane(fromIndex: number, toIndex: number): void {
  if (fromIndex === toIndex || fromIndex < 0 || fromIndex >= state.panes.length) return;
  const [pane] = state.panes.splice(fromIndex, 1);
  state.panes.splice(Math.min(toIndex, state.panes.length), 0, pane);
  notify();
}

export function paneDirty(pane: PaneState): boolean {
  return paneHasChanges(pane) || paneMetadataChanged(pane);
}

export function scheduleMetadataSave(pane: PaneState): void {
  if (pane.metadataTimer !== null) window.clearTimeout(pane.metadataTimer);
  pane.metadataTimer = window.setTimeout(() => {
    pane.metadataTimer = null;
    void saveMetadata(pane);
  }, 500);
}

export async function saveMetadata(pane: PaneState): Promise<void> {
  if (!paneMetadataChanged(pane)) return;
  try {
    const previous = promptByID(pane.promptID);
    const library = await api.saveMetadata(pane.promptID, pane.summary, pane.author);
    state.library = library;
    const updated = promptByID(pane.promptID);
    for (const other of state.panes) {
      if (other === pane || other.promptID !== pane.promptID || !updated) continue;
      if (other.summary === previous?.summary) other.summary = updated.summary;
      if (other.author === previous?.author) other.author = updated.author;
    }
    refreshPaneUI(pane.id);
    notify();
  } catch (error) {
    toast(errorMessage(error), 'error');
  }
}

export async function saveDraft(pane: PaneState): Promise<boolean> {
  // macOS saves summary/author in the same gesture as the draft.
  await saveMetadata(pane);
  if (!paneHasChanges(pane)) {
    return true;
  }
  pane.saveState = 'saving';
  notify();
  const sent = {
    title: pane.title, body: pane.body, tags: promptByID(pane.promptID)?.tags ?? pane.tags,
    styles: pane.styles.map((style) => ({ ...style })),
  };
  try {
    const result = await api.saveDraft(pane.promptID, sent.title, sent.body, sent.tags, sent.styles);
    state.library = result.library;
    if (result.pendingID && pane.revisionID !== result.pendingID) {
      pane.revisionID = result.pendingID;
      await loadPaneGraph(pane, true);
    }
    const prompt = promptByID(pane.promptID);
    if (prompt) {
      // Do not overwrite characters typed while the request was in flight.
      if (pane.title === sent.title) pane.title = prompt.title;
      if (pane.body === sent.body) pane.body = prompt.body;
      if (pane.tags === sent.tags) pane.tags = prompt.tags;
      if (sameStyles(pane.styles, sent.styles)) {
        pane.styles = prompt.placeholderStyles.map((style) => ({ ...style }));
      }
    }
    pane.saveState = 'saved';
    pane.savedAt = Date.now();
    refreshPaneUI(pane.id);
    notify();
    return true;
  } catch (error) {
    pane.saveState = 'error';
    notify();
    toast(errorMessage(error), 'error');
    return false;
  }
}

export async function flushPane(pane: PaneState): Promise<void> {
  await saveMetadata(pane);
  if (paneHasChanges(pane)) await saveDraft(pane);
}

export async function flushAll(): Promise<void> {
  for (const pane of state.panes) await flushPane(pane);
  await saveWorkbenchNow();
}

/**
 * Save the current draft before a navigation that will replace the working
 * base. Returns false when the save failed; the caller must then stay put.
 */
export async function prepareDraftForNavigation(pane: PaneState): Promise<boolean> {
  await saveMetadata(pane);
  if (!paneHasChanges(pane)) return true;
  return saveDraft(pane);
}

/**
 * Close panes whose prompt was just trashed or permanently deleted. macOS
 * closes those sessions instead of leaving a read-only trash preview behind.
 */
export function dropPanesForPrompts(promptIDs: Set<string>): void {
  if (promptIDs.size === 0) return;
  const removedActive = state.panes.some((pane) =>
    promptIDs.has(pane.promptID) && pane.id === state.activePaneID);
  for (const pane of state.panes) {
    if (promptIDs.has(pane.promptID)) setPaneRefreshHandler(pane.id, null);
  }
  state.panes = state.panes.filter((pane) => !promptIDs.has(pane.promptID));
  if (removedActive) {
    const next = state.panes[state.panes.length - 1];
    state.activePaneID = next?.id ?? null;
    if (next) {
      state.explorer.selectedPromptID = next.promptID;
      void api.setActivePrompt(next.promptID);
    } else {
      state.explorer.selectedPromptID = null;
      if (state.right.page === 'versionTree') state.right.page = null;
      void api.setActivePrompt('');
    }
  }
  notify();
}

export async function trashPromptWithPanes(promptID: string): Promise<void> {
  const pane = paneForPrompt(promptID);
  if (pane) await flushPane(pane);
  state.library = await api.trashPrompt(promptID);
  const openIDs = new Set(state.panes.map((item) => item.promptID));
  dropPanesForPrompts(new Set([...openIDs].filter((id) => {
    const prompt = promptByID(id);
    return prompt === undefined || prompt.deletedAt !== null;
  })));
  notify();
}

export async function trashFolderWithPanes(folderID: string): Promise<void> {
  for (const pane of state.panes) await flushPane(pane);
  state.library = await api.trashFolder(folderID);
  const openIDs = new Set(state.panes.map((item) => item.promptID));
  dropPanesForPrompts(new Set([...openIDs].filter((id) => {
    const prompt = promptByID(id);
    return prompt === undefined || prompt.deletedAt !== null;
  })));
  notify();
}

export async function purgePromptCompletely(promptID: string): Promise<void> {
  state.library = await api.deletePrompt(promptID);
  dropPanesForPrompts(new Set([promptID]));
  notify();
}

export async function copyPaneBody(pane: PaneState): Promise<void> {
  try {
    const revision = paneIsReadOnlyPreview(pane) ? revisionInPane(pane, pane.revisionID) : undefined;
    const analysis = await api.analyzeText(revision?.body ?? pane.body,
      revision?.placeholderStyles ?? pane.styles, state.prefs?.placeholderPalette ?? []);
    pane.analysis = analysis;
    await api.copyText(analysis.plainText);
    toast(t('已复制到剪贴板'), 'success', 1600);
  } catch (error) {
    toast(errorMessage(error), 'error');
  }
}

// MARK: - Version actions

export function setPaneAnalysis(pane: PaneState, analysis: PlaceholderAnalysis): void {
  pane.analysis = analysis;
}

export function stylesFromAnalysis(analysis: PlaceholderAnalysis): PlaceholderStyle[] {
  return analysis.tokens.map((token, index) => ({
    location: token.range.location,
    length: token.range.length,
    color: analysis.colors[index],
  }));
}

/**
 * The caller decides whether the current draft is committed or discarded
 * first; checkout itself only switches the working base, matching macOS.
 */
export async function checkoutRevision(pane: PaneState, revisionID: string): Promise<void> {
  try {
    const result = await api.checkout(pane.promptID, revisionID);
    pane.graph = result.graph;
    state.library = result.library;
    pane.revisionID = revisionID;
    pane.comparing = false;
    pane.compare = null;
    pane.compareFor = null;
    pane.compareLoading = false;
    hydratePaneIfNeeded(pane);
    notify();
  } catch (error) {
    toast(errorMessage(error), 'error');
  }
}

export async function newBranch(pane: PaneState, revisionID: string, name: string): Promise<void> {
  try {
    const result = await api.newBranch(pane.promptID, revisionID, name);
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
}

export async function discardPending(pane: PaneState, revisionID: string): Promise<void> {
  try {
    const result = await api.discardPending(pane.promptID, revisionID);
    pane.graph = result.graph;
    state.library = result.library;
    pane.revisionID = result.revisionID;
    hydratePaneIfNeeded(pane);
    notify();
  } catch (error) {
    toast(errorMessage(error), 'error');
  }
}

export async function discardCurrentChanges(pane: PaneState): Promise<void> {
  if (!paneCanDiscardChanges(pane)) return;
  const base = baseRevision(pane);
  if (base?.pending) {
    await discardPending(pane, base.id);
  } else if (base) {
    await checkoutRevision(pane, base.id);
  } else {
    try {
      const result = await api.saveDraft(pane.promptID, t('未命名提示词'), '',
        promptByID(pane.promptID)?.tags ?? pane.tags, []);
      state.library = result.library;
      hydratePaneIfNeeded(pane);
      notify();
    } catch (error) {
      toast(errorMessage(error), 'error');
    }
  }
  state.editorContentVersion++;
  notify();
}

export async function runGraphAction(
  pane: PaneState,
  action: (promptID: string, revisionID: string) => Promise<GraphSnapshot>,
  revisionID: string,
): Promise<void> {
  try {
    pane.graph = await action(pane.promptID, revisionID);
    await refreshLibrary();
    if (pane.revisionID === revisionID) {
      const revision = revisionInPane(pane, revisionID);
      if (revision?.archived) pane.revisionID = promptByID(pane.promptID)?.baseID ?? null;
    }
    notify();
  } catch (error) {
    toast(errorMessage(error), 'error');
  }
}

export async function toggleFoldSelection(pane: PaneState, revisionID: string, extend: boolean): Promise<void> {
  if (!extend) {
    pane.foldSelection = new Set([revisionID]);
  } else if (pane.foldSelection.has(revisionID)) {
    pane.foldSelection.delete(revisionID);
  } else {
    pane.foldSelection.add(revisionID);
  }
  notify();
}

export async function foldSelection(pane: PaneState): Promise<void> {
  const ids = [...pane.foldSelection];
  if (ids.length < 2) return;
  try {
    const reason = await api.foldEligibility(pane.promptID, ids);
    if (reason) {
      toast(reason, 'error');
      return;
    }
    pane.graph = await api.fold(pane.promptID, ids);
    pane.foldSelection.clear();
    notify();
  } catch (error) {
    toast(errorMessage(error), 'error');
  }
}

export function toggleExpandedGroup(pane: PaneState, groupID: string): void {
  if (pane.expandedGroups.has(groupID)) pane.expandedGroups.delete(groupID);
  else pane.expandedGroups.add(groupID);
  notify();
}

export function foldGroupContaining(pane: PaneState, revision: Revision): FoldGroup | undefined {
  return pane.graph?.foldGroups.find((group) => {
    if (group.branchID !== revision.branchID) return false;
    const first = pane.graph?.revisions.find((item) => item.id === group.firstID);
    const last = pane.graph?.revisions.find((item) => item.id === group.lastID);
    if (!first || !last) return false;
    return first.number <= revision.number && revision.number <= last.number;
  });
}

// MARK: - Workbench

let workbenchSaveTimer: number | null = null;

export function setWorkbench(next: WorkbenchState): void {
  state.workbench = next;
  if (workbenchSaveTimer !== null) window.clearTimeout(workbenchSaveTimer);
  workbenchSaveTimer = window.setTimeout(async () => {
    workbenchSaveTimer = null;
    try {
      await api.saveWorkbench(state.workbench);
    } catch (error) {
      toast(errorMessage(error), 'error');
    }
  }, 500);
  notify();
}

let workbenchPersistTimer: number | null = null;

// Body edits do not change grouping, so they can be persisted without
// notifying every view and stealing focus from the editor.
export function persistWorkbenchQuietly(): void {
  if (workbenchPersistTimer !== null) window.clearTimeout(workbenchPersistTimer);
  workbenchPersistTimer = window.setTimeout(async () => {
    workbenchPersistTimer = null;
    try {
      await api.saveWorkbench(state.workbench);
    } catch (error) {
      toast(errorMessage(error), 'error');
    }
  }, 400);
}

export async function saveWorkbenchNow(): Promise<void> {
  if (workbenchSaveTimer !== null) {
    window.clearTimeout(workbenchSaveTimer);
    workbenchSaveTimer = null;
  }
  try {
    await api.saveWorkbench(state.workbench);
  } catch (error) {
    toast(errorMessage(error), 'error');
  }
}

// MARK: - Quick ball

export async function saveQuickBall(enabled: boolean, slots: (string | number | null)[]): Promise<void> {
  try {
    state.quickBall = await api.saveQuickBall(enabled, slots);
    notify();
  } catch (error) {
    toast(errorMessage(error), 'error');
  }
}

export async function copyQuickBallSlot(slot: number): Promise<void> {
  try {
    await api.copyQuickBallSlot(slot);
    await api.hideQuickBall();
  } catch (error) {
    toast(errorMessage(error), 'error');
  }
}
