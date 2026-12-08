import { api, errorMessage } from './api';
import { contrastColor, languageNativeName, t } from './i18n';
import {
  applyBootstrap, flushAll, notify, resetSessionsAfterStorageChange, state, updatePreferences,
} from './state';
import {
  button, h, icon, showModal, toast, type Child,
} from './ui';

// The Windows settings window mirrors the macOS SettingsView: the same five
// sections in the same order (storage, export, language, theme, accent color)
// and no Windows-only pages such as shortcuts or About. Windows applies storage
// moves immediately, so only that caption differs from the macOS original.

const ACCENT_PRESETS = [
  '#E8A23A', // default orange
  '#E05B4B', // coral
  '#D65C9A', // rose
  '#9B6BD6', // purple
  '#5D7BE2', // blue
  '#3E9F8F', // teal
  '#5FAF5A', // green
  '#A9784F', // brown
];
const DEFAULT_ACCENT_HEX = '#E8A23A';
const LANGUAGES = ['en', 'zh-Hans', 'ja', 'ko'] as const;

const THEMES = [
  ['system', '跟随系统', 'contrast'],
  ['light', '浅色', 'sun'],
  ['dark', '深色', 'moon'],
] as const;

interface SettingsSession {
  exporting: boolean;
  exportMessage: string | null;
}

// A second Ctrl+, while the window is already open should not stack modals.
let settingsOpen = false;

export function openSettings(): void {
  if (settingsOpen || !state.prefs || !state.bootstrap) return;
  settingsOpen = true;

  const session: SettingsSession = { exporting: false, exportMessage: null };
  let modal: ReturnType<typeof showModal> | null = null;

  const rerender = () => {
    if (!modal || !modal.element.isConnected) return;
    const title = modal.element.querySelector<HTMLElement>('.modal-head h2');
    if (title) title.textContent = t('设置');
    const body = modal.element.querySelector<HTMLElement>('.modal-body');
    if (!body) return;
    const scroll = body.scrollTop;
    body.replaceChildren(buildSettings(session, rerender));
    body.scrollTop = scroll;
  };

  modal = showModal({
    title: t('设置'),
    width: 540,
    className: 'settings',
    body: buildSettings(session, rerender),
    onClose: () => { settingsOpen = false; },
  });
}

function buildSettings(session: SettingsSession, rerender: () => void): HTMLElement {
  const prefs = state.prefs!;
  const bootstrap = state.bootstrap!;

  // MARK: - Data storage

  const storageDirectory = bootstrap.storageDirectory;
  const hasCustomStorage = Boolean(prefs.storageFolder);
  const revealLabel = bootstrap.platform === 'darwin' ? t('在 Finder 中显示')
    : bootstrap.platform === 'windows' ? t('在资源管理器中显示') : t('在文件管理器中显示');

  const chooseStorage = async () => {
    try {
      await flushAll();
      const next = await api.chooseStorageFolder();
      // The folder picker returns the unchanged bootstrap when the user
      // cancels; do not clear open panes or claim a move in that case.
      const changed = next.storageDirectory !== bootstrap.storageDirectory;
      applyBootstrap(next);
      if (!changed) {
        rerender();
        return;
      }
      resetSessionsAfterStorageChange();
      notify();
      toast(t('数据库已移动到新位置'), 'success', 2400);
      rerender();
    } catch (error) {
      toast(errorMessage(error), 'error');
    }
  };

  const restoreStorage = async () => {
    try {
      await flushAll();
      const next = await api.resetStorageFolder();
      applyBootstrap(next);
      resetSessionsAfterStorageChange();
      notify();
      toast(t('已恢复到默认位置'), 'success', 2000);
      rerender();
    } catch (error) {
      toast(errorMessage(error), 'error');
    }
  };

  const revealStorage = () => {
    void api.revealStorageFolder().catch((error: unknown) => toast(errorMessage(error), 'error'));
  };

  const storageSection = section(t('数据存储'), [
    h('div', { class: 'settings-row settings-path-row' },
      icon('drive', 15),
      h('span', { class: 'settings-path', title: storageDirectory }, storageDirectory),
      h('button', { class: 'link-btn', type: 'button', onclick: revealStorage },
        revealLabel)),
    h('div', { class: 'settings-row' },
      button(t('选择文件夹…'), { icon: 'folder', onClick: chooseStorage }),
      hasCustomStorage
        ? button(t('恢复默认存储位置'), { onClick: restoreStorage })
        : null),
    bootstrap.storageWarning
      ? h('p', { class: 'settings-hint warning' }, icon('lock', 13), bootstrap.storageWarning)
      : null,
    hint(t('提示词数据库保存在这里。更换后会把当前数据复制到新文件夹，并立即使用新位置。')),
  ]);

  // MARK: - Download prompt files

  const exportDirectory = bootstrap.exportDirectory;

  const downloadAll = async () => {
    if (session.exporting) return;
    session.exporting = true;
    session.exportMessage = null;
    rerender();
    try {
      await flushAll();
      const result = await api.exportMarkdown();
      session.exportMessage = t('已下载 %lld 条提示词到 %@', result.promptCount, result.directory);
      toast(session.exportMessage, 'success', 4200);
    } catch (error) {
      session.exportMessage = t('下载失败：%@', errorMessage(error));
      toast(session.exportMessage, 'error', 5000);
    } finally {
      session.exporting = false;
      rerender();
    }
  };

  const revealExport = () => {
    void api.revealExportFolder().catch((error: unknown) => toast(errorMessage(error), 'error'));
  };

  const exportSection = section(t('下载提示词文件'), [
    h('div', { class: 'settings-row settings-path-row' },
      icon('download', 15),
      h('span', { class: 'settings-path', title: exportDirectory }, exportDirectory),
      h('button', { class: 'link-btn', type: 'button', onclick: revealExport },
        revealLabel)),
    h('div', { class: 'settings-row' },
      button(session.exporting ? t('正在导出…') : t('下载全部提示词'), {
        disabled: session.exporting,
        onClick: () => void downloadAll(),
      })),
    session.exportMessage ? hint(session.exportMessage) : null,
    hint(t('导出到「下载/PromptShelf」，按软件中的文件夹层级存放。每个提示词是 Markdown（含 YAML 元数据）；不包含垃圾桶和版本历史，同名文件会覆盖。')),
  ]);

  // MARK: - Language

  const languageSelect = h('select', {
    class: 'text-input settings-select',
    onchange: () => {
      void updatePreferences({ language: languageSelect.value }).then(() => rerender());
    },
  }, ...LANGUAGES.map((value) =>
    h('option', { value, selected: prefs.language === value }, languageNativeName(value))));

  const languageSection = section(t('语言'), [
    h('div', { class: 'settings-row' }, languageSelect),
    hint(t('切换后立即生效；提示词正文和标题不会被翻译。')),
  ]);

  // MARK: - Theme

  const themeRow = h('div', { class: 'segmented settings-segmented' });
  const themeButtons: HTMLButtonElement[] = [];
  for (const [value, label, iconName] of THEMES) {
    const segment = h('button', {
      class: `segment${prefs.theme === value ? ' active' : ''}`,
      type: 'button',
      dataset: { themeValue: value },
      onclick: () => {
        void updatePreferences({ theme: value });
        for (const item of themeButtons) {
          item.classList.toggle('active', item.dataset.themeValue === value);
        }
      },
    }, icon(iconName, 13), h('span', {}, t(label)));
    themeButtons.push(segment);
    themeRow.appendChild(segment);
  }

  const themeSection = section(t('主题'), [
    h('div', { class: 'settings-row' }, themeRow),
    hint(t('「跟随系统」会随系统的浅色／深色模式自动切换。')),
  ]);

  // MARK: - Accent color

  const accentInput = h('input', {
    type: 'color',
    class: 'color-input',
    value: prefs.accentHex.toLowerCase(),
    oninput: () => {
      void updatePreferences({ accentHex: accentInput.value }).then(() => syncAccent());
    },
  });

  const swatches: HTMLButtonElement[] = [];
  const presetRow = h('div', { class: 'accent-presets' });
  for (const color of ACCENT_PRESETS) {
    const swatch = h('button', {
      class: 'accent-swatch',
      type: 'button',
      title: color,
      dataset: { hex: color.toUpperCase() },
      style: `--swatch:${color}`,
      onclick: () => {
        accentInput.value = color.toLowerCase();
        void updatePreferences({ accentHex: color }).then(() => syncAccent());
      },
    });
    swatches.push(swatch);
    presetRow.appendChild(swatch);
  }

  const hexLabel = h('span', { class: 'accent-hex' }, prefs.accentHex.toUpperCase());
  const resetButton = button(t('恢复默认橙色'), {
    variant: 'soft',
    onClick: () => {
      accentInput.value = DEFAULT_ACCENT_HEX.toLowerCase();
      void updatePreferences({ accentHex: DEFAULT_ACCENT_HEX }).then(() => syncAccent());
    },
  });

  const syncAccent = () => {
    const hex = state.prefs!.accentHex.toUpperCase();
    accentInput.value = hex.toLowerCase();
    hexLabel.textContent = hex;
    resetButton.disabled = hex === DEFAULT_ACCENT_HEX;
    for (const swatch of swatches) {
      const selected = swatch.dataset.hex === hex;
      swatch.classList.toggle('selected', selected);
      swatch.replaceChildren();
      if (!selected) continue;
      const check = icon('check', 11);
      check.classList.add('accent-check');
      check.style.color = contrastColor(hex);
      swatch.appendChild(check);
    }
  };
  syncAccent();

  const accentSection = section(t('高亮色'), [
    h('div', { class: 'settings-row accent-row' },
      presetRow,
      h('span', { class: 'accent-custom-label' }, t('自定义颜色')),
      accentInput),
    h('div', { class: 'settings-row' },
      h('span', { class: 'accent-dot' }),
      hexLabel,
      h('span', { class: 'settings-spacer' }),
      resetButton),
    h('div', { class: 'settings-row' },
      h('div', { class: 'accent-preview' },
        h('span', { class: 'accent-selected' }, icon('check', 12), t('选中')),
        button(t('强调按钮'), { variant: 'primary' }),
        button(t('普通按钮'), { variant: 'soft' }))),
    hint(t('用于选中项、强调按钮、标签页和拖动指示；占位符颜色仍在「占位符设置」里单独调整。')),
  ]);

  return h('div', { class: 'settings-form' },
    storageSection, exportSection, languageSection, themeSection, accentSection);
}

function section(title: string, children: Child[]): HTMLElement {
  return h('section', { class: 'settings-group' },
    h('div', { class: 'settings-group-title' }, title),
    h('div', { class: 'settings-card' }, ...children));
}

function hint(text: string): HTMLElement {
  return h('p', { class: 'settings-hint' }, text);
}
