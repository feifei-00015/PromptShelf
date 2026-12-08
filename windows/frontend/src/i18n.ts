import strings from './i18n/strings.json';
import extra from './i18n/extra.json';

type TranslationSet = Record<string, { en?: string; ja?: string; ko?: string }>;

const table: TranslationSet = {
  ...(strings as TranslationSet),
  ...(extra as TranslationSet),
};

let language = 'zh-Hans';

export function setLanguage(value: string): void {
  language = value;
}

export function currentLanguage(): string {
  return language;
}

export function languageNativeName(value: string): string {
  switch (value) {
    case 'en': return 'English';
    case 'ja': return '日本語';
    case 'ko': return '한국어';
    default: return '简体中文';
  }
}

function interpolate(text: string, args: unknown[]): string {
  let number = 0;
  text = text.replace(/%lld/g, () => String(args[number++]));
  text = text.replace(/%d/g, () => String(args[number++]));
  text = text.replace(/%s|%@/g, () => String(args[number++]));
  return text.replace(/\{(\d+)\}/g, (_match, index: string) => {
    const value = args[Number(index)];
    return value === undefined ? `{${index}}` : String(value);
  });
}

// t() is called with the Chinese source string as the key, the same convention
// the macOS localization uses. Missing translations fall back to the source.
export function t(key: string, ...args: unknown[]): string {
  let text = key;
  if (language !== 'zh-Hans') {
    const entry = table[key];
    const translated = entry && (entry as Record<string, string>)[language];
    if (translated) text = translated;
  }
  return args.length > 0 ? interpolate(text, args) : text;
}

export function applyTheme(theme: string): void {
  const root = document.documentElement;
  if (theme === 'system') {
    root.removeAttribute('data-theme');
  } else {
    root.setAttribute('data-theme', theme);
  }
}

export function applyAccent(hex: string): void {
  const normalized = normalizeHex(hex) ?? '#E8A23A';
  document.documentElement.style.setProperty('--accent', normalized);
  document.documentElement.style.setProperty('--accent-contrast', contrastColor(normalized));
}

export function normalizeHex(value: string): string | null {
  const match = /^#?([0-9a-fA-F]{6})$/.exec(value.trim());
  return match ? `#${match[1].toUpperCase()}` : null;
}

export function contrastColor(hex: string): string {
  const value = Number.parseInt(hex.replace('#', ''), 16);
  const r = ((value >> 16) & 255) / 255;
  const g = ((value >> 8) & 255) / 255;
  const b = (value & 255) / 255;
  return 0.299 * r + 0.587 * g + 0.114 * b > 0.62 ? '#111318' : '#FFFFFF';
}

export function branchColor(branchID: string | null, isMain: boolean): string {
  if (isMain || !branchID) return '#5DADE2';
  const id = Number(branchID);
  const rawHue = ((id * 0.6180339887498949) % 1 + 1) % 1;
  const blueGap = 0.1;
  const compressed = rawHue * (1 - blueGap);
  const hue = compressed < 0.52 ? compressed : compressed + blueGap;
  const saturation = 0.55 + (id % 3) * 0.07;
  const brightness = 0.78 + (Math.floor(id / 3) % 2) * 0.06;
  return hsvToHex(hue * 360, saturation, brightness);
}

export function hsvToHex(h: number, s: number, v: number): string {
  const c = v * s;
  const x = c * (1 - Math.abs(((h / 60) % 2) - 1));
  const m = v - c;
  let r = 0, g = 0, b = 0;
  if (h < 60) [r, g, b] = [c, x, 0];
  else if (h < 120) [r, g, b] = [x, c, 0];
  else if (h < 180) [r, g, b] = [0, c, x];
  else if (h < 240) [r, g, b] = [0, x, c];
  else if (h < 300) [r, g, b] = [x, 0, c];
  else [r, g, b] = [c, 0, x];
  const hex = (value: number) => Math.round((value + m) * 255).toString(16).padStart(2, '0');
  return `#${hex(r)}${hex(g)}${hex(b)}`.toUpperCase();
}

const tagPalette = ['#5DADE2', '#66BB88', '#BF85D5', '#E8A23A', '#E87686', '#4DB6AC', '#9575CD', '#FFB74D'];

export function tagColor(tag: string): string {
  let hash = 1469598103934665603n;
  for (const scalar of tag) {
    hash = ((hash ^ BigInt(scalar.codePointAt(0) ?? 0)) * 1099511628211n) & 0xFFFFFFFFFFFFFFFFn;
  }
  return tagPalette[Number(hash % BigInt(tagPalette.length))];
}
