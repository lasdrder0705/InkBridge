import { Inflate, zipSync, strToU8 } from 'fflate';
import { bundleVirtualFiles, injectOfflineAutoMath, normalizeVirtualPath } from './compiler.js';

// This module only processes caller-selected bytes. No DOM, filesystem, fetch, or script execution.
const MiB = 1024 * 1024;
const MAX_HTML = 20 * MiB;
const MAX_ASSET_LIBRARY = 64 * MiB;
const MAX_IMAGE = 8 * MiB;
const MAX_PDF = 16 * MiB;
const MAX_PROJECT_FILE = 24 * MiB;
const MAX_FILES = 512;
const TOKEN = 'inkasset://';
const encoder = new TextEncoder();
const utf8 = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true });
const sizeError = '课件或还原后的 HTML 超过 20 MB，请精简资源后重试。';
const imageError = '单张图片不能超过 8 MB。';
const pdfError = '单个 PDF 文档不能超过 16 MB。';
const missingPrefix = '尚未嵌入的本地图片';
const imageTypes = new Map(Object.entries({
  png: 'image/png', jpg: 'image/jpeg', jpeg: 'image/jpeg', gif: 'image/gif',
  webp: 'image/webp', avif: 'image/avif', bmp: 'image/bmp', ico: 'image/x-icon',
  svg: 'image/svg+xml',
}));
const fontTypes = new Map(Object.entries({
  woff: 'font/woff', woff2: 'font/woff2', ttf: 'font/ttf', otf: 'font/otf',
  eot: 'application/vnd.ms-fontobject',
}));
const extraMimeTypes = new Map(Object.entries({
  html: 'text/html', htm: 'text/html', css: 'text/css',
  js: 'text/javascript', mjs: 'text/javascript', cjs: 'text/javascript',
  ts: 'text/typescript', tsx: 'text/tsx', jsx: 'text/jsx', vue: 'text/x-vue',
  json: 'application/json', md: 'text/markdown', markdown: 'text/markdown',
  txt: 'text/plain', csv: 'text/csv', tsv: 'text/tab-separated-values',
  py: 'text/x-python', xml: 'application/xml', yaml: 'text/yaml', yml: 'text/yaml',
  pdf: 'application/pdf',
  xlsx: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  xls: 'application/vnd.ms-excel',
  docx: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  pptx: 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  mp3: 'audio/mpeg', wav: 'audio/wav', m4a: 'audio/mp4', flac: 'audio/flac',
  ogg: 'audio/ogg', aac: 'audio/aac',
  mp4: 'video/mp4', mov: 'video/quicktime', webm: 'video/webm', m4v: 'video/mp4'
}));
const extensions = new Map([...imageTypes, ...fontTypes].map(([ext, mime]) => [mime, ext]));
extensions.set('image/jpeg', 'jpg');
extensions.set('application/pdf', 'pdf');

export const PROJECT_TEXT_EXTENSIONS = new Set([
  'html', 'htm', 'css', 'js', 'mjs', 'cjs', 'ts', 'tsx', 'jsx', 'vue', 'json', 'svg',
  'md', 'markdown', 'txt', 'csv', 'tsv', 'py', 'xml', 'yaml', 'yml'
]);

/** 归一化工程内文本/代码/Markdown/CSV 文件路径（兼容现有 code 路径与文档类文本文件）。 */
export function normalizeProjectTextPath(raw) {
  const clean = String(raw || '').trim().replace(/\\/g, '/').replace(/^\/+/, '').replace(/^\.\//, '');
  if (!clean || clean.length > 160 || clean.includes('\0') || /[\x00-\x1f:*?"<>|]/.test(clean)) return '';
  const parts = clean.split('/').filter(Boolean);
  if (!parts.length || parts.some(p => p === '.' || p === '..' || p.startsWith('.'))) return '';
  const joined = parts.join('/');
  const ext = joined.includes('.') ? joined.split('.').pop().toLowerCase() : '';
  if (!PROJECT_TEXT_EXTENSIONS.has(ext)) return '';
  // 代码路径保持严格 ASCII（与 compiler.js 一致），文档/数据路径允许中文与空格
  const codeStrict = normalizeVirtualPath(joined);
  if (codeStrict) return codeStrict;
  if (['md', 'markdown', 'txt', 'csv', 'tsv', 'py', 'xml', 'yaml', 'yml'].includes(ext)) {
    if (!/^[\p{L}\p{N}_./ -]+$/u.test(joined)) return '';
    return joined;
  }
  return '';
}

export function detectFileMime(name, fallbackMime = '') {
  const ext = extension(String(name || ''));
  if (imageTypes.has(ext)) return imageTypes.get(ext);
  if (fontTypes.has(ext)) return fontTypes.get(ext);
  if (extraMimeTypes.has(ext)) return extraMimeTypes.get(ext);
  const cleanFallback = String(fallbackMime || '').split(';')[0].trim().toLowerCase();
  if (/^[\w.+-]+\/[\w.+-]+$/.test(cleanFallback)) return cleanFallback;
  return 'application/octet-stream';
}

export function classifyProjectFile(name = '', mime = '') {
  const ext = extension(String(name || ''));
  const m = String(mime || detectFileMime(name)).toLowerCase();
  if (['md', 'markdown'].includes(ext) || m === 'text/markdown') return 'markdown';
  if (['xlsx', 'xls', 'csv', 'tsv'].includes(ext) || m.includes('spreadsheet') || m === 'application/vnd.ms-excel' || m === 'text/csv' || m === 'text/tab-separated-values') return 'table';
  if (ext === 'docx' || m.includes('wordprocessingml')) return 'document';
  if (ext === 'pptx' || m.includes('presentationml')) return 'presentation';
  if (ext === 'pdf' || m === 'application/pdf') return 'pdf';
  if (['mp3', 'wav', 'm4a', 'flac', 'ogg', 'aac'].includes(ext) || m.startsWith('audio/')) return 'audio';
  if (['mp4', 'mov', 'webm', 'm4v'].includes(ext) || m.startsWith('video/')) return 'video';
  if (['png', 'jpg', 'jpeg', 'webp', 'gif', 'avif', 'bmp', 'ico'].includes(ext) || (m.startsWith('image/') && ext !== 'svg')) return 'image';
  if (['html', 'htm', 'css', 'js', 'mjs', 'cjs', 'ts', 'tsx', 'jsx', 'vue', 'json', 'svg', 'py', 'xml', 'yaml', 'yml', 'txt'].includes(ext)) return 'code';
  return 'other';
}

function check(ok, message) {
  if (!ok) throw new Error(message);
}

function bytesOf(text) {
  check(typeof text === 'string' && text.length <= MAX_HTML, sizeError);
  const length = encoder.encode(text).byteLength;
  check(length <= MAX_HTML, sizeError);
  return length;
}

function decode(bytes, name) {
  try {
    return utf8.decode(bytes);
  } catch {
    throw new Error('无法读取“' + name + '”，请使用 UTF-8 编码。');
  }
}

function basename(name) {
  return String(name || '').split(/[/\\]/).pop().replace(/[\x00-\x1f]/g, '').trim();
}

function htmlName(name) {
  return (basename(name).replace(/\.(?:html?|zip)$/i, '') || '未命名课件') + '.html';
}

function extension(path) {
  return path.split('.').pop().toLowerCase();
}

export function assetToken(id) {
  check(typeof id === 'string' && /^a[1-9]\d{0,8}$/.test(id), '资源编号无效。');
  return TOKEN + id;
}

// Keep the original data URL byte-for-byte, including MIME parameters and wrapped payloads.
const dataHead = /data:([\w.+-]+\/[\w.+-]+)(?:;[^,;"'<>\s]{1,120})*;base64,/gi;
function payloadLength(url, start) {
  const body = url.slice(start);
  check(body.length && !/[^A-Za-z0-9+/=\t\r\n ]/.test(body), '内嵌资源的 Base64 数据不完整。');
  const clean = /\s/.test(body) ? body.replace(/\s/g, '') : body;
  const pad = clean.endsWith('==') ? 2 : clean.endsWith('=') ? 1 : 0;
  check(clean.length > pad && clean.length % 4 !== 1 && (!pad || clean.length % 4 === 0)
    && !clean.slice(0, clean.length - pad).includes('='), '内嵌资源的 Base64 数据不完整。');
  return Math.floor(clean.length * 3 / 4) - pad;
}

function validate(project, render) {
  check(project && typeof project.name === 'string' && /\.html?$/i.test(project.name)
    && typeof project.source === 'string' && Array.isArray(project.assets)
    && Array.isArray(project.warnings) && project.warnings.every(w => typeof w === 'string'),
  '课件结构不完整，请重新打开。');
  if (project.files != null) {
    check(typeof project.files === 'object' && !Array.isArray(project.files), '多文件结构无效。');
    const keys = Object.keys(project.files);
    check(keys.length <= MAX_FILES, '多文件数量超过 512 个，请精简工程。');
    let filesBytes = 0;
    for (const k of keys) {
      check(normalizeProjectTextPath(k) === k && typeof project.files[k] === 'string', '虚拟文件路径或内容无效：' + k);
      filesBytes += bytesOf(project.files[k]);
      check(filesBytes <= MAX_HTML, sizeError);
    }
  }
  let size = bytesOf(project.source);
  let library = 0;
  const urls = new Map();
  check(project.assets.length <= MAX_FILES, '资源数量超过 512 个，请精简课件。');
  for (const asset of project.assets) {
    check(asset && typeof asset.name === 'string' && typeof asset.mime === 'string'
      && typeof asset.url === 'string', '资源信息不完整。');
    const token = assetToken(asset.id);
    check(!urls.has(token), '课件中有重复的资源编号。');
    library += asset.url.length;
    check(library <= MAX_ASSET_LIBRARY, '资源库超过 64 MB，请精简附件或图片。');
    const header = new RegExp('^' + dataHead.source, 'i').exec(asset.url);
    check(header && header[1].toLowerCase() === asset.mime.toLowerCase(), '资源类型或本地数据地址无效。');
    const length = payloadLength(asset.url, header[0].length);
    if (asset.mime.toLowerCase().startsWith('image/')) check(length <= MAX_IMAGE, imageError);
    urls.set(token, asset.url);
  }
  const pattern = /inkasset:\/\/[\w-]*/g;
  for (const [token] of project.source.matchAll(pattern)) {
    const url = urls.get(token);
    check(url, '找不到资源“' + token.slice(0, 64) + '”，请检查源码中的资源标记。');
    size += url.length - token.length;
    check(size <= MAX_HTML, sizeError);
  }
  return render ? project.source.replace(pattern, token => urls.get(token)) : project;
}

export function assertProject(project) {
  return validate(project, false);
}

export function materialize(project) {
  return validate(project, true);
}

// AI 验收、手动检查、预览、书架同步和导出共用此入口。在还原素材的基础上幂等注入 100% 离线 KaTeX + window.InkBridgeMath 运行时。
// 不改动 materialize() 的逐字节无损契约。
export function materializeOffline(project, options = { onlyIfNeeded: true }) {
  const html = materialize(project);
  return injectOfflineAutoMath(html, options);
}

// 统计工程规模与大文件分布，帮助大工程（如 48 文件 / 77 万字符）做清晰元数据展示与编辑策略决策。
export function projectStats(project) {
  const files = project?.files && typeof project.files === 'object' ? project.files : null;
  const keys = files ? Object.keys(files).sort() : [];
  const totalChars = keys.length
    ? keys.reduce((sum, k) => sum + String(files[k] || '').length, 0)
    : String(project?.source || '').length;
  const largestFiles = keys
    .map(path => {
      const text = String(files[path] || '');
      return { path, chars: text.length, lines: text.split('\n').length };
    })
    .sort((a, b) => b.chars - a.chars)
    .slice(0, 8);
  return {
    multiFile: keys.length > 0,
    fileCount: keys.length || 1,
    totalChars,
    sourceChars: String(project?.source || '').length,
    isLarge: keys.length >= 12 || totalChars >= 120_000,
    stack: project?.stack || (keys.length ? 'multi-file' : 'single-html'),
    largestFiles
  };
}

// 统一的整页/整文件写入策略：
// - 只读/计划模式禁止所有写入；
// - 新建空白项目允许 write_document 整页写入；
// - 多文件模块化工程始终允许对任意单模块使用 write_file(overwrite: true) 整写与分段 append；
// - 小型单文件工程在显式授权 allowSmallRewrite 时也可安全整页重写，避免超长局部替换摩擦。
export function canWriteDocumentPolicy(project, options = {}) {
  const {
    isBlank = false,
    readOnly = false,
    plan = false,
    allowSmallRewrite = false,
    smallFileThreshold = 24000
  } = options || {};
  if (readOnly || plan) {
    return {
      canWriteWholeDocument: false,
      canOverwriteFiles: false,
      recommendedTool: 'read_file / search_files',
      reason: '当前为只读或计划模式。'
    };
  }
  const multiFile = !!(project?.files && Object.keys(project.files).length);
  if (isBlank) {
    return {
      canWriteWholeDocument: true,
      canOverwriteFiles: true,
      recommendedTool: 'write_document / create_scaffold / write_file',
      reason: '新建空白项目，支持整页写入或直接初始化多文件工程。'
    };
  }
  if (multiFile) {
    return {
      canWriteWholeDocument: false,
      canOverwriteFiles: true,
      recommendedTool: 'write_file(overwrite:true) / replace_lines / replace_in_files / edit_file',
      reason: '多文件工程支持对单个模块文件直接整写（write_file overwrite:true）或按行/跨文件编辑。'
    };
  }
  const sourceLen = String(project?.source || '').length;
  if (allowSmallRewrite && sourceLen <= smallFileThreshold) {
    return {
      canWriteWholeDocument: true,
      canOverwriteFiles: true,
      recommendedTool: 'write_document / replace_lines / edit_file',
      reason: `小型单文件课件（${sourceLen} 字符 ≤ ${smallFileThreshold}），允许整页重写或局部编辑。`
    };
  }
  return {
    canWriteWholeDocument: false,
    canOverwriteFiles: true,
    recommendedTool: 'replace_lines / edit_file / write_file(转多文件)',
    reason: '既有单文件课件优先使用按行编辑或局部替换，也可通过 write_file 拆分为多文件模块。'
  };
}

export function encodeBytesBase64(bytes) {
  check(bytes instanceof Uint8Array, '需要有效的二进制字节数组。');
  const blocks = [];
  for (let i = 0; i < bytes.length; i += 24576) {
    blocks.push(btoa(String.fromCharCode(...bytes.subarray(i, i + 24576))));
  }
  return blocks.join('');
}

export function decodeBase64Bytes(base64) {
  const clean = String(base64 || '').replace(/\s+/g, '');
  check(clean.length > 0, 'Base64 数据为空。');
  const bin = atob(clean);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

export function decodeDataURLBytes(url) {
  const comma = String(url || '').indexOf(',');
  check(comma > 0, '内嵌资源数据地址格式无效。');
  return decodeBase64Bytes(url.slice(comma + 1));
}

function dataURL(mime, bytes) {
  // Use chunks divisible by three so no padding appears between Base64 blocks.
  return 'data:' + mime + ';base64,' + encodeBytesBase64(bytes);
}

export function hasPDFHeader(bytes) {
  if (!(bytes instanceof Uint8Array) || bytes.length < 5) return false;
  const limit = Math.min(bytes.length - 4, 1024);
  for (let i = 0; i < limit; i++) {
    if (bytes[i] === 0x25 && bytes[i + 1] === 0x50 && bytes[i + 2] === 0x44 && bytes[i + 3] === 0x46 && bytes[i + 4] === 0x2d) {
      return true;
    }
  }
  return false;
}

function pdfFileName(name) {
  const leaf = basename(name).replace(/\.pdf$/i, '').replace(/[/\\:*?"<>|\r\n]+/g, ' ').trim();
  return (leaf || '文档').slice(0, 96) + '.pdf';
}

function imageData(name, bytes) {
  check(bytes instanceof Uint8Array && bytes.length, '请选择有效的本地图片。');
  check(bytes.length <= MAX_IMAGE, imageError);
  const head = String.fromCharCode(...bytes.subarray(0, 20));
  let mime;
  if (head.startsWith('\x89PNG\r\n\x1a\n') && head.slice(12, 16) === 'IHDR') mime = 'image/png';
  else if (head.startsWith('\xff\xd8\xff')) mime = 'image/jpeg';
  else if (/^GIF8[79]a/.test(head)) mime = 'image/gif';
  else if (head.startsWith('RIFF') && head.slice(8, 12) === 'WEBP') mime = 'image/webp';
  else if (/^ftypavi[fs]/.test(head.slice(4))) mime = 'image/avif';
  else if (head.startsWith('BM') && bytes.length >= 54) mime = 'image/bmp';
  check(mime, '请使用 PNG、JPEG、GIF、WebP、AVIF 或 BMP 本地图片。');
  return { name: basename(name) || '图片.' + extensions.get(mime), mime, url: dataURL(mime, bytes) };
}

function nextNumber(assets) {
  return assets.reduce((n, a) => Math.max(n, Number(a.id.slice(1)) + 1), 1);
}

export function addImage(project, name, bytes, replaceId = null) {
  assertProject(project);
  const id = replaceId ?? 'a' + nextNumber(project.assets);
  const assets = project.assets.slice();
  const index = replaceId === null ? assets.length : assets.findIndex(a => a.id === replaceId);
  check(index >= 0, '找不到要替换的图片。');
  if (replaceId !== null) check(assets[index].mime.startsWith('image/'), '只能用图片替换图片资源。');
  assets[index] = { id, ...imageData(name, bytes) };
  return { project: assertProject({ ...project, assets }), id, token: assetToken(id) };
}

export function addPDF(project, name, bytes, replaceId = null) {
  assertProject(project);
  check(bytes instanceof Uint8Array && bytes.length > 0, '请提供有效的 PDF 二进制数据。');
  check(bytes.length <= MAX_PDF, pdfError);
  check(hasPDFHeader(bytes), '文件内容不是有效的 PDF 文档（缺少 %PDF- 文件头）。');
  const id = replaceId ?? 'a' + nextNumber(project.assets);
  const assets = project.assets.slice();
  const index = replaceId === null ? assets.length : assets.findIndex(a => a.id === replaceId);
  check(index >= 0, '找不到要替换的 PDF 资源。');
  if (replaceId !== null) check(assets[index].mime.toLowerCase() === 'application/pdf', '只能用 PDF 替换 PDF 资源。');
  const finalName = pdfFileName(name || (replaceId !== null ? assets[index].name : '文档.pdf'));
  assets[index] = { id, name: finalName, mime: 'application/pdf', url: dataURL('application/pdf', bytes) };
  const nextProject = assertProject({ ...project, assets });
  if (project[localImages]) nextProject[localImages] = project[localImages];
  return { project: nextProject, id, token: assetToken(id), name: finalName, byteLength: bytes.length };
}

export function listPDFs(project) {
  if (!project || !Array.isArray(project.assets)) return [];
  return project.assets
    .filter(a => a && typeof a.mime === 'string' && a.mime.toLowerCase() === 'application/pdf')
    .map(a => {
      const comma = a.url.indexOf(',');
      const b64Len = comma >= 0 ? a.url.length - comma - 1 : 0;
      const pad = a.url.endsWith('==') ? 2 : a.url.endsWith('=') ? 1 : 0;
      const byteLength = Math.max(0, Math.floor(b64Len * 3 / 4) - pad);
      return { id: a.id, token: assetToken(a.id), name: a.name, mime: a.mime, byteLength };
    });
}

export function resolveProjectAsset(project, ref, { mimePrefix = '' } = {}) {
  assertProject(project);
  const prefix = String(mimePrefix || '').toLowerCase();
  const candidates = project.assets.filter(a => !prefix || a.mime.toLowerCase().startsWith(prefix));
  if (!candidates.length) return null;
  const query = String(ref || '').trim();
  if (!query) return candidates.at(-1) || null;
  const stripped = query.startsWith(TOKEN) ? query.slice(TOKEN.length) : query;
  const lower = stripped.toLowerCase();
  return (
    candidates.find(a => a.id === stripped) ||
    candidates.find(a => a.name === stripped) ||
    candidates.find(a => a.name.toLowerCase() === lower) ||
    candidates.find(a => a.name.replace(/\.pdf$/i, '').toLowerCase() === lower) ||
    null
  );
}

export function removeAsset(project, id) {
  assertProject(project);
  const idx = project.assets.findIndex(a => a.id === id);
  check(idx >= 0, '找不到要移除的资源。');
  const token = assetToken(id);
  check(!new RegExp(token + '(?![0-9])').test(project.source), '该资源正在 HTML 源码中被引用，请先移除引用后再删除。');
  const assets = project.assets.filter(a => a.id !== id);
  const nextProject = assertProject({ ...project, assets });
  if (project[localImages]) nextProject[localImages] = project[localImages];
  return nextProject;
}

function assetLibrary(previous = []) {
  const assets = previous.slice();
  const byURL = new Map(assets.map(a => [a.url, assetToken(a.id)]));
  let total = assets.reduce((n, a) => n + a.url.length, 0);
  let next = nextNumber(assets);
  function intern(mime, url, name) {
    // Distinct named files must remain independently replaceable, even when their bytes match.
    if (!name && byURL.has(url)) return byURL.get(url);
    total += url.length;
    check(total <= MAX_HTML, sizeError);
    check(assets.length < MAX_FILES, '资源数量超过 512 个，请精简课件。');
    const id = 'a' + next++;
    const token = assetToken(id);
    assets.push({ id, name: name || id + '.' + (extensions.get(mime) || 'bin'), mime, url });
    if (!name) byURL.set(url, token);
    return token;
  }
  function extract(text) {
    const out=[];
    let cursor=0;
    const head=new RegExp(dataHead.source,'gi');
    for (let m; (m=head.exec(text));) {
      let at=m.index-1;
      while(at>=0 && /[ \t\r\n]/.test(text[at]))at--;
      const quote=text[at];
      const quoted=quote==='"' || quote==="'" || quote==='\x60';
      // Keep all legal whitespace *inside* a quoted image while stopping at the
      // attribute boundary for unquoted URLs. Never leave a wrapped tail in source.
      const data=quoted ? /[A-Za-z0-9+/= \t\r\n]+/y : /[A-Za-z0-9+/=]+/y;
      data.lastIndex=head.lastIndex;
      const found=data.exec(text);
      if(!found)continue;
      let end=data.lastIndex;
      if(quoted) {
        // In srcset the density token can include a decimal point. The base64
        // alphabet includes "1x", so inspect the boundary before consuming it.
        const tail=text.slice(head.lastIndex,Math.min(text.length,end+40));
        const descriptor=/\s+(?:\d+(?:\.\d+)?|\.\d+)[wx]\s*(?=,|["'])/i.exec(tail);
        if(descriptor && (tail[descriptor.index+descriptor[0].length]===',' ||
            /srcset\s*=\s*$/i.test(text.slice(Math.max(0,at-25),at)))) end=head.lastIndex+descriptor.index;
      }
      out.push(text.slice(cursor,m.index),intern(m[1].toLowerCase(),text.slice(m.index,end)));
      cursor=end;
      head.lastIndex=end;
    }
    return out.join('')+text.slice(cursor);
  }
  return { assets, intern, extract };
}

// A lexical walk avoids a live HTML parser. Preserve all unmatched source, including inline SVG,
// comments, quoted attributes, scripts and the original whitespace.
function attributes(tag) {
  const list = [];
  const pattern = /([^\s"'<>/=]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'<>]+)))?/g;
  pattern.exec(tag); // tag name
  for (let m; (m = pattern.exec(tag));) {
    const value = m[2] ?? m[3] ?? m[4] ?? '';
    const end = pattern.lastIndex - Number(m[2] != null || m[3] != null);
    list.push({ key: m[1].toLowerCase(), value, start: end - value.length, end, raw: m[0] });
  }
  return list;
}

// Use the import scanner for the editor, so comments, quoted attributes, textarea and
// script literals are skipped in the same way. Positions refer to the untouched source.
export function sourceFiles(html) {
  const files=[{path:'index.html',start:0,end:html.length}],counts={style:0,script:0};
  let insertion=html.length;
  rewriteHTML(html,{
    boundary(pos){insertion=Math.min(insertion,pos)},
    block(tag,raw,start,end){
      const attrs=attributes(raw);
      const get=key=>attrs.find(a=>a.key===key)?.value;
      if(tag==='script'&&(get('src')!=null||!/^($|module$|(?:text|application)\/(?:java|ecma)script$)/i.test((get('type')||'').trim())))return;
      const suffix=tag==='style'?'css':'js';
      const hint=get('data-ink-file');
      const path=validFileName(hint)&&hint.endsWith('.'+suffix)?hint:'inline/'+tag+'-'+(++counts[tag])+'.'+suffix;
      files.push({path,start,end,tag});
    }
  });
  return {files,insertion};
}
export const validFileName=name=>typeof name==='string'&&/^[a-zA-Z0-9_-][a-zA-Z0-9_.-]{0,76}\.(?:css|js)$/.test(name);

function rewriteHTML(html, visit) {
  const out = [];
  const deferred = [];
  const opening = /<!--|<\/(?:body|html)\s*>|<([A-Za-z][\w:-]*)/gi;
  let cursor = 0;
  for (let m; (m = opening.exec(html));) {
    if (m[0].startsWith('</')) {
      visit.boundary?.(m.index);
      if (deferred.length) {
        out.push(html.slice(cursor, m.index), deferred.join('\n'));
        deferred.length = 0;
        cursor = m.index;
      }
      continue;
    }
    if (!m[1]) {
      const end = html.indexOf('-->', opening.lastIndex);
      if (end < 0) break;
      opening.lastIndex = end + 3;
      continue;
    }
    let pos = opening.lastIndex;
    let quote = '';
    for (; pos < html.length; pos++) {
      const ch = html[pos];
      if (quote) {
        if (ch === quote) quote = '';
      } else if (ch === '"' || ch === "'") quote = ch;
      else if (ch === '>') break;
    }
    if (pos === html.length) break;
    const tag = m[1].toLowerCase();
    const raw = html.slice(m.index, ++pos);
    opening.lastIndex = pos;
    let body = '';
    let close = '';
    if (['script', 'style', 'title', 'textarea', 'xmp'].includes(tag)) {
      const closing = new RegExp('</' + tag + '\\s*>', 'ig');
      closing.lastIndex = pos;
      const end = closing.exec(html);
      body = html.slice(pos, end?.index ?? html.length);
      close = end?.[0] || '';
      opening.lastIndex = end ? closing.lastIndex : html.length;
    }
    if (visit.block) {
      if(close&&(tag==='script'||tag==='style'))visit.block(tag,raw,pos,pos+body.length);
      continue;
    }
    if (!['script', 'style', 'base'].includes(tag) && !/\b(?:style|background|poster|src|srcset|href|data)\s*=/i.test(raw)) continue;
    const attrs = attributes(raw);
    const get = key => attrs.find(a => a.key === key)?.value;
    if (tag === 'base' && get('href')) visit.base();
    if (tag === 'link' && /\bstylesheet\b/i.test(get('rel') || '') && get('href')) {
      const css = visit.stylesheet(get('href'));
      if (css !== null) {
        const options = attrs.filter(a => ['id', 'title', 'nonce', 'media', 'disabled'].includes(a.key))
          .map(a => ' ' + a.raw).join('');
        out.push(html.slice(cursor, m.index), '<style' + options + '>',
          css.replace(/<\/style/gi, prefix => '<\\/' + prefix.slice(2)), '</style>');
        cursor = opening.lastIndex;
        continue;
      }
    }
    if (tag === 'script') {
      const src = get('src');
      if (src) {
        const module = get('type')?.trim().toLowerCase() === 'module';
        const timed = !module && (get('async') != null || get('defer') != null);
        const result = visit.script(src, timed);
        if (result !== null) {
          const options = attrs.filter(a => !['src', 'integrity', 'crossorigin', 'referrerpolicy', 'defer'].includes(a.key)
            && (module || a.key !== 'async'))
            .map(a => ' ' + a.raw).join('');
          const inline = '<script' + options + '>' +
            result.replace(/<\/script/gi, prefix => '<\\/' + prefix.slice(2)) + '</script>';
          out.push(html.slice(cursor, m.index));
          if (timed) deferred.push(inline);
          else out.push(inline);
          cursor = opening.lastIndex;
          continue;
        }
      }
      visit.inspectScript(body);
    }
    const rewrittenBody = tag === 'style' ? visit.css(body) : body;
    let start = 0;
    for (const attr of attrs) {
      const { key, value } = attr;
      if (!value) continue;
      let replacement;
      if (key === 'style') replacement = visit.css(value);
      else if (key === 'srcset' && (tag === 'img' || tag === 'source')) {
        // Each URL ends at whitespace or a trailing comma. An inline data URL can itself contain a comma.
        replacement = value.replace(/(^|,\s*)([^\s,]+)/g, (_, prefix, url) => prefix + visit.binary(url, 'image'));
      } else if (key === 'poster' || key === 'background' ||
                 (['img', 'input', 'source'].includes(tag) && key === 'src') ||
                 (['image', 'feimage'].includes(tag) && ['href', 'xlink:href'].includes(key)) ||
                 (tag === 'link' && key === 'href' && /\bicon\b/i.test(get('rel') || ''))) {
        replacement = visit.binary(value, 'image');
      } else if ((key === 'src' && tag !== 'script') || (key === 'data' && tag === 'object')
                 || (key === 'href' && ['use', 'a', 'link'].includes(tag))) {
        visit.other(value);
      }
      if (replacement != null && replacement !== value) {
        if (!start) out.push(html.slice(cursor, m.index));
        out.push(raw.slice(start, attr.start), replacement);
        start = attr.end;
      }
    }
    if (!start && body === rewrittenBody) continue;
    if (!start) out.push(html.slice(cursor, m.index));
    out.push(raw.slice(start), rewrittenBody, close);
    cursor = opening.lastIndex;
  }
  out.push(html.slice(cursor), deferred.join('\n'));
  return out.join('');
}

// Resolve CSS imports relative to the stylesheet that contains them. Ignore comments and literals.
function rewriteCSS(css, binary, stylesheet) {
  const pattern = /\/\*|["']|@import\b|\burl\(/gi;
  const out = [];
  let cursor = 0;
  for (let m; (m = pattern.exec(css));) {
    if (m[0] === '/*') {
      const end = css.indexOf('*/', pattern.lastIndex);
      if (end < 0) break;
      pattern.lastIndex = end + 2;
      continue;
    }
    if (m[0].length === 1) {
      let pos = pattern.lastIndex;
      while (pos < css.length && css[pos] !== m[0]) pos += css[pos] === '\\' ? 2 : 1;
      pattern.lastIndex = pos + 1;
      continue;
    }
    const imported = m[0][0] === '@';
    let end=pattern.lastIndex, quote='';
    for(;end<css.length;end++) {
      const c=css[end];
      if(c==='\\'){end++;continue;}
      if(quote){if(c===quote)quote='';continue;}
      if(c==='"'||c==="'"){quote=c;continue;}
      if(c===(imported?';':')'))break;
    }
    if(end>=css.length)break;
    const args = css.slice(pattern.lastIndex, end).trim();
    pattern.lastIndex = end + 1;
    if (imported) {
      const parts = /^(?:url\(\s*)?(?:"([^"]+)"|'([^']+)'|([^\s)]+))\s*\)?/i.exec(args);
      if (!parts) continue;
      const body = stylesheet(parts[1] || parts[2] || parts[3]);
      if (body === null) continue;
      const media = args.slice(parts[0].length).trim();
      out.push(css.slice(cursor, m.index), media ? '@media ' + media + '{' + body + '}' : body);
      cursor = end + 1;
    } else {
      const quoted = args[0] === '"' || args[0] === "'";
      if (!args || (quoted && !args.endsWith(args[0]))) continue;
      const url = quoted ? args.slice(1, -1) : args;
      const decoded=url.replace(/\\([()'" ])/g,'$1');
      const mapped = binary(decoded);
      if (mapped === decoded) continue;
      const start = css.indexOf(args, m.index + m[0].length) + Number(quoted);
      out.push(css.slice(cursor, start), mapped);
      cursor = start + url.length;
    }
  }
  out.push(css.slice(cursor));
  return out.join('');
}

function relativePath(parent, raw) {
  const input = raw.trim();
  if (!input || /^(?:#|data:|inkasset:)/i.test(input)) return null;
  if (/^(?:[a-z][a-z0-9+.-]*:|\/\/)/i.test(input)) return { external: true };
  let path;
  try {
    path = decodeURIComponent(input.split(/[?#]/, 1)[0].replace(/&amp;/gi, '&')).normalize('NFC');
  } catch {
    return { unsafe: true };
  }
  if (!path || path.startsWith('/') || /[\\:\x00-\x1f]/.test(path)) return { unsafe: true };
  const parts = parent.split('/').slice(0, -1);
  for (const part of path.split('/')) {
    if (part === '..') {
      if (!parts.length) return { unsafe: true };
      parts.pop();
    } else if (part && part !== '.') parts.push(part);
  }
  const hash = input.indexOf('#');
  return { path: parts.join('/'), fragment: hash < 0 ? '' : input.slice(hash) };
}

function missingWarning(paths) {
  return missingPrefix + '共 ' + paths.size + ' 张（' +
    [...paths].slice(0, 3).map(p => p.slice(0, 120)).join('、') + (paths.size > 3 ? '…' : '') +
    '）。请补选图片，或连同 HTML 按原目录打包为 ZIP 导入。';
}

// Per-project metadata, never serialized into a draft or applied to other imports.
const localImages = Symbol('notebookPackageImages');
export function linkPackageImages(project, paths) {
  project[localImages] = paths;
  if (project.warnings.some(w => w.startsWith(missingPrefix))) {
    const missing = new Set(missingImages(project));
    project.warnings = project.warnings.filter(w => !w.startsWith(missingPrefix));
    if (missing.size) project.warnings.push(missingWarning(missing));
  }
}

function processSource(html, parent, library, archive = null, attached = new Map(), packageImages = null) {
  const warnings = new Set();
  const missing = new Set();
  const visiting = new Set();
  const embedded = new Map();
  let expanded = bytesOf(html);
  let hasBase = false;
  const warnDynamic = () => warnings.add('课件使用动态加载或模块依赖，无法保证这些资源已嵌入，请检查预览中的交互。');
  function inspectScript(text) {
    if (/\b(?:fetch\s*\(|XMLHttpRequest\b|import\s*[(\s'"]|(?:Shared)?Worker\s*\(|(?:src|href)\s*=|new\s+URL\s*\()/.test(text)) warnDynamic();
  }
  function locate(raw, owner, kind) {
    const ref = relativePath(owner, raw);
    if (!ref) return null;
    if (ref.external) {
      warnings.add('课件引用外部地址。导入时不会下载，离线预览可能缺少内容。');
      return null;
    }
    if (ref.unsafe || hasBase) {
      warnings.add('有路径无法在所选文件范围内解析，已保留原引用。');
      return null;
    }
    if (kind === 'image' && attached.has(ref.path)) return ref;
    if (kind === 'image' && packageImages?.has(ref.path)) return null;
    if (!archive?.has(ref.path)) {
      if (kind === 'image') {
        missing.add(ref.path);
        check(missing.size <= MAX_FILES, '引用的本地图片超过 512 张，请精简课件。');
        if (archive) return { ...ref, missing: true };
      }
      else warnings.add('部分脚本、样式、字体或链接没有随课件嵌入，请检查相对路径和打包内容。');
      return null;
    }
    return ref;
  }
  function binary(raw, owner, hint) {
    const ext = extension(raw.split(/[?#]/, 1)[0]);
    const mime = imageTypes.get(ext) || fontTypes.get(ext);
    const kind = imageTypes.has(ext) || (hint === 'image' && !fontTypes.has(ext)) ? 'image' : 'font';
    const ref = locate(raw, owner, kind);
    if (!ref) return raw;
    const path = ref.path;
    if (ref.missing) {
      // Once nested HTML and stylesheets are flattened, only the ZIP root is common to
      // all their URLs. Keep a single, unambiguous path for later manual attachment.
      if (relativePath('', raw)?.path === path) return raw;
      const canonical = path.split('/').map(part => encodeURIComponent(part)
        .replace(/['()]/g, c => '%' + c.charCodeAt(0).toString(16))).join('/');
      const url = canonical + (raw.trim().match(/[?#][\s\S]*$/)?.[0] || '');
      expanded += Math.max(0, url.length - raw.length);
      check(expanded <= MAX_HTML, sizeError);
      return url;
    }
    if (attached.has(path)) return attached.get(path) + ref.fragment;
    if (!mime) {
      warnings.add('有不支持内嵌的资源类型，已保留原引用。');
      return raw;
    }
    if (!embedded.has(path)) {
      const bytes = archive.read(path);
      if (mime.startsWith('image/')) check(bytes.length <= MAX_IMAGE, imageError);
      embedded.set(path, library.intern(mime, dataURL(mime, bytes), basename(path)));
    }
    return embedded.get(path) + ref.fragment;
  }
  function readText(path) {
    const bytes = archive.read(path);
    expanded += bytes.length;
    check(expanded <= MAX_HTML, sizeError);
    const text = decode(bytes, basename(path)).replace(/^\uFEFF/, '');
    check(!text.includes(TOKEN), '原课件中已含有保留的资源标记，请先检查源码。');
    return text;
  }
  function css(text, owner) {
    return rewriteCSS(text, url => binary(url, owner), url => stylesheet(url, owner));
  }
  function stylesheet(raw, owner) {
    const ref = locate(raw, owner, 'css');
    if (!ref) return null;
    if (extension(ref.path) !== 'css' || visiting.has(ref.path) || visiting.size >= 12) {
      warnings.add('样式表含循环引用、过深嵌套或不支持的格式，已保留相关引用。');
      return null;
    }
    visiting.add(ref.path);
    const result = css(library.extract(readText(ref.path)), ref.path);
    visiting.delete(ref.path);
    return result;
  }
  function script(raw, timed) {
    const ref = locate(raw, parent, 'script');
    if (!ref) return null;
    if (!['js', 'mjs'].includes(extension(ref.path))) {
      warnDynamic();
      return null;
    }
    const text = readText(ref.path);
    inspectScript(text);
    // Inline classic scripts ignore defer/async. Keep them in order after the page elements
    // without requiring data: script access in the isolated preview.
    if (timed) warnings.add('已将延迟或异步脚本按原顺序移至页面末尾。若课件依赖加载时机，请检查预览。');
    return library.extract(text);
  }
  const source = rewriteHTML(html, {
    css: text => css(text, parent), stylesheet: raw => stylesheet(raw, parent), script, inspectScript,
    binary: (raw, hint) => binary(raw, parent, hint),
    base() {
      hasBase = true;
      warnings.add('课件使用了自定义基准地址，后续相对引用需手动检查。');
    },
    other(raw) {
      const ref = relativePath(parent, raw);
      if (ref && !/^(?:mailto|tel):/i.test(raw)) warnings.add('部分页面链接、媒体或嵌入内容保留原地址，离线时可能不可用。');
    },
  });
  if (missing.size) warnings.add(missingWarning(missing));
  return { source, missing, warnings: [...warnings] };
}

// Read only the central directory first. Output sizes, paths and local headers must all be
// consistent before any expansion. Only the entry page and its referenced files are inflated.
const crcTable = Uint32Array.from({ length: 256 }, (_, index) => {
  let n = index;
  for (let i = 0; i < 8; i++) n = (n >>> 1) ^ ((n & 1) ? 0xedb88320 : 0);
  return n;
});

function crc32(bytes) {
  let n = 0xffffffff;
  for (let i = 0; i < bytes.length; i++) n = (n >>> 8) ^ crcTable[(n ^ bytes[i]) & 255];
  return (n ^ 0xffffffff) >>> 0;
}

function safeEntry(name) {
  const path = name.normalize('NFC');
  check(path && path.length <= 2048 && !path.startsWith('/') && !/[\\:\x00-\x1f]/.test(path)
    && !/%(?:2e|2f|5c|00|25)/i.test(path) && !path.split('/').includes('..'),
  'ZIP 文件名或路径不安全，无法导入。');
  return path.split('/').filter(p => p && p !== '.').join('/');
}

function indexZip(bytes) {
  const invalid = 'ZIP 文件损坏或格式不支持，请重新压缩为普通 ZIP 文件。';
  const zip = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const u16 = i => zip.getUint16(i, true);
  const u32 = i => zip.getUint32(i, true);
  let end = bytes.length - 22;
  const min = Math.max(0, end - 65535);
  while (end >= min && (u32(end) !== 0x06054b50 || end + 22 + u16(end + 20) !== bytes.length)) end--;
  check(end >= min && !u32(end + 4) && u16(end + 8) === u16(end + 10), invalid);
  const count = u16(end + 10);
  const directory = u32(end + 16);
  check(directory + u32(end + 12) === end, invalid);
  check(count <= MAX_FILES, 'ZIP 条目超过 512 个，请移除无关文件。');
  const entries = new Map();
  const spans = [];
  let total = 0;
  let pos = directory;
  for (let i = 0; i < count; i++) {
    check(pos + 46 <= end && u32(pos) === 0x02014b50, invalid);
    const flags = u16(pos + 8);
    const method = u16(pos + 10);
    const crc = u32(pos + 16);
    const compressed = u32(pos + 20);
    const size = u32(pos + 24);
    const nameLength = u16(pos + 28);
    const local = u32(pos + 42);
    total += size;
    check(total <= MAX_HTML, 'ZIP 解压后的总大小超过 20 MB。');
    check(!(flags & 1) && (method === 0 || method === 8), '仅支持未加密、普通压缩或未压缩的 ZIP。');
    check((u16(pos + 40) & 0xf000) !== 0xa000, 'ZIP 中包含符号链接，请改用实际文件。');
    check(nameLength <= 4096 && pos + 46 + nameLength <= end, invalid);
    const name = decode(bytes.subarray(pos + 46, pos + 46 + nameLength), 'ZIP 文件名');
    const path = safeEntry(name);
    check(local + 30 <= directory && u32(local) === 0x04034b50 &&
      u16(local + 6) === flags && u16(local + 8) === method && u16(local + 26) === nameLength, invalid);
    const start = local + 30 + nameLength + u16(local + 28);
    check(start + compressed <= directory && (method !== 0 || size === compressed), invalid);
    check(decode(bytes.subarray(local + 30, local + 30 + nameLength), 'ZIP 文件名') === name, invalid);
    if (!(flags & 8)) {
      check(u32(local + 14) === crc && u32(local + 18) === compressed && u32(local + 22) === size, invalid);
    }
    spans.push([local, start + compressed]);
    pos += 46 + nameLength + u16(pos + 30) + u16(pos + 32);
    if (name.endsWith('/') || path.startsWith('__MACOSX/') || basename(path).startsWith('._')) continue;
    check(path && !entries.has(path), 'ZIP 内存在重名文件或重复路径。');
    entries.set(path, { start, compressed, size, method, crc });
  }
  spans.sort((a, b) => a[0] - b[0]);
  check(pos === end && spans.every(([start], i) => !i || start >= spans[i - 1][1]), invalid);

  function read(path) {
    const item = entries.get(path);
    check(item, '课件包中缺少所需文件。');
    if (item.bytes) return item.bytes;
    const input = bytes.subarray(item.start, item.start + item.compressed);
    let output = input;
    if (item.method === 8) {
      output = new Uint8Array(item.size);
      let offset = 0;
      // Small input chunks bound transient allocations even if the archive lies about output size.
      const stream = new Inflate(chunk => {
        check(offset + chunk.length <= item.size, invalid);
        output.set(chunk, offset);
        offset += chunk.length;
      });
      try {
        for (let i = 0; i < input.length; i += 4096) {
          stream.push(input.subarray(i, i + 4096), i + 4096 >= input.length);
        }
      } catch {
        throw new Error(invalid);
      }
      check(offset === item.size, invalid);
    }
    check(crc32(output) === item.crc, 'ZIP 中文件校验失败，请重新打包。');
    item.bytes = output;
    return output;
  }
  return { names: [...entries.keys()], has: key => entries.has(key), read };
}

function entryPage(archive) {
  const pages = archive.names.filter(p => /\.html?$/i.test(p));
  check(pages.length, 'ZIP 中没有 HTML 入口文件。');
  const manifests = archive.names.filter(p => basename(p) === 'inkbridge-manifest.json');
  if (manifests.length === 1) {
    const path = manifests[0];
    const data = archive.read(path);
    check(data.length < MiB, '课件入口清单过大。');
    let manifest;
    try { manifest = JSON.parse(decode(data, path).replace(/^\uFEFF/, '')); }
    catch { throw new Error('课件入口清单无法解析。'); }
    const ref = manifest?.entryRelativePath ?? manifest?.entry;
    if (ref != null) {
      const target = typeof ref === 'string' && relativePath(path, ref)?.path;
      check(pages.includes(target), '课件清单指定的入口不在 ZIP 中。');
      return target;
    }
  }
  if (pages.length === 1) return pages[0];
  const defaults = pages.filter(p => /^index\.html?$/i.test(basename(p)))
    .sort((a, b) => a.split('/').length - b.split('/').length);
  check(defaults.length && (defaults.length === 1 || defaults[0].split('/').length < defaults[1].split('/').length),
    'ZIP 中有多个 HTML 文件，请将入口命名为 index.html 或提供入口清单。');
  return defaults[0];
}

function importHTML(name, html, archive, entry) {
  bytesOf(html);
  check(!html.includes(TOKEN), '原课件中已含有保留的资源标记，请先检查源码。');
  const library = assetLibrary();
  const { source, warnings } = processSource(library.extract(html), entry, library, archive);
  return assertProject({ name: htmlName(name), source, assets: library.assets, warnings });
}

export function fromHTML(name, html) {
  return importHTML(name, html, null, '');
}

export function fromFiles(name, rawFiles, options = {}) {
  check(rawFiles && typeof rawFiles === 'object' && !Array.isArray(rawFiles), '请提供有效的虚拟文件映射。');
  const cleanFiles = {};
  const webFiles = {};
  for (const [rawPath, content] of Object.entries(rawFiles)) {
    const clean = normalizeProjectTextPath(rawPath);
    check(clean, '虚拟文件路径不受支持：' + rawPath);
    check(typeof content === 'string', '虚拟文件内容必须为文本：' + clean);
    cleanFiles[clean] = content;
    if (normalizeVirtualPath(clean) === clean) {
      webFiles[clean] = content;
    }
  }
  const bundleInput = Object.keys(webFiles).length ? webFiles : { 'index.html': '<!doctype html><html><body></body></html>' };
  const compiled = bundleVirtualFiles(bundleInput);
  const library = assetLibrary(options.assets || []);
  const extractedHTML = library.extract(compiled.html);
  const { source, warnings } = processSource(extractedHTML, '', library, null, undefined, options.packageImages);
  for (const diag of compiled.diagnostics || []) {
    if (!warnings.includes(diag)) warnings.push(diag);
  }
  return assertProject({
    name: htmlName(name),
    source,
    files: cleanFiles,
    ...(options.stack ? { stack: String(options.stack).slice(0, 48) } : {}),
    assets: library.assets,
    warnings
  });
}

function sanitizeAssetFileName(name, fallbackMime) {
  const leaf = basename(name).replace(/[/\\:*?"<>|\r\n]+/g, ' ').trim();
  if (leaf) return leaf.slice(0, 120);
  const ext = extensions.get(fallbackMime) || 'bin';
  return '附件.' + ext;
}

/**
 * 向工程导入任意格式文件：
 * - 文本/代码/Markdown/CSV/TSV 存入 `project.files`（自动保留现有 `index.html`）；
 * - Excel/Word/PPT/PDF/音视频/图片等二进制文件以安全 Data URL 存入 `project.assets`。
 */
export function addProjectFile(project, { name = '', bytes = null, text = null, mime = '', path = '' } = {}) {
  assertProject(project);
  const rawName = String(path || name || '').trim();
  check(rawName.length > 0, '请提供导入的文件名。');
  const resolvedMime = detectFileMime(rawName, mime);
  const category = classifyProjectFile(rawName, resolvedMime);
  const ext = extension(rawName);
  const isTextKind = PROJECT_TEXT_EXTENSIONS.has(ext) && ext !== 'svg'
    ? true
    : (ext === 'svg' && (typeof text === 'string' || !bytes));

  if (isTextKind) {
    const candidatePath = normalizeProjectTextPath(rawName) || normalizeProjectTextPath(basename(rawName));
    check(candidatePath, '文本文件路径或后缀无效：' + rawName);
    const content = typeof text === 'string'
      ? text
      : (bytes instanceof Uint8Array ? decode(bytes, basename(candidatePath)).replace(/^\uFEFF/, '') : '');
    const currentFiles = project.files && Object.keys(project.files).length
      ? { ...project.files }
      : { 'index.html': project.source };
    currentFiles[candidatePath] = content;
    const nextProject = updateProjectFiles(project, currentFiles);
    return {
      project: nextProject,
      kind: 'text',
      path: candidatePath,
      name: basename(candidatePath),
      mime: resolvedMime,
      byteLength: encoder.encode(content).byteLength,
      category
    };
  }

  check(bytes instanceof Uint8Array && bytes.length > 0, '文件内容为空，无法导入：' + rawName);
  if (resolvedMime === 'application/pdf') {
    const res = addPDF(project, rawName, bytes);
    return { ...res, kind: 'asset', path: res.name, mime: 'application/pdf', category: 'pdf' };
  }
  if (resolvedMime.startsWith('image/') && resolvedMime !== 'image/svg+xml') {
    const res = addImage(project, rawName, bytes);
    const added = res.project.assets.find(a => a.id === res.id);
    return {
      project: res.project,
      kind: 'asset',
      id: res.id,
      token: res.token,
      path: added?.name || basename(rawName),
      name: added?.name || basename(rawName),
      mime: added?.mime || resolvedMime,
      byteLength: bytes.length,
      category: 'image'
    };
  }

  check(bytes.length <= MAX_PROJECT_FILE, '单个导入文件不能超过 24 MB。');
  const id = 'a' + nextNumber(project.assets);
  const finalName = sanitizeAssetFileName(rawName, resolvedMime);
  const assets = [...project.assets, { id, name: finalName, mime: resolvedMime, url: dataURL(resolvedMime, bytes) }];
  const nextProject = assertProject({ ...project, assets });
  if (project[localImages]) nextProject[localImages] = project[localImages];
  return {
    project: nextProject,
    kind: 'asset',
    id,
    token: assetToken(id),
    path: finalName,
    name: finalName,
    mime: resolvedMime,
    byteLength: bytes.length,
    category
  };
}

function estimateAssetBytes(asset) {
  const comma = String(asset?.url || '').indexOf(',');
  if (comma < 0) return 0;
  const b64Len = asset.url.length - comma - 1;
  const pad = asset.url.endsWith('==') ? 2 : asset.url.endsWith('=') ? 1 : 0;
  return Math.max(0, Math.floor(b64Len * 3 / 4) - pad);
}

/** 列出工程内全部文件（代码/Markdown 虚拟文件 + 全部导入的表格/文档/PPT/PDF/音视频/图片资源）。 */
export function listAllProjectFiles(project) {
  if (!project) return [];
  const out = [];
  if (project.files && Object.keys(project.files).length) {
    for (const filePath of Object.keys(project.files).sort()) {
      const content = String(project.files[filePath] || '');
      const mime = detectFileMime(filePath);
      out.push({
        path: filePath,
        name: basename(filePath),
        source: 'files',
        category: classifyProjectFile(filePath, mime),
        mime,
        byteLength: encoder.encode(content).byteLength,
        lines: content.split('\n').length
      });
    }
  } else if (typeof project.source === 'string') {
    for (const seg of sourceFiles(project.source).files) {
      const body = project.source.slice(seg.start, seg.end);
      const mime = detectFileMime(seg.path);
      out.push({
        path: seg.path,
        name: basename(seg.path),
        source: 'inline',
        category: classifyProjectFile(seg.path, mime),
        mime,
        byteLength: encoder.encode(body).byteLength,
        lines: body.split('\n').length
      });
    }
  }
  for (const asset of project.assets || []) {
    if (!asset?.id) continue;
    const category = classifyProjectFile(asset.name, asset.mime);
    out.push({
      path: asset.name,
      name: asset.name,
      id: asset.id,
      token: assetToken(asset.id),
      source: 'asset',
      category,
      mime: asset.mime,
      byteLength: estimateAssetBytes(asset)
    });
  }
  return out;
}

/** 按路径、文件名、资源 ID 或 inkasset:// token 查找工程内任意文件（代码/文本或二进制资源）。 */
export function findProjectFile(project, ref) {
  if (!project || !ref) return null;
  const query = String(ref).trim();
  const stripped = query.startsWith(TOKEN) ? query.slice(TOKEN.length) : query;
  const lower = stripped.toLowerCase();

  if (project.files && Object.keys(project.files).length) {
    if (Object.hasOwn(project.files, stripped)) {
      const mime = detectFileMime(stripped);
      return { source: 'files', path: stripped, name: basename(stripped), mime, category: classifyProjectFile(stripped, mime), content: project.files[stripped] };
    }
    const foundKey = Object.keys(project.files).find(k => k.toLowerCase() === lower || basename(k).toLowerCase() === lower);
    if (foundKey) {
      const mime = detectFileMime(foundKey);
      return { source: 'files', path: foundKey, name: basename(foundKey), mime, category: classifyProjectFile(foundKey, mime), content: project.files[foundKey] };
    }
  }

  const asset = (project.assets || []).find(a =>
    a.id === stripped || a.name === stripped || a.name.toLowerCase() === lower
  );
  if (asset) {
    return {
      source: 'asset',
      id: asset.id,
      token: assetToken(asset.id),
      path: asset.name,
      name: asset.name,
      mime: asset.mime,
      category: classifyProjectFile(asset.name, asset.mime),
      url: asset.url,
      asset
    };
  }

  if (typeof project.source === 'string') {
    const seg = sourceFiles(project.source).files.find(f => f.path === stripped || f.path.toLowerCase() === lower);
    if (seg) {
      const mime = detectFileMime(seg.path);
      return {
        source: 'inline',
        path: seg.path,
        name: basename(seg.path),
        mime,
        category: classifyProjectFile(seg.path, mime),
        content: project.source.slice(seg.start, seg.end)
      };
    }
  }
  return null;
}

export function removeProjectFile(project, pathOrId) {
  assertProject(project);
  const target = findProjectFile(project, pathOrId);
  check(target, '找不到要删除的工程文件：' + pathOrId);
  if (target.source === 'asset') {
    return removeAsset(project, target.id);
  }
  check(target.source === 'files', '单文件模式下不能删除内联切片。');
  check(target.path !== 'index.html', '不能删除入口文件 index.html。');
  const nextFiles = { ...project.files };
  delete nextFiles[target.path];
  return updateProjectFiles(project, nextFiles);
}

export function updateProjectFiles(project, nextFiles, options = {}) {
  assertProject(project);
  const updated = fromFiles(project.name, nextFiles, {
    assets: project.assets,
    packageImages: project[localImages],
    stack: options.stack ?? project.stack ?? ''
  });
  if (project[localImages]) updated[localImages] = project[localImages];
  return updated;
}

export function exportProjectZip(project) {
  assertProject(project);
  const entries = Object.create(null);
  if (project.files && Object.keys(project.files).length) {
    for (const [filePath, content] of Object.entries(project.files)) {
      entries[filePath] = strToU8(content);
    }
    entries['dist/offline-bundle.html'] = strToU8(materializeOffline(project, { onlyIfNeeded: true }));
  } else {
    entries['index.html'] = strToU8(materializeOffline(project, { onlyIfNeeded: true }));
  }
  return zipSync(entries, { level: 6 });
}

// Both direct source edits and assistant changes may mix old tokens and new data URLs.
// Check existing references before allocating IDs so a typo cannot bind to a new image.
export function normalizeSource(project, source) {
  check(typeof source === 'string' && source.trim(), '课件源码不能为空，请保留需要的内容。');
  assertProject({ ...project, source });
  const library = assetLibrary(project.assets);
  const normalized = library.extract(source);
  const { warnings } = processSource(normalized, '', null, null, undefined, project[localImages]);
  // Recompute live references while preserving import-only notices, e.g. moved defer scripts.
  if (project.warnings.length) {
    const previous = new Set(processSource(project.source, '', null).warnings);
    for (const warning of project.warnings) {
      if (!warning.startsWith(missingPrefix) && !previous.has(warning) && !warnings.includes(warning)) {
        warnings.push(warning);
      }
    }
  }
  const result = assertProject({ ...project, source: normalized, assets: library.assets, warnings });
  if (project.files) {
    // 若通过源码编辑器直接改了单文件 HTML，仅在明确同步时保留原多文件或退出多文件态
    delete result.files;
  }
  if (project[localImages]) result[localImages] = project[localImages];
  return result;
}

export async function openProject(name, bytes) {
  check(bytes instanceof Uint8Array && bytes.length, '所选文件为空或无法读取。');
  check(bytes.length <= MAX_HTML, sizeError);
  if (/\.html?$/i.test(name)) return fromHTML(name, decode(bytes, basename(name)));
  check(/\.zip$/i.test(name), '请选择 HTML、HTM 或 ZIP 课件。');
  const archive = indexZip(bytes);
  const entry = entryPage(archive);
  return importHTML(name, decode(archive.read(entry), basename(entry)), archive, entry);
}

export function missingImages(project) {
  assertProject(project);
  return [...processSource(project.source, '', null, null, undefined, project[localImages]).missing];
}

export function attachImages(project, files) {
  check(Array.isArray(files) && files.length <= MAX_FILES, '一次最多选择 512 个文件。');
  const missing = missingImages(project);
  const library = assetLibrary(project.assets);
  const selected = files.map(file => ({ ...file, path: safeEntry(file.name) }));
  const matches = new Map();
  const used = new Set();
  for (const path of missing) {
    const filename = basename(path);
    let candidates = selected.filter(f => f.path === path);
    if (!candidates.length) candidates = selected.filter(f => f.path.endsWith('/' + path));
    // Never guess which of two diagrams named "image.png" belongs in a given folder.
    if (!candidates.length && missing.filter(p => basename(p) === filename).length === 1) {
      candidates = selected.filter(f => basename(f.path) === filename);
    }
    if (candidates.length !== 1 || used.has(candidates[0])) continue;
    const file = candidates[0];
    const image = imageData(file.name, file.bytes);
    matches.set(path, library.intern(image.mime, image.url, image.name));
    used.add(file);
  }
  const { source, missing: unresolved } = processSource(project.source, '', library, null, matches, project[localImages]);
  const warnings = project.warnings.filter(w => !w.startsWith(missingPrefix));
  if (unresolved.size) warnings.push(missingWarning(unresolved));
  return {
    project: assertProject({ ...project, source, assets: library.assets, warnings }),
    attached: selected.filter(f => used.has(f)).map(f => f.name),
    skipped: selected.filter(f => !used.has(f)).map(f => f.name),
  };
}
