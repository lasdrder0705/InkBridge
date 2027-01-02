// VS Studio 风格语法高亮代码工作台 + Markdown 三态排版预览 + 实时语法校验 + 行内红删绿增 Diff + 全格式资料预览
// 基于开源 CodeMirror 6 + @lezer/highlight + js-beautify + sucrase + diff + fflate（纯同步 JS，零 Web Worker，100% 兼容严格 CSP）。
// 全部 DOM 纯手动构造，严禁 innerHTML，零 emoji。

import { Compartment, EditorState, RangeSetBuilder, StateEffect, StateField } from '@codemirror/state';
import {
  Decoration,
  EditorView,
  WidgetType,
  drawSelection,
  highlightActiveLine,
  highlightActiveLineGutter,
  keymap,
  lineNumbers
} from '@codemirror/view';
import { defaultKeymap, history, historyKeymap, indentWithTab } from '@codemirror/commands';
import {
  HighlightStyle,
  bracketMatching,
  foldGutter,
  foldKeymap,
  indentOnInput,
  syntaxHighlighting
} from '@codemirror/language';
import { highlightSelectionMatches, searchKeymap } from '@codemirror/search';
import { autocompletion, closeBrackets, closeBracketsKeymap, completionKeymap } from '@codemirror/autocomplete';
import { html } from '@codemirror/lang-html';
import { javascript, javascriptLanguage, jsxLanguage, tsxLanguage, typescriptLanguage } from '@codemirror/lang-javascript';
import { css, cssLanguage } from '@codemirror/lang-css';
import { json, jsonLanguage } from '@codemirror/lang-json';
import { markdown, markdownLanguage } from '@codemirror/lang-markdown';
import { python, pythonLanguage } from '@codemirror/lang-python';
import { xml, xmlLanguage } from '@codemirror/lang-xml';
import { highlightTree, tagHighlighter, tags as t } from '@lezer/highlight';
import beautify from 'js-beautify';
import { transform as sucraseTransform } from 'sucrase';
import { diffLines, diffWordsWithSpace } from 'diff';
import { renderMarkdownInto } from './markdown.js';
import { classifyProjectFile, decodeDataURLBytes, detectFileMime, sourceFiles } from './project.js';
import { decodeCsvTsv, decodeProjectFile } from './file-decoders.js';

const SVG_NS = 'http://www.w3.org/2000/svg';

// 缓存带 JS/CSS parseMixed 嵌套解析能力的完整 HTML 语言解析器，彻底解决 <script>/<style> 纯白无着色问题。
const htmlMixedSupport = html();
const htmlMixedLanguage = htmlMixedSupport.language;

const ICON_PATHS = {
  sidebar: ['M3 5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V5Z', 'M9 3v18'],
  folder: ['M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V7Z'],
  chevronRight: ['M9 6l6 6-6 6'],
  chevronDown: ['M6 9l6 6 6-6'],
  file: ['M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8z', 'M14 2v6h6'],
  plus: ['M12 5v14', 'M5 12h14'],
  upload: ['M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4', 'M17 8l-5-5-5 5', 'M12 3v12'],
  rename: ['M12 20h9', 'M16.5 3.5a2.1 2.1 0 0 1 3 3L7 19l-4 1 1-4Z'],
  trash: ['M3 6h18', 'M8 6V4h8v2', 'M19 6l-1 14H6L5 6', 'M10 11v6', 'M14 11v6'],
  close: ['M18 6 6 18', 'M6 6l12 12'],
  format: ['M4 6h16', 'M4 12h10', 'M4 18h14', 'M18 11l2 2-2 2'],
  preview: ['M2 12s3.5-7 10-7 10 7 10 7-3.5 7-10 7S2 12 2 12Z', 'M12 15a3 3 0 1 0 0-6 3 3 0 0 0 0 6Z'],
  split: ['M3 5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V5Z', 'M12 3v18'],
  code: ['M8 9l-4 3 4 3', 'M16 9l4 3-4 3', 'M13.5 5l-3 14'],
  spark: ['M12 3l2.2 5.8L20 11l-5.8 2.2L12 19l-2.2-5.8L4 11l5.8-2.2L12 3Z'],
  quote: ['M3 21c3 0 7-1 7-8V5c0-1.25-.75-2-2-2H4c-1.25 0-2 .75-2 2v6c0 1.25.75 2 2 2h4', 'M14 21c3 0 7-1 7-8V5c0-1.25-.75-2-2-2h-4c-1.25 0-2 .75-2 2v6c0 1.25.75 2 2 2h4'],
  up: ['M18 15l-6-6-6 6'],
  down: ['M6 9l6 6 6-6'],
  check: ['M20 6 9 17l-5-5'],
  alert: ['M10.3 3.9 1.8 18.2A2 2 0 0 0 3.5 21h17a2 2 0 0 0 1.7-2.8L13.7 3.9a2 2 0 0 0-3.4 0Z', 'M12 9v4', 'M12 17h.01']
};

function createSvgIcon(doc, name, cls = 'cw-icon') {
  const paths = ICON_PATHS[name] || ICON_PATHS.file;
  if (typeof doc.createElementNS !== 'function') {
    const s = doc.createElement('span');
    s.className = cls;
    s.setAttribute('aria-hidden', 'true');
    return s;
  }
  const svg = doc.createElementNS(SVG_NS, 'svg');
  svg.setAttribute('viewBox', '0 0 24 24');
  svg.setAttribute('class', cls);
  svg.setAttribute('aria-hidden', 'true');
  svg.setAttribute('fill', 'none');
  svg.setAttribute('stroke', 'currentColor');
  svg.setAttribute('stroke-width', '1.7');
  svg.setAttribute('stroke-linecap', 'round');
  svg.setAttribute('stroke-linejoin', 'round');
  for (const d of paths) {
    const p = doc.createElementNS(SVG_NS, 'path');
    p.setAttribute('d', d);
    svg.append(p);
  }
  return svg;
}

/** 根据文件路径或语言标识归一化语言类型。 */
export function detectLanguage(pathOrLang = '') {
  const raw = String(pathOrLang || '').trim().toLowerCase();
  if (!raw) return 'html';
  const ext = raw.includes('.') ? raw.split('.').pop() : raw;
  switch (ext) {
    case 'html': case 'htm': case 'vue': case 'svelte': return 'html';
    case 'svg': case 'xml': case 'xhtml': case 'mathml': return 'xml';
    case 'css': case 'scss': case 'less': return 'css';
    case 'js': case 'mjs': case 'cjs': case 'javascript': return 'javascript';
    case 'jsx': return 'jsx';
    case 'ts': case 'mts': case 'cts': case 'typescript': return 'typescript';
    case 'tsx': return 'tsx';
    case 'json': case 'jsonc': case 'json5': return 'json';
    case 'md': case 'markdown': case 'mdx': return 'markdown';
    case 'py': case 'python': return 'python';
    case 'csv': case 'tsv': return 'csv';
    default: return 'text';
  }
}

export function isMarkdownPath(pathOrLang = '') {
  return detectLanguage(pathOrLang) === 'markdown';
}

function fileBadgeInfo(path = '', mime = '') {
  const ext = String(path || '').includes('.') ? String(path).split('.').pop().toLowerCase() : '';
  const cat = classifyProjectFile(path, mime);
  if (ext === 'xlsx' || ext === 'xls') return { text: 'XLS', cls: 'b-xls' };
  if (ext === 'csv' || ext === 'tsv') return { text: ext.toUpperCase(), cls: 'b-xls' };
  if (ext === 'docx') return { text: 'DOC', cls: 'b-doc' };
  if (ext === 'pptx') return { text: 'PPT', cls: 'b-ppt' };
  if (cat === 'pdf') return { text: 'PDF', cls: 'b-pdf' };
  if (cat === 'audio') return { text: 'AUD', cls: 'b-aud' };
  if (cat === 'video') return { text: 'VID', cls: 'b-vid' };
  if (cat === 'image') return { text: 'IMG', cls: 'b-img' };
  const lang = detectLanguage(path);
  const map = {
    html: { text: 'HTM', cls: 'b-html' },
    xml: { text: 'XML', cls: 'b-xml' },
    css: { text: 'CSS', cls: 'b-css' },
    javascript: { text: 'JS', cls: 'b-js' },
    jsx: { text: 'JSX', cls: 'b-js' },
    typescript: { text: 'TS', cls: 'b-ts' },
    tsx: { text: 'TSX', cls: 'b-ts' },
    json: { text: 'JSON', cls: 'b-json' },
    markdown: { text: 'MD', cls: 'b-md' },
    python: { text: 'PY', cls: 'b-py' },
    csv: { text: 'CSV', cls: 'b-xls' },
    text: { text: 'TXT', cls: 'b-txt' }
  };
  return map[lang] || map.text;
}

function languageParserFor(lang) {
  switch (lang) {
    case 'html': return htmlMixedLanguage;
    case 'xml': return xmlLanguage;
    case 'css': return cssLanguage;
    case 'javascript': return javascriptLanguage;
    case 'jsx': return jsxLanguage;
    case 'typescript': return typescriptLanguage;
    case 'tsx': return tsxLanguage;
    case 'json': return jsonLanguage;
    case 'markdown': return markdownLanguage;
    case 'python': return pythonLanguage;
    default: return null;
  }
}

function cmLanguageExtensionFor(lang) {
  switch (lang) {
    case 'html': return htmlMixedSupport;
    case 'xml': return xml();
    case 'css': return css();
    case 'javascript': return javascript();
    case 'jsx': return javascript({ jsx: true });
    case 'typescript': return javascript({ typescript: true });
    case 'tsx': return javascript({ jsx: true, typescript: true });
    case 'json': return json();
    case 'markdown': return markdown({ base: markdownLanguage });
    case 'python': return python();
    default: return [];
  }
}

/** 对不含 HTML 标签外壳的孤立代码片段（如从 HTML <script>/<style> 截出的单行或片段）推断 JS/CSS 语言。 */
function inferStandaloneSnippetLang(code) {
  const s = String(code || '').trim();
  if (!s || /<[a-zA-Z!/]/.test(s)) return null;
  if (/^(?:\/\/|\/\*|\*\/)/.test(s)) return 'javascript';
  if (/\b(?:function|const|let|var|return|if|else|for|while|switch|case|break|continue|class|import|export|async|await|try|catch|finally|new|typeof|instanceof|throw|yield)\b/.test(s)) {
    return 'javascript';
  }
  if (/=>|\.\w+\s*\(|^\s*\}\s*(?:else|catch|finally)?|^\s*[\w$]+\s*\([^)]*\)\s*\{/.test(s)) {
    return 'javascript';
  }
  if (/^(?:--[\w-]+|[a-z-]+)\s*:\s*[^;{}]+;?\s*$/i.test(s) || /^[.#@:a-zA-Z][\w\s.,#:>+~[\]="*-]*\{\s*/.test(s)) {
    return 'css';
  }
  return null;
}

// VS Studio 语义色类映射（同时供 CodeMirror 与 highlightCodeToDOM / highlightCodeSliceToDOM 使用）
const vsTagHighlighter = tagHighlighter([
  { tag: [t.controlKeyword, t.moduleKeyword], class: 'vs-ctrl' },
  { tag: [t.keyword, t.operatorKeyword, t.definitionKeyword, t.modifier], class: 'vs-kw' },
  { tag: [t.comment, t.lineComment, t.blockComment, t.docComment], class: 'vs-com' },
  { tag: [t.string, t.special(t.string), t.attributeValue], class: 'vs-str' },
  { tag: [t.regexp, t.escape], class: 'vs-regexp' },
  { tag: [t.number, t.integer, t.float], class: 'vs-num' },
  { tag: [t.bool, t.null, t.atom, t.self], class: 'vs-bool' },
  { tag: [t.function(t.variableName), t.function(t.propertyName), t.definition(t.function(t.variableName))], class: 'vs-fn' },
  { tag: [t.typeName, t.className, t.namespace, t.standard(t.typeName)], class: 'vs-type' },
  { tag: [t.tagName], class: 'vs-tag' },
  { tag: [t.attributeName], class: 'vs-attr' },
  { tag: [t.propertyName, t.labelName], class: 'vs-prop' },
  { tag: [t.variableName, t.definition(t.variableName)], class: 'vs-var' },
  { tag: [t.operator, t.compareOperator, t.logicOperator, t.arithmeticOperator], class: 'vs-op' },
  { tag: [t.punctuation, t.bracket, t.angleBracket, t.squareBracket, t.brace, t.paren, t.separator], class: 'vs-punc' },
  { tag: [t.heading, t.heading1, t.heading2, t.heading3], class: 'vs-heading' },
  { tag: [t.link, t.url], class: 'vs-link' },
  { tag: [t.meta, t.processingInstruction, t.annotation], class: 'vs-meta' },
  { tag: [t.invalid], class: 'vs-invalid' }
]);

// VS Studio Light+ HighlightStyle
const vsLightHighlight = HighlightStyle.define([
  { tag: [t.controlKeyword, t.moduleKeyword], color: '#af00db' },
  { tag: [t.keyword, t.operatorKeyword, t.definitionKeyword, t.modifier], color: '#0000ff' },
  { tag: [t.comment, t.lineComment, t.blockComment, t.docComment], color: '#008000', fontStyle: 'italic' },
  { tag: [t.string, t.special(t.string), t.attributeValue], color: '#a31515' },
  { tag: [t.regexp, t.escape], color: '#811f3f' },
  { tag: [t.number, t.integer, t.float], color: '#098658' },
  { tag: [t.bool, t.null, t.atom, t.self], color: '#0000ff' },
  { tag: [t.function(t.variableName), t.function(t.propertyName)], color: '#795e26' },
  { tag: [t.typeName, t.className, t.namespace], color: '#267f99' },
  { tag: [t.tagName], color: '#800000' },
  { tag: [t.attributeName], color: '#e50000' },
  { tag: [t.propertyName, t.labelName], color: '#001080' },
  { tag: [t.variableName], color: '#001080' },
  { tag: [t.operator, t.punctuation, t.bracket, t.angleBracket], color: '#383a42' },
  { tag: [t.heading], color: '#800000', fontWeight: '600' },
  { tag: [t.link, t.url], color: '#0451a5', textDecoration: 'underline' },
  { tag: [t.meta, t.processingInstruction], color: '#6b6e78' },
  { tag: [t.invalid], color: '#cd3131', textDecoration: 'underline wavy' }
]);

// VS Studio Dark+ HighlightStyle
const vsDarkHighlight = HighlightStyle.define([
  { tag: [t.controlKeyword, t.moduleKeyword], color: '#c586c0' },
  { tag: [t.keyword, t.operatorKeyword, t.definitionKeyword, t.modifier], color: '#569cd6' },
  { tag: [t.comment, t.lineComment, t.blockComment, t.docComment], color: '#6a9955', fontStyle: 'italic' },
  { tag: [t.string, t.special(t.string), t.attributeValue], color: '#ce9178' },
  { tag: [t.regexp, t.escape], color: '#d16969' },
  { tag: [t.number, t.integer, t.float], color: '#b5cea8' },
  { tag: [t.bool, t.null, t.atom, t.self], color: '#569cd6' },
  { tag: [t.function(t.variableName), t.function(t.propertyName)], color: '#dcdcaa' },
  { tag: [t.typeName, t.className, t.namespace], color: '#4ec9b0' },
  { tag: [t.tagName], color: '#569cd6' },
  { tag: [t.attributeName], color: '#9cdcfe' },
  { tag: [t.propertyName, t.labelName], color: '#9cdcfe' },
  { tag: [t.variableName], color: '#9cdcfe' },
  { tag: [t.operator, t.punctuation, t.bracket, t.angleBracket], color: '#d4d4d4' },
  { tag: [t.heading], color: '#569cd6', fontWeight: '600' },
  { tag: [t.link, t.url], color: '#4fc1ff', textDecoration: 'underline' },
  { tag: [t.meta, t.processingInstruction], color: '#808080' },
  { tag: [t.invalid], color: '#f44747', textDecoration: 'underline wavy' }
]);

const vsLightEditorTheme = EditorView.theme({
  '&': {
    backgroundColor: '#ffffff',
    color: '#1f2328',
    height: '100%',
    fontSize: '13px',
    fontFamily: "var(--mono, ui-monospace, 'SF Mono', Menlo, monospace)"
  },
  '.cm-scroller': { overflow: 'auto', lineHeight: '1.65', fontFamily: 'inherit' },
  '.cm-content': { padding: '10px 0 44px', caretColor: '#0f67d4' },
  '.cm-line': { padding: '0 14px 0 10px' },
  '.cm-gutters': {
    backgroundColor: '#fafafb',
    color: '#8b909a',
    borderRight: '1px solid #eceef2',
    userSelect: 'none'
  },
  '.cm-lineNumbers .cm-gutterElement': { padding: '0 8px 0 12px', minWidth: '36px' },
  '.cm-activeLine': { backgroundColor: 'rgba(15, 103, 212, 0.055)' },
  '.cm-activeLineGutter': { backgroundColor: 'rgba(15, 103, 212, 0.08)', color: '#1b1c20', fontWeight: '600' },
  '&.cm-focused .cm-selectionBackground, .cm-selectionBackground': { backgroundColor: '#cfe5ff' },
  '.cm-selectionMatch': { backgroundColor: 'rgba(15, 103, 212, 0.14)', borderRadius: '2px' },
  '.cm-matchingBracket': { backgroundColor: 'rgba(15, 103, 212, 0.16)', outline: '1px solid rgba(15, 103, 212, 0.35)' },
  '.cm-foldPlaceholder': {
    backgroundColor: '#eef2f9',
    border: '1px solid #d4deef',
    color: '#4b67b4',
    borderRadius: '4px',
    padding: '0 5px'
  },
  '.cw-line-focus': { backgroundColor: 'rgba(245, 166, 35, 0.18) !important' }
}, { dark: false });

const vsDarkEditorTheme = EditorView.theme({
  '&': {
    backgroundColor: '#1e1e1e',
    color: '#d4d4d4',
    height: '100%',
    fontSize: '13px',
    fontFamily: "var(--mono, ui-monospace, 'SF Mono', Menlo, monospace)"
  },
  '.cm-scroller': { overflow: 'auto', lineHeight: '1.65', fontFamily: 'inherit' },
  '.cm-content': { padding: '10px 0 44px', caretColor: '#69a7ff' },
  '.cm-line': { padding: '0 14px 0 10px' },
  '.cm-gutters': {
    backgroundColor: '#1e1e1e',
    color: '#6e7681',
    borderRight: '1px solid #2d3138',
    userSelect: 'none'
  },
  '.cm-lineNumbers .cm-gutterElement': { padding: '0 8px 0 12px', minWidth: '36px' },
  '.cm-activeLine': { backgroundColor: 'rgba(255, 255, 255, 0.045)' },
  '.cm-activeLineGutter': { backgroundColor: 'rgba(255, 255, 255, 0.06)', color: '#d4d4d4', fontWeight: '600' },
  '&.cm-focused .cm-selectionBackground, .cm-selectionBackground': { backgroundColor: '#264f78' },
  '.cm-selectionMatch': { backgroundColor: 'rgba(86, 156, 214, 0.24)', borderRadius: '2px' },
  '.cm-matchingBracket': { backgroundColor: 'rgba(86, 156, 214, 0.26)', outline: '1px solid rgba(156, 220, 254, 0.45)' },
  '.cm-foldPlaceholder': {
    backgroundColor: '#2b3240',
    border: '1px solid #3f4a5e',
    color: '#9cdcfe',
    borderRadius: '4px',
    padding: '0 5px'
  },
  '.cw-line-focus': { backgroundColor: 'rgba(235, 178, 52, 0.22) !important' }
}, { dark: true });

// ─── 行定位高亮 ───
const setHighlightLinesEffect = StateEffect.define();
const lineHighlightField = StateField.define({
  create() { return Decoration.none; },
  update(decos, tr) {
    for (const e of tr.effects) {
      if (e.is(setHighlightLinesEffect)) {
        const range = e.value;
        if (!range) return Decoration.none;
        const builder = new RangeSetBuilder();
        const total = tr.state.doc.lines;
        const fromLine = Math.max(1, Math.min(range.lineStart || 1, total));
        const toLine = Math.max(fromLine, Math.min(range.lineEnd || fromLine, total));
        const deco = Decoration.line({ class: 'cw-line-focus' });
        for (let ln = fromLine; ln <= toLine; ln++) {
          const line = tr.state.doc.line(ln);
          builder.add(line.from, line.from, deco);
        }
        return builder.finish();
      }
    }
    return tr.docChanged ? decos.map(tr.changes) : decos;
  },
  provide: f => EditorView.decorations.from(f)
});

// ─── 实时语法错误行内波浪红线标记 ───
const setSyntaxErrorsEffect = StateEffect.define();
const syntaxErrorField = StateField.define({
  create() { return Decoration.none; },
  update(decos, tr) {
    for (const e of tr.effects) {
      if (e.is(setSyntaxErrorsEffect)) {
        const errors = Array.isArray(e.value) ? e.value : [];
        if (!errors.length) return Decoration.none;
        const doc = tr.state.doc;
        const items = [];
        const markedLines = new Set();
        for (const err of errors) {
          const ln = Math.max(1, Math.min(err.line || 1, doc.lines));
          const lineObj = doc.line(ln);
          if (!markedLines.has(ln)) {
            markedLines.add(ln);
            items.push({ from: lineObj.from, to: lineObj.from, deco: Decoration.line({ class: 'cw-syntax-error-line' }) });
          }
          const start = Number.isInteger(err.from)
            ? Math.max(lineObj.from, Math.min(err.from, lineObj.to))
            : Math.min(lineObj.from + Math.max(0, (err.column || 1) - 1), lineObj.to);
          const end = Number.isInteger(err.to) && err.to > start
            ? Math.min(err.to, lineObj.to)
            : Math.min(Math.max(start + 1, lineObj.to), lineObj.to);
          if (end > start) {
            items.push({
              from: start,
              to: end,
              deco: Decoration.mark({ class: 'cw-syntax-error', attributes: { title: err.message || '语法错误' } })
            });
          }
        }
        items.sort((a, b) => a.from - b.from || (a.to - a.from) - (b.to - b.from));
        const builder = new RangeSetBuilder();
        for (const it of items) builder.add(it.from, it.to, it.deco);
        return builder.finish();
      }
    }
    return tr.docChanged ? decos.map(tr.changes) : decos;
  },
  provide: f => EditorView.decorations.from(f)
});

// ─── 行旁与行内红删绿增 Diff 装饰器 ───
class DeletedCodeWidget extends WidgetType {
  constructor(text) {
    super();
    this.text = String(text || '');
  }
  eq(other) {
    return other instanceof DeletedCodeWidget && other.text === this.text;
  }
  toDOM(view) {
    const doc = view.dom.ownerDocument || document;
    const wrap = doc.createElement('div');
    wrap.className = 'cw-diff-del-block';
    wrap.setAttribute('aria-label', 'AI 删除的原代码');
    const lines = this.text.replace(/\n$/, '').split('\n');
    for (const ln of lines) {
      const row = doc.createElement('div');
      row.className = 'cw-diff-del-line';
      const sign = doc.createElement('span');
      sign.className = 'cw-diff-del-sign';
      sign.textContent = '−';
      const code = doc.createElement('span');
      code.className = 'cw-diff-del-text';
      code.textContent = ln || ' ';
      row.append(sign, code);
      wrap.append(row);
    }
    return wrap;
  }
  ignoreEvent() { return true; }
}

const setDiffDecorationsEffect = StateEffect.define();
const diffField = StateField.define({
  create() { return Decoration.none; },
  update(decos, tr) {
    for (const e of tr.effects) {
      if (e.is(setDiffDecorationsEffect)) {
        const diffData = e.value;
        if (!diffData) return Decoration.none;
        const doc = tr.state.doc;
        const entries = [];

        for (const blk of diffData.deletedBlocks || []) {
          const anchorLine = Math.max(1, Math.min(blk.anchorLine || 1, doc.lines));
          const lineObj = doc.line(anchorLine);
          const pos = blk.afterEnd ? lineObj.to : lineObj.from;
          const side = blk.afterEnd ? 1 : -1;
          entries.push({
            from: pos,
            to: pos,
            priority: 0,
            deco: Decoration.widget({ widget: new DeletedCodeWidget(blk.text), block: true, side })
          });
        }

        for (const ln of diffData.addedLines || []) {
          if (ln < 1 || ln > doc.lines) continue;
          const lineObj = doc.line(ln);
          entries.push({
            from: lineObj.from,
            to: lineObj.from,
            priority: 1,
            deco: Decoration.line({ class: 'cw-diff-line-add' })
          });
        }

        for (const wa of diffData.wordAdds || []) {
          if (wa.line < 1 || wa.line > doc.lines) continue;
          const lineObj = doc.line(wa.line);
          const from = Math.min(lineObj.to, lineObj.from + Math.max(0, wa.fromCol));
          const to = Math.min(lineObj.to, lineObj.from + Math.max(0, wa.toCol));
          if (to > from) {
            entries.push({
              from,
              to,
              priority: 2,
              deco: Decoration.mark({ class: 'cw-diff-word-add' })
            });
          }
        }

        entries.sort((a, b) => a.from - b.from || a.priority - b.priority || a.to - b.to);
        const builder = new RangeSetBuilder();
        for (const it of entries) builder.add(it.from, it.to, it.deco);
        return builder.finish();
      }
    }
    return tr.docChanged ? decos.map(tr.changes) : decos;
  },
  provide: f => EditorView.decorations.from(f)
});

/**
 * 纯函数计算红删绿增 Diff 块（供 CodeMirror 装饰器与单测共享）。
 */
export function computeCodeDiffHunks(before = '', after = '') {
  const oldStr = String(before ?? '').replace(/\r\n?/g, '\n');
  const newStr = String(after ?? '').replace(/\r\n?/g, '\n');
  if (oldStr === newStr) {
    return { added: 0, removed: 0, addedLines: [], deletedBlocks: [], wordAdds: [], hunks: [] };
  }
  const parts = diffLines(oldStr, newStr);
  const afterTotalLines = newStr ? newStr.split('\n').length : 1;
  const addedLines = [];
  const deletedBlocks = [];
  const wordAdds = [];
  const hunks = [];

  let newLine = 1;
  let totalAdded = 0;
  let totalRemoved = 0;

  for (let i = 0; i < parts.length; i++) {
    const part = parts[i];
    const lineCount = part.count || part.value.replace(/\n$/, '').split('\n').length;

    if (!part.added && !part.removed) {
      newLine += lineCount;
      continue;
    }

    if (part.removed && parts[i + 1]?.added) {
      const next = parts[i + 1];
      const addedCount = next.count || next.value.replace(/\n$/, '').split('\n').length;
      const startLine = Math.min(newLine, afterTotalLines);
      deletedBlocks.push({
        anchorLine: startLine,
        afterEnd: newLine > afterTotalLines,
        text: part.value,
        lineCount
      });
      for (let k = 0; k < addedCount; k++) {
        addedLines.push(newLine + k);
      }
      // 词级对比，标出精确绿增片段
      const oldChunkLines = part.value.replace(/\n$/, '').split('\n');
      const newChunkLines = next.value.replace(/\n$/, '').split('\n');
      const pairCount = Math.min(oldChunkLines.length, newChunkLines.length, 40);
      for (let p = 0; p < pairCount; p++) {
        let col = 0;
        for (const w of diffWordsWithSpace(oldChunkLines[p], newChunkLines[p])) {
          if (w.removed) continue;
          if (w.added && w.value.trim()) {
            wordAdds.push({ line: newLine + p, fromCol: col, toCol: col + w.value.length });
          }
          col += w.value.length;
        }
      }
      hunks.push({
        index: hunks.length,
        lineStart: startLine,
        lineEnd: Math.min(afterTotalLines, startLine + Math.max(0, addedCount - 1)),
        addedCount,
        removedCount: lineCount
      });
      totalRemoved += lineCount;
      totalAdded += addedCount;
      newLine += addedCount;
      i++;
      continue;
    }

    if (part.removed) {
      const anchor = Math.min(newLine, afterTotalLines);
      deletedBlocks.push({
        anchorLine: anchor,
        afterEnd: newLine > afterTotalLines,
        text: part.value,
        lineCount
      });
      hunks.push({
        index: hunks.length,
        lineStart: anchor,
        lineEnd: anchor,
        addedCount: 0,
        removedCount: lineCount
      });
      totalRemoved += lineCount;
      continue;
    }

    if (part.added) {
      const startLine = Math.min(newLine, afterTotalLines);
      for (let k = 0; k < lineCount; k++) addedLines.push(newLine + k);
      hunks.push({
        index: hunks.length,
        lineStart: startLine,
        lineEnd: Math.min(afterTotalLines, startLine + Math.max(0, lineCount - 1)),
        addedCount: lineCount,
        removedCount: 0
      });
      totalAdded += lineCount;
      newLine += lineCount;
    }
  }

  return { added: totalAdded, removed: totalRemoved, addedLines, deletedBlocks, wordAdds, hunks };
}

function buildLineStarts(text) {
  const starts = [0];
  for (let i = 0; i < text.length; i++) {
    if (text.charCodeAt(i) === 10) starts.push(i + 1);
  }
  return starts;
}

function offsetToLineCol(starts, offset) {
  let lo = 0;
  let hi = starts.length - 1;
  while (lo <= hi) {
    const mid = (lo + hi) >> 1;
    if (starts[mid] <= offset) lo = mid + 1;
    else hi = mid - 1;
  }
  const idx = Math.max(0, hi);
  return { line: idx + 1, column: offset - starts[idx] + 1 };
}

function resolveHighlightLanguage(source, pathOrLang) {
  let lang = detectLanguage(pathOrLang);
  if (lang === 'html') {
    const inferred = inferStandaloneSnippetLang(source);
    if (inferred) lang = inferred;
  }
  return { lang, parser: languageParserFor(lang) };
}

function renderTreeRangeToFragment(doc, source, tree, sliceFrom, sliceTo) {
  const frag = doc.createDocumentFragment();
  let cursor = sliceFrom;
  highlightTree(tree, vsTagHighlighter, (from, to, classes) => {
    const a = Math.max(from, sliceFrom);
    const b = Math.min(to, sliceTo);
    if (a > cursor) {
      frag.append(doc.createTextNode(source.slice(cursor, a)));
    }
    if (b > a) {
      const span = doc.createElement('span');
      span.className = classes;
      span.textContent = source.slice(a, b);
      frag.append(span);
    }
    if (b > cursor) cursor = b;
  }, sliceFrom, sliceTo);
  if (cursor < sliceTo) {
    frag.append(doc.createTextNode(source.slice(cursor, sliceTo)));
  }
  return frag;
}

/**
 * 基于 @lezer/highlight 与完整混合语法解析器的纯 DOM VS Studio 语法着色器。
 * 严格零 innerHTML，支持 HTML 内嵌 <script>/<style> 完整嵌套高亮及孤立 JS/CSS 片段回退。
 */
export function highlightCodeToDOM(doc, code, lang = '') {
  const source = String(code ?? '');
  const frag = doc.createDocumentFragment();
  if (!source) return frag;
  const { parser } = resolveHighlightLanguage(source, lang);
  if (!parser?.parser) {
    frag.append(doc.createTextNode(source));
    return frag;
  }
  try {
    const tree = parser.parser.parse(source);
    return renderTreeRangeToFragment(doc, source, tree, 0, source.length);
  } catch {
    frag.append(doc.createTextNode(source));
    return frag;
  }
}

/**
 * 先对完整 `fullSource` 做混合语法树解析，再精确截取 `[startLine, endLine]`（1-based 闭区间）输出着色 DOM 片段。
 * 彻底解决 HTML 内嵌 <script>/<style> 在文件速览按区间查看时上下文丢失、纯白无颜色的问题。
 */
export function highlightCodeSliceToDOM(doc, fullSource, pathOrLang = '', startLine = 1, endLine = Infinity) {
  const source = String(fullSource ?? '').replace(/\r\n?/g, '\n');
  const frag = doc.createDocumentFragment();
  if (!source) return frag;

  const starts = buildLineStarts(source);
  const totalLines = starts.length;
  const sLine = Math.max(1, Math.min(Number.isFinite(startLine) ? Math.floor(startLine) : 1, totalLines));
  const eLine = Math.max(sLine, Math.min(Number.isFinite(endLine) ? Math.floor(endLine) : totalLines, totalLines));

  const sliceFrom = starts[sLine - 1];
  const sliceTo = eLine < totalLines ? starts[eLine] - 1 : source.length;
  if (sliceTo <= sliceFrom) return frag;

  const { parser } = resolveHighlightLanguage(source, pathOrLang);
  if (!parser?.parser) {
    frag.append(doc.createTextNode(source.slice(sliceFrom, sliceTo)));
    return frag;
  }
  try {
    const tree = parser.parser.parse(source);
    return renderTreeRangeToFragment(doc, source, tree, sliceFrom, sliceTo);
  } catch {
    frag.append(doc.createTextNode(source.slice(sliceFrom, sliceTo)));
    return frag;
  }
}

/**
 * 对完整 `fullSource` 解析一次混合语法树，按行返回 `[startLine, endLine]` 每行的纯 DOM 着色片段。
 * 供文件速览弹窗逐行带行号展示（如 index.html 605–634 行），零重复解析、100% 保留 <script>/<style> 上下文。
 */
export function highlightCodeLinesToDOM(doc, fullSource, pathOrLang = '', startLine = 1, endLine = Infinity) {
  const source = String(fullSource ?? '').replace(/\r\n?/g, '\n');
  if (!source) return [];
  const starts = buildLineStarts(source);
  const totalLines = starts.length;
  const sLine = Math.max(1, Math.min(Number.isFinite(startLine) ? Math.floor(startLine) : 1, totalLines));
  const eLine = Math.max(sLine, Math.min(Number.isFinite(endLine) ? Math.floor(endLine) : totalLines, totalLines));

  const { parser } = resolveHighlightLanguage(source, pathOrLang);
  let tree = null;
  if (parser?.parser) {
    try { tree = parser.parser.parse(source); } catch { tree = null; }
  }

  const out = [];
  for (let ln = sLine; ln <= eLine; ln++) {
    const from = starts[ln - 1];
    const to = ln < totalLines ? starts[ln] - 1 : source.length;
    let fragment;
    if (to <= from) {
      fragment = doc.createDocumentFragment();
      fragment.append(doc.createTextNode(' '));
    } else if (tree) {
      try {
        fragment = renderTreeRangeToFragment(doc, source, tree, from, to);
      } catch {
        fragment = doc.createDocumentFragment();
        fragment.append(doc.createTextNode(source.slice(from, to)));
      }
    } else {
      fragment = doc.createDocumentFragment();
      fragment.append(doc.createTextNode(source.slice(from, to)));
    }
    out.push({ lineNumber: ln, fragment });
  }
  return out;
}

function validateCssBraces(cssText, baseOffset, starts, errors) {
  const stack = [];
  let inSingle = false;
  let inDouble = false;
  let inComment = false;
  let commentStart = -1;

  for (let i = 0; i < cssText.length; i++) {
    const ch = cssText[i];
    const next = cssText[i + 1];
    if (inComment) {
      if (ch === '*' && next === '/') { inComment = false; i++; }
      continue;
    }
    if (inSingle) {
      if (ch === '\\') { i++; continue; }
      if (ch === "'") inSingle = false;
      continue;
    }
    if (inDouble) {
      if (ch === '\\') { i++; continue; }
      if (ch === '"') inDouble = false;
      continue;
    }
    if (ch === '/' && next === '*') {
      inComment = true;
      commentStart = i;
      i++;
      continue;
    }
    if (ch === "'") { inSingle = true; continue; }
    if (ch === '"') { inDouble = true; continue; }
    if (ch === '{') {
      stack.push(i);
    } else if (ch === '}') {
      if (!stack.length) {
        const pos = offsetToLineCol(starts, baseOffset + i);
        errors.push({ line: pos.line, column: pos.column, from: baseOffset + i, to: baseOffset + i + 1, message: 'CSS 多余的右花括号 "}"', source: 'css' });
      } else {
        stack.pop();
      }
    }
  }
  if (inComment) {
    const pos = offsetToLineCol(starts, baseOffset + commentStart);
    errors.push({ line: pos.line, column: pos.column, from: baseOffset + commentStart, to: baseOffset + commentStart + 2, message: 'CSS 注释未闭合 "/*"', source: 'css' });
  }
  if (stack.length) {
    const last = stack[stack.length - 1];
    const pos = offsetToLineCol(starts, baseOffset + last);
    errors.push({ line: pos.line, column: pos.column, from: baseOffset + last, to: baseOffset + last + 1, message: 'CSS 花括号 "{" 未闭合', source: 'css' });
  }
}

function validateJsWithSucrase(code, lang, baseOffset, starts, errors) {
  if (!code.trim()) return;
  const transforms = [];
  if (lang === 'typescript' || lang === 'tsx') transforms.push('typescript');
  if (lang === 'jsx' || lang === 'tsx') transforms.push('jsx');
  try {
    sucraseTransform(code, { transforms, disableESTransforms: true });
  } catch (err) {
    const loc = err?.loc;
    let absOffset = baseOffset;
    if (loc && Number.isFinite(loc.line)) {
      const subStarts = buildLineStarts(code);
      const subIdx = Math.max(0, Math.min(loc.line - 1, subStarts.length - 1));
      absOffset = baseOffset + subStarts[subIdx] + Math.max(0, (loc.column || 0));
    }
    const pos = offsetToLineCol(starts, absOffset);
    const cleanMsg = String(err?.message || 'JavaScript 语法错误').replace(/^Error parsing file:\s*/i, '').slice(0, 140);
    errors.push({
      line: pos.line,
      column: pos.column,
      from: absOffset,
      to: absOffset + 1,
      message: cleanMsg,
      source: 'sucrase'
    });
  }
}

function collectLezerErrors(code, parser, starts, errors, maxErrors = 12) {
  if (!parser?.parser) return;
  try {
    const tree = parser.parser.parse(code);
    const cursor = tree.cursor();
    const seenLines = new Set(errors.map(e => e.line));
    do {
      if (cursor.type.isError) {
        const from = cursor.from;
        const to = Math.max(cursor.to, from + 1);
        const pos = offsetToLineCol(starts, from);
        if (!seenLines.has(pos.line)) {
          seenLines.add(pos.line);
          errors.push({
            line: pos.line,
            column: pos.column,
            from,
            to,
            message: `第 ${pos.line} 行存在语法或格式错误`,
            source: 'lezer'
          });
          if (errors.length >= maxErrors) break;
        }
      }
    } while (cursor.next());
  } catch {}
}

/**
 * 实时源码语法格式校验器（纯同步）：
 * - JSON: JSON.parse 精确定位；
 * - JS/TS/JSX/TSX: sucrase 精确解析；
 * - HTML: 内嵌 <script> 用 sucrase / JSON.parse 校验 + 内嵌 <style> 花括号校验 + Lezer 错误节点检查；
 * - CSS: 花括号/注释平衡 + Lezer；
 * - XML/SVG/Python: Lezer 语法错误节点检查。
 */
export function validateSourceSyntax(code, pathOrLang = '') {
  const source = String(code ?? '').replace(/\r\n?/g, '\n');
  const lang = detectLanguage(pathOrLang);
  if (!source.trim() || lang === 'markdown' || lang === 'text' || lang === 'csv') {
    return { ok: true, language: lang, errors: [] };
  }
  const starts = buildLineStarts(source);
  const errors = [];

  if (lang === 'json') {
    try {
      JSON.parse(source);
    } catch (err) {
      const msg = String(err?.message || 'JSON 格式错误');
      const posMatch = /position\s+(\d+)/i.exec(msg);
      const lineMatch = /line\s+(\d+)(?:\s+column\s+(\d+))?/i.exec(msg);
      let line = 1;
      let column = 1;
      let from = 0;
      if (posMatch) {
        from = Math.min(source.length, parseInt(posMatch[1], 10));
        ({ line, column } = offsetToLineCol(starts, from));
      } else if (lineMatch) {
        line = Math.max(1, parseInt(lineMatch[1], 10));
        column = lineMatch[2] ? Math.max(1, parseInt(lineMatch[2], 10)) : 1;
        from = (starts[Math.min(line - 1, starts.length - 1)] || 0) + column - 1;
      } else {
        collectLezerErrors(source, jsonLanguage, starts, errors, 4);
      }
      if (!errors.length) {
        errors.push({ line, column, from, to: from + 1, message: msg.slice(0, 140), source: 'json' });
      }
    }
    return { ok: errors.length === 0, language: lang, errors };
  }

  if (lang === 'javascript' || lang === 'jsx' || lang === 'typescript' || lang === 'tsx') {
    validateJsWithSucrase(source, lang, 0, starts, errors);
    return { ok: errors.length === 0, language: lang, errors };
  }

  if (lang === 'css') {
    validateCssBraces(source, 0, starts, errors);
    if (!errors.length) collectLezerErrors(source, cssLanguage, starts, errors, 6);
    return { ok: errors.length === 0, language: lang, errors };
  }

  if (lang === 'html') {
    // 1. 校验内联 <script> 与 <style>
    const blockRe = /<(script|style)\b([^>]*)>([\s\S]*?)<\/\1\s*>/gi;
    for (const m of source.matchAll(blockRe)) {
      const tag = m[1].toLowerCase();
      const attrs = m[2] || '';
      const body = m[3] || '';
      const bodyOffset = m.index + m[0].indexOf('>') + 1;
      if (tag === 'style') {
        validateCssBraces(body, bodyOffset, starts, errors);
      } else if (tag === 'script') {
        if (/\bsrc\s*=/i.test(attrs)) continue;
        const typeMatch = /\btype\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/i.exec(attrs);
        const scriptType = (typeMatch?.[1] ?? typeMatch?.[2] ?? typeMatch?.[3] ?? '').trim().toLowerCase();
        if (scriptType === 'application/json' || scriptType === 'importmap') {
          try { JSON.parse(body); } catch (err) {
            const pos = offsetToLineCol(starts, bodyOffset);
            errors.push({ line: pos.line, column: pos.column, from: bodyOffset, to: bodyOffset + 1, message: '内嵌 JSON 脚本格式错误：' + String(err?.message || '').slice(0, 80), source: 'json' });
          }
          continue;
        }
        if (scriptType && !['module', 'text/javascript', 'application/javascript', 'text/ecmascript'].includes(scriptType)) {
          continue;
        }
        validateJsWithSucrase(body, 'javascript', bodyOffset, starts, errors);
      }
    }
    // 2. 用 Lezer 混合解析器补充检查 HTML 标签结构错误
    collectLezerErrors(source, htmlMixedLanguage, starts, errors, 8);
    errors.sort((a, b) => a.line - b.line || a.column - b.column);
    return { ok: errors.length === 0, language: lang, errors };
  }

  const parser = languageParserFor(lang);
  if (parser) collectLezerErrors(source, parser, starts, errors, 8);
  return { ok: errors.length === 0, language: lang, errors };
}

/**
 * 基于 js-beautify 的纯同步源码格式化器（HTML / CSS / JS / TS / JSX / JSON），优雅容错。
 */
export function formatSourceCode(code, pathOrLang = '') {
  const source = String(code ?? '');
  if (!source.trim()) return source;
  const lang = detectLanguage(pathOrLang);
  try {
    if (lang === 'json') {
      try {
        return JSON.stringify(JSON.parse(source), null, 2) + '\n';
      } catch {
        return beautify.js(source, { indent_size: 2, preserve_newlines: true, max_preserve_newlines: 2 });
      }
    }
    if (lang === 'html' || lang === 'xml') {
      return beautify.html(source, {
        indent_size: 2,
        indent_char: ' ',
        indent_inner_html: true,
        preserve_newlines: true,
        max_preserve_newlines: 2,
        wrap_line_length: 0,
        unformatted: ['pre', 'code'],
        content_unformatted: ['pre', 'textarea']
      });
    }
    if (lang === 'css') {
      return beautify.css(source, {
        indent_size: 2,
        newline_between_rules: true,
        selector_separator_newline: true
      });
    }
    if (lang === 'javascript' || lang === 'jsx' || lang === 'typescript' || lang === 'tsx') {
      return beautify.js(source, {
        indent_size: 2,
        space_in_empty_paren: false,
        preserve_newlines: true,
        max_preserve_newlines: 2,
        e4x: lang === 'jsx' || lang === 'tsx'
      });
    }
    return source;
  } catch {
    return source;
  }
}

/** 将扁平多文件路径列表构造为排序后的层级目录树节点。 */
function buildDirectoryTree(paths) {
  const root = { name: '', path: '', type: 'dir', children: [] };
  const dirMap = new Map([['', root]]);

  const ensureDir = (dirPath) => {
    if (dirMap.has(dirPath)) return dirMap.get(dirPath);
    const parts = dirPath.split('/');
    const name = parts.pop();
    const parent = ensureDir(parts.join('/'));
    const node = { name, path: dirPath, type: 'dir', children: [] };
    parent.children.push(node);
    dirMap.set(dirPath, node);
    return node;
  };

  for (const full of [...paths].sort()) {
    const parts = full.split('/');
    const name = parts.pop();
    const parent = ensureDir(parts.join('/'));
    parent.children.push({ name, path: full, type: 'file' });
  }

  const sortNode = (node) => {
    node.children.sort((a, b) => {
      if (a.type !== b.type) return a.type === 'dir' ? -1 : 1;
      return a.name.localeCompare(b.name);
    });
    for (const c of node.children) if (c.type === 'dir') sortNode(c);
  };
  sortNode(root);
  return root;
}

function canMountCodeMirror(doc) {
  return Boolean(
    typeof window !== 'undefined' &&
    doc &&
    typeof doc.createRange === 'function' &&
    typeof window.getSelection === 'function'
  );
}

function formatByteSize(bytes) {
  if (!Number.isFinite(bytes) || bytes <= 0) return '';
  if (bytes < 1024) return bytes + ' B';
  if (bytes < 1024 * 1024) return (bytes / 1024).toFixed(1) + ' KB';
  return (bytes / (1024 * 1024)).toFixed(2) + ' MB';
}

/**
 * 创建 VS Studio 风格代码工作台：
 * - 左侧折叠文件树（代码/Markdown 目录树 + 工程全格式资料区 + 「导入文件」按钮）
 * - 顶部多标签与面包屑（实时语法校验徽标 + 红删绿增 Diff 跳转条）
 * - CodeMirror 6 Light+/Dark+ 编辑器（自由编辑 + 选区浮动操作胶囊 + 行内 Diff 标记）
 * - `.md` 文件三态切换（预览 / 分栏 / 源码，预览顶栏带一键编辑按钮）
 * - 非代码文件（Excel/CSV/Word/PPT/PDF/音视频/图片）专属排版预览
 */
export function createCodeWorkspace({
  container,
  textarea,
  getProject,
  getActiveFile,
  onSelectFile,
  onBufferChange,
  onCreateFile,
  onRenameFile,
  onDeleteFile,
  onQuoteSelection,
  onAskAIModifySelection,
  onImportProjectFiles,
  onPreview,
  getTheme,
  decodeFileBridge
} = {}) {
  if (!container) throw new Error('createCodeWorkspace requires a container element.');
  const doc = container.ownerDocument || document;

  let destroyed = false;
  let sidebarCollapsed = false;
  let wrapEnabled = true;
  let currentPath = '';
  let currentAssetId = ''; // 当打开工程内二进制资料（Excel/Word/PPT/PDF/音视频/图片）时记录 asset id
  let currentTheme = 'light';
  let mdMode = 'preview'; // 'preview' | 'split' | 'source'
  let openTabs = [];
  const collapsedDirs = new Set();
  let isSyncing = false;
  let pendingDeletePath = '';
  let lastFindQuery = '';
  let lastFindPos = -1;
  let mdDebounceTimer = null;
  let syntaxDebounceTimer = null;
  let currentContent = textarea ? String(textarea.value || '') : '';
  let lastSyntaxResult = { ok: true, language: 'html', errors: [] };
  let syntaxErrorCursor = 0;

  // AI Diff 状态
  const baselinesByPath = new Map();
  const diffsByPath = new Map();
  let diffHunkCursor = 0;

  // 选区浮动胶囊状态
  let activeSelection = null; // { text, lineStart, lineEnd }
  let aiInputExpanded = false;

  if (textarea) {
    textarea.classList?.add('cw-legacy-textarea');
    textarea.hidden = true;
  }

  // 构造工作台 DOM 骨架
  const root = doc.createElement('div');
  root.className = 'cw-root';
  root.setAttribute('data-cw-theme', 'light');

  // 顶栏
  const topbar = doc.createElement('div');
  topbar.className = 'cw-topbar';

  const sidebarToggleBtn = doc.createElement('button');
  sidebarToggleBtn.type = 'button';
  sidebarToggleBtn.className = 'cw-icon-btn';
  sidebarToggleBtn.title = '切换文件树';
  sidebarToggleBtn.setAttribute('aria-label', '切换文件树');
  sidebarToggleBtn.append(createSvgIcon(doc, 'sidebar'));

  const tabsEl = doc.createElement('div');
  tabsEl.className = 'cw-tabs';
  tabsEl.setAttribute('role', 'tablist');

  const topActions = doc.createElement('div');
  topActions.className = 'cw-top-actions';

  const mdSeg = doc.createElement('div');
  mdSeg.className = 'cw-md-seg';
  mdSeg.setAttribute('role', 'group');
  mdSeg.setAttribute('aria-label', 'Markdown 视图模式');
  mdSeg.hidden = true;
  const mdModeButtons = {};
  for (const [key, label, icon] of [
    ['preview', '预览', 'preview'],
    ['split', '分栏', 'split'],
    ['source', '源码', 'code']
  ]) {
    const b = doc.createElement('button');
    b.type = 'button';
    b.className = 'cw-seg-btn';
    b.setAttribute('data-md-mode', key);
    b.append(createSvgIcon(doc, icon, 'cw-icon sm'), doc.createTextNode(label));
    b.addEventListener?.('click', () => setMarkdownMode(key));
    mdModeButtons[key] = b;
    mdSeg.append(b);
  }

  const formatBtn = doc.createElement('button');
  formatBtn.type = 'button';
  formatBtn.className = 'cw-action-btn';
  formatBtn.title = '格式化当前文件';
  formatBtn.setAttribute('data-cw-action', 'format');
  formatBtn.append(createSvgIcon(doc, 'format', 'cw-icon sm'), doc.createTextNode('格式化'));

  topActions.append(mdSeg, formatBtn);
  topbar.append(sidebarToggleBtn, tabsEl, topActions);

  // 面包屑栏（含实时语法状态徽标 + Diff 修改导航条）
  const breadcrumb = doc.createElement('div');
  breadcrumb.className = 'cw-breadcrumb';
  const crumbPathEl = doc.createElement('div');
  crumbPathEl.className = 'cw-crumb-path';

  const diffNavEl = doc.createElement('div');
  diffNavEl.className = 'cw-diff-nav';
  diffNavEl.hidden = true;
  const diffCountEl = doc.createElement('span');
  diffCountEl.className = 'cw-diff-stats';
  const diffPrevBtn = doc.createElement('button');
  diffPrevBtn.type = 'button';
  diffPrevBtn.className = 'cw-crumb-btn';
  diffPrevBtn.setAttribute('data-cw-diff', 'prev');
  diffPrevBtn.append(createSvgIcon(doc, 'up', 'cw-icon xs'), doc.createTextNode('上一处修改'));
  const diffNextBtn = doc.createElement('button');
  diffNextBtn.type = 'button';
  diffNextBtn.className = 'cw-crumb-btn';
  diffNextBtn.setAttribute('data-cw-diff', 'next');
  diffNextBtn.append(createSvgIcon(doc, 'down', 'cw-icon xs'), doc.createTextNode('下一处修改'));
  const diffClearBtn = doc.createElement('button');
  diffClearBtn.type = 'button';
  diffClearBtn.className = 'cw-crumb-btn';
  diffClearBtn.setAttribute('data-cw-diff', 'clear');
  diffClearBtn.textContent = '清除标记';
  diffNavEl.append(diffCountEl, diffPrevBtn, diffNextBtn, diffClearBtn);

  const syntaxBadgeBtn = doc.createElement('button');
  syntaxBadgeBtn.type = 'button';
  syntaxBadgeBtn.className = 'cw-syntax-badge is-ok';
  syntaxBadgeBtn.setAttribute('data-cw-syntax', 'ok');
  syntaxBadgeBtn.textContent = '语法正常';

  const crumbMetaEl = doc.createElement('div');
  crumbMetaEl.className = 'cw-crumb-meta';

  const crumbRight = doc.createElement('div');
  crumbRight.className = 'cw-crumb-right';
  crumbRight.append(diffNavEl, syntaxBadgeBtn, crumbMetaEl);
  breadcrumb.append(crumbPathEl, crumbRight);

  // 主体分栏
  const body = doc.createElement('div');
  body.className = 'cw-body';

  const sidebar = doc.createElement('aside');
  sidebar.className = 'cw-sidebar';
  sidebar.setAttribute('aria-label', '工程文件树');

  const sideHead = doc.createElement('div');
  sideHead.className = 'cw-side-head';
  const sideTitle = doc.createElement('span');
  sideTitle.className = 'cw-side-title';
  sideTitle.textContent = '工程文件';
  const sideBtns = doc.createElement('div');
  sideBtns.className = 'cw-side-btns';

  const importFilesBtn = doc.createElement('button');
  importFilesBtn.type = 'button';
  importFilesBtn.className = 'cw-mini-icon-btn cw-import-btn';
  importFilesBtn.title = '导入文件（表格/文档/PPT/PDF/音视频/图片）';
  importFilesBtn.setAttribute('aria-label', '导入文件');
  importFilesBtn.setAttribute('data-cw-action', 'import');
  importFilesBtn.append(createSvgIcon(doc, 'upload', 'cw-icon sm'));

  const newFileBtn = doc.createElement('button');
  newFileBtn.type = 'button';
  newFileBtn.className = 'cw-mini-icon-btn';
  newFileBtn.title = '新建文件';
  newFileBtn.setAttribute('aria-label', '新建文件');
  newFileBtn.append(createSvgIcon(doc, 'plus', 'cw-icon sm'));

  const renameFileBtn = doc.createElement('button');
  renameFileBtn.type = 'button';
  renameFileBtn.className = 'cw-mini-icon-btn';
  renameFileBtn.title = '重命名当前文件';
  renameFileBtn.setAttribute('aria-label', '重命名当前文件');
  renameFileBtn.append(createSvgIcon(doc, 'rename', 'cw-icon sm'));

  const deleteFileBtn = doc.createElement('button');
  deleteFileBtn.type = 'button';
  deleteFileBtn.className = 'cw-mini-icon-btn danger';
  deleteFileBtn.title = '删除当前文件';
  deleteFileBtn.setAttribute('aria-label', '删除当前文件');
  deleteFileBtn.append(createSvgIcon(doc, 'trash', 'cw-icon sm'));

  sideBtns.append(importFilesBtn, newFileBtn, renameFileBtn, deleteFileBtn);
  sideHead.append(sideTitle, sideBtns);

  const inlineForm = doc.createElement('div');
  inlineForm.className = 'cw-inline-form';
  inlineForm.hidden = true;

  const treeEl = doc.createElement('div');
  treeEl.className = 'cw-tree';

  sidebar.append(sideHead, inlineForm, treeEl);

  const stage = doc.createElement('div');
  stage.className = 'cw-stage';

  const editorHost = doc.createElement('div');
  editorHost.className = 'cw-editor-host';

  // 选区浮动操作胶囊（让 AI 修改选区 | 引用到对话）
  const selectionPill = doc.createElement('div');
  selectionPill.className = 'cw-selection-pill';
  selectionPill.setAttribute('role', 'toolbar');
  selectionPill.setAttribute('aria-label', '选区快捷操作');
  selectionPill.hidden = true;

  const pillBtnRow = doc.createElement('div');
  pillBtnRow.className = 'cw-pill-row';
  const pillAskAIBtn = doc.createElement('button');
  pillAskAIBtn.type = 'button';
  pillAskAIBtn.className = 'cw-pill-btn primary';
  pillAskAIBtn.setAttribute('data-cw-pill', 'ask-ai');
  pillAskAIBtn.append(createSvgIcon(doc, 'spark', 'cw-icon xs'), doc.createTextNode('让 AI 修改选区'));
  const pillQuoteBtn = doc.createElement('button');
  pillQuoteBtn.type = 'button';
  pillQuoteBtn.className = 'cw-pill-btn';
  pillQuoteBtn.setAttribute('data-cw-pill', 'quote');
  pillQuoteBtn.append(createSvgIcon(doc, 'quote', 'cw-icon xs'), doc.createTextNode('引用到对话'));
  pillBtnRow.append(pillAskAIBtn, pillQuoteBtn);

  const pillFormRow = doc.createElement('div');
  pillFormRow.className = 'cw-pill-form';
  pillFormRow.hidden = true;
  const pillInput = doc.createElement('input');
  pillInput.type = 'text';
  pillInput.className = 'cw-pill-input';
  pillInput.placeholder = '输入修改要求（留空直接交由 AI 优化）…';
  pillInput.setAttribute('aria-label', 'AI 修改选区指令');
  const pillSubmitBtn = doc.createElement('button');
  pillSubmitBtn.type = 'button';
  pillSubmitBtn.className = 'cw-pill-btn primary';
  pillSubmitBtn.setAttribute('data-cw-pill', 'submit-ai');
  pillSubmitBtn.textContent = '发送修改';
  const pillCancelBtn = doc.createElement('button');
  pillCancelBtn.type = 'button';
  pillCancelBtn.className = 'cw-pill-btn';
  pillCancelBtn.textContent = '取消';
  pillFormRow.append(pillInput, pillSubmitBtn, pillCancelBtn);

  selectionPill.append(pillBtnRow, pillFormRow);

  // Markdown 预览区（顶部带快捷编辑入口 + 目录）
  const mdPreview = doc.createElement('div');
  mdPreview.className = 'cw-md-preview';
  mdPreview.hidden = true;

  const mdTopStrip = doc.createElement('div');
  mdTopStrip.className = 'cw-md-top-strip';
  const mdTopLabel = doc.createElement('span');
  mdTopLabel.className = 'cw-md-top-label';
  mdTopLabel.textContent = '文档排版预览';
  const mdTopBtns = doc.createElement('div');
  mdTopBtns.className = 'cw-md-top-btns';
  const mdQuickEditBtn = doc.createElement('button');
  mdQuickEditBtn.type = 'button';
  mdQuickEditBtn.className = 'cw-action-btn';
  mdQuickEditBtn.setAttribute('data-cw-md-edit', 'source');
  mdQuickEditBtn.append(createSvgIcon(doc, 'rename', 'cw-icon sm'), doc.createTextNode('编辑'));
  const mdQuickSplitBtn = doc.createElement('button');
  mdQuickSplitBtn.type = 'button';
  mdQuickSplitBtn.className = 'cw-action-btn';
  mdQuickSplitBtn.setAttribute('data-cw-md-edit', 'split');
  mdQuickSplitBtn.append(createSvgIcon(doc, 'split', 'cw-icon sm'), doc.createTextNode('分栏'));
  mdTopBtns.append(mdQuickEditBtn, mdQuickSplitBtn);
  mdTopStrip.append(mdTopLabel, mdTopBtns);

  const mdToc = doc.createElement('nav');
  mdToc.className = 'cw-md-toc';
  mdToc.setAttribute('aria-label', '文档目录');
  mdToc.hidden = true;
  const mdBody = doc.createElement('article');
  mdBody.className = 'cw-md-body';
  mdPreview.append(mdTopStrip, mdToc, mdBody);

  // 非代码文件专属排版预览舞台（Excel/CSV/Word/PPT/PDF/音视频/图片）
  const richPreview = doc.createElement('div');
  richPreview.className = 'cw-rich-preview';
  richPreview.hidden = true;

  stage.append(editorHost, selectionPill, mdPreview, richPreview);
  body.append(sidebar, stage);
  root.append(topbar, breadcrumb, body);
  container.append(root);

  // CodeMirror 6 隔舱与实例
  const languageCompartment = new Compartment();
  const themeCompartment = new Compartment();
  const wrapCompartment = new Compartment();
  const readOnlyCompartment = new Compartment();
  let view = null;

  function resolveThemeMode(explicit) {
    const raw = explicit || (typeof getTheme === 'function' ? getTheme() : null);
    if (raw === 'dark' || raw === 'light') return raw;
    const attr = doc.documentElement?.getAttribute?.('data-theme') || doc.documentElement?.dataset?.theme;
    return attr === 'dark' ? 'dark' : 'light';
  }

  function themeExtensions(mode) {
    return mode === 'dark'
      ? [vsDarkEditorTheme, syntaxHighlighting(vsDarkHighlight)]
      : [vsLightEditorTheme, syntaxHighlighting(vsLightHighlight)];
  }

  function syncTextareaFromEditor(text, selFrom, selTo) {
    currentContent = text;
    if (!textarea) return;
    isSyncing = true;
    try {
      if (textarea.value !== text) textarea.value = text;
      if (Number.isInteger(selFrom) && Number.isInteger(selTo) && typeof textarea.setSelectionRange === 'function') {
        try { textarea.setSelectionRange(selFrom, selTo); } catch {}
      }
    } finally {
      isSyncing = false;
    }
  }

  function updateSyntaxBadge(result) {
    lastSyntaxResult = result || { ok: true, language: detectLanguage(currentPath), errors: [] };
    syntaxErrorCursor = 0;
    if (currentAssetId) {
      syntaxBadgeBtn.hidden = true;
      return;
    }
    syntaxBadgeBtn.hidden = false;
    if (lastSyntaxResult.ok || !lastSyntaxResult.errors.length) {
      syntaxBadgeBtn.className = 'cw-syntax-badge is-ok';
      syntaxBadgeBtn.setAttribute('data-cw-syntax', 'ok');
      syntaxBadgeBtn.title = '语法检查通过';
      syntaxBadgeBtn.replaceChildren(createSvgIcon(doc, 'check', 'cw-icon xs'), doc.createTextNode('语法正常'));
    } else {
      const first = lastSyntaxResult.errors[0];
      const count = lastSyntaxResult.errors.length;
      syntaxBadgeBtn.className = 'cw-syntax-badge is-error';
      syntaxBadgeBtn.setAttribute('data-cw-syntax', 'error');
      syntaxBadgeBtn.title = first.message;
      syntaxBadgeBtn.replaceChildren(
        createSvgIcon(doc, 'alert', 'cw-icon xs'),
        doc.createTextNode(`发现 ${count} 处语法问题（第 ${first.line} 行）`)
      );
    }
    if (view) {
      view.dispatch({ effects: setSyntaxErrorsEffect.of(lastSyntaxResult.errors) });
    }
  }

  function runSyntaxValidationNow() {
    if (destroyed || currentAssetId) {
      updateSyntaxBadge({ ok: true, language: 'text', errors: [] });
      return;
    }
    const res = validateSourceSyntax(getValue(), currentPath);
    updateSyntaxBadge(res);
  }

  function scheduleSyntaxValidation() {
    if (syntaxDebounceTimer) clearTimeout(syntaxDebounceTimer);
    syntaxDebounceTimer = setTimeout(() => {
      syntaxDebounceTimer = null;
      if (!destroyed) runSyntaxValidationNow();
    }, 240);
  }

  function updateDiffNavUI() {
    const diffData = !currentAssetId && currentPath ? diffsByPath.get(currentPath) : null;
    if (!diffData || !diffData.hunks?.length) {
      diffNavEl.hidden = true;
      if (view) view.dispatch({ effects: setDiffDecorationsEffect.of(null) });
      return;
    }
    diffNavEl.hidden = false;
    diffCountEl.textContent = `+${diffData.added} / −${diffData.removed}`;
    if (view) view.dispatch({ effects: setDiffDecorationsEffect.of(diffData) });
  }

  function hideSelectionPill() {
    activeSelection = null;
    aiInputExpanded = false;
    pillFormRow.hidden = true;
    pillBtnRow.hidden = false;
    pillInput.value = '';
    selectionPill.hidden = true;
  }

  function updateSelectionPillFromState() {
    if (currentAssetId || (isMarkdownPath(currentPath) && mdMode === 'preview')) {
      hideSelectionPill();
      return;
    }
    let text = '';
    let lineStart = 1;
    let lineEnd = 1;
    let coords = null;

    if (view) {
      const sel = view.state.selection.main;
      if (sel.empty) {
        if (!aiInputExpanded) hideSelectionPill();
        return;
      }
      text = view.state.doc.sliceString(sel.from, sel.to);
      if (!text.trim()) {
        if (!aiInputExpanded) hideSelectionPill();
        return;
      }
      lineStart = view.state.doc.lineAt(sel.from).number;
      lineEnd = view.state.doc.lineAt(sel.to).number;
      try { coords = view.coordsAtPos(sel.from); } catch { coords = null; }
    } else if (textarea) {
      const a = textarea.selectionStart || 0;
      const b = textarea.selectionEnd || 0;
      if (b <= a) {
        if (!aiInputExpanded) hideSelectionPill();
        return;
      }
      const val = String(textarea.value || '');
      text = val.slice(a, b);
      if (!text.trim()) {
        if (!aiInputExpanded) hideSelectionPill();
        return;
      }
      lineStart = val.slice(0, a).split('\n').length;
      lineEnd = val.slice(0, b).split('\n').length;
    }

    if (!text.trim()) {
      hideSelectionPill();
      return;
    }

    activeSelection = { text, lineStart, lineEnd };
    selectionPill.hidden = false;
    pillAskAIBtn.hidden = typeof onAskAIModifySelection !== 'function';

    // 定位在选区上方（避免超出舞台边界）
    if (coords && typeof stage.getBoundingClientRect === 'function') {
      const stageRect = stage.getBoundingClientRect();
      const relTop = Math.max(8, coords.top - stageRect.top - 42);
      const relLeft = Math.max(12, Math.min(coords.left - stageRect.left, Math.max(12, stageRect.width - 280)));
      selectionPill.style.top = `${Math.round(relTop)}px`;
      selectionPill.style.left = `${Math.round(relLeft)}px`;
      selectionPill.style.right = 'auto';
    } else {
      selectionPill.style.top = '10px';
      selectionPill.style.right = '14px';
      selectionPill.style.left = 'auto';
    }
  }

  function updateCursorMeta() {
    if (currentAssetId) {
      const { project } = getProjectData();
      const asset = (project?.assets || []).find(a => a.id === currentAssetId);
      crumbMetaEl.textContent = asset ? `${asset.mime}` : '工程资料';
      return;
    }
    const lang = detectLanguage(currentPath);
    const labelMap = {
      html: 'HTML', xml: 'XML/SVG', css: 'CSS', javascript: 'JavaScript', jsx: 'JSX',
      typescript: 'TypeScript', tsx: 'TSX', json: 'JSON', markdown: 'Markdown', python: 'Python', csv: 'CSV/TSV', text: '纯文本'
    };
    let line = 1;
    let col = 1;
    let selLen = 0;
    if (view) {
      const sel = view.state.selection.main;
      const lineObj = view.state.doc.lineAt(sel.head);
      line = lineObj.number;
      col = sel.head - lineObj.from + 1;
      selLen = Math.abs(sel.to - sel.from);
    }
    const selStr = selLen > 0 ? ` · 已选 ${selLen} 字符` : '';
    crumbMetaEl.textContent = `${labelMap[lang] || '源码'} · 第 ${line} 行，第 ${col} 列${selStr}`;
  }

  function renderMarkdownPreview() {
    const text = getValue();
    const headings = [];
    renderMarkdownInto(mdBody, text, {
      highlightCode: highlightCodeToDOM,
      onHeading: h => headings.push(h)
    });
    if (headings.length >= 2) {
      const frag = doc.createDocumentFragment();
      for (const h of headings.slice(0, 24)) {
        const b = doc.createElement('button');
        b.type = 'button';
        b.className = 'cw-toc-item level-' + Math.min(4, h.level);
        b.textContent = h.text.replace(/[`*_~]/g, '');
        b.addEventListener?.('click', () => {
          h.element?.scrollIntoView?.({ behavior: 'smooth', block: 'start' });
        });
        frag.append(b);
      }
      mdToc.replaceChildren(frag);
      mdToc.hidden = false;
    } else {
      mdToc.replaceChildren();
      mdToc.hidden = true;
    }
  }

  function scheduleMarkdownPreview() {
    if (!isMarkdownPath(currentPath) || mdMode === 'source' || currentAssetId) return;
    if (mdDebounceTimer) clearTimeout(mdDebounceTimer);
    mdDebounceTimer = setTimeout(() => {
      mdDebounceTimer = null;
      if (!destroyed) renderMarkdownPreview();
    }, 110);
  }

  function renderTableMatrix(containerEl, sheets) {
    if (!Array.isArray(sheets) || !sheets.length) {
      const empty = doc.createElement('div');
      empty.className = 'cw-rich-empty';
      empty.textContent = '未检测到表格数据行。';
      containerEl.replaceChildren(empty);
      return;
    }
    let activeIdx = 0;
    const sheetBar = doc.createElement('div');
    sheetBar.className = 'cw-sheet-tabs';
    const tableWrap = doc.createElement('div');
    tableWrap.className = 'cw-sheet-table-wrap';

    const drawSheet = (idx) => {
      activeIdx = idx;
      const sheet = sheets[idx];
      const barFrag = doc.createDocumentFragment();
      sheets.forEach((s, i) => {
        const b = doc.createElement('button');
        b.type = 'button';
        b.className = 'cw-sheet-tab' + (i === activeIdx ? ' is-active' : '');
        b.textContent = `${s.name} (${s.rowCount}×${s.colCount})`;
        b.addEventListener?.('click', () => drawSheet(i));
        barFrag.append(b);
      });
      sheetBar.replaceChildren(barFrag);

      const table = doc.createElement('table');
      table.className = 'cw-data-table';
      const rows = sheet.rows || [];
      if (rows.length) {
        const thead = doc.createElement('thead');
        const htr = doc.createElement('tr');
        const corner = doc.createElement('th');
        corner.className = 'cw-row-num';
        corner.textContent = '#';
        htr.append(corner);
        rows[0].forEach((cell, c) => {
          const th = doc.createElement('th');
          th.textContent = cell || `列 ${c + 1}`;
          htr.append(th);
        });
        thead.append(htr);
        table.append(thead);

        const tbody = doc.createElement('tbody');
        for (let r = 1; r < rows.length; r++) {
          const tr = doc.createElement('tr');
          const rn = doc.createElement('td');
          rn.className = 'cw-row-num';
          rn.textContent = String(r);
          tr.append(rn);
          for (const val of rows[r]) {
            const td = doc.createElement('td');
            td.textContent = val;
            tr.append(td);
          }
          tbody.append(tr);
        }
        table.append(tbody);
      }
      tableWrap.replaceChildren(table);
    };

    containerEl.replaceChildren(sheetBar, tableWrap);
    drawSheet(0);
  }

  async function renderRichAssetPreview(asset) {
    if (!asset) return;
    const category = classifyProjectFile(asset.name, asset.mime);
    const bytes = decodeDataURLBytes(asset.url);

    const header = doc.createElement('div');
    header.className = 'cw-rich-head';
    const titleBox = doc.createElement('div');
    titleBox.className = 'cw-rich-title';
    const badge = fileBadgeInfo(asset.name, asset.mime);
    const badgeEl = doc.createElement('span');
    badgeEl.className = 'cw-file-badge ' + badge.cls;
    badgeEl.textContent = badge.text;
    const nameEl = doc.createElement('strong');
    nameEl.textContent = asset.name;
    const sizeEl = doc.createElement('span');
    sizeEl.className = 'cw-rich-meta';
    sizeEl.textContent = `${formatByteSize(bytes.length)} · ${asset.mime}`;
    titleBox.append(badgeEl, nameEl, sizeEl);
    header.append(titleBox);

    const contentArea = doc.createElement('div');
    contentArea.className = 'cw-rich-body';
    richPreview.replaceChildren(header, contentArea);

    if (category === 'image') {
      const frame = doc.createElement('div');
      frame.className = 'cw-rich-image-wrap';
      const img = doc.createElement('img');
      img.className = 'cw-rich-image';
      img.src = asset.url;
      img.alt = asset.name;
      frame.append(img);
      contentArea.append(frame);
      return;
    }

    if (category === 'table') {
      const decoded = await decodeProjectFile({ name: asset.name, mime: asset.mime, bytes, url: asset.url, nativeBridge: decodeFileBridge });
      if (decoded.sheets?.length) {
        renderTableMatrix(contentArea, decoded.sheets);
      } else {
        const pre = doc.createElement('pre');
        pre.className = 'cw-rich-pre';
        pre.textContent = decoded.text || decoded.summary || '无法预览表格。';
        contentArea.append(pre);
      }
      return;
    }

    if (category === 'document') {
      const decoded = await decodeProjectFile({ name: asset.name, mime: asset.mime, bytes, url: asset.url, nativeBridge: decodeFileBridge });
      const article = doc.createElement('article');
      article.className = 'cw-rich-doc';
      if (Array.isArray(decoded.blocks) && decoded.blocks.length) {
        for (const blk of decoded.blocks) {
          if (blk.type === 'heading') {
            const h = doc.createElement('h' + Math.min(4, Math.max(1, blk.level || 2)));
            h.className = 'cw-doc-h';
            h.textContent = blk.text;
            article.append(h);
          } else if (blk.type === 'table') {
            const wrap = doc.createElement('div');
            wrap.className = 'cw-sheet-table-wrap';
            const tEl = doc.createElement('table');
            tEl.className = 'cw-data-table';
            blk.rows.forEach((r, ri) => {
              const tr = doc.createElement('tr');
              r.forEach(c => {
                const cell = doc.createElement(ri === 0 ? 'th' : 'td');
                cell.textContent = c;
                tr.append(cell);
              });
              tEl.append(tr);
            });
            wrap.append(tEl);
            article.append(wrap);
          } else {
            const p = doc.createElement('p');
            p.className = 'cw-doc-p';
            p.textContent = blk.text;
            article.append(p);
          }
        }
      } else {
        const p = doc.createElement('p');
        p.className = 'cw-doc-p';
        p.textContent = decoded.text || decoded.summary || '文档为空。';
        article.append(p);
      }
      contentArea.append(article);
      return;
    }

    if (category === 'presentation') {
      const decoded = await decodeProjectFile({ name: asset.name, mime: asset.mime, bytes, url: asset.url, nativeBridge: decodeFileBridge });
      const grid = doc.createElement('div');
      grid.className = 'cw-slide-grid';
      for (const slide of decoded.slides || []) {
        const card = doc.createElement('section');
        card.className = 'cw-slide-card';
        const head = doc.createElement('div');
        head.className = 'cw-slide-head';
        const num = doc.createElement('span');
        num.className = 'cw-slide-num';
        num.textContent = `P${slide.index}`;
        const stitle = doc.createElement('strong');
        stitle.textContent = slide.title;
        head.append(num, stitle);
        card.append(head);
        if (slide.lines?.length) {
          const ul = doc.createElement('ul');
          ul.className = 'cw-slide-list';
          for (const line of slide.lines) {
            const li = doc.createElement('li');
            li.textContent = line;
            ul.append(li);
          }
          card.append(ul);
        }
        if (slide.notes) {
          const note = doc.createElement('div');
          note.className = 'cw-slide-note';
          note.textContent = '备注：' + slide.notes;
          card.append(note);
        }
        grid.append(card);
      }
      if (!grid.children.length) {
        const empty = doc.createElement('div');
        empty.className = 'cw-rich-empty';
        empty.textContent = decoded.summary || '未提取到幻灯片内容。';
        contentArea.append(empty);
      } else {
        contentArea.append(grid);
      }
      return;
    }

    if (category === 'audio' || category === 'video' || category === 'pdf') {
      if (category === 'audio') {
        const audio = doc.createElement('audio');
        audio.className = 'cw-media-player';
        audio.controls = true;
        audio.src = asset.url;
        contentArea.append(audio);
      } else if (category === 'video') {
        const video = doc.createElement('video');
        video.className = 'cw-media-video';
        video.controls = true;
        video.playsInline = true;
        video.src = asset.url;
        contentArea.append(video);
      }

      const decodeBar = doc.createElement('div');
      decodeBar.className = 'cw-decode-bar';
      const decodeBtn = doc.createElement('button');
      decodeBtn.type = 'button';
      decodeBtn.className = 'cw-action-btn';
      decodeBtn.textContent = category === 'audio' ? '语音转文字' : category === 'video' ? '抽帧与转写' : '提取文本 / OCR';
      const resultBox = doc.createElement('div');
      resultBox.className = 'cw-decode-result';

      decodeBtn.addEventListener?.('click', async () => {
        decodeBtn.disabled = true;
        resultBox.textContent = '正在调用离线原生引擎解码…';
        const decoded = await decodeProjectFile({
          name: asset.name,
          mime: asset.mime,
          bytes,
          url: asset.url,
          nativeBridge: decodeFileBridge
        });
        decodeBtn.disabled = false;
        const frag = doc.createDocumentFragment();
        if (decoded.frames?.length) {
          const strip = doc.createElement('div');
          strip.className = 'cw-frame-strip';
          for (const fr of decoded.frames) {
            if (typeof fr?.dataURL !== 'string' || !fr.dataURL.startsWith('data:image/')) continue;
            const fig = doc.createElement('figure');
            fig.className = 'cw-frame-item';
            const img = doc.createElement('img');
            img.src = fr.dataURL;
            img.alt = fr.label || '关键帧';
            const cap = doc.createElement('figcaption');
            cap.textContent = fr.label || '';
            fig.append(img, cap);
            strip.append(fig);
          }
          if (strip.children.length) frag.append(strip);
        }
        const pre = doc.createElement('pre');
        pre.className = 'cw-rich-pre';
        pre.textContent = decoded.text || decoded.transcript || decoded.summary || decoded.error || '暂无解码文本。';
        frag.append(pre);
        resultBox.replaceChildren(frag);
      });

      decodeBar.append(decodeBtn);
      contentArea.append(decodeBar, resultBox);
      return;
    }

    const fallback = doc.createElement('div');
    fallback.className = 'cw-rich-empty';
    fallback.textContent = `${asset.name}（${formatByteSize(bytes.length)}）· 已保存在工程中，可供 AI 通过 read_decoded_file 读取。`;
    contentArea.append(fallback);
  }

  function applyMarkdownLayout() {
    if (currentAssetId) {
      mdSeg.hidden = true;
      formatBtn.hidden = true;
      editorHost.hidden = true;
      mdPreview.hidden = true;
      richPreview.hidden = false;
      hideSelectionPill();
      root.setAttribute('data-md-mode', 'rich');
      return;
    }

    richPreview.hidden = true;
    const isMd = isMarkdownPath(currentPath);
    const isCsv = detectLanguage(currentPath) === 'csv';
    mdSeg.hidden = !isMd;
    formatBtn.hidden = (isMd && mdMode === 'preview') || isCsv;
    root.setAttribute('data-md-mode', isMd ? mdMode : 'source');

    if (!isMd) {
      editorHost.hidden = false;
      mdPreview.hidden = true;
      return;
    }
    for (const [key, btn] of Object.entries(mdModeButtons)) {
      const active = key === mdMode;
      btn.classList?.toggle('is-active', active);
      btn.setAttribute('aria-pressed', String(active));
    }
    if (mdMode === 'preview') {
      editorHost.hidden = true;
      mdPreview.hidden = false;
      hideSelectionPill();
      renderMarkdownPreview();
    } else if (mdMode === 'split') {
      editorHost.hidden = false;
      mdPreview.hidden = false;
      renderMarkdownPreview();
    } else {
      editorHost.hidden = false;
      mdPreview.hidden = true;
    }
  }

  function setMarkdownMode(mode) {
    if (!['preview', 'split', 'source'].includes(mode)) return;
    mdMode = mode;
    applyMarkdownLayout();
    if (mode !== 'preview') view?.focus?.();
  }

  function mountEditor(initialText, lang) {
    if (!canMountCodeMirror(doc)) return;
    currentTheme = resolveThemeMode();
    root.setAttribute('data-cw-theme', currentTheme);

    const state = EditorState.create({
      doc: initialText,
      extensions: [
        lineNumbers(),
        highlightActiveLineGutter(),
        highlightActiveLine(),
        drawSelection(),
        foldGutter(),
        bracketMatching(),
        closeBrackets(),
        indentOnInput(),
        history(),
        highlightSelectionMatches(),
        autocompletion(),
        lineHighlightField,
        syntaxErrorField,
        diffField,
        keymap.of([
          ...closeBracketsKeymap,
          ...defaultKeymap,
          ...historyKeymap,
          ...foldKeymap,
          ...searchKeymap,
          ...completionKeymap,
          indentWithTab
        ]),
        languageCompartment.of(cmLanguageExtensionFor(lang)),
        themeCompartment.of(themeExtensions(currentTheme)),
        wrapCompartment.of(wrapEnabled ? EditorView.lineWrapping : []),
        readOnlyCompartment.of(EditorState.readOnly.of(false)),
        EditorView.updateListener.of(update => {
          if (update.docChanged) {
            const next = update.state.doc.toString();
            const sel = update.state.selection.main;
            syncTextareaFromEditor(next, sel.from, sel.to);
            if (!isSyncing && typeof onBufferChange === 'function') {
              onBufferChange(next, currentPath);
            }
            scheduleMarkdownPreview();
            scheduleSyntaxValidation();
          } else if (update.selectionSet) {
            const sel = update.state.selection.main;
            syncTextareaFromEditor(update.state.doc.toString(), sel.from, sel.to);
            updateSelectionPillFromState();
          }
          if (update.docChanged || update.selectionSet) {
            updateCursorMeta();
          }
        })
      ]
    });
    view = new EditorView({ state, parent: editorHost });
  }

  function getProjectData() {
    const project = typeof getProject === 'function' ? getProject() : null;
    const files = project?.files && typeof project.files === 'object' ? project.files : null;
    const filePaths = files ? Object.keys(files).sort() : [];
    const assets = Array.isArray(project?.assets) ? project.assets : [];
    const isMultiFile = filePaths.length > 0;
    return { project, files, filePaths, assets, isMultiFile };
  }

  function renderBreadcrumb() {
    const frag = doc.createDocumentFragment();
    const parts = (currentPath || 'index.html').split('/').filter(Boolean);
    parts.forEach((seg, idx) => {
      if (idx > 0) {
        const sep = doc.createElement('span');
        sep.className = 'cw-crumb-sep';
        sep.textContent = '/';
        frag.append(sep);
      }
      const span = doc.createElement('span');
      span.className = idx === parts.length - 1 ? 'cw-crumb-file' : 'cw-crumb-dir';
      span.textContent = seg;
      frag.append(span);
    });
    crumbPathEl.replaceChildren(frag);
    updateCursorMeta();
    updateDiffNavUI();
  }

  function renderTabs(filePaths, isMultiFile) {
    if (currentAssetId) {
      const frag = doc.createDocumentFragment();
      const tab = doc.createElement('div');
      tab.className = 'cw-tab is-active';
      tab.setAttribute('role', 'tab');
      tab.setAttribute('aria-selected', 'true');
      const btn = doc.createElement('button');
      btn.type = 'button';
      btn.className = 'cw-tab-btn';
      const badge = fileBadgeInfo(currentPath);
      const badgeEl = doc.createElement('span');
      badgeEl.className = 'cw-file-badge ' + badge.cls;
      badgeEl.textContent = badge.text;
      const nameEl = doc.createElement('span');
      nameEl.className = 'cw-tab-name';
      nameEl.textContent = currentPath;
      btn.append(badgeEl, nameEl);
      tab.append(btn);
      frag.append(tab);
      tabsEl.replaceChildren(frag);
      return;
    }

    if (!isMultiFile) {
      openTabs = [currentPath || 'index.html'];
    } else {
      openTabs = openTabs.filter(p => filePaths.includes(p));
      if (currentPath && filePaths.includes(currentPath) && !openTabs.includes(currentPath)) {
        openTabs.push(currentPath);
      }
      if (!openTabs.length && filePaths.length) openTabs.push(filePaths[0]);
    }

    const frag = doc.createDocumentFragment();
    for (const tabPath of openTabs) {
      const active = tabPath === currentPath;
      const hasDiff = diffsByPath.has(tabPath);
      const tab = doc.createElement('div');
      tab.className = 'cw-tab' + (active ? ' is-active' : '') + (hasDiff ? ' has-diff' : '');
      tab.setAttribute('role', 'tab');
      tab.setAttribute('aria-selected', String(active));
      tab.setAttribute('data-cw-tab', tabPath);

      const btn = doc.createElement('button');
      btn.type = 'button';
      btn.className = 'cw-tab-btn';
      const badge = fileBadgeInfo(tabPath);
      const badgeEl = doc.createElement('span');
      badgeEl.className = 'cw-file-badge ' + badge.cls;
      badgeEl.textContent = badge.text;
      const nameEl = doc.createElement('span');
      nameEl.className = 'cw-tab-name';
      nameEl.textContent = tabPath.split('/').pop();
      btn.title = tabPath;
      btn.append(badgeEl, nameEl);
      if (hasDiff) {
        const dot = doc.createElement('span');
        dot.className = 'cw-diff-dot';
        dot.title = '含 AI 改动标记';
        btn.append(dot);
      }
      btn.addEventListener?.('click', () => openFile(tabPath));
      tab.append(btn);

      if (isMultiFile && openTabs.length > 1) {
        const closeBtn = doc.createElement('button');
        closeBtn.type = 'button';
        closeBtn.className = 'cw-tab-close';
        closeBtn.title = '关闭标签';
        closeBtn.setAttribute('aria-label', '关闭 ' + tabPath);
        closeBtn.append(createSvgIcon(doc, 'close', 'cw-icon xs'));
        closeBtn.addEventListener?.('click', e => {
          e.stopPropagation?.();
          const idx = openTabs.indexOf(tabPath);
          openTabs = openTabs.filter(p => p !== tabPath);
          if (tabPath === currentPath && openTabs.length) {
            openFile(openTabs[Math.max(0, idx - 1)]);
          } else {
            renderTabs(filePaths, isMultiFile);
          }
        });
        tab.append(closeBtn);
      }
      frag.append(tab);
    }
    tabsEl.replaceChildren(frag);
  }

  function closeInlineForm() {
    pendingDeletePath = '';
    inlineForm.hidden = true;
    inlineForm.replaceChildren();
  }

  function showInlineInput({ initialValue = '', placeholder = '', onConfirm }) {
    pendingDeletePath = '';
    const input = doc.createElement('input');
    input.type = 'text';
    input.className = 'cw-inline-input';
    input.value = initialValue;
    input.placeholder = placeholder;
    input.setAttribute('aria-label', placeholder);

    const okBtn = doc.createElement('button');
    okBtn.type = 'button';
    okBtn.className = 'cw-inline-btn primary';
    okBtn.textContent = '确定';

    const cancelBtn = doc.createElement('button');
    cancelBtn.type = 'button';
    cancelBtn.className = 'cw-inline-btn';
    cancelBtn.textContent = '取消';

    const submit = () => {
      const val = input.value.trim().replace(/^\/+/, '');
      if (!val) { closeInlineForm(); return; }
      closeInlineForm();
      onConfirm(val);
    };

    okBtn.addEventListener?.('click', submit);
    cancelBtn.addEventListener?.('click', closeInlineForm);
    input.addEventListener?.('keydown', e => {
      if (e.key === 'Enter') { e.preventDefault?.(); submit(); }
      else if (e.key === 'Escape') { e.preventDefault?.(); closeInlineForm(); }
    });

    inlineForm.replaceChildren(input, okBtn, cancelBtn);
    inlineForm.hidden = false;
    input.focus?.();
    input.select?.();
  }

  function showDeleteConfirm(targetPath) {
    pendingDeletePath = targetPath;
    const msg = doc.createElement('span');
    msg.className = 'cw-inline-msg';
    msg.textContent = `删除 ${targetPath.split('/').pop()}？`;
    const okBtn = doc.createElement('button');
    okBtn.type = 'button';
    okBtn.className = 'cw-inline-btn danger';
    okBtn.textContent = '确认删除';
    const cancelBtn = doc.createElement('button');
    cancelBtn.type = 'button';
    cancelBtn.className = 'cw-inline-btn';
    cancelBtn.textContent = '取消';
    okBtn.addEventListener?.('click', () => {
      const p = pendingDeletePath;
      closeInlineForm();
      if (p) onDeleteFile?.(p);
    });
    cancelBtn.addEventListener?.('click', closeInlineForm);
    inlineForm.replaceChildren(msg, okBtn, cancelBtn);
    inlineForm.hidden = false;
  }

  function renderTree(project, files, filePaths, assets, isMultiFile) {
    importFilesBtn.hidden = typeof onImportProjectFiles !== 'function';
    newFileBtn.hidden = typeof onCreateFile !== 'function';
    renameFileBtn.hidden = !isMultiFile || Boolean(currentAssetId) || typeof onRenameFile !== 'function';
    deleteFileBtn.hidden = !isMultiFile || Boolean(currentAssetId) || typeof onDeleteFile !== 'function' || filePaths.length <= 1;

    const frag = doc.createDocumentFragment();
    if (isMultiFile) {
      sideTitle.textContent = `工程文件 (${filePaths.length + assets.length})`;
      const tree = buildDirectoryTree(filePaths);
      const renderNode = (node, depth) => {
        for (const child of node.children) {
          if (child.type === 'dir') {
            const collapsed = collapsedDirs.has(child.path);
            const row = doc.createElement('button');
            row.type = 'button';
            row.className = 'cw-tree-row cw-tree-dir';
            row.style.paddingLeft = `${10 + depth * 14}px`;
            row.append(
              createSvgIcon(doc, collapsed ? 'chevronRight' : 'chevronDown', 'cw-icon xs'),
              createSvgIcon(doc, 'folder', 'cw-icon sm'),
              Object.assign(doc.createElement('span'), { className: 'cw-tree-name', textContent: child.name })
            );
            row.addEventListener?.('click', () => {
              if (collapsedDirs.has(child.path)) collapsedDirs.delete(child.path);
              else collapsedDirs.add(child.path);
              renderTree(project, files, filePaths, assets, isMultiFile);
            });
            frag.append(row);
            if (!collapsed) renderNode(child, depth + 1);
          } else {
            const active = !currentAssetId && child.path === currentPath;
            const hasDiff = diffsByPath.has(child.path);
            const badge = fileBadgeInfo(child.path);
            const row = doc.createElement('button');
            row.type = 'button';
            row.className = 'cw-tree-row cw-tree-file' + (active ? ' is-active' : '');
            row.setAttribute('data-cw-file', child.path);
            row.style.paddingLeft = `${16 + depth * 14}px`;
            const b = doc.createElement('span');
            b.className = 'cw-file-badge ' + badge.cls;
            b.textContent = badge.text;
            const name = doc.createElement('span');
            name.className = 'cw-tree-name';
            name.textContent = child.name;
            row.title = child.path;
            row.append(b, name);
            if (hasDiff) {
              const dot = doc.createElement('span');
              dot.className = 'cw-diff-dot';
              row.append(dot);
            }
            row.addEventListener?.('click', () => openFile(child.path));
            frag.append(row);
          }
        }
      };
      renderNode(tree, 0);
    } else {
      sideTitle.textContent = assets.length ? `单文件结构 + ${assets.length} 资料` : '单文件结构';
      const src = getValue() || project?.source || '';
      const segments = sourceFiles(src).files || [];
      for (const seg of segments) {
        const badge = fileBadgeInfo(seg.path);
        const row = doc.createElement('button');
        row.type = 'button';
        row.className = 'cw-tree-row cw-tree-file' + (!currentAssetId && seg.path === currentPath ? ' is-active' : '');
        row.setAttribute('data-cw-segment', seg.path);
        row.style.paddingLeft = '12px';
        const b = doc.createElement('span');
        b.className = 'cw-file-badge ' + badge.cls;
        b.textContent = badge.text;
        const name = doc.createElement('span');
        name.className = 'cw-tree-name';
        name.textContent = seg.path;
        const size = doc.createElement('span');
        size.className = 'cw-tree-size';
        size.textContent = `${Math.max(0, seg.end - seg.start)}`;
        row.append(b, name, size);
        row.addEventListener?.('click', () => {
          currentAssetId = '';
          applyMarkdownLayout();
          jumpToOffset(seg.start, seg.tag ? Math.min(seg.end, seg.start + 120) : seg.start);
        });
        frag.append(row);
      }
    }

    // 工程资料区（Excel / Word / PPT / PDF / 音视频 / 图片）
    if (assets.length) {
      const sec = doc.createElement('div');
      sec.className = 'cw-tree-section';
      sec.textContent = `工程资料 (${assets.length})`;
      frag.append(sec);
      for (const asset of assets) {
        const active = currentAssetId === asset.id;
        const badge = fileBadgeInfo(asset.name, asset.mime);
        const row = doc.createElement('button');
        row.type = 'button';
        row.className = 'cw-tree-row cw-tree-file cw-tree-asset' + (active ? ' is-active' : '');
        row.setAttribute('data-cw-asset', asset.id);
        row.style.paddingLeft = '12px';
        const b = doc.createElement('span');
        b.className = 'cw-file-badge ' + badge.cls;
        b.textContent = badge.text;
        const name = doc.createElement('span');
        name.className = 'cw-tree-name';
        name.textContent = asset.name;
        row.title = `${asset.name} (${asset.mime})`;
        row.append(b, name);
        row.addEventListener?.('click', () => openAsset(asset));
        frag.append(row);
      }
    }

    treeEl.replaceChildren(frag);
  }

  function openAsset(asset) {
    if (!asset) return;
    currentAssetId = asset.id;
    currentPath = asset.name;
    const { project, files, filePaths, assets, isMultiFile } = getProjectData();
    applyMarkdownLayout();
    renderTabs(filePaths, isMultiFile);
    renderTree(project, files, filePaths, assets, isMultiFile);
    renderBreadcrumb();
    updateSyntaxBadge({ ok: true, language: 'text', errors: [] });
    renderRichAssetPreview(asset).catch(() => {});
  }

  function jumpToOffset(from, to = from) {
    if (!view) return;
    const max = view.state.doc.length;
    const a = Math.max(0, Math.min(from, max));
    const b = Math.max(a, Math.min(to, max));
    view.dispatch({
      selection: { anchor: a, head: b },
      effects: EditorView.scrollIntoView(a, { y: 'center' })
    });
    view.focus();
  }

  function applyLineHighlight(lineStart, lineEnd) {
    if (!view) return;
    if (!lineStart || lineStart < 1) {
      view.dispatch({ effects: setHighlightLinesEffect.of(null) });
      return;
    }
    const total = view.state.doc.lines;
    const startLine = Math.max(1, Math.min(lineStart, total));
    const endLine = Math.max(startLine, Math.min(lineEnd || startLine, total));
    const lineObj = view.state.doc.line(startLine);
    view.dispatch({
      selection: { anchor: lineObj.from },
      effects: [
        setHighlightLinesEffect.of({ lineStart: startLine, lineEnd: endLine }),
        EditorView.scrollIntoView(lineObj.from, { y: 'center' })
      ]
    });
  }

  function setValue(text) {
    const next = String(text ?? '');
    currentContent = next;
    syncTextareaFromEditor(next);
    if (view) {
      const prev = view.state.doc.toString();
      if (prev !== next) {
        isSyncing = true;
        try {
          view.dispatch({ changes: { from: 0, to: prev.length, insert: next } });
        } finally {
          isSyncing = false;
        }
      }
    }
    if (isMarkdownPath(currentPath) && mdMode !== 'source' && !currentAssetId) renderMarkdownPreview();
    runSyntaxValidationNow();
    updateCursorMeta();
  }

  function getValue() {
    if (view) return view.state.doc.toString();
    return textarea ? String(textarea.value || '') : currentContent;
  }

  function setLanguageForPath(path) {
    if (!view) return;
    const lang = detectLanguage(path);
    view.dispatch({
      effects: languageCompartment.reconfigure(cmLanguageExtensionFor(lang))
    });
  }

  function openFile(path, opts = {}) {
    const { project, files, filePaths, assets, isMultiFile } = getProjectData();
    // 支持按 asset id 或文件名打开非代码工程资料
    const matchedAsset = assets.find(a => a.id === path || a.name === path);
    if (matchedAsset && !(isMultiFile && files && Object.hasOwn(files, path))) {
      openAsset(matchedAsset);
      return;
    }

    currentAssetId = '';
    const targetPath = path || currentPath || (isMultiFile ? filePaths[0] : (project?.name || 'index.html'));
    const pathChanged = targetPath !== currentPath;
    currentPath = targetPath;

    if (pathChanged && typeof onSelectFile === 'function') {
      onSelectFile(targetPath);
    }

    if (isMultiFile && files && Object.hasOwn(files, targetPath)) {
      if (!openTabs.includes(targetPath)) openTabs.push(targetPath);
      setValue(files[targetPath]);
    } else if (!isMultiFile && project?.source != null) {
      setValue(textarea?.value || project.source);
    }

    setLanguageForPath(targetPath);

    if (isMarkdownPath(targetPath)) {
      if (opts.mode && ['preview', 'split', 'source'].includes(opts.mode)) {
        mdMode = opts.mode;
      } else if (opts.lineStart) {
        mdMode = 'source';
      } else if (pathChanged) {
        mdMode = 'preview';
      }
    }

    applyMarkdownLayout();
    renderTabs(filePaths, isMultiFile);
    renderTree(project, files, filePaths, assets, isMultiFile);
    renderBreadcrumb();
    runSyntaxValidationNow();

    if (opts.lineStart) {
      applyLineHighlight(opts.lineStart, opts.lineEnd || opts.lineStart);
    }
  }

  function refresh() {
    if (destroyed) return;
    const { project, files, filePaths, assets, isMultiFile } = getProjectData();
    if (currentAssetId) {
      const stillThere = assets.find(a => a.id === currentAssetId);
      if (stillThere) {
        renderTree(project, files, filePaths, assets, isMultiFile);
        return;
      }
      currentAssetId = '';
    }
    const activeFromHost = typeof getActiveFile === 'function' ? getActiveFile() : null;
    const nextPath = isMultiFile
      ? (activeFromHost && Object.hasOwn(files, activeFromHost)
          ? activeFromHost
          : (currentPath && Object.hasOwn(files, currentPath)
              ? currentPath
              : (Object.hasOwn(files, 'index.html') ? 'index.html' : filePaths[0])))
      : (activeFromHost || project?.name || 'index.html');

    const pathChanged = nextPath !== currentPath;
    currentPath = nextPath;

    const hostText = isMultiFile && files && Object.hasOwn(files, nextPath)
      ? files[nextPath]
      : (textarea ? textarea.value : (project?.source || ''));

    if (hostText !== getValue()) setValue(hostText);
    setLanguageForPath(currentPath);
    setTheme(resolveThemeMode());

    if (isMarkdownPath(currentPath) && pathChanged) {
      mdMode = 'preview';
    }
    applyMarkdownLayout();
    renderTabs(filePaths, isMultiFile);
    renderTree(project, files, filePaths, assets, isMultiFile);
    renderBreadcrumb();
    runSyntaxValidationNow();
  }

  // ─── AI Diff API：recordFileBaseline / applyAIDiff / clearDiffMarkers ───
  function recordFileBaseline(path, content) {
    const key = path || currentPath || 'index.html';
    const text = content !== undefined
      ? String(content)
      : (key === currentPath ? getValue() : String(getProjectData().files?.[key] ?? getProjectData().project?.source ?? ''));
    baselinesByPath.set(key, text);
    return text;
  }

  function applyAIDiff(path, before, after) {
    const key = path || currentPath || 'index.html';
    const baseText = before !== undefined ? String(before) : (baselinesByPath.get(key) ?? '');
    const nextText = after !== undefined ? String(after) : getValue();
    const diffData = computeCodeDiffHunks(baseText, nextText);
    if (diffData.hunks.length) {
      diffsByPath.set(key, diffData);
      diffHunkCursor = 0;
    } else {
      diffsByPath.delete(key);
    }
    if (key === currentPath && !currentAssetId) {
      if (nextText !== getValue()) setValue(nextText);
      updateDiffNavUI();
    }
    const { project, files, filePaths, assets, isMultiFile } = getProjectData();
    renderTabs(filePaths, isMultiFile);
    renderTree(project, files, filePaths, assets, isMultiFile);
    return diffData;
  }

  function clearDiffMarkers(path) {
    if (path) {
      diffsByPath.delete(path);
      baselinesByPath.delete(path);
    } else {
      diffsByPath.clear();
      baselinesByPath.clear();
    }
    diffHunkCursor = 0;
    updateDiffNavUI();
    const { project, files, filePaths, assets, isMultiFile } = getProjectData();
    renderTabs(filePaths, isMultiFile);
    renderTree(project, files, filePaths, assets, isMultiFile);
  }

  function jumpDiffHunk(delta) {
    const diffData = diffsByPath.get(currentPath);
    if (!diffData?.hunks?.length) return null;
    const total = diffData.hunks.length;
    diffHunkCursor = ((diffHunkCursor + delta) % total + total) % total;
    const hunk = diffData.hunks[diffHunkCursor];
    if (isMarkdownPath(currentPath) && mdMode === 'preview') setMarkdownMode('source');
    applyLineHighlight(hunk.lineStart, hunk.lineEnd);
    return hunk;
  }

  function formatCurrent() {
    if (currentAssetId) return { changed: false, value: '' };
    const before = getValue();
    const after = formatSourceCode(before, currentPath);
    const changed = after !== before;
    if (changed) {
      setValue(after);
      onBufferChange?.(after, currentPath);
    }
    return { changed, value: after };
  }

  function findNext(query, dir = 1, reset = false) {
    const q = String(query || '');
    if (!q || currentAssetId) {
      lastFindQuery = '';
      lastFindPos = -1;
      return { total: 0, index: 0, from: -1, to: -1 };
    }
    const text = getValue();
    const hay = text.toLowerCase();
    const needle = q.toLowerCase();
    const positions = [];
    let idx = hay.indexOf(needle);
    while (idx !== -1 && positions.length < 5000) {
      positions.push(idx);
      idx = hay.indexOf(needle, idx + needle.length);
    }
    if (!positions.length) {
      return { total: 0, index: 0, from: -1, to: -1 };
    }
    let pick = 0;
    if (reset || q !== lastFindQuery || lastFindPos < 0) {
      pick = 0;
    } else if (dir < 0) {
      const prev = positions.filter(p => p < lastFindPos);
      pick = prev.length ? prev.length - 1 : positions.length - 1;
    } else {
      const nextIdx = positions.findIndex(p => p > lastFindPos);
      pick = nextIdx >= 0 ? nextIdx : 0;
    }
    const from = positions[pick];
    const to = from + needle.length;
    lastFindQuery = q;
    lastFindPos = from;
    if (isMarkdownPath(currentPath) && mdMode === 'preview') setMarkdownMode('source');
    if (view) {
      view.dispatch({
        selection: { anchor: from, head: to },
        effects: EditorView.scrollIntoView(from, { y: 'center' })
      });
    } else if (textarea?.setSelectionRange) {
      textarea.setSelectionRange(from, to);
    }
    updateSelectionPillFromState();
    return { total: positions.length, index: pick + 1, from, to };
  }

  function setWrap(enabled) {
    wrapEnabled = enabled !== false;
    if (view) {
      view.dispatch({
        effects: wrapCompartment.reconfigure(wrapEnabled ? EditorView.lineWrapping : [])
      });
    }
  }

  function getSelectionText() {
    if (view) {
      const sel = view.state.selection.main;
      return view.state.doc.sliceString(sel.from, sel.to);
    }
    if (textarea) {
      const start = textarea.selectionStart || 0;
      const end = textarea.selectionEnd || 0;
      return String(textarea.value || '').slice(start, end);
    }
    return '';
  }

  function setTheme(theme) {
    const resolved = resolveThemeMode(theme === 'auto' ? null : theme);
    if (resolved === currentTheme && root.getAttribute('data-cw-theme') === resolved) return;
    currentTheme = resolved;
    root.setAttribute('data-cw-theme', resolved);
    if (view) {
      view.dispatch({
        effects: themeCompartment.reconfigure(themeExtensions(resolved))
      });
    }
  }

  function focus() {
    if (currentAssetId) {
      richPreview.focus?.();
      return;
    }
    if (isMarkdownPath(currentPath) && mdMode === 'preview') {
      mdPreview.focus?.();
      return;
    }
    if (view) view.focus();
    else textarea?.focus?.();
  }

  // ─── 事件绑定 ───
  sidebarToggleBtn.addEventListener?.('click', () => {
    sidebarCollapsed = !sidebarCollapsed;
    root.classList?.toggle('cw-sidebar-collapsed', sidebarCollapsed);
  });

  formatBtn.addEventListener?.('click', () => formatCurrent());

  mdQuickEditBtn.addEventListener?.('click', () => setMarkdownMode('source'));
  mdQuickSplitBtn.addEventListener?.('click', () => setMarkdownMode('split'));

  syntaxBadgeBtn.addEventListener?.('click', () => {
    if (!lastSyntaxResult?.errors?.length) return;
    const err = lastSyntaxResult.errors[syntaxErrorCursor % lastSyntaxResult.errors.length];
    syntaxErrorCursor = (syntaxErrorCursor + 1) % lastSyntaxResult.errors.length;
    if (isMarkdownPath(currentPath) && mdMode === 'preview') setMarkdownMode('source');
    applyLineHighlight(err.line, err.line);
  });

  diffPrevBtn.addEventListener?.('click', () => jumpDiffHunk(-1));
  diffNextBtn.addEventListener?.('click', () => jumpDiffHunk(1));
  diffClearBtn.addEventListener?.('click', () => clearDiffMarkers(currentPath));

  // 选区浮动胶囊交互
  const submitAskAI = () => {
    if (!activeSelection) return;
    const payload = {
      path: currentPath,
      selectionText: activeSelection.text,
      lineStart: activeSelection.lineStart,
      lineEnd: activeSelection.lineEnd,
      instruction: pillInput.value.trim()
    };
    hideSelectionPill();
    onAskAIModifySelection?.(payload);
  };

  pillAskAIBtn.addEventListener?.('click', () => {
    aiInputExpanded = true;
    pillBtnRow.hidden = true;
    pillFormRow.hidden = false;
    pillInput.focus?.();
  });
  pillSubmitBtn.addEventListener?.('click', submitAskAI);
  pillCancelBtn.addEventListener?.('click', () => hideSelectionPill());
  pillInput.addEventListener?.('keydown', e => {
    if (e.key === 'Enter') { e.preventDefault?.(); submitAskAI(); }
    else if (e.key === 'Escape') { e.preventDefault?.(); hideSelectionPill(); }
  });
  pillQuoteBtn.addEventListener?.('click', () => {
    const sel = activeSelection;
    hideSelectionPill();
    if (sel) onQuoteSelection?.(sel.text, currentPath, { lineStart: sel.lineStart, lineEnd: sel.lineEnd });
  });

  // 侧边栏按钮
  importFilesBtn.addEventListener?.('click', () => {
    onImportProjectFiles?.();
  });

  newFileBtn.addEventListener?.('click', () => {
    showInlineInput({
      placeholder: '新建路径，如 src/app.js 或 notes.md',
      onConfirm: newPath => {
        onCreateFile?.(newPath);
        refresh();
      }
    });
  });

  renameFileBtn.addEventListener?.('click', () => {
    if (!currentPath || currentAssetId) return;
    showInlineInput({
      initialValue: currentPath,
      placeholder: '输入新的文件路径',
      onConfirm: newPath => {
        if (newPath !== currentPath) {
          const old = currentPath;
          onRenameFile?.(old, newPath);
          openTabs = openTabs.map(t => (t === old ? newPath : t));
          currentPath = newPath;
          refresh();
        }
      }
    });
  });

  deleteFileBtn.addEventListener?.('click', () => {
    if (!currentPath || currentAssetId) return;
    showDeleteConfirm(currentPath);
  });

  // 初始挂载
  const initData = getProjectData();
  currentPath = (typeof getActiveFile === 'function' ? getActiveFile() : null)
    || (initData.isMultiFile ? (Object.hasOwn(initData.files, 'index.html') ? 'index.html' : initData.filePaths[0]) : (initData.project?.name || 'index.html'));
  const initText = initData.isMultiFile && initData.files && Object.hasOwn(initData.files, currentPath)
    ? initData.files[currentPath]
    : (textarea ? String(textarea.value || '') : String(initData.project?.source || ''));
  syncTextareaFromEditor(initText);
  mountEditor(initText, detectLanguage(currentPath));
  applyMarkdownLayout();
  renderTabs(initData.filePaths, initData.isMultiFile);
  renderTree(initData.project, initData.files, initData.filePaths, initData.assets, initData.isMultiFile);
  renderBreadcrumb();
  runSyntaxValidationNow();

  function destroy() {
    if (destroyed) return;
    destroyed = true;
    if (mdDebounceTimer) { clearTimeout(mdDebounceTimer); mdDebounceTimer = null; }
    if (syntaxDebounceTimer) { clearTimeout(syntaxDebounceTimer); syntaxDebounceTimer = null; }
    if (view) { view.destroy(); view = null; }
    root.remove?.();
    if (textarea) {
      textarea.classList?.remove('cw-legacy-textarea');
      textarea.hidden = false;
    }
  }

  return {
    refresh,
    openFile,
    getValue,
    setValue,
    formatCurrent,
    findNext,
    setWrap,
    getSelectionText,
    setTheme,
    focus,
    destroy,
    recordFileBaseline,
    applyAIDiff,
    clearDiffMarkers,
    getSyntaxStatus: () => lastSyntaxResult,
    getMode: () => mdMode,
    setMode: setMarkdownMode,
    getActivePath: () => currentPath,
    element: root,
    quoteSelection: () => onQuoteSelection?.(getSelectionText(), currentPath),
    preview: () => onPreview?.()
  };
}
