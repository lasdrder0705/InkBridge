import { diffArrays } from 'diff';
import { zipSync, zlibSync } from 'fflate';
import { differences, limit } from './edits.js';
import { assertProject, materialize, normalizeSource } from './project.js';

const utf8 = new TextEncoder();
const encode = text => utf8.encode(text);
const invalidGit = '提交记录或分支信息不完整，无法打开此项目。';
function requireThat(ok, message=invalidGit) {
  if (!ok) throw new Error(message);
}

// Local numbers are stable across checkouts. All parents precede their children,
// including gaps left over from a version-1 book's bounded history.
export function linearGit(entries) {
  const commits = entries.map((entry, i) => ({...entry, parents:i ? [entries[i-1].n] : []}));
  return {current:'main', branches:[{name:'main', head:commits.at(-1).n}], commits};
}

function ref(git, name=git.current) {
  const branch = git.branches.find(b => b.name === name);
  requireThat(branch, '找不到指定的分支。');
  return branch;
}

function checkName(name) {
  // A name becomes a ZIP path component. Restrict to portable Git refs and
  // reject directory/file and case collisions even on insensitive volumes.
  const valid = typeof name === 'string' && name.length <= 128 && encode(name).length <= 128
    && name === name.normalize('NFC') && !/^head$/i.test(name)
    && name.split('/').every(part => /^[\p{L}\p{N}_][\p{L}\p{N}_.-]*$/u.test(part)
      && !part.includes('..') && !/(?:\.|\.lock)$/i.test(part)
      && !/^(?:con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\.|$)/i.test(part));
  requireThat(valid, '分支名请使用中文、字母、数字、下划线或短横线，可用斜线分组。请勿以点或短横线开头，最长 128 字节。');
}

function validateRefs(branches) {
  const paths = new Map();
  for (const {name} of branches) {
    checkName(name);
    let path = '';
    for (const part of name.split('/')) {
      path = path ? path+'/'+part : part;
      const key = path.normalize('NFKC').toUpperCase();
      const directory = path !== name;
      requireThat(!paths.has(key) || (directory && paths.get(key) === path),
        '此分支名已被占用，或与已有分支的路径冲突。');
      paths.set(key, directory ? path : null);
    }
  }
}

function ancestors(git, heads) {
  const seen = new Set(heads);
  for (let i=git.commits.length-1; i>=0; i--) {
    const entry = git.commits[i];
    if (seen.has(entry.n)) for (const parent of entry.parents) seen.add(parent);
  }
  return seen;
}

export function validateGit(git) {
  requireThat(Array.isArray(git?.commits) && git.commits.length && Array.isArray(git.branches)
    && git.branches.length && typeof git.current === 'string');
  const numbers = new Set();
  let previous = 0;
  for (const entry of git.commits) {
    requireThat(Number.isSafeInteger(entry?.n) && entry.n > previous && entry.n < Number.MAX_SAFE_INTEGER
      && Number.isSafeInteger(entry.at) && entry.at >= 0 && entry.at <= 8640000000000000
      && typeof entry.label === 'string' && Array.isArray(entry.parents)
      && (previous ? entry.parents.length >= 1 && entry.parents.length <= 2 : entry.parents.length === 0)
      && new Set(entry.parents).size === entry.parents.length
      && entry.parents.every(n => numbers.has(n)));
    numbers.add(entry.n);
    previous = entry.n;
  }
  for (const branch of git.branches) requireThat(numbers.has(branch?.head));
  validateRefs(git.branches);
  ref(git);
  requireThat(ancestors(git, git.branches.map(b=>b.head)).size === numbers.size);
}

export function getCommit(book, n=ref(book.git).head) {
  const entry = book.git.commits.find(c => c.n === n);
  requireThat(entry, '找不到指定的提交。');
  return entry;
}

export function gitLog(book, name=book.git.current) {
  const reachable = ancestors(book.git, [ref(book.git, name).head]);
  return book.git.commits.filter(entry => reachable.has(entry.n)).reverse();
}

// Keep the small first-parent view used by the editor. It never removes commits.
export function currentVersions(git) {
  const result = [];
  let n = ref(git).head;
  for (let i=git.commits.length-1; i>=0 && result.length<11; i--) {
    const entry = git.commits[i];
    if (entry.n !== n) continue;
    result.push(entry);
    n = entry.parents[0];
  }
  if (n != null) result.push(git.commits[0]);
  return result.reverse();
}

function update(book, git) {
  book.versions = currentVersions(git);
  book.git = git;
}

function moveHead(book, head, commits=book.git.commits) {
  const {current, branches} = book.git;
  update(book, {current, commits, branches:branches.map(b=>b.name === current ? {...b,head} : b)});
}

const sameAsset = (a,b) => a === b || !!(a && b && a.id === b.id && a.url === b.url
  && a.name === b.name && a.mime === b.mime);
function sameFiles(a, b) {
  if (!a && !b) return true;
  if (!a || !b) return false;
  const ka = Object.keys(a), kb = Object.keys(b);
  if (ka.length !== kb.length) return false;
  return ka.every(k => Object.hasOwn(b, k) && a[k] === b[k]);
}
export function sameProject(a, b) {
  return a.source === b.source && a.assets.length === b.assets.length
    && a.assets.every((asset,i) => sameAsset(asset,b.assets[i]))
    && sameFiles(a.files, b.files);
}

export function commitProject(book, revision, secondParent) {
  const {commits} = book.git;
  const parents = [ref(book.git).head];
  if (secondParent != null) parents.push(getCommit(book,secondParent).n);
  const entry = {project:assertProject(revision.project), n:commits.at(-1).n+1, at:Date.now(),
    label:limit(String(revision.label || '').trim(), 160) || '更新课件', needsCheck:!!revision.needsCheck, parents};
  moveHead(book, entry.n, [...commits,entry]);
  return entry;
}

export function compareCommits(book, fromN, toN) {
  const before = getCommit(book,fromN), after = getCommit(book,toN);
  const old = new Map(before.project.assets.map(a=>[a.id,a]));
  const assets = [];
  for (const a of after.project.assets) {
    const prior = old.get(a.id);
    if (!prior) assets.push('新增素材　'+a.name);
    else if (!sameAsset(prior,a)) assets.push('替换素材　'+prior.name+' → '+a.name);
    old.delete(a.id);
  }
  for (const a of old.values()) assets.push('移除素材　'+a.name);
  return {before,after,assets,...differences(before.project.source,after.project.source)};
}

function requireClean(book) {
  requireThat(book.buffer == null && !book.pending, '当前有未提交的改动，请先提交或放弃改动。');
}

// Sessions and goals belong to a branch, never to the commit graph or ZIP.
export function branchRecord({name,head,workspace}) {
  if (workspace == null) return {name,head};
  const invalid = '本地分支会话数据无效，无法保存。';
  requireThat(typeof workspace === 'object' && !Array.isArray(workspace)
    && [Object.prototype,null].includes(Object.getPrototypeOf(workspace)), invalid);
  let json;
  try { json = JSON.stringify(workspace); } catch { throw new Error(invalid); }
  requireThat(json?.startsWith('{'), invalid);
  requireThat(encode(json).length <= 4*1024*1024, '分支的会话和目标超过 4 MiB，请先精简对话。');
  return {name,head,workspace:JSON.parse(json)};
}

export function switchBranch(book, name) {
  requireClean(book);
  const target = ref(book.git,name);
  if (target.name === book.git.current) return target;
  update(book, {...book.git,current:name});
  return target;
}

export function createBranch(book, name, fromN) {
  requireClean(book);
  validateRefs([...book.git.branches,{name}]);
  const current = ref(book.git), head = getCommit(book,fromN).n;
  const target = branchRecord({name,head,workspace:head === current.head ? current.workspace : undefined});
  update(book, {...book.git,current:name,branches:[...book.git.branches,target]});
  return target;
}

export function renameBranch(book, oldName, name) {
  const {current,branches} = book.git;
  const target = ref(book.git,oldName);
  const renamed = branches.map(b=>b === target ? {...b,name} : b);
  validateRefs(renamed);
  update(book, {...book.git,current:current === oldName ? name : current,branches:renamed});
}

export function deleteBranch(book, name) {
  const target = ref(book.git,name);
  requireThat(target.name !== book.git.current, '无法删除当前分支，请先切换到其他分支。');
  requireThat(ancestors(book.git,[ref(book.git).head]).has(target.head),
    '此分支还有未合并的提交，请先将其合并到当前分支。');
  update(book, {...book.git,branches:book.git.branches.filter(b=>b !== target)});
}

const lineStart = (text,at) => at === 0 || text[at-1] === '\n' || (text[at-1] === '\r' && text[at] !== '\n');

// Trim each branch against the base independently. Only whole, identical lines
// are anchors. Keep CRLF together and don't invent a newline at EOF.
function changedSpan(base, next) {
  let start = 0, end = base.length, to = next.length;
  while (start < end && start < to && base[start] === next[start]) start++;
  while (!lineStart(base,start) || !lineStart(next,start)) start--;
  while (end > start && to > start && base[end-1] === next[to-1]) { end--; to--; }
  while (end < base.length && (!lineStart(base,end) || !lineStart(next,to))) { end++; to++; }
  return {start,end,to};
}

function linesIn(text, start, end) {
  const rows = [], newline = /\r\n?|\n/g;
  newline.lastIndex = start;
  while (start < end) {
    // Bound tokenization before diff's timeout starts on a large rewrite.
    if (rows.length >= 100000) return null;
    const to = newline.exec(text) ? newline.lastIndex : end;
    rows.push(text.slice(start,to));
    start = to;
  }
  return rows;
}

function lineEdits(base, next) {
  const {start,end,to} = changedSpan(base,next);
  const old = linesIn(base,start,end), rows = linesIn(next,start,to);
  if (!old || !rows) return null;
  const edits = [], removed = new Set(), added = new Set();
  let at = start;
  if (old.length === rows.length) {
    // Several identical placeholders can be filled in one pass. Compare their
    // original positions directly, except where content appears to have moved.
    for (let i=0; i<old.length; i++) {
      if (old[i] !== rows[i]) {
        if (edits.length >= 1000) return null;
        removed.add(old[i]);
        edits.push({start:at,end:at+old[i].length,value:rows[i]});
      }
      at += old[i].length;
    }
    return edits.some(e=>removed.has(e.value)) ? null : edits;
  }

  const parts = diffArrays(old,rows,{timeout:200,maxEditLength:1000});
  if (!parts) return null;
  const text = row=>row.replace(/(?:\r\n?|\n)$/,'');
  let edit;
  for (const part of parts) {
    if (!part.added && !part.removed) edit = null;
    else if (!edit) {
      edit = {start:at,end:at,value:''};
      edits.push(edit);
    }
    for (const row of part.value) {
      if (!part.added) at += row.length;
      if (part.removed) { removed.add(text(row)); edit.end = at; }
      if (part.added) { added.add(text(row)); edit.value += row; }
    }
  }
  // Repeated lines can let an insertion/deletion slide onto a different copy.
  // Check both the changed span and its two immediate unchanged neighbours.
  if (old.some(row=>added.has(text(row))) || rows.some(row=>removed.has(text(row)))) return null;
  let before = start-1, after = end+1;
  while (before > 0 && !lineStart(base,before)) before--;
  while (after < base.length && !lineStart(base,after)) after++;
  const ambiguous = row=>removed.has(text(row)) || added.has(text(row));
  if ((start && ambiguous(base.slice(before,start))) || (end<base.length && ambiguous(base.slice(end,after)))) return null;
  return edits;
}

function combineText(base, ours, theirs) {
  if (ours === theirs || theirs === base) return ours;
  if (ours === base) return theirs;
  const a = lineEdits(base,ours), b = lineEdits(base,theirs);
  if (!a || !b) return null;
  const changes = [...a,...b].sort((x,y)=>x.start-y.start || x.end-y.end);
  let last, cursor = 0, result = '';
  for (const change of changes) {
    if (last && last.start === change.start && last.end === change.end && last.value === change.value) continue;
    // Distinct insertions at one boundary, or an insertion inside a replacement,
    // cannot be ordered without guessing.
    if (change.start < cursor || change.start === last?.start) return null;
    if (change.start === cursor && last?.value && !/[\r\n]$/.test(last.value)) return null;
    result += base.slice(cursor,change.start) + change.value;
    cursor = change.end;
    last = change;
  }
  return result + base.slice(cursor);
}

function imageUses(project) {
  const uses = new Map();
  for (const [,id] of project.source.matchAll(/inkasset:\/\/(a\d+)/g)) {
    uses.set(id,(uses.get(id) || 0)+1);
  }
  return uses;
}

function combineProjects(base, ours, theirs) {
  const source = combineText(base.source,ours.source,theirs.source);
  if (source == null) return {reason:'双方改动重叠、重复行的位置不明确或变动过多，无法自动合并。'};
  const [original,a,b] = [base,ours,theirs].map(p=>new Map(p.assets.map(asset=>[asset.id,asset])));
  const assets = [];
  let uses;
  for (const id of new Set([...a.keys(),...b.keys()])) {
    const prev = original.get(id), left = a.get(id), right = b.get(id);
    let asset;
    if (sameAsset(left,right) || sameAsset(prev,right)) asset = left;
    else if (sameAsset(prev,left)) asset = right;
    else return {reason:'两个分支对素材 '+id+' 使用了不同内容。'};
    // Asset URLs are interned outside the source. Merging a replacement with
    // another branch's removal of the image can silently hide the replacement.
    if (prev && left && right && left.url !== right.url) {
      uses ??= [base,ours,theirs].map(imageUses);
      const unmodified = left.url === prev.url ? uses[1] : uses[2];
      if (uses[1].get(id) !== uses[2].get(id) && unmodified.get(id) !== uses[0].get(id))
        return {reason:'一个分支替换了素材 '+id+'，另一个分支修改了它的引用。'};
    }
    if (asset) assets.push(asset);
  }
  try {
    const warnings = [...new Set([...ours.warnings,...theirs.warnings])];
    const project = normalizeSource({...ours,assets,warnings},source);
    return {project};
  } catch (error) {
    return {reason:'合并后的课件无法通过校验。'+error.message};
  }
}

export function mergeBranch(book, source, resolution) {
  requireClean(book);
  requireThat(resolution == null || ['ours','theirs'].includes(resolution), '请选择需要保留的分支内容。');
  const {git} = book, ours = ref(git).head, theirs = ref(git,source).head;
  const left = ancestors(git,[ours]);
  if (left.has(theirs)) return {kind:'up-to-date',head:ours};
  const right = ancestors(git,[theirs]);
  if (right.has(ours)) {
    moveHead(book,theirs);
    return {kind:'fast-forward',head:theirs};
  }

  const mine = getCommit(book,ours), other = getCommit(book,theirs);
  let project, label = '合并分支 '+source;
  if (resolution) {
    project = resolution === 'ours' ? mine.project : other.project;
    label += resolution === 'ours' ? '（保留当前分支内容）' : '（采用来源分支内容）';
  } else {
    const common = git.commits.filter(c=>left.has(c.n) && right.has(c.n));
    const parents = new Set(common.flatMap(c=>c.parents));
    const bases = common.filter(c=>!parents.has(c.n));
    const merged = bases.length === 1 ? combineProjects(bases[0].project,mine.project,other.project)
      : {reason:'存在多个共同基线，无法自动判断应保留的内容。'};
    if (!merged.project) return {kind:'conflict',ours,theirs,reason:merged.reason};
    project = merged.project;
  }
  const entry = commitProject(book,{project,label,needsCheck:true},theirs);
  return {kind:'merged',head:entry.n};
}

const fileName = 'index.html';
const maxZip = 64*1024*1024;
const zipError = 'Git 仓库过大，无法在本机安全打包。请先导出当前 HTML，已保存的分支和提交仍保留。';
const hex = bytes => Array.from(bytes, x=>x.toString(16).padStart(2,'0')).join('');
const concat = (a,b) => {
  const data = new Uint8Array(a.length+b.length);
  data.set(a);
  data.set(b,a.length);
  return data;
};

// Standard Git object identifiers. Some offline WKWebView contexts expose
// crypto.getRandomValues without SubtleCrypto; in those the host uses CryptoKit.
async function gitDigest(bytes, fallback) {
  if (typeof globalThis.crypto?.subtle?.digest === 'function') {
    try { return new Uint8Array(await globalThis.crypto.subtle.digest('SHA-1',bytes)); }
    catch (error) {
      if (error.name !== 'NotSupportedError' && error.name !== 'SecurityError') throw error;
    }
  }
  requireThat(typeof fallback === 'function', '此环境无法计算 Git 文件标识，请在课件工坊应用内导出。');
  const result = await fallback(bytes);
  if (result instanceof Uint8Array && result.length === 20) return result;
  requireThat(typeof result === 'string' && /^[a-f0-9]{40}$/i.test(result), 'Git 文件标识计算失败。');
  return Uint8Array.from(result.match(/../g), byte=>parseInt(byte,16));
}

// A real v2 Git index makes the extracted working tree clean immediately. Zero
// stat timestamps cause Git to verify index.html on the first status/checkout.
async function gitIndex(blob, size, fallback) {
  const path = encode(fileName);
  const header = 12, fixed = 62;
  const index = new Uint8Array(header + Math.ceil((fixed+path.length+1)/8)*8);
  const view = new DataView(index.buffer);
  index.set(encode('DIRC'));
  view.setUint32(4,2);
  view.setUint32(8,1);
  view.setUint32(header+24,0o100644);
  view.setUint32(header+36,size);
  index.set(blob,header+40);
  view.setUint16(header+60,path.length);
  index.set(path,header+fixed);
  return concat(index,await gitDigest(index,fallback));
}

export async function exportGitZip(book, fallbackDigest) {
  // Capture an immutable graph before awaiting a digest. Drafts, chats, goals,
  // model settings and unattached assets never become files or commit metadata.
  const git = {...book.git,branches:book.git.branches.map(({name,head})=>({name,head}))};
  validateGit(git);
  const head = ref(git).head, ids = new Map(), files = Object.create(null);
  // Git loose objects are already zlib-compressed. Store them verbatim in ZIP
  // and budget each header and byte before allocating the final archive.
  let budget = maxZip-22, count = 0, currentBlob, currentSize;
  function add(path, bytes) {
    budget -= 76 + 2*encode(path).length + bytes.length;
    requireThat(++count < 65535 && budget >= 0, zipError);
    files[path] = bytes;
  }
  async function object(type, body) {
    const data = concat(encode(type+' '+body.length+'\0'), body);
    const raw = await gitDigest(data, fallbackDigest), id = hex(raw);
    const path = '.git/objects/'+id.slice(0,2)+'/'+id.slice(2);
    if (!files[path]) add(path,zlibSync(data,{level:3}));
    return {id,raw};
  }

  add('.git/HEAD',encode('ref: refs/heads/'+git.current+'\n'));
  add('.git/config',encode('[core]\n\trepositoryformatversion = 0\n\tbare = false\n\tfilemode = false\n\tautocrlf = false\n'));
  for (const entry of git.commits) {
    const content = encode(materialize(entry.project));
    const blob = await object('blob',content);
    if (entry.n === head) {
      currentBlob = blob.raw;
      currentSize = content.length;
      add(fileName,content);
    }
    const tree = await object('tree',concat(encode('100644 '+fileName+'\0'),blob.raw));
    const parents = entry.parents.map(n=>'parent '+ids.get(n)+'\n').join('');
    const who = 'InkBridge <html-lab@inkbridge.invalid> '+Math.floor(entry.at/1000)+' +0000';
    const subject = limit(entry.label.replace(/[\x00-\x1f\x7f]+/g,' ').trim(),160) || '更新课件';
    const message = 'tree '+tree.id+'\n'+parents+'author '+who+'\ncommitter '+who+'\n\n'
      +subject+'\n\nInkBridge-Version: '+entry.n+'\n';
    const commit = await object('commit',encode(message));
    ids.set(entry.n,commit.id);
  }
  for (const branch of git.branches) add('.git/refs/heads/'+branch.name,encode(ids.get(branch.head)+'\n'));
  add('.git/index',await gitIndex(currentBlob,currentSize,fallbackDigest));
  return zipSync(files,{level:0});
}
