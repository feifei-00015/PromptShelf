import * as Service from '../bindings/promptshelf/internal/app/service';
import type {
  Bootstrap, CompareResult, ExportResult, GraphSnapshot, LibrarySnapshot,
  PlaceholderAnalysis, Preferences, QuickBallItemsResult, QuickBallSettings,
  WorkbenchState,
  SyncStatus, SyncScanResult, FullSnapshot,
} from './types';

// Thin typed facade over the generated Wails bindings. The bindings call Go
// through Call.ByID; keeping every call here means views never depend on the
// generated file layout.

// The Wails generator types pointer fields of int64 as number|null even though
// the `,string` JSON option makes them decimal strings at runtime. The facade
// deliberately erases the generated signatures; this module is the single
// typed boundary and our own interfaces below are authoritative.
type AnyCall = (...args: any[]) => Promise<any>;
const S = Service as unknown as Record<string, AnyCall>;

export function errorMessage(error: unknown): string {
  if (typeof error === 'string') return error;
  if (error instanceof Error) return error.message;
  if (error && typeof error === 'object') {
    const candidate = error as { message?: string; Message?: string };
    if (candidate.message) return candidate.message;
    if (candidate.Message) return candidate.Message;
  }
  return String(error);
}

export const api = {
  bootstrap: () => S.Bootstrap() as Promise<Bootstrap>,
  getLibrary: () => S.GetLibrary() as Promise<LibrarySnapshot>,
  pollExternalChanges: () => S.PollExternalChanges() as Promise<boolean>,
  getWorkbench: () => S.GetWorkbench() as Promise<WorkbenchState>,
  getQuickBall: () => S.GetQuickBall() as Promise<QuickBallSettings>,
  getPreferences: () => S.GetPreferences() as Promise<Preferences>,
  syncStatus: () => S.SyncStatus() as Promise<SyncStatus>,
  syncChooseDirectory: () => S.SyncChooseDirectory() as Promise<string>,
  syncConfigure: (kind: string, path: string) => S.SyncConfigure({ kind, path }) as Promise<SyncStatus>,
  syncDeactivate: () => S.SyncDeactivate() as Promise<SyncStatus>,
  syncScan: () => S.SyncScan() as Promise<SyncScanResult>,
  syncFullSnapshots: () => S.SyncFullSnapshots() as Promise<FullSnapshot[] | null>,
  syncPublishFull: () => S.SyncPublishFull() as Promise<FullSnapshot>,
  syncApplyFull: (id: string) => S.SyncApplyFull(id) as Promise<FullSnapshot>,
  syncApply: (eventID: string, remoteFields: string[]) => S.SyncApply({ eventID, remoteFields }) as Promise<SyncStatus>,
  syncReject: (eventID: string) => S.SyncReject(eventID) as Promise<SyncStatus>,

  createFolder: (name: string, parentID: string | null) =>
    S.CreateFolder({ name, parentID }) as Promise<LibrarySnapshot>,
  renameFolder: (id: string, name: string) =>
    S.RenameFolder({ id, name }) as Promise<LibrarySnapshot>,
  moveFolder: (id: string, parentID: string | null) =>
    S.MoveFolder({ id, parentID }) as Promise<LibrarySnapshot>,
  trashFolder: (id: string) => S.TrashFolder({ id }) as Promise<LibrarySnapshot>,
  restoreFolder: (id: string) => S.RestoreFolder({ id }) as Promise<LibrarySnapshot>,
  purgeFolder: (id: string) => S.PurgeFolder({ id }) as Promise<LibrarySnapshot>,
  purgeAllTrash: () => S.PurgeAllTrash() as Promise<LibrarySnapshot>,

  createPrompt: (folderID: string | null, defaultTitle: string) =>
    S.CreatePrompt({ folderID, defaultTitle }) as Promise<import('./types').CreatePromptResult>,
  saveDraft: (promptID: string, title: string, body: string, tags: string, styles: unknown[]) =>
    S.SaveDraft({ promptID, title, body, tags, styles: styles as never }) as Promise<import('./types').SaveDraftResult>,
  saveMetadata: (promptID: string, summary: string, author: string) =>
    S.SaveMetadata({ promptID, summary, author }),
  saveTags: (promptID: string, tags: string) =>
    S.SaveTags({ promptID, tags }) as Promise<LibrarySnapshot>,
  movePrompt: (id: string, parentID: string | null) =>
    S.MovePrompt({ id, parentID }) as Promise<LibrarySnapshot>,
  trashPrompt: (id: string) => S.TrashPrompt({ id }) as Promise<LibrarySnapshot>,
  restorePrompt: (id: string) => S.RestorePrompt({ id }) as Promise<LibrarySnapshot>,
  deletePrompt: (id: string) => S.DeletePrompt({ id }) as Promise<LibrarySnapshot>,

  loadGraph: (promptID: string) => S.LoadGraph({ promptID }) as Promise<GraphSnapshot>,
  commit: (payload: {
    promptID: string; title: string; body: string; tags: string; styles: unknown[];
    versionName: string; summary: string; details: string;
  }) => S.Commit(payload as never) as Promise<import('./types').CommitResult>,
  newBranch: (promptID: string, revisionID: string, name: string) =>
    S.NewBranch({ promptID, revisionID, name }) as Promise<import('./types').GraphResult>,
  discardPending: (promptID: string, revisionID: string) =>
    S.DiscardPending({ promptID, revisionID }) as Promise<import('./types').GraphResult>,
  checkout: (promptID: string, revisionID: string) =>
    S.Checkout({ promptID, revisionID }) as Promise<import('./types').GraphResult>,
  renameRevision: (promptID: string, revisionID: string, name: string) =>
    S.RenameRevision({ promptID, revisionID, name }) as Promise<GraphSnapshot>,
  lockRevision: (promptID: string, revisionID: string) =>
    S.LockRevision({ promptID, revisionID }) as Promise<GraphSnapshot>,
  unlockRevision: (promptID: string, revisionID: string) =>
    S.UnlockRevision({ promptID, revisionID }) as Promise<GraphSnapshot>,
  archiveRevision: (promptID: string, revisionID: string) =>
    S.ArchiveRevision({ promptID, revisionID }) as Promise<GraphSnapshot>,
  unarchiveRevision: (promptID: string, revisionID: string) =>
    S.UnarchiveRevision({ promptID, revisionID }) as Promise<GraphSnapshot>,
  purgeArchivedRevision: (promptID: string, revisionID: string) =>
    S.PurgeArchivedRevision({ promptID, revisionID }) as Promise<GraphSnapshot>,
  removeVersion: (promptID: string, revisionID: string) =>
    S.RemoveVersion({ promptID, revisionID }) as Promise<GraphSnapshot>,
  removeVersionEligibility: (promptID: string, revisionID: string) =>
    S.RemoveVersionEligibility({ promptID, revisionID }) as Promise<string>,
  foldEligibility: (promptID: string, ids: string[]) =>
    S.FoldEligibility({ promptID, ids }) as Promise<string>,
  fold: (promptID: string, ids: string[]) =>
    S.Fold({ promptID, ids }) as Promise<GraphSnapshot>,
  unfold: (promptID: string, groupID: string) =>
    S.Unfold({ promptID, groupID }) as Promise<GraphSnapshot>,
  merge: (promptID: string, sourceID: string, targetBranchID: string) =>
    S.Merge({ promptID, sourceID, targetBranchID }) as Promise<import('./types').GraphResult>,
  mergeTargets: (promptID: string, revisionID: string) =>
    S.MergeTargets({ promptID, revisionID }) as Promise<import('./types').Branch[]>,
  versionEligibility: (promptID: string, revisionID: string, operation: string) =>
    S.VersionEligibility({ promptID, revisionID, operation }) as Promise<string>,

  addWorkbenchCard: (defaultName: string) =>
    S.AddWorkbenchCard(defaultName) as Promise<WorkbenchState>,
  workbenchAddPrompt: (promptID: string, index?: number | null) =>
    S.WorkbenchAddPrompt({ promptID, index: index ?? null }) as Promise<WorkbenchState>,
  workbenchFillCard: (cardID: string, promptID: string) =>
    S.WorkbenchFillCard({ cardID, promptID }) as Promise<WorkbenchState>,
  workbenchDuplicate: (cardID: string) =>
    S.WorkbenchDuplicate({ cardID }) as Promise<WorkbenchState>,
  workbenchToggleCollapse: (cardID: string) =>
    S.WorkbenchToggleCollapse({ cardID }) as Promise<WorkbenchState>,
  workbenchSetCollapsed: (collapsed: boolean) =>
    S.WorkbenchSetCollapsed({ collapsed }) as Promise<WorkbenchState>,
  workbenchDeleteCard: (cardID: string) =>
    S.WorkbenchDeleteCard({ cardID }) as Promise<WorkbenchState>,
  workbenchDeleteGroup: (groupID: string) =>
    S.WorkbenchDeleteGroup({ groupID }) as Promise<WorkbenchState>,
  workbenchUngroup: (groupID: string) =>
    S.WorkbenchUngroup({ groupID }) as Promise<WorkbenchState>,
  workbenchUngroupCard: (cardID: string) =>
    S.WorkbenchUngroupCard({ cardID }) as Promise<WorkbenchState>,
  workbenchGroupCards: (ids: string[]) =>
    S.WorkbenchGroupCards({ ids }) as Promise<WorkbenchState>,
  workbenchGroup: (cardID: string, targetID: string, after: boolean) =>
    S.WorkbenchGroup({ cardID, targetID, after }) as Promise<WorkbenchState>,
  workbenchMove: (cardID: string, targetID: string, after: boolean, leavingGroup: boolean) =>
    S.WorkbenchMove({ cardID, targetID, after, leavingGroup }) as Promise<WorkbenchState>,
  workbenchMoveGroup: (groupID: string, targetID: string, after: boolean) =>
    S.WorkbenchMoveGroup({ groupID, targetID, after }) as Promise<WorkbenchState>,

  saveWorkbench: (state: WorkbenchState) =>
    S.SaveWorkbench(state as never) as Promise<WorkbenchState>,
  previewWorkbench: (state: WorkbenchState, edits: Record<string, string>) =>
    S.PreviewWorkbench({ state: state as never, edits }) as Promise<import('./types').WorkbenchPreview>,
  saveWorkbenchAsPrompt: (
    title: string, tags: string, folderID: string | null, body: string, styles: unknown[],
  ) => S.SaveWorkbenchAsPrompt({
    title, tags, folderID, body, styles: styles as never,
  }) as Promise<import('./types').CreatePromptResult>,

  quickBallItems: () => S.QuickBallItems() as Promise<QuickBallItemsResult>,
  saveQuickBall: (enabled: boolean, slots: (string | number | null)[]) =>
    S.SaveQuickBall({
      enabled,
      slots: slots.map((value) => (value === null ? null : String(value))),
    }) as Promise<QuickBallSettings>,
  copyQuickBallSlot: (slot: number) => S.CopyQuickBallSlot({ slot }) as Promise<string>,
  copyPrompt: (id: string) => S.CopyPrompt({ id }) as Promise<string>,
  copyText: (text: string) => S.CopyText({ text }) as Promise<string>,
  showQuickBall: () => S.ShowQuickBall(),
  hideQuickBall: () => S.HideQuickBall(),
  quitApp: () => S.QuitApp() as Promise<void>,

  analyzeText: (text: string, styles: unknown[], palette: string[]) =>
    S.AnalyzeText({ text, styles: styles as never, palette }) as Promise<PlaceholderAnalysis>,
  compare: (oldText: string, newText: string) =>
    S.Compare({ old: oldText, new: newText }) as Promise<CompareResult>,

  updatePreferences: (preferences: Preferences) =>
    S.UpdatePreferences(preferences) as Promise<Preferences>,
  setWindowsHotkey: (accelerator: string) =>
    S.SetWindowsHotkey(accelerator) as Promise<Preferences>,
  chooseStorageFolder: () => S.ChooseStorageFolder() as Promise<Bootstrap>,
  resetStorageFolder: () => S.ResetStorageFolder() as Promise<Bootstrap>,
  exportMarkdown: () => S.ExportMarkdown() as Promise<ExportResult>,
  revealStorageFolder: () => S.RevealStorageFolder() as Promise<void>,
  revealExportFolder: () => S.RevealExportFolder() as Promise<void>,
  importDatabase: (path: string) => S.ImportDatabase(path) as Promise<Bootstrap>,

  logClient: (message: string) => {
    try {
      void S.ClientLog(message);
    } catch {
      console.error(message);
    }
  },

  openPanel: (page: string) => S.OpenPanel(page),
  hidePanel: (page: string) => S.HidePanel(page),
  setActivePrompt: (promptID: string) => S.SetActivePrompt({ promptID }),
  activePrompt: () => S.ActivePrompt() as Promise<string | null>,
};

export type Api = typeof api;
