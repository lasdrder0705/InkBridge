// 工程全格式文件离线解码器（纯同步 JS + fflate 解压 OOXML，音视频/PDF/OCR 通过 native('decodeFile') 桥接）。
// 严禁 innerHTML 与动态代码执行，100% 兼容离线严格 CSP。
import { strFromU8, unzipSync } from 'fflate';
import { native } from './bridge.js';

const MAX_DECODE_ROWS = 400;
const MAX_DECODE_COLS = 60;
const MAX_TEXT_CHARS = 36000;

const decodeCache = new Map();
const MAX_CACHE_ENTRIES = 32;

function cacheGet(key) {
  if (!decodeCache.has(key)) return null;
  const val = decodeCache.get(key);
  decodeCache.delete(key);
  decodeCache.set(key, val);
  return val;
}

function cacheSet(key, value) {
  if (decodeCache.size >= MAX_CACHE_ENTRIES) {
    const oldest = decodeCache.keys().next().value;
    if (oldest !== undefined) decodeCache.delete(oldest);
  }
  decodeCache.set(key, value);
}

function extOf(name = '') {
  const s = String(name || '').trim().toLowerCase();
  const dot = s.lastIndexOf('.');
  return dot >= 0 ? s.slice(dot + 1) : '';
}

function decodeXmlEntities(str) {
  return String(str || '')
    .replace(/&#x([0-9a-fA-F]+);/g, (_, hex) => {
      const code = parseInt(hex, 16);
      return Number.isFinite(code) ? String.fromCodePoint(code) : '';
    })
    .replace(/&#(\d+);/g, (_, dec) => {
      const code = parseInt(dec, 10);
      return Number.isFinite(code) ? String.fromCodePoint(code) : '';
    })
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&apos;/g, "'")
    .replace(/&amp;/g, '&');
}

function colLettersToIndex(ref) {
  const m = /^([A-Za-z]+)/.exec(String(ref || ''));
  if (!m) return -1;
  const letters = m[1].toUpperCase();
  let col = 0;
  for (let i = 0; i < letters.length; i++) {
    col = col * 26 + (letters.charCodeAt(i) - 64);
  }
  return col - 1;
}

function unzipSafe(bytes) {
  if (!(bytes instanceof Uint8Array) || !bytes.length) {
    throw new Error('文件数据为空或格式无效。');
  }
  try {
    return unzipSync(bytes);
  } catch {
    throw new Error('无法解压 OOXML 文档包，请确认文件未加密且未损坏。');
  }
}

function readZipText(entries, targetPath) {
  const norm = String(targetPath || '').replace(/^\/+/, '');
  const exact = entries[norm];
  if (exact) return strFromU8(exact);
  const lower = norm.toLowerCase();
  for (const [k, v] of Object.entries(entries)) {
    if (k.toLowerCase() === lower) return strFromU8(v);
  }
  return null;
}

function parseXmlAttr(tag, attrName) {
  const re = new RegExp(`\\b${attrName}\\s*=\\s*(?:"([^"]*)"|'([^']*)')`, 'i');
  const m = re.exec(tag);
  return m ? decodeXmlEntities(m[1] ?? m[2] ?? '') : '';
}

function clampText(text, max = MAX_TEXT_CHARS) {
  const s = String(text || '');
  return s.length > max ? s.slice(0, max) + '\n…（内容较长已截断）' : s;
}

/** 解码 Excel `.xlsx`（离线解析 sharedStrings、workbook、rels 与多工作表单元格矩阵）。 */
export function decodeXlsx(bytes, { maxRows = MAX_DECODE_ROWS, maxCols = MAX_DECODE_COLS } = {}) {
  const entries = unzipSafe(bytes);
  const sharedStrings = [];
  const ssXml = readZipText(entries, 'xl/sharedStrings.xml');
  if (ssXml) {
    for (const siMatch of ssXml.matchAll(/<si\b[^>]*>([\s\S]*?)<\/si>/gi)) {
      const parts = [];
      for (const tMatch of siMatch[1].matchAll(/<t\b[^>]*>([\s\S]*?)<\/t>/gi)) {
        parts.push(decodeXmlEntities(tMatch[1]));
      }
      sharedStrings.push(parts.join(''));
    }
  }

  // 解析关系映射 rId -> target
  const relMap = new Map();
  const relsXml = readZipText(entries, 'xl/_rels/workbook.xml.rels');
  if (relsXml) {
    for (const m of relsXml.matchAll(/<Relationship\b[^>]*>/gi)) {
      const id = parseXmlAttr(m[0], 'Id');
      const target = parseXmlAttr(m[0], 'Target');
      if (id && target) {
        const clean = target.replace(/^\/+/, '');
        relMap.set(id, clean.startsWith('xl/') ? clean : 'xl/' + clean.replace(/^\.\//, ''));
      }
    }
  }

  // 解析工作表顺序与名称
  const sheetDefs = [];
  const wbXml = readZipText(entries, 'xl/workbook.xml');
  if (wbXml) {
    for (const m of wbXml.matchAll(/<sheet\b[^>]*>/gi)) {
      const name = parseXmlAttr(m[0], 'name') || `工作表 ${sheetDefs.length + 1}`;
      const rId = parseXmlAttr(m[0], 'r:id') || parseXmlAttr(m[0], 'id');
      const sheetId = parseXmlAttr(m[0], 'sheetId');
      const target = relMap.get(rId) || `xl/worksheets/sheet${sheetDefs.length + 1}.xml`;
      sheetDefs.push({ name, target, sheetId });
    }
  }
  if (!sheetDefs.length) {
    const found = Object.keys(entries)
      .filter(k => /^xl\/worksheets\/sheet\d+\.xml$/i.test(k))
      .sort((a, b) => {
        const na = parseInt(a.match(/\d+/)?.[0] || '0', 10);
        const nb = parseInt(b.match(/\d+/)?.[0] || '0', 10);
        return na - nb;
      });
    found.forEach((target, idx) => sheetDefs.push({ name: `Sheet${idx + 1}`, target }));
  }

  const sheets = [];
  const textBlocks = [];

  for (const def of sheetDefs) {
    const xml = readZipText(entries, def.target);
    if (!xml) continue;
    const rows = [];
    let totalRows = 0;
    let maxColSeen = 0;
    let truncated = false;

    for (const rowMatch of xml.matchAll(/<row\b[^>]*>([\s\S]*?)<\/row>/gi)) {
      totalRows++;
      if (rows.length >= maxRows) {
        truncated = true;
        continue;
      }
      const rowValues = [];
      let nextCol = 0;
      for (const cellMatch of rowMatch[1].matchAll(/<c\b([^>]*?)(?:\/>|>([\s\S]*?)<\/c>)/gi)) {
        const attrs = cellMatch[1] || '';
        const body = cellMatch[2] || '';
        const ref = parseXmlAttr('<c ' + attrs + '>', 'r');
        const type = parseXmlAttr('<c ' + attrs + '>', 't');
        const colIdx = ref ? colLettersToIndex(ref) : nextCol;
        if (colIdx < 0 || colIdx >= maxCols) {
          nextCol = Math.max(nextCol + 1, colIdx + 1);
          continue;
        }
        nextCol = colIdx + 1;
        let val = '';
        if (type === 's') {
          const vMatch = /<v\b[^>]*>([\s\S]*?)<\/v>/i.exec(body);
          const idx = vMatch ? parseInt(vMatch[1].trim(), 10) : -1;
          val = Number.isInteger(idx) && idx >= 0 && idx < sharedStrings.length ? sharedStrings[idx] : '';
        } else if (type === 'inlineStr') {
          const parts = [];
          for (const tm of body.matchAll(/<t\b[^>]*>([\s\S]*?)<\/t>/gi)) {
            parts.push(decodeXmlEntities(tm[1]));
          }
          val = parts.join('');
        } else if (type === 'b') {
          const vMatch = /<v\b[^>]*>([\s\S]*?)<\/v>/i.exec(body);
          val = vMatch && vMatch[1].trim() === '1' ? 'TRUE' : 'FALSE';
        } else {
          const vMatch = /<v\b[^>]*>([\s\S]*?)<\/v>/i.exec(body);
          val = vMatch ? decodeXmlEntities(vMatch[1].trim()) : '';
        }
        while (rowValues.length < colIdx) rowValues.push('');
        rowValues[colIdx] = val;
        if (colIdx + 1 > maxColSeen) maxColSeen = colIdx + 1;
      }
      if (rowValues.some(c => c !== '')) rows.push(rowValues);
    }

    // 统一补齐列宽
    const normalizedRows = rows.map(r => {
      const padded = r.slice(0, maxColSeen);
      while (padded.length < maxColSeen) padded.push('');
      return padded;
    });

    sheets.push({
      name: def.name,
      rows: normalizedRows,
      rowCount: totalRows,
      colCount: maxColSeen,
      truncated
    });

    const previewLines = normalizedRows.slice(0, 60).map(r => r.join('\t')).join('\n');
    textBlocks.push(`## 工作表：${def.name}（${totalRows} 行 × ${maxColSeen} 列）\n${previewLines}`);
  }

  return {
    ok: true,
    format: 'xlsx',
    kind: 'table',
    sheets,
    sheetCount: sheets.length,
    text: clampText(textBlocks.join('\n\n')),
    summary: `Excel 工作簿 · ${sheets.length} 个工作表（${sheets.map(s => `${s.name}:${s.rowCount}行`).join('，')}）`
  };
}

/** 解码 Word `.docx`（离线解析段落、标题层级与表格矩阵）。 */
export function decodeDocx(bytes) {
  const entries = unzipSafe(bytes);
  const docXml = readZipText(entries, 'word/document.xml');
  if (!docXml) throw new Error('Word 文档缺少 word/document.xml 正文。');

  const bodyMatch = /<w:body\b[^>]*>([\s\S]*?)<\/w:body>/i.exec(docXml);
  const bodyXml = bodyMatch ? bodyMatch[1] : docXml;

  const extractParagraphText = (pXml) => {
    const withBreaks = pXml
      .replace(/<w:tab\b[^>]*\/>/gi, '\t')
      .replace(/<w:(?:br|cr)\b[^>]*\/>/gi, '\n');
    const runs = [];
    for (const m of withBreaks.matchAll(/<w:t\b[^>]*>([\s\S]*?)<\/w:t>/gi)) {
      runs.push(decodeXmlEntities(m[1]));
    }
    return runs.join('').replace(/\u00a0/g, ' ').trim();
  };

  const blocks = [];
  const paragraphs = [];
  const tables = [];

  // 按文档顺序提取顶级 <w:p> 和 <w:tbl>
  const tokenRe = /<w:tbl\b[^>]*>[\s\S]*?<\/w:tbl>|<w:p\b[^>]*>[\s\S]*?<\/w:p>/gi;
  for (const m of bodyXml.matchAll(tokenRe)) {
    const chunk = m[0];
    if (/^<w:tbl\b/i.test(chunk)) {
      const tableRows = [];
      for (const trMatch of chunk.matchAll(/<w:tr\b[^>]*>([\s\S]*?)<\/w:tr>/gi)) {
        const cells = [];
        for (const tcMatch of trMatch[1].matchAll(/<w:tc\b[^>]*>([\s\S]*?)<\/w:tc>/gi)) {
          const cellParas = [];
          for (const cp of tcMatch[1].matchAll(/<w:p\b[^>]*>([\s\S]*?)<\/w:p>/gi)) {
            const t = extractParagraphText(cp[0]);
            if (t) cellParas.push(t);
          }
          cells.push(cellParas.join('\n'));
        }
        if (cells.length) tableRows.push(cells);
      }
      if (tableRows.length) {
        tables.push(tableRows);
        blocks.push({ type: 'table', rows: tableRows });
      }
    } else {
      const text = extractParagraphText(chunk);
      if (!text) continue;
      const styleMatch = /<w:pStyle\b[^>]*w:val="([^"]+)"/i.exec(chunk);
      const style = styleMatch ? styleMatch[1] : '';
      const headingMatch = /(?:heading|标题)\s*(\d)/i.exec(style);
      const level = headingMatch ? Math.min(4, Math.max(1, parseInt(headingMatch[1], 10))) : 0;
      paragraphs.push(text);
      blocks.push({ type: level ? 'heading' : 'paragraph', level, text });
    }
  }

  const textParts = blocks.map(b => {
    if (b.type === 'heading') return '#'.repeat(b.level) + ' ' + b.text;
    if (b.type === 'table') return b.rows.map(r => '| ' + r.join(' | ') + ' |').join('\n');
    return b.text;
  });

  return {
    ok: true,
    format: 'docx',
    kind: 'document',
    paragraphs,
    tables,
    blocks,
    text: clampText(textParts.join('\n\n')),
    summary: `Word 文档 · ${paragraphs.length} 段正文${tables.length ? ` · ${tables.length} 个表格` : ''}`
  };
}

/** 解码 PowerPoint `.pptx`（离线提取每页幻灯片标题、文本要点与演讲者备注）。 */
export function decodePptx(bytes) {
  const entries = unzipSafe(bytes);
  const slidePaths = Object.keys(entries)
    .filter(k => /^ppt\/slides\/slide\d+\.xml$/i.test(k))
    .sort((a, b) => {
      const na = parseInt(a.match(/\d+/)?.[0] || '0', 10);
      const nb = parseInt(b.match(/\d+/)?.[0] || '0', 10);
      return na - nb;
    });

  const extractDrawingLines = (xml) => {
    const lines = [];
    for (const pMatch of xml.matchAll(/<a:p\b[^>]*>([\s\S]*?)<\/a:p>/gi)) {
      const runs = [];
      for (const tMatch of pMatch[1].matchAll(/<a:t\b[^>]*>([\s\S]*?)<\/a:t>/gi)) {
        runs.push(decodeXmlEntities(tMatch[1]));
      }
      const line = runs.join('').trim();
      if (line) lines.push(line);
    }
    return lines;
  };

  const slides = [];
  for (const slidePath of slidePaths) {
    const numMatch = /slide(\d+)\.xml$/i.exec(slidePath);
    const index = numMatch ? parseInt(numMatch[1], 10) : slides.length + 1;
    const xml = readZipText(entries, slidePath) || '';
    const lines = extractDrawingLines(xml);

    // 读取对应演讲者备注
    let notes = '';
    const relsPath = `ppt/slides/_rels/slide${index}.xml.rels`;
    const relsXml = readZipText(entries, relsPath);
    let notesPath = `ppt/notesSlides/notesSlide${index}.xml`;
    if (relsXml) {
      const nm = /Target="([^"]*notesSlide\d+\.xml)"/i.exec(relsXml);
      if (nm) {
        notesPath = 'ppt/' + nm[1].replace(/^(\.\.\/)+/, '').replace(/^\/+/, '');
      }
    }
    const notesXml = readZipText(entries, notesPath);
    if (notesXml) {
      notes = extractDrawingLines(notesXml)
        .filter(l => !/^\d+$/.test(l))
        .join('\n');
    }

    const title = lines[0] || `第 ${index} 页`;
    const bodyLines = lines.length > 1 ? lines.slice(1) : [];
    slides.push({ index, title, lines: bodyLines, allLines: lines, notes });
  }

  const text = clampText(slides.map(s => {
    const head = `### 第 ${s.index} 页 · ${s.title}`;
    const body = s.lines.map(l => '- ' + l).join('\n');
    const note = s.notes ? `\n备注：${s.notes}` : '';
    return [head, body, note].filter(Boolean).join('\n');
  }).join('\n\n'));

  return {
    ok: true,
    format: 'pptx',
    kind: 'presentation',
    slides,
    slideCount: slides.length,
    text,
    summary: `PPT 演示文稿 · 共 ${slides.length} 页幻灯片`
  };
}

/** 解码 CSV / TSV 表格（RFC 4180 兼容，支持引号转义、内嵌逗号与换行、分隔符自动探测）。 */
export function decodeCsvTsv(textOrBytes, { delimiter = '', maxRows = MAX_DECODE_ROWS, maxCols = MAX_DECODE_COLS, formatHint = '' } = {}) {
  const rawText = textOrBytes instanceof Uint8Array
    ? strFromU8(textOrBytes)
    : String(textOrBytes || '');
  const text = rawText.replace(/^\uFEFF/, '');
  const firstLine = text.split(/\r?\n/, 1)[0] || '';
  const delim = delimiter || (
    formatHint === 'tsv' ? '\t'
      : (firstLine.includes('\t') && !firstLine.includes(',') ? '\t' : ',')
  );
  const format = delim === '\t' ? 'tsv' : 'csv';

  const rows = [];
  let row = [];
  let field = '';
  let inQuotes = false;
  let totalRows = 0;
  let truncated = false;

  for (let i = 0; i < text.length; i++) {
    const ch = text[i];
    if (inQuotes) {
      if (ch === '"') {
        if (text[i + 1] === '"') {
          field += '"';
          i++;
        } else {
          inQuotes = false;
        }
      } else {
        field += ch;
      }
      continue;
    }
    if (ch === '"' && !field) {
      inQuotes = true;
      continue;
    }
    if (ch === delim) {
      if (row.length < maxCols) row.push(field.trim());
      field = '';
      continue;
    }
    if (ch === '\r' || ch === '\n') {
      if (ch === '\r' && text[i + 1] === '\n') i++;
      if (row.length < maxCols) row.push(field.trim());
      field = '';
      if (row.some(c => c !== '')) {
        totalRows++;
        if (rows.length < maxRows) rows.push(row);
        else truncated = true;
      }
      row = [];
      continue;
    }
    field += ch;
  }
  if (field !== '' || row.length > 0) {
    if (row.length < maxCols) row.push(field.trim());
    if (row.some(c => c !== '')) {
      totalRows++;
      if (rows.length < maxRows) rows.push(row);
      else truncated = true;
    }
  }

  const colCount = rows.reduce((m, r) => Math.max(m, r.length), 0);
  const normalizedRows = rows.map(r => {
    const padded = r.slice(0, colCount);
    while (padded.length < colCount) padded.push('');
    return padded;
  });
  const headers = normalizedRows[0] || [];
  const plainText = clampText(normalizedRows.slice(0, 80).map(r => r.join('\t')).join('\n'));

  return {
    ok: true,
    format,
    kind: 'table',
    headers,
    rows: normalizedRows,
    sheets: [{ name: format.toUpperCase(), rows: normalizedRows, rowCount: totalRows, colCount, truncated }],
    rowCount: totalRows,
    colCount,
    truncated,
    text: plainText,
    summary: `${format.toUpperCase()} 表格 · ${totalRows} 行 × ${colCount} 列`
  };
}

/** 对旧版二进制 `.xls`（OLE2 BIFF）做优雅离线可读字符串提取与说明。 */
export function decodeLegacyXls(bytes) {
  const arr = bytes instanceof Uint8Array ? bytes : new Uint8Array();
  // 提取可见 UTF-16LE / ASCII 字符串片段供预览参考
  const snippets = [];
  let cur = '';
  for (let i = 0; i < Math.min(arr.length, 262144); i++) {
    const b = arr[i];
    if (b >= 32 && b <= 126) cur += String.fromCharCode(b);
    else {
      if (cur.length >= 4 && !/^(Root Entry|Workbook|SummaryInformation|Microsoft|Biff)/i.test(cur)) {
        snippets.push(cur.trim());
      }
      cur = '';
    }
  }
  const uniq = [...new Set(snippets)].slice(0, 80);
  return {
    ok: true,
    format: 'xls',
    kind: 'table',
    sheets: [{ name: 'XLS 摘要', rows: uniq.map(s => [s]), rowCount: uniq.length, colCount: 1, truncated: false }],
    text: clampText(uniq.join('\n') || '（旧版二进制 .xls 文件，建议另存为 .xlsx 或 .csv 以获取完整单元格矩阵）'),
    summary: '旧版 Excel (.xls) · 已提取可读文本摘要（推荐转为 .xlsx/.csv 获取完整多表矩阵）'
  };
}

function bytesToBase64(bytes) {
  const chunks = [];
  for (let i = 0; i < bytes.length; i += 24576) {
    chunks.push(btoa(String.fromCharCode(...bytes.subarray(i, i + 24576))));
  }
  return chunks.join('');
}

function dataUrlToBytes(url) {
  const comma = String(url || '').indexOf(',');
  if (comma < 0) return null;
  const bin = atob(url.slice(comma + 1).replace(/\s+/g, ''));
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

function dataUrlToBase64(url) {
  const comma = String(url || '').indexOf(',');
  return comma >= 0 ? url.slice(comma + 1).replace(/\s+/g, '') : '';
}

/**
 * 统一文件解码入口：
 * - `.xlsx/.docx/.pptx/.csv/.tsv/.xls` 与纯文本/Markdown/代码全部离线同步解码；
 * - `.pdf`、音频（`.mp3/.wav/.m4a/.flac`）、视频（`.mp4/.mov/.webm`）、图片（`.png/.jpg/.webp`）
 *   调用 `native('decodeFile', ...)`（或传入的 `nativeBridge`）获取原生 PDFKit/Vision OCR/AVFoundation/SenseVoice 解码结果。
 */
export async function decodeProjectFile({
  name = '',
  mime = '',
  bytes = null,
  text = null,
  url = '',
  nativeBridge = null,
  maxFrames = 6,
  maxPages = 24,
  useCache = true
} = {}) {
  const ext = extOf(name);
  const lowerMime = String(mime || '').toLowerCase();
  const rawBytes = bytes instanceof Uint8Array ? bytes : (url ? dataUrlToBytes(url) : null);
  const cacheKey = useCache ? `${name}|${lowerMime}|${rawBytes?.length ?? text?.length ?? 0}` : '';
  if (cacheKey) {
    const hit = cacheGet(cacheKey);
    if (hit) return hit;
  }

  let result;

  // 1. 离线表格 / 文档 / 演示文稿
  if (ext === 'xlsx' || lowerMime.includes('spreadsheetml')) {
    result = decodeXlsx(rawBytes);
  } else if (ext === 'xls' || lowerMime === 'application/vnd.ms-excel') {
    result = decodeLegacyXls(rawBytes);
  } else if (ext === 'docx' || lowerMime.includes('wordprocessingml')) {
    result = decodeDocx(rawBytes);
  } else if (ext === 'pptx' || lowerMime.includes('presentationml')) {
    result = decodePptx(rawBytes);
  } else if (ext === 'csv' || ext === 'tsv' || lowerMime === 'text/csv' || lowerMime === 'text/tab-separated-values') {
    result = decodeCsvTsv(text != null ? text : rawBytes, { formatHint: ext === 'tsv' ? 'tsv' : 'csv' });
  } else if (
    text != null ||
    ['md', 'markdown', 'txt', 'json', 'html', 'htm', 'css', 'js', 'mjs', 'cjs', 'ts', 'tsx', 'jsx', 'vue', 'py', 'xml', 'svg', 'yaml', 'yml'].includes(ext)
  ) {
    const str = text != null ? String(text) : (rawBytes ? strFromU8(rawBytes) : '');
    result = {
      ok: true,
      format: ext || 'text',
      kind: ext === 'md' || ext === 'markdown' ? 'markdown' : 'text',
      text: clampText(str),
      lines: str.split('\n').length,
      summary: `${name || '文本文件'} · ${str.split('\n').length} 行 · ${str.length} 字符`
    };
  } else {
    // 2. 原生解码桥接（PDF / 音频 / 视频 / 图片）
    const kind = (ext === 'pdf' || lowerMime === 'application/pdf') ? 'pdf'
      : (lowerMime.startsWith('audio/') || ['mp3', 'wav', 'm4a', 'flac', 'ogg', 'aac'].includes(ext)) ? 'audio'
      : (lowerMime.startsWith('video/') || ['mp4', 'mov', 'webm', 'm4v'].includes(ext)) ? 'video'
      : (lowerMime.startsWith('image/') || ['png', 'jpg', 'jpeg', 'webp', 'gif', 'bmp', 'avif'].includes(ext)) ? 'image'
      : 'document';

    const bridgeFn = typeof nativeBridge === 'function'
      ? nativeBridge
      : (typeof window !== 'undefined' && window.webkit?.messageHandlers?.lab ? native : null);

    if (bridgeFn) {
      const dataBase64 = url ? dataUrlToBase64(url) : (rawBytes ? bytesToBase64(rawBytes) : '');
      try {
        const res = await bridgeFn('decodeFile', {
          name,
          mime: lowerMime,
          kind,
          dataBase64,
          maxFrames,
          maxPages
        });
        if (res && res.ok !== false) {
          const textOut = [
            res.text || '',
            res.transcript ? `【语音转写】\n${res.transcript}` : '',
            Array.isArray(res.pages) && !res.text
              ? res.pages.map(p => `--- 第 ${p.page} 页 ---\n${p.text || ''}`).join('\n\n')
              : ''
          ].filter(Boolean).join('\n\n');
          result = {
            ok: true,
            format: ext || kind,
            kind,
            nativeDecoded: true,
            text: clampText(textOut),
            transcript: res.transcript || '',
            pages: Array.isArray(res.pages) ? res.pages : [],
            frames: Array.isArray(res.frames) ? res.frames : [],
            metadata: res.metadata || {},
            summary: res.summary || `${name} · 原生已解码（${kind}）`
          };
        } else {
          result = {
            ok: false,
            format: ext || kind,
            kind,
            text: '',
            error: res?.error || '原生解码未能提取内容。',
            summary: `${name} · ${res?.error || '解码未返回正文'}`
          };
        }
      } catch (err) {
        result = {
          ok: false,
          format: ext || kind,
          kind,
          text: '',
          error: err?.message || '原生解码桥接调用失败。',
          summary: `${name} · ${err?.message || '解码失败'}`
        };
      }
    } else {
      const kb = rawBytes ? (rawBytes.length / 1024).toFixed(1) + ' KB' : '未知大小';
      result = {
        ok: true,
        format: ext || kind,
        kind,
        nativeDecoded: false,
        text: '',
        metadata: { byteLength: rawBytes?.length ?? 0, mime: lowerMime },
        summary: `${name}（${kind.toUpperCase()} · ${kb}）· 当前离线环境未连接原生解码桥接`
      };
    }
  }

  if (cacheKey && result?.ok) cacheSet(cacheKey, result);
  return result;
}
