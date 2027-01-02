import { z } from 'zod';
import {
  sourceFiles,
  materializeOffline,
  validFileName,
  updateProjectFiles,
  normalizeProjectTextPath,
  listAllProjectFiles,
  findProjectFile,
  decodeDataURLBytes
} from './project.js';
import { fileExt } from './compiler.js';
import { decodeProjectFile } from './file-decoders.js';
import {
  applyEdits,
  applyLineEdits,
  appendOrReplaceChunk,
  differences,
  limit,
  replaceInFiles,
  searchFiles,
  searchSource
} from './edits.js';

// 仅当 WebKit 指出转义错误时，在对应行内找可供 edit_file 核对的起点。
// 成对反斜杠和合法的 Unicode/十六进制转义无需改动。多个候选时只报行号。
function escapeCandidate(line) {
  let result = -1;
  for (const match of line.matchAll(/\\+/g)) {
    if (match[0].length % 2 === 0) continue;
    const end = match.index + match[0].length;
    if (line[end] !== 'u' && line[end] !== 'x') continue;
    const escape = line.slice(end);
    if (/^(?:u[\da-fA-F]{4}|x[\da-fA-F]{2})/.test(escape)) continue;
    const code = /^u\{([\da-fA-F]+)\}/.exec(escape);
    if (code && parseInt(code[1], 16) <= 0x10ffff) continue;
    if (result >= 0) return -1;
    result = end - 1;
  }
  return result;
}

// WebKit 返回的是已注入离线样式、运行时的预览行号。按同一脚本的原文映射，
// 不猜固定差值，不执行课件，也不把打包后的代码或报错行全文回传给模型。
export function withScriptDiagnostics(project, report, renderedHTML) {
  const pattern = /^脚本错误（第 (\d+) 行）[：:]/;
  const errors = report?.errors;
  if (!Array.isArray(errors) || !errors.some(e => typeof e === 'string' && pattern.test(e))) return report;
  const original = project?.files ? project.files['index.html'] : project?.source;
  if (!original) return report;
  const preview = renderedHTML ?? materializeOffline(project, {onlyIfNeeded:true});
  const scripts = text => sourceFiles(text).files.filter(f => f.tag === 'script');
  const before = scripts(original), after = preview === original ? before : scripts(preview);
  // 只保存错误所涉行的范围，不把整个离线包逐行拆成字符串。
  const targets = new Set(errors.map(e => Number(pattern.exec(e)?.[1])).filter(Boolean));
  const ranges = new Map();
  let row = 1, start = 0;
  for (const br of preview.matchAll(/\r\n?|\n/g)) {
    if (targets.has(row)) ranges.set(row, [start, br.index]);
    if (ranges.size === targets.size) break;
    row++;
    start = br.index + br[0].length;
  }
  if (!ranges.has(row) && targets.has(row)) ranges.set(row, [start, preview.length]);
  const lineAt = (text, offset) => {
    let line = 1;
    for (let i = 0; i < offset; i++) if (text.charCodeAt(i) === 10) line++;
    return line;
  };
  const mapped = errors.map(error => {
    const range = ranges.get(Number(pattern.exec(error)?.[1]));
    if (!range) return error;
    const [from, to] = range;
    const blocks = after.filter(f => f.start < to && f.end > from);
    if (blocks.length !== 1) return error;
    const block = blocks[0];
    const slots = before.filter(f => f.path === block.path);
    if (slots.length !== 1) return error;
    const file = slots[0], code = original.slice(file.start, file.end);
    if (code !== preview.slice(block.start, block.end)) return error;
    const offset = Math.max(from - block.start, 0);
    const sourceLine = lineAt(original, file.start + offset);
    const address = project.files ? 'index.html 第 ' + sourceLine + ' 行'
      : file.path + ' 第 ' + lineAt(code, offset) + ' 行（index.html 第 ' + sourceLine + ' 行）';
    const candidate = /\\[ux]|unicode|escape|转义/i.test(error)
      ? escapeCandidate(code.slice(offset, to - block.start)) : -1;
    let hint = '';
    if (candidate >= 0) {
      const text = project.files ? original : code;
      const index = (project.files ? file.start : 0) + offset + candidate;
      const column = index - text.lastIndexOf('\n', index - 1);
      hint = '，疑似转义第 ' + column + ' 列，edit_file index=' + index +
        '。若为普通 JS 字符串中的公式，源码用双反斜杠，工具 JSON 中写四个';
    }
    return '【源码 ' + address + hint + '】' + error;
  });
  return {...report, errors: mapped};
}

function sliceLines(text, startLine, endLine) {
  const lines = text.split('\n');
  const totalLines = lines.length;
  const from = Math.max(1, Math.min(startLine || 1, totalLines));
  const to = Math.max(from, Math.min(endLine || Math.min(from + 260, totalLines), totalLines));
  const body = lines.slice(from - 1, to)
    .map((line, i) => `${from + i}: ${line}`)
    .join('\n');
  return { startLine: from, endLine: to, totalLines, text: limit(body, 24000) };
}

function isMultiFilePath(path) {
  if (path.includes('/')) return true;
  const ext = fileExt(path);
  return ['ts', 'tsx', 'jsx', 'vue', 'json', 'svg', 'mjs', 'cjs', 'md', 'markdown', 'txt', 'csv', 'tsv', 'py', 'xml', 'yaml', 'yml'].includes(ext);
}

// 同时支持单文件内联段、虚拟多文件工程（含 PLAN.md / Markdown / CSV / 代码）以及工程全格式解码读取。
// 解决同轮多文件 edit_file/write_file 的 revision 顺序基线冲突，支持跨文件搜索/批量替换、按行编辑与大文件分段写入。
export function codeTools({
  draft,
  revision,
  stepBaseRevision = revision,
  editedPathsInStep = new Set(),
  base,
  define,
  change,
  changeFiles,
  readOnly,
  extended = false,
  extendedReadOnly = false,
  decodeFileBridge = null,
  includeDecodedTools = false
}) {
  const pathSchema = z.string().min(1).max(160);
  const offset = z.number().int().min(0);
  let indexed, cache;

  const hasVirtualFiles = () => !!(draft().files && Object.keys(draft().files).length);

  function index() {
    if (indexed !== draft()) {
      indexed = draft();
      cache = sourceFiles(indexed.source);
    }
    return cache;
  }

  function currentFileMap() {
    if (hasVirtualFiles()) return draft().files;
    const map = {};
    for (const f of index().files) {
      map[f.path] = draft().source.slice(f.start, f.end);
    }
    return map;
  }

  function listAllFiles(prefix = '') {
    const cleanPrefix = String(prefix || '').trim().replace(/^\/+/, '');
    if (hasVirtualFiles()) {
      const files = draft().files;
      return Object.keys(files)
        .filter(p => !cleanPrefix || p.startsWith(cleanPrefix) || p.includes(cleanPrefix))
        .sort()
        .map(p => ({
          path: p,
          virtual: true,
          length: files[p].length,
          lines: files[p].split('\n').length,
          preview: limit(files[p].trimStart(), 80)
        }));
    }
    return index().files
      .filter(f => !cleanPrefix || f.path.startsWith(cleanPrefix) || f.path.includes(cleanPrefix))
      .map(f => {
        const body = draft().source.slice(f.start, f.end);
        return {
          path: f.path,
          virtual: false,
          start: f.start,
          length: f.end - f.start,
          lines: body.split('\n').length,
          preview: limit(body.trimStart(), 80)
        };
      });
  }

  function lookupSingle(filePath, required = true) {
    const slots = index().files.filter(f => f.path === filePath);
    if (slots.length > 1) throw new Error('文件名重复，请在 index.html 中查找并修正。');
    if (!slots.length && required) throw new Error('没有这个文件，请先调用 list_files 查看。');
    return slots[0];
  }

  function readContents(filePath) {
    if (hasVirtualFiles()) {
      const files = draft().files;
      const clean = normalizeProjectTextPath(filePath);
      if (!clean || !Object.hasOwn(files, clean)) {
        throw new Error('没有这个文件，请先调用 list_files 查看。');
      }
      return { path: clean, content: files[clean], virtual: true };
    }
    const file = lookupSingle(filePath, true);
    return { path: file.path, content: draft().source.slice(file.start, file.end), virtual: false, file };
  }

  // 允许同轮内对不同文件沿用本轮起始 revision，避免并发/多工具调用因前一次写入递增 revision 而全部报错。
  function verifyRevision(provided, targetPath) {
    const current = revision();
    if (provided === current) return;
    const baseRev = stepBaseRevision();
    if (provided === baseRev && (!targetPath || !editedPathsInStep.has(targetPath))) return;
    throw new Error(`版本已变化（当前 revision 为 ${current}），请重新读取目标文件。`);
  }

  function commitVirtualFiles(nextFiles, touchedPaths) {
    const markTouched = () => {
      if (Array.isArray(touchedPaths)) {
        for (const p of touchedPaths) if (p) editedPathsInStep.add(p);
      } else if (touchedPaths) {
        editedPathsInStep.add(touchedPaths);
      }
    };
    if (typeof changeFiles === 'function') {
      const res = changeFiles(nextFiles);
      markTouched();
      return res;
    }
    const nextProject = updateProjectFiles(draft(), nextFiles);
    const res = change(nextProject.source, nextProject);
    markTouched();
    return res;
  }

  function writeSingle(file, body, { allowNoop = false } = {}) {
    const source = draft().source;
    if (file.tag && new RegExp('</' + file.tag + '(?=[\\s/>])', 'i').test(body)) {
      throw new Error('内联代码不能包含结束标签，请在字符串中转义斜杠。');
    }
    if (body === source.slice(file.start, file.end)) {
      if (allowNoop) {
        return {
          ok: true,
          unchanged: true,
          savedToWorkspace: true,
          sourceLength: source.length,
          multiFile: false,
          revision: revision(),
          path: file.path,
          length: body.length,
          lines: body.split('\n').length,
          note: `文件 ${file.path} 内容已与目标完全一致（revision=${revision()}），无需重复写入；请直接继续下一步或调用 run_browser 验证。`
        };
      }
      throw new Error(`文件 ${file.path} 未产生修改（当前内容已与目标完全一致，revision=${revision()}）。请勿重复提交，直接继续下一步或调用 run_browser 验证。`);
    }
    const res = change(source.slice(0, file.start) + body + source.slice(file.end));
    editedPathsInStep.add(file.path);
    return res;
  }

  const tools = {
    list_files: define(
      'list_files',
      '列文件与 revision。',
      {
        start: offset.optional(),
        prefix: z.string().max(120).optional()
      },
      ({ start = 0, prefix = '' }) => {
        const all = listAllFiles(prefix);
        const totalChars = all.reduce((sum, f) => sum + f.length, 0);
        return {
          revision: revision(),
          multiFile: hasVirtualFiles(),
          stack: draft().stack || (hasVirtualFiles() ? 'multi-file' : 'single-html'),
          total: all.length,
          totalChars,
          files: all.slice(start, start + 160)
        };
      }
    ),
    read_file: define(
      'read_file',
      '读文件。',
      {
        path: pathSchema,
        startLine: z.number().int().min(1).optional(),
        endLine: z.number().int().min(1).optional(),
        start: offset.optional(),
        length: z.number().int().min(1).max(24000).optional(),
        query: z.string().min(1).max(460).optional(),
        regex: z.boolean().optional(),
        ignoreCase: z.boolean().optional()
      },
      ({ path, startLine, endLine, start = 0, length = 12000, query, regex = false, ignoreCase = false }) => {
        const { path: cleanPath, content } = readContents(path);
        const totalLines = content.split('\n').length;
        if (query) {
          return {
            revision: revision(),
            path: cleanPath,
            total: content.length,
            totalLines,
            ...searchSource(content, query, start, 16, { regex, ignoreCase })
          };
        }
        if (startLine != null || endLine != null) {
          return {
            revision: revision(),
            path: cleanPath,
            total: content.length,
            ...sliceLines(content, startLine, endLine)
          };
        }
        return {
          revision: revision(),
          path: cleanPath,
          total: content.length,
          totalLines,
          start,
          text: content.slice(start, start + length)
        };
      }
    ),
    view_diff: define(
      'view_diff',
      '查代码差异。',
      { start: offset.optional(), path: pathSchema.optional() },
      ({ start = 0, path }) => {
        const textFor = project => {
          if (!path) return project.source;
          if (project.files) return Object.hasOwn(project.files, path) ? project.files[path] : '';
          const file = sourceFiles(project.source).files.find(f => f.path === path);
          return file ? project.source.slice(file.start, file.end) : '';
        };
        const oldText = textFor(base);
        const newText = textFor(draft());
        const { added, removed, segments, clipped } = differences(oldText, newText);
        const rows = [];
        let room = 5400;
        for (const s of segments.slice(start, start + 12)) {
          const text = s.lines.join('\n');
          rows.push({ kind: s.kind, line: s.start, text: limit(text, Math.min(room, 1400)) });
          room -= text.length;
          if (room < 1) break;
        }
        return { revision: revision(), path: path || 'index.html', added, removed, clipped, total: segments.length, rows };
      }
    )
  };

  if (extendedReadOnly || (extended && !readOnly)) {
    tools.search_files = define(
      'search_files',
      '跨文件搜索。',
      {
        query: z.string().min(1).max(460),
        regex: z.boolean().optional(),
        ignoreCase: z.boolean().optional(),
        pathPattern: z.string().max(160).optional(),
        maxResults: z.number().int().min(1).max(120).optional()
      },
      ({ query, regex = false, ignoreCase = false, pathPattern = '', maxResults = 40 }) => ({
        revision: revision(),
        ...searchFiles(currentFileMap(), query, { regex, ignoreCase, pathPattern, maxResults })
      })
    );
  }

  const hasExtraProjectFiles = Boolean(
    includeDecodedTools ||
    decodeFileBridge ||
    hasVirtualFiles() ||
    (Array.isArray(draft()?.assets) && draft().assets.length > 0)
  );
  if (hasExtraProjectFiles) {
    tools.list_project_files = define(
      'list_project_files',
      '列工程全部文件。',
      {
        category: z.string().max(24).optional()
      },
      ({ category = '' }) => {
        const cleanCat = String(category || '').trim().toLowerCase();
        const all = listAllProjectFiles(draft()).filter(f => !cleanCat || f.category === cleanCat);
        return {
          revision: revision(),
          total: all.length,
          files: all.slice(0, 160)
        };
      }
    );

    tools.read_decoded_file = define(
      'read_decoded_file',
      '解码读表格/文档/PPT/PDF/音视频/图片。',
      {
        ref: z.string().min(1).max(160),
        sheet: z.string().max(64).optional(),
        maxChars: z.number().int().min(200).max(24000).optional()
      },
      async ({ ref, sheet = '', maxChars = 14000 }) => {
        const found = findProjectFile(draft(), ref);
        if (!found) throw new Error('找不到工程文件，请先调用 list_project_files 查看。');
        const decoded = await decodeProjectFile({
          name: found.name,
          mime: found.mime,
          text: found.source === 'asset' ? null : found.content,
          bytes: found.source === 'asset' ? decodeDataURLBytes(found.url) : null,
          url: found.url || '',
          nativeBridge: decodeFileBridge
        });
        if (sheet && Array.isArray(decoded.sheets)) {
          const picked = decoded.sheets.find(s => s.name === sheet || s.name.toLowerCase() === sheet.toLowerCase());
          if (picked) {
            return {
              ok: true,
              ref: found.path,
              category: found.category,
              format: decoded.format,
              sheet: picked.name,
              rowCount: picked.rowCount,
              colCount: picked.colCount,
              rows: picked.rows.slice(0, 120),
              text: limit(picked.rows.slice(0, 120).map(r => r.join('\t')).join('\n'), maxChars)
            };
          }
        }
        return {
          ok: decoded.ok !== false,
          ref: found.path,
          category: found.category,
          format: decoded.format,
          summary: decoded.summary || '',
          ...(decoded.sheets ? { sheets: decoded.sheets.map(s => ({ name: s.name, rowCount: s.rowCount, colCount: s.colCount })) } : {}),
          ...(decoded.slides ? { slideCount: decoded.slides.length } : {}),
          ...(decoded.metadata ? { metadata: decoded.metadata } : {}),
          ...(decoded.frames?.length ? { frames: decoded.frames.map(f => ({ label: f.label, timestampSec: f.timestampSec })) } : {}),
          ...(decoded.error ? { error: decoded.error } : {}),
          text: limit(decoded.text || '', maxChars)
        };
      }
    );
  }

  if (readOnly) return tools;

  tools.edit_file = define(
    'edit_file',
    '批量改文件（before/after或行号）。',
    {
      path: pathSchema,
      revision: offset,
      changes: z.array(z.object({
        before: z.string().min(1).max(48000).optional(),
        after: z.string().max(160000),
        index: offset.optional(),
        startLine: z.number().int().min(1).optional(),
        endLine: z.number().int().min(1).optional()
      })).min(1).max(40)
    },
    args => {
      const target = readContents(args.path);
      verifyRevision(args.revision, target.path);
      const hasLineOps = args.changes.some(c => c.startLine != null);
      const hasTextOps = args.changes.some(c => c.before != null);
      if (hasLineOps && hasTextOps) {
        throw new Error('同一次 edit_file 调用不能混用 before 原文替换与按行号替换，请分两次调用或改用 replace_lines。');
      }
      let updated;
      if (hasLineOps) {
        const lineOps = args.changes.map(c => ({
          op: 'replace', startLine: c.startLine, endLine: c.endLine ?? c.startLine, content: c.after
        }));
        updated = applyLineEdits(target.content, lineOps);
      } else {
        updated = applyEdits(target.content, args.changes);
      }
      if (target.virtual) {
        return commitVirtualFiles({ ...draft().files, [target.path]: updated }, target.path);
      }
      return writeSingle(target.file, updated);
    }
  );

  tools.write_file = define(
    'write_file',
    '写文件（覆盖需overwrite:true，分段传mode；单文件index.html用edit_file/replace_lines）。',
    {
      path: pathSchema,
      revision: offset,
      content: z.string().min(1).max(400000),
      overwrite: z.boolean().optional(),
      mode: z.enum(['write', 'append', 'prepend']).optional()
    },
    args => {
      const requestedPath = String(args.path || '').trim();
      // list_files 中的 inline/script-1.js 是 index.html 的可编辑切片。
      // 先匹配已有切片，否则路径中的斜杠会让覆盖操作另建一个未被引用的文件。
      const file = hasVirtualFiles() ? null : lookupSingle(normalizeProjectTextPath(requestedPath), false);
      const rawPath = file?.path || requestedPath;
      const mode = args.mode || 'write';
      const useVirtual = hasVirtualFiles() || (!file && isMultiFilePath(rawPath));

      if (useVirtual) {
        const clean = normalizeProjectTextPath(rawPath);
        if (!clean) throw new Error('文件路径非法或后缀不受支持（支持 html/css/js/mjs/ts/tsx/jsx/vue/json/svg/md/txt/csv/tsv/py/xml/yaml）。');
        verifyRevision(args.revision, clean);
        const currentFiles = hasVirtualFiles()
          ? { ...draft().files }
          : { 'index.html': draft().source };
        const exists = Object.hasOwn(currentFiles, clean);
        if (mode === 'append' || mode === 'prepend') {
          const nextContent = appendOrReplaceChunk(exists ? currentFiles[clean] : '', { mode, content: args.content });
          if (exists && currentFiles[clean] === nextContent) {
            throw new Error(`文件 ${clean} 分段 ${mode} 未产生修改（当前内容已一致，revision=${revision()}）。请先用 read_file 核对最新内容，切勿重复提交。`);
          }
          currentFiles[clean] = nextContent;
          return { ...commitVirtualFiles(currentFiles, clean), path: clean, mode, length: nextContent.length, multiFile: true };
        }
        if (exists && !args.overwrite) {
          throw new Error(`文件 ${clean} 已存在，整体覆盖请显式传入 overwrite: true，或传 mode: "append" 分段追加。`);
        }
        if (exists && currentFiles[clean] === args.content) {
          return {
            ok: true,
            unchanged: true,
            savedToWorkspace: true,
            sourceLength: draft().source.length,
            multiFile: true,
            revision: revision(),
            path: clean,
            length: args.content.length,
            lines: args.content.split('\n').length,
            note: `文件 ${clean} 内容已与目标完全一致（revision=${revision()}），无需重复写入；请直接继续下一步或调用 run_browser 验证。`
          };
        }
        currentFiles[clean] = args.content;
        return { ...commitVirtualFiles(currentFiles, clean), path: clean, multiFile: true };
      }

      // 向下兼容：单文件模式下写平级 theme.css / app.js 仍内联写入 HTML
      verifyRevision(args.revision, rawPath);
      if (file) {
        if (mode === 'append' || mode === 'prepend') {
          if (!file.tag) throw new Error('单文件 index.html 分段修改请用 edit_file 或 replace_lines，或转为多文件工程。');
          const currentBody = draft().source.slice(file.start, file.end);
          const nextBody = appendOrReplaceChunk(currentBody, { mode, content: args.content });
          if (nextBody === currentBody) {
            throw new Error(`文件 ${rawPath} 分段 ${mode} 未产生修改（当前内容已一致，revision=${revision()}）。请先用 read_file 核对最新内容，切勿重复提交。`);
          }
          return writeSingle(file, nextBody);
        }
        if (!file.tag || !args.overwrite) {
          throw new Error(!file.tag
            ? '单文件模式的 index.html 不可用 write_file 整页覆盖，请改用 edit_file / replace_lines 局部编辑（或创建多文件工程）。'
            : `文件 ${rawPath} 已存在，整体覆盖请显式传入 overwrite: true，或传 mode: "append" 分段追加。`);
        }
        return writeSingle(file, args.content, { allowNoop: true });
      }
      if (!validFileName(rawPath)) {
        throw new Error('仅支持合法的英文文件名与受支持前端后缀（.html/.css/.js/.ts/.tsx/.jsx/.vue/.json/.svg）。');
      }
      const tag = rawPath.endsWith('.css') ? 'style' : 'script';
      const source = draft().source, at = index().insertion;
      if (new RegExp('</' + tag + '(?=[\\s/>])', 'i').test(args.content)) throw new Error('请转义结束标签。');
      const next = source.slice(0, at) + '\n<' + tag + ' data-ink-file="' + rawPath + '">' + args.content + '</' + tag + '>\n' + source.slice(at);
      if (!sourceFiles(next).files.some(f => f.path === rawPath)) throw new Error('课件有未闭合标签，请先修复。');
      const res = change(next);
      editedPathsInStep.add(rawPath);
      return res;
    }
  );

  tools.delete_file = define(
    'delete_file',
    '删虚拟文件。',
    { path: pathSchema, revision: offset },
    args => {
      if (!hasVirtualFiles()) throw new Error('当前为单文件 HTML 模式，没有可删除的独立虚拟文件。');
      const clean = normalizeProjectTextPath(args.path);
      if (!clean || clean === 'index.html') throw new Error('不能删除入口文件 index.html。');
      if (!Object.hasOwn(draft().files, clean)) throw new Error('找不到要删除的文件：' + clean);
      verifyRevision(args.revision, clean);
      const nextFiles = { ...draft().files };
      delete nextFiles[clean];
      return { ...commitVirtualFiles(nextFiles, clean), deleted: clean };
    }
  );

  tools.rename_file = define(
    'rename_file',
    '重命名虚拟文件。',
    { from: pathSchema, to: pathSchema, revision: offset },
    args => {
      if (!hasVirtualFiles()) throw new Error('当前为单文件 HTML 模式，请先创建多文件工程。');
      const src = normalizeProjectTextPath(args.from);
      const dst = normalizeProjectTextPath(args.to);
      if (!src || !dst) throw new Error('源路径或目标路径无效。');
      if (src === 'index.html' || dst === 'index.html') throw new Error('不能重命名或覆盖入口 index.html。');
      if (!Object.hasOwn(draft().files, src)) throw new Error('找不到源文件：' + src);
      if (Object.hasOwn(draft().files, dst)) throw new Error('目标路径已存在：' + dst);
      verifyRevision(args.revision, src);
      const nextFiles = { ...draft().files };
      nextFiles[dst] = nextFiles[src];
      delete nextFiles[src];
      return { ...commitVirtualFiles(nextFiles, dst), from: src, to: dst };
    }
  );

  if (extended) {
    tools.replace_in_files = define(
      'replace_in_files',
      '多文件批量替换。',
      {
        revision: offset,
        query: z.string().min(1).max(460),
        replacement: z.string().max(48000),
        regex: z.boolean().optional(),
        ignoreCase: z.boolean().optional(),
        pathPattern: z.string().max(160).optional(),
        dryRun: z.boolean().optional()
      },
      args => {
        if (!hasVirtualFiles()) {
          throw new Error('replace_in_files 用于多文件工程；单文件模式请用 replace_text 或 edit_file。');
        }
        verifyRevision(args.revision, '');
        const outcome = replaceInFiles(draft().files, {
          query: args.query,
          replacement: args.replacement,
          regex: args.regex,
          ignoreCase: args.ignoreCase,
          pathPattern: args.pathPattern,
          dryRun: args.dryRun
        });
        if (args.dryRun) {
          return {
            dryRun: true,
            revision: revision(),
            filesScanned: outcome.filesScanned,
            changedCount: outcome.changedCount,
            totalReplacements: outcome.totalReplacements,
            changedFiles: outcome.changedFiles.slice(0, 40)
          };
        }
        if (outcome.changedCount === 0) throw new Error('未在匹配文件中找到可替换的内容。');
        const touched = outcome.changedFiles.map(f => f.path);
        const committed = commitVirtualFiles(outcome.nextFiles, touched);
        return {
          ...committed,
          filesScanned: outcome.filesScanned,
          changedCount: outcome.changedCount,
          totalReplacements: outcome.totalReplacements,
          changedFiles: outcome.changedFiles.slice(0, 40)
        };
      }
    );

    tools.replace_lines = define(
      'replace_lines',
      '按行替换或插入。',
      {
        path: pathSchema,
        revision: offset,
        startLine: z.number().int().min(0),
        endLine: z.number().int().min(1).optional(),
        content: z.string().max(160000),
        insert: z.enum(['before', 'after']).optional(),
        expectedStartText: z.string().max(400).optional()
      },
      args => {
        const target = readContents(args.path);
        verifyRevision(args.revision, target.path);
        const op = args.insert
          ? { op: 'insert', line: args.startLine, position: args.insert, content: args.content, expectedLineText: args.expectedStartText }
          : { op: 'replace', startLine: args.startLine, endLine: args.endLine ?? args.startLine, content: args.content, expectedStartText: args.expectedStartText };
        const updated = applyLineEdits(target.content, [op]);
        if (target.virtual) {
          return { ...commitVirtualFiles({ ...draft().files, [target.path]: updated }, target.path), path: target.path, totalLines: updated.split('\n').length };
        }
        return { ...writeSingle(target.file, updated), path: target.path, totalLines: updated.split('\n').length };
      }
    );
  }

  return tools;
}
