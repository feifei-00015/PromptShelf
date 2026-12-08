import { api, errorMessage } from './api';
import { t } from './i18n';
import type { PlaceholderAnalysis, PlaceholderStyle } from './types';

// The editor keeps the database string as the only source of truth: a native
// textarea handles IME composition, selection and undo, while an identical,
// pointer-transparent mirror behind it paints placeholder colours. Suffixes
// are collapsed when idle and shown while editing so the caret stays aligned.
//
// During IME composition the textarea's own text becomes visible and the mirror
// is hidden. That keeps Chinese/Japanese/Korean input predictable instead of
// fighting the browser's composition UI.

export interface PlaceholderEditor {
  element: HTMLElement;
  textarea: HTMLTextAreaElement;
  setValue: (value: string, styles: PlaceholderStyle[]) => void;
  getValue: () => string;
  getStyles: () => PlaceholderStyle[];
  focus: () => void;
}

export interface PlaceholderEditorOptions {
  value: string;
  styles: PlaceholderStyle[];
  palette: string[];
  placeholder?: string;
  minHeight?: number;
  label?: string;
  onChange: (value: string, styles: PlaceholderStyle[]) => void;
  onFocus?: () => void;
}

export function createPlaceholderEditor(options: PlaceholderEditorOptions): PlaceholderEditor {
  const textarea = document.createElement('textarea');
  textarea.className = 'pe-input';
  textarea.spellcheck = false;
  textarea.wrap = 'soft';
  textarea.value = options.value;
  textarea.placeholder = options.placeholder ?? '';
  textarea.setAttribute('aria-label', options.label ?? t('正文'));

  const mirror = document.createElement('div');
  mirror.className = 'pe-mirror';
  mirror.setAttribute('aria-hidden', 'true');

  const wrapper = document.createElement('div');
  wrapper.className = 'pe';
  if (options.minHeight) wrapper.style.minHeight = `${options.minHeight}px`;
  wrapper.append(mirror, textarea);

  let styles = options.styles.map((style) => ({ ...style }));
  let palette = [...options.palette];
  let analysis: PlaceholderAnalysis | null = null;
  let analyzedText: string | null = null;
  let requestID = 0;
  let composing = false;
  let caret = 0;

  const render = () => {
    const value = textarea.value;
    const fragment = document.createDocumentFragment();
    if (!analysis || analyzedText !== value) {
      fragment.appendChild(document.createTextNode(value));
    } else {
      let cursor = 0;
      analysis.tokens.forEach((token, index) => {
        const start = token.range.location;
        if (start < cursor) return;
        if (start > cursor) fragment.appendChild(document.createTextNode(value.slice(cursor, start)));
        const color = analysis?.colors[index] ?? palette[0] ?? '#5DADE2';
        const tokenSpan = document.createElement('span');
        tokenSpan.className = `pe-token${token.isBlock ? ' pe-token-block' : ''}`;
        tokenSpan.style.color = color;
        const end = start + token.range.length;
        const suffixStart = token.suffixRange?.location ?? end - 1;
        const inner = value.slice(start + 1, suffixStart);
        tokenSpan.appendChild(document.createTextNode(`【${inner}`));
        const suffix = value.slice(suffixStart, end - 1);
        const suffixSpan = document.createElement('span');
        suffixSpan.className = 'pe-suffix';
        suffixSpan.textContent = suffix;
        const editing = document.activeElement === textarea;
        const caretInside = caret >= start && caret <= end;
        suffixSpan.style.display = editing ? 'inline' : 'none';
        suffixSpan.style.opacity = caretInside ? '0.9' : '0.45';
        tokenSpan.appendChild(suffixSpan);
        tokenSpan.appendChild(document.createTextNode('】'));
        fragment.appendChild(tokenSpan);
        cursor = end;
      });
      if (cursor < value.length) fragment.appendChild(document.createTextNode(value.slice(cursor)));
    }
    mirror.replaceChildren(fragment);
    mirror.scrollTop = textarea.scrollTop;
    mirror.scrollLeft = textarea.scrollLeft;
  };

  const analyze = async (notifyChange: boolean) => {
    const value = textarea.value;
    const current = ++requestID;
    try {
      const result = await api.analyzeText(value, styles, palette);
      if (current !== requestID || value !== textarea.value) return;
      analysis = result;
      analyzedText = value;
      styles = result.tokens.map((token, index) => ({
        location: token.range.location,
        length: token.range.length,
        color: result.colors[index],
      }));
      render();
      if (notifyChange) options.onChange(value, styles);
    } catch (error) {
      // Analysis is display-only; a failed call must not block typing.
      if (current === requestID) console.error(errorMessage(error));
    }
  };

  const updateCaret = () => {
    const next = textarea.selectionStart ?? 0;
    if (next === caret) return;
    caret = next;
    render();
  };

  textarea.addEventListener('input', () => {
    if (composing) {
      render();
      return;
    }
    render();
    void analyze(true);
  });
  textarea.addEventListener('compositionstart', () => {
    composing = true;
    wrapper.classList.add('composing');
  });
  textarea.addEventListener('compositionend', () => {
    composing = false;
    wrapper.classList.remove('composing');
    render();
    void analyze(true);
  });
  textarea.addEventListener('scroll', () => {
    mirror.scrollTop = textarea.scrollTop;
    mirror.scrollLeft = textarea.scrollLeft;
  });
  textarea.addEventListener('keyup', updateCaret);
  textarea.addEventListener('click', updateCaret);
  textarea.addEventListener('select', updateCaret);
  textarea.addEventListener('focus', () => {
    options.onFocus?.();
    updateCaret();
    render();
  });
  textarea.addEventListener('blur', render);

  // First render, then resolve colours through Go.
  render();
  void analyze(false);

  return {
    element: wrapper,
    textarea,
    setValue(value, nextStyles) {
      if (textarea.value === value && sameStyleList(styles, nextStyles)) {
        styles = nextStyles.map((style) => ({ ...style }));
        return;
      }
      textarea.value = value;
      styles = nextStyles.map((style) => ({ ...style }));
      analysis = null;
      analyzedText = null;
      render();
      void analyze(false);
    },
    getValue: () => textarea.value,
    getStyles: () => styles.map((style) => ({ ...style })),
    focus() {
      textarea.focus();
      updateCaret();
    },
  };
}

function sameStyleList(a: PlaceholderStyle[], b: PlaceholderStyle[]): boolean {
  if (a.length !== b.length) return false;
  return a.every((style, index) =>
    style.location === b[index].location && style.length === b[index].length &&
    style.color === b[index].color);
}

// Read-only rendering for past revisions and hover previews. The suffix is
// never shown, but the raw text is left untouched.
export function renderPlaceholderContent(
  text: string, styles: PlaceholderStyle[], palette: string[],
): DocumentFragment {
  const fragment = document.createDocumentFragment();
  const tokens = tokenizeLocally(text);
  let cursor = 0;
  const [tokensResolved] = [tokens];
  for (const token of tokensResolved) {
    if (token.start < cursor) continue;
    if (token.start > cursor) fragment.appendChild(document.createTextNode(text.slice(cursor, token.start)));
    const stored = styles.find((style) =>
      style.location <= token.start && token.start < style.location + style.length)?.color;
    let color = stored ?? palette[0] ?? '#5DADE2';
    if (token.colorIndex !== null && token.colorIndex >= 1 && token.colorIndex <= palette.length) {
      color = palette[token.colorIndex - 1];
    }
    const span = document.createElement('span');
    span.className = 'pe-token';
    span.style.color = color;
    const inner = text.slice(token.start + 1, token.end - 1);
    const suffix = /[（(]\s*c\s*(\d{1,2})?\s*[）)]\s*$/i.exec(inner);
    const visibleInner = suffix ? inner.slice(0, suffix.index) : inner;
    span.textContent = `【${visibleInner}】`;
    fragment.appendChild(span);
    cursor = token.end;
  }
  if (cursor < text.length) fragment.appendChild(document.createTextNode(text.slice(cursor)));
  return fragment;
}

interface LocalToken {
  start: number;
  end: number;
  colorIndex: number | null;
}

// Minimal synchronous tokenizer used only for read-only previews (past
// versions and workbench preview). The authoritative parser is Go; this covers
// the same `【…】` shape so a preview can paint before the async call returns.
function tokenizeLocally(text: string): LocalToken[] {
  const tokens: LocalToken[] = [];
  const regex = /【[^】]+】/g;
  let match: RegExpExecArray | null;
  while ((match = regex.exec(text)) !== null) {
    const start = match.index;
    const end = start + match[0].length;
    const inner = text.slice(start + 1, end - 1);
    const suffix = /[（(]\s*c\s*(\d{1,2})?\s*[）)]\s*$/i.exec(inner);
    let colorIndex: number | null = null;
    if (suffix && suffix[1]) colorIndex = Number(suffix[1]);
    tokens.push({ start, end, colorIndex });
  }
  return tokens;
}
