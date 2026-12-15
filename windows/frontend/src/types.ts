// Shared data shapes. They mirror the JSON produced by internal/app; ID fields
// are decimal strings so they can never exceed JavaScript's safe integer range.

export interface Folder {
  id: string;
  parentID: string | null;
  name: string;
  deletedAt: number | null;
  trashRootID: string | null;
}

export interface PlaceholderStyle {
  location: number;
  length: number;
  color: string;
}

export interface Prompt {
  id: string;
  folderID: string | null;
  title: string;
  body: string;
  tags: string;
  version: number;
  updatedAt: number;
  branchID: string | null;
  baseID: string | null;
  deletedAt: number | null;
  placeholderStyles: PlaceholderStyle[];
  trashFolderID: string | null;
  summary: string;
  author: string;
}

export interface Revision {
  id: string;
  promptID: string;
  number: number;
  title: string;
  body: string;
  tags: string;
  createdAt: number;
  parentID: string | null;
  branchID: string | null;
  versionName: string;
  note: string;
  summary: string;
  details: string;
  archived: boolean;
  placeholderStyles: PlaceholderStyle[];
  locked: boolean;
  mergedFromID: string | null;
  pending: boolean;
}

export interface Branch {
  id: string;
  promptID: string;
  name: string;
  tipID: string | null;
  originID: string | null;
}

export interface FoldGroup {
  id: string;
  promptID: string;
  branchID: string;
  firstID: string;
  lastID: string;
  count: number;
}

export interface LibrarySnapshot {
  folders: Folder[];
  trashedFolders: Folder[];
  prompts: Prompt[];
}

export interface GraphSnapshot {
  promptID: string;
  baseID: string | null;
  revisions: Revision[];
  branches: Branch[];
  foldGroups: FoldGroup[];
}

export interface LayoutPreferences {
  sidebarWidth: number;
  historyWidth: number;
  workbenchPanelWidth: number;
  tagPanelHeight: number;
  functionPanelCollapsed: boolean;
}

export interface Preferences {
  language: string;
  theme: string;
  accentHex: string;
  placeholderPalette: string[];
  storageFolder: string;
  windowsHotkey: string;
  layout: LayoutPreferences;
  preferredWindowPages: string[];
  pendingStorageSource: string;
}

export interface QuickBallHotkey {
  keyCode: number;
  key: string;
  modifiers: number;
}

export interface QuickBallSettings {
  enabled: boolean;
  hotkey: QuickBallHotkey;
  slots: (number | null)[];
}

export interface WorkbenchModule {
  id: string;
  name: string;
  color: string;
  body: string;
  styles: PlaceholderStyle[];
  sourceID: number | null;
  collapsed: boolean;
  groupID: string | null;
}

export interface WorkbenchState {
  cards: WorkbenchModule[];
}

export interface Bootstrap {
  library: LibrarySnapshot;
  workbench: WorkbenchState;
  quickBall: QuickBallSettings;
  preferences: Preferences;
  databasePath: string;
  storageDirectory: string;
  version: string;
  platform: string;
  storageWarning: string;
  hotkeyError: string;
  exportDirectory: string;
  selfTest: boolean;
}

export interface PlaceholderRange {
  location: number;
  length: number;
}

export interface PlaceholderToken {
  range: PlaceholderRange;
  suffixRange: PlaceholderRange | null;
  colorIndex: number | null;
  isBlock: boolean;
}

export interface PlaceholderAnalysis {
  tokens: PlaceholderToken[];
  colors: string[];
  plainText: string;
  utf16Length: number;
}

export interface TextSegment {
  text: string;
  kind: 'equal' | 'deletion' | 'insertion';
}

export interface CompareLine {
  id: string;
  block: number;
  kind: string;
  marker: string;
  segments: TextSegment[];
  trailing: string;
}

export interface CompareRow {
  id: number;
  status: '=' | '~' | '±' | '⇄' | '−' | '+';
  old: CompareLine[];
  new: CompareLine[];
}

export interface WorkbenchPreviewSegment {
  id: string;
  name: string;
  color: string;
  range: PlaceholderRange;
}

export interface WorkbenchPreviewPlaceholder {
  id: string;
  name: string;
  color: string;
  range: PlaceholderRange;
  moduleID: string;
  occurrence: number;
}

export interface WorkbenchPreview {
  text: string;
  segments: WorkbenchPreviewSegment[];
  placeholders: WorkbenchPreviewPlaceholder[];
  styles: PlaceholderStyle[];
}

export interface CompareResult {
  rows: CompareRow[];
  oldLineCount: number;
  newLineCount: number;
  complete: boolean;
}

export interface QuickBallItem {
  slot: number;
  displayNumber: number;
  promptID: string;
  title: string;
}

export interface QuickBallItemsResult {
  items: QuickBallItem[];
  enabled: boolean;
  assigned: number;
  settings: QuickBallSettings;
}

export interface SaveDraftResult {
  pendingID: string | null;
  library: LibrarySnapshot;
}

export interface GraphResult {
  revisionID: string;
  graph: GraphSnapshot;
  library: LibrarySnapshot;
}

export interface CommitResult {
  revisionID: string;
  graph: GraphSnapshot;
  library: LibrarySnapshot;
}

export interface CreatePromptResult {
  promptID: string;
  library: LibrarySnapshot;
}

export interface ExportResult {
  promptCount: number;
  folderCount: number;
  files: string[];
  directory: string;
}

export const FUNCTION_PAGES = ['versionTree', 'workbench', 'quickBall', 'sync'] as const;
export type FunctionPage = (typeof FUNCTION_PAGES)[number];

export interface SyncChannel { id: string; kind: string; path: string; epoch?: string }
export interface FullSnapshot {
  version: number; channel: string; id: string; device: string; name: string;
  createdAt: number; size: number; sha256: string; prompts: number; revisions: number;
}
export interface SyncIncoming {
  id: string; kind: string; object: string; base: Record<string, string> | null;
  remote: Record<string, string> | null; local: Record<string, string> | null;
  conflicts: string[]; status: string; reason: string; title: string;
  localID?: string; folderID?: string; labels?: Record<string, string>;
}
export interface SyncStatus { channels: SyncChannel[]; active: SyncChannel | null; device: string; incoming: SyncIncoming[]; health: 'green' | 'yellow' | 'red' | ''; pendingSnapshot?: FullSnapshot }
export interface SyncScanResult { sent: number; received: number }
