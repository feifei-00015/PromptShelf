import '@wailsio/runtime';
import './styles.css';
import { api, errorMessage } from './api';
import { applyBootstrap } from './state';
import { t } from './i18n';
import { mountApp } from './app';
import { mountDetachedWindow } from './panels';
import { mountQuickBallWindow } from './quickball';
import { runSelfTest } from './selftest';
import { installTooltips } from './ui';

const params = new URLSearchParams(window.location.search);
const windowKind = params.get('window');

function log(message: string): void {
  try {
    void api.logClient(message);
  } catch {
    console.error(message);
  }
}

window.addEventListener('error', (event) => {
  log(`ERROR ${event.message} @ ${event.filename}:${event.lineno}:${event.colno}`);
});
window.addEventListener('unhandledrejection', (event) => {
  const reason = event.reason;
  log(`REJECTION ${reason instanceof Error ? reason.stack ?? reason.message : String(reason)}`);
});

async function boot(): Promise<void> {
  installTooltips();
  if (windowKind === 'quickball') {
    // The overlay still needs the prompt library so cards can show titles.
    const bootstrap = await api.bootstrap();
    applyBootstrap(bootstrap);
    mountQuickBallWindow();
    log(`quickball boot ${window.innerWidth}x${window.innerHeight}`);
    return;
  }
  if (windowKind) {
    const bootstrap = await api.bootstrap();
    applyBootstrap(bootstrap);
    mountDetachedWindow(windowKind);
    log(`detached boot ${windowKind} ${window.innerWidth}x${window.innerHeight}`);
    return;
  }
  mountApp();
  log(`main boot ${window.innerWidth}x${window.innerHeight} dpr=${window.devicePixelRatio}`);
  const bootstrap = await api.bootstrap();
  if (bootstrap.selfTest) {
    window.setTimeout(() => { void runSelfTest(); }, 1200);
  }
}

boot().catch((error) => {
  const root = document.getElementById('app')!;
  root.innerHTML = '';
  const card = document.createElement('div');
  card.className = 'fatal';
  card.innerHTML = `<div class="fatal-card"><h1>${escapeText(t('PromptShelf 无法启动'))}</h1><p class="muted">${escapeText(errorMessage(error))}</p></div>`;
  root.appendChild(card);
});

function escapeText(value: string): string {
  return value.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');
}
