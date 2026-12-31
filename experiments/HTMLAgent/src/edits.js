import { diffLines } from 'diff';

export const limit = (value, count = 400) => {
  const s = String(value ?? '');
  return s.length <= count ? s : s.slice(0, count) + '…';
};

function buildLineIndex(text) {
  const starts = [0];
  for (let i = 0; i < text.length; i++) {
    if (text.charCodeAt(i) === 10) starts.push(i + 1);
  }
  return starts;
}

function lineNumberAt(lineStarts, pos) {
  let lo = 0, hi = lineStarts.length - 1;
  while (lo <= hi) {
    const mid = (lo + hi) >>> 1;
    if (lineStarts[mid] <= pos) lo = mid + 1;
    else hi = mid - 1;
  }
  return Math.max(1, hi + 1);
}

function compilePattern(query, { regex = false, ignoreCase = false } = {}) {
  if (!query) throw new Error('请提供要查找的文字。');
  if (regex && query.length > 240) throw new Error('正则表达式过长（上限 240 字符）。');
  const escaped = regex ? query : query.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  try {
    return new RegExp(escaped, ignoreCase ? 'gi' : 'g');
  } catch {
    throw new Error('正则表达式语法无效，请检查转义。');
  }
}

function compilePathMatcher(pathPattern) {
  const raw = String(pathPattern || '').trim();
  if (!raw) return () => true;
  if (raw.length > 160) throw new Error('路径过滤模式过长（上限 160 字符）。');
  if (/[*?[\]]/.test(raw)) {
    const reSrc = '^' + raw
      .replace(/[.+^${}()|\\]/g, '\\$&')
      .replace(/\*\*/g, '\uE000')
      .replace(/\*/g, '[^/]*')
      .replace(/\?/g, '[^/]')
      .replace(/\uE000/g, '.*') + '$';
    try {
      const re = new RegExp(reSrc, 'i');
      return p => re.test(p);
    } catch {}
  }
  try {
    const re = new RegExp(raw, 'i');
    return p => re.test(p);
  } catch {
    const lower = raw.toLowerCase();
    return p => p.toLowerCase().includes(lower);
  }
}

export function searchSource(source, query, start = 0, count = 8, options = {}) {
  if (!query) throw new Error('请提供要查找的文字。');
  const { regex = false, ignoreCase = false } = options || {};
  const out = [];
  let cursor = Math.max(0, start);
  const lineStarts = buildLineIndex(source);
  const lineAt = pos => lineNumberAt(lineStarts, pos);
  if (regex || ignoreCase) {
    const pattern = compilePattern(query, { regex, ignoreCase });
    pattern.lastIndex = cursor;
    let nextIndex = -1;
    for (let m; (m = pattern.exec(source));) {
      if (!m[0].length) { pattern.lastIndex++; continue; }
      const index = m.index;
      const end = index + m[0].length;
      if (out.length < count) {
        out.push({
          index,
          end,
          line: lineAt(index),
          match: limit(m[0], 160),
          context: limit(source.slice(Math.max(0, index - 105), end + 105), 690)
        });
      } else {
        nextIndex = index;
        break;
      }
    }
    return { results: out, next: nextIndex };
  }
  while (cursor < source.length && out.length < count) {
    const index = source.indexOf(query, cursor);
    if (index < 0) break;
    const end = index + query.length;
    out.push({ index, end, line: lineAt(index), context: limit(source.slice(Math.max(0, index - 105), end + 105), 690) });
    cursor = end;
  }
  return { results: out, next: source.indexOf(query, cursor) };
}

// 跨全部项目文件的快速正则/字面搜索（带精确文件路径、行号与上下文），专为 48+ 文件大工程定位设计。
export function searchFiles(fileMap, query, options = {}) {
  if (!fileMap || typeof fileMap !== 'object') throw new Error('项目文件映射无效。');
  const {
    regex = false,
    ignoreCase = false,
    pathPattern = '',
    maxResults = 40,
    maxPerFile = 8
  } = options || {};
  const cap = Math.max(1, Math.min(120, Number(maxResults) || 40));
  const perFileCap = Math.max(1, Math.min(40, Number(maxPerFile) || 8));
  const pattern = compilePattern(query, { regex, ignoreCase });
  const matchPath = compilePathMatcher(pathPattern);

  const paths = Object.keys(fileMap).sort().filter(matchPath);
  const matches = [];
  let matchedFiles = 0;
  let totalMatches = 0;
  let truncated = false;

  for (const filePath of paths) {
    const content = fileMap[filePath];
    if (typeof content !== 'string' || !content) continue;
    pattern.lastIndex = 0;
    let fileHits = 0;
    let lineStarts = null;
    let lines = null;
    for (let m; (m = pattern.exec(content));) {
      if (!m[0].length) { pattern.lastIndex++; continue; }
      totalMatches++;
      if (fileHits === 0) matchedFiles++;
      if (matches.length < cap && fileHits < perFileCap) {
        if (!lineStarts) {
          lineStarts = buildLineIndex(content);
          lines = content.split('\n');
        }
        const index = m.index;
        const end = index + m[0].length;
        const line = lineNumberAt(lineStarts, index);
        const lineText = limit((lines[line - 1] || '').replace(/\r$/, ''), 220);
        const ctxStart = Math.max(0, line - 2);
        const ctxEnd = Math.min(lines.length, line + 1);
        const context = limit(
          lines.slice(ctxStart, ctxEnd).map((l, idx) => `${ctxStart + idx + 1}: ${l.replace(/\r$/, '')}`).join('\n'),
          460
        );
        matches.push({ path: filePath, line, index, end, match: limit(m[0], 140), lineText, context });
        fileHits++;
      } else {
        truncated = true;
      }
    }
  }

  return {
    query,
    filesSearched: paths.length,
    matchedFiles,
    filesMatched: matchedFiles,
    totalMatches,
    truncated,
    matches
  };
}

// 跨全部或指定路径过滤文件的原子批量替换（支持字面替换防 $ 误吞、正则替换与 dryRun 预览）。
export function replaceInFiles(fileMap, options = {}) {
  if (!fileMap || typeof fileMap !== 'object') throw new Error('项目文件映射无效。');
  const {
    query,
    replacement,
    regex = false,
    ignoreCase = false,
    pathPattern = '',
    dryRun = false,
    maxFiles = 64,
    maxReplacements = 400
  } = options || {};
  if (!query) throw new Error('请提供要替换的原文或正则。');
  if (typeof replacement !== 'string') throw new Error('请提供替换后的文字 replacement。');
  const fileCap = Math.max(1, Math.min(200, Number(maxFiles) || 64));
  const replaceCap = Math.max(1, Math.min(2000, Number(maxReplacements) || 400));
  const pattern = compilePattern(query, { regex, ignoreCase });
  const matchPath = compilePathMatcher(pathPattern);

  const paths = Object.keys(fileMap).sort().filter(matchPath);
  const nextFiles = { ...fileMap };
  const changedFiles = [];
  let totalReplacements = 0;

  for (const filePath of paths) {
    const content = fileMap[filePath];
    if (typeof content !== 'string' || !content) continue;
    pattern.lastIndex = 0;
    let countInFile = 0;
    const samples = [];
    let lineStarts = null;
    const updated = content.replace(pattern, function(matched) {
      if (!matched.length) return matched;
      countInFile++;
      totalReplacements++;
      if (totalReplacements > replaceCap) {
        throw new Error(`跨文件替换总数超过安全上限（${replaceCap} 处），请缩小 pathPattern 或查询条件。`);
      }
      const offset = arguments[arguments.length - 2];
      if (samples.length < 3) {
        if (!lineStarts) lineStarts = buildLineIndex(content);
        samples.push({ line: lineNumberAt(lineStarts, offset), before: limit(matched, 80) });
      }
      if (!regex) return replacement;
      // 正则模式支持 $1/$& 等标准捕获组回填
      const groups = Array.prototype.slice.call(arguments, 1, arguments.length - 2);
      return replacement.replace(/\$(?:\$|&|`|'|(\d{1,2}))/g, (tok, num) => {
        if (tok === '$$') return '$';
        if (tok === '$&') return matched;
        if (tok === '$`') return content.slice(0, offset);
        if (tok === "$'") return content.slice(offset + matched.length);
        const idx = Number(num) - 1;
        return idx >= 0 && idx < groups.length && groups[idx] !== undefined ? groups[idx] : '';
      });
    });
    if (countInFile > 0 && updated !== content) {
      if (changedFiles.length >= fileCap) {
        throw new Error(`单次跨文件替换波及文件数超过上限（${fileCap} 个），请使用 pathPattern 分批处理。`);
      }
      changedFiles.push({ path: filePath, replacements: countInFile, samples });
      if (!dryRun) nextFiles[filePath] = updated;
    }
  }

  return {
    filesScanned: paths.length,
    changedCount: changedFiles.length,
    totalReplacements,
    dryRun: !!dryRun,
    changedFiles,
    nextFiles
  };
}

// Every edit in a batch targets the same revision. A mismatch rejects the entire batch.
export function applyEdits(source, changes) {
  if (!changes.length || changes.length > 40) throw new Error('一次可提交 1 至 40 个修改。');
  let cachedLineStarts = null;
  const lineOf = pos => {
    if (!cachedLineStarts) cachedLineStarts = buildLineIndex(source);
    return lineNumberAt(cachedLineStarts, pos);
  };
  const edits = changes.map(({ before, after, index }, idx) => {
    if (!before || typeof after !== 'string') throw new Error('需要原文和新文字。');
    const start = index == null ? source.indexOf(before) : index;
    if (!Number.isSafeInteger(start) || start < 0 || !source.startsWith(before, start)) {
      const probe = before.split(/\r?\n/).map(s => s.trim()).find(s => s.length >= 6)?.slice(0, 80);
      const nearPos = probe ? source.indexOf(probe) : -1;
      const hint = nearPos >= 0
        ? `（相近首行位于第 ${lineOf(nearPos)} 行附近，请先用 read_file / find_text 读取最新原文，或改用 replace_lines 按行号替换）`
        : '（请先用 read_file / find_text 重新搜索当前源码，或改用 replace_lines 按行号替换）';
      throw new Error(`第 ${idx + 1} 项原文不匹配。${hint}`);
    }
    if (index == null && source.indexOf(before, start + 1) !== -1) {
      throw new Error(`第 ${idx + 1} 项原文出现多次（首次位于第 ${lineOf(start)} 行）。请补全上下文，提供搜索得到的精确起点 index，或改用 replace_lines 按行号替换。`);
    }
    return { start, end: start + before.length, after };
  }).sort((a, b) => a.start - b.start);
  let end = 0, result = '';
  for (const edit of edits) {
    if (edit.start < end) throw new Error('同批修改有重叠，未应用本批。');
    result += source.slice(end, edit.start) + edit.after;
    end = edit.end;
  }
  result += source.slice(end);
  if (result === source) {
    const noopIndices = changes
      .map((c, i) => (c.before === c.after ? i + 1 : -1))
      .filter(i => i > 0);
    if (noopIndices.length) {
      throw new Error(`本批未产生修改：第 ${noopIndices.join('、')} 项的 before 与 after 完全相同（当前源码已是目标内容）。请勿重复提交，直接继续下一步或调用 run_browser 验证。`);
    }
    throw new Error('本批未产生修改（替换结果与当前源码完全一致）。请勿重复提交，先用 read_file 核对最新内容或直接继续下一步。');
  }
  return result;
}

// 按 1-indexed 行号范围执行原子批量替换、插入或删除，彻底免去复制超长 before 原文的摩擦。
export function applyLineEdits(source, operations) {
  if (!Array.isArray(operations) || !operations.length || operations.length > 40) {
    throw new Error('一次可提交 1 至 40 个按行修改操作。');
  }
  const eol = source.includes('\r\n') && !source.replace(/\r\n/g, '').includes('\n') ? '\r\n' : '\n';
  const lines = source.split(/\r?\n/);
  const totalLines = lines.length;

  const normalized = operations.map(op => {
    const kind = op.op || (op.insertAtLine != null || op.line != null ? 'insert' : 'replace');
    if (kind === 'insert') {
      const line = op.line ?? op.insertAtLine;
      const position = op.position === 'before' ? 'before' : 'after';
      if (!Number.isInteger(line) || line < 0 || line > totalLines) {
        throw new Error(`插入行号 ${line} 超出范围（当前文件共 ${totalLines} 行）。`);
      }
      if (typeof op.content !== 'string') throw new Error('插入操作需要字符串 content。');
      if (op.expectedLineText != null && line >= 1) {
        if (!lines[line - 1].includes(op.expectedLineText)) {
          throw new Error(`第 ${line} 行锚点不匹配，请先用 read_file 核对行号。`);
        }
      }
      const insertAt = position === 'before' ? Math.max(0, line - 1) : line;
      return { kind: 'insert', startIdx: insertAt, endIdx: insertAt, lines: op.content === '' ? [] : op.content.split(/\r?\n/) };
    }
    if (kind === 'delete' || kind === 'replace') {
      const startLine = op.startLine;
      const endLine = op.endLine ?? startLine;
      if (!Number.isInteger(startLine) || !Number.isInteger(endLine) || startLine < 1 || endLine < startLine || endLine > totalLines) {
        throw new Error(`行号范围 [${startLine}, ${endLine}] 超出范围（当前文件共 ${totalLines} 行）。`);
      }
      if (op.expectedStartText != null && !lines[startLine - 1].includes(op.expectedStartText)) {
        throw new Error(`第 ${startLine} 行起始锚点不匹配，请先用 read_file 核对行号。`);
      }
      const newLines = kind === 'delete' || op.content === ''
        ? []
        : String(op.content ?? '').split(/\r?\n/);
      return { kind, startIdx: startLine - 1, endIdx: endLine, lines: newLines };
    }
    throw new Error('不支持的行编辑操作类型：' + kind);
  }).sort((a, b) => a.startIdx - b.startIdx || a.endIdx - b.endIdx);

  for (let i = 1; i < normalized.length; i++) {
    if (normalized[i].startIdx < normalized[i - 1].endIdx) {
      throw new Error('同批按行修改范围有重叠，未应用本批。');
    }
  }

  const out = [];
  let cursor = 0;
  for (const edit of normalized) {
    for (let i = cursor; i < edit.startIdx; i++) out.push(lines[i]);
    for (const l of edit.lines) out.push(l);
    cursor = edit.endIdx;
  }
  for (let i = cursor; i < totalLines; i++) out.push(lines[i]);

  const result = out.join(eol);
  if (result === source) throw new Error('本批按行操作未产生修改（目标行内容已与新内容完全一致）。请勿重复提交，直接继续下一步或调用 run_browser 验证。');
  return result;
}

export function replaceLines(source, { startLine, endLine, content = '', expectedStartText } = {}) {
  return applyLineEdits(source, [{ op: 'replace', startLine, endLine: endLine ?? startLine, content, expectedStartText }]);
}

export function insertAtLine(source, { line, content, position = 'after', expectedLineText } = {}) {
  return applyLineEdits(source, [{ op: 'insert', line, content, position, expectedLineText }]);
}

// 大文件分段写入（append / prepend / after_marker / before_marker），无需每次整文件回传。
export function appendOrReplaceChunk(source, { mode = 'append', content = '', marker = '', separator = '\n' } = {}) {
  if (typeof content !== 'string' || !content.length) throw new Error('分段写入需要非空 content。');
  const existing = String(source ?? '');
  if (mode === 'append') {
    if (!existing) return content;
    const joiner = separator && !existing.endsWith(separator) && !content.startsWith(separator) ? separator : '';
    return existing + joiner + content;
  }
  if (mode === 'prepend') {
    if (!existing) return content;
    const joiner = separator && !content.endsWith(separator) && !existing.startsWith(separator) ? separator : '';
    return content + joiner + existing;
  }
  if (mode === 'after_marker' || mode === 'before_marker') {
    if (!marker) throw new Error(mode + ' 模式需要提供唯一 marker。');
    const pos = existing.indexOf(marker);
    if (pos < 0) throw new Error('未找到标记：' + limit(marker, 80));
    if (existing.indexOf(marker, pos + 1) >= 0) throw new Error('标记出现多次，请提供唯一 marker。');
    const at = mode === 'after_marker' ? pos + marker.length : pos;
    return existing.slice(0, at) + content + existing.slice(at);
  }
  throw new Error('不支持的分段写入模式：' + mode);
}

function deltaLine(segments, kind, line, content) {
  const last = segments.at(-1);
  if (last && last.kind === kind && last.lines.length < 8 && line === last.start + last.lines.length) {
    last.lines.push(content);
  } else {
    segments.push({ kind, start: line, lines: [content] });
  }
}

// Keep large inline slides responsive. Do not calculate a character diff across a whole deck.
export function differences(oldText, newText) {
  if (oldText === newText) return { added: 0, removed: 0, segments: [], clipped: false };
  const parts = diffLines(oldText, newText, { ignoreWhitespace: false, timeout: 200, maxEditLength: 1000 });
  if (!parts) {
    return {
      added: newText.split('\n').length, removed: oldText.split('\n').length,
      segments: [{ kind: 'delete', start: 1, lines: [limit(oldText, 4500)] }, { kind: 'add', start: 1, lines: [limit(newText, 4500)] }],
      clipped: true
    };
  }
  let oldLine = 1, newLine = 1, added = 0, removed = 0, displayed = 0, clipped = false;
  const segments = [];
  for (const part of parts) {
    const count = part.count || 0;
    if (part.added || part.removed) {
      if (part.added) added += count;
      else removed += count;
      const lines = part.value.split('\n');
      if (!lines.at(-1)) lines.pop();
      for (let i = 0; i < lines.length; i++) {
        if (++displayed > 320) { clipped = true; break; }
        if (lines[i].length > 6400) clipped = true;
        deltaLine(segments, part.added ? 'add' : 'delete', (part.added ? newLine : oldLine) + i, limit(lines[i], 6400));
      }
    }
    if (!part.added) oldLine += count;
    if (!part.removed) newLine += count;
  }
  return { added, removed, segments, clipped };
}
