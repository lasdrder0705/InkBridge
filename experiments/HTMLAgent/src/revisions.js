import { assertProject } from './project.js';
import { limit } from './edits.js';
import { linearGit, currentVersions, validateGit, getCommit, sameProject, commitProject, branchRecord } from './localgit.js';
export { sameProject };

export function newID(){
  if (globalThis.crypto.randomUUID) return crypto.randomUUID();
  const random = crypto.getRandomValues(new Uint8Array(16));
  random[6] = (random[6] & 15) | 64; random[8] = (random[8] & 63) | 128;
  const hex = [...random].map(n=>n.toString(16).padStart(2,'0')).join('');
  return hex.slice(0,8)+'-'+hex.slice(8,12)+'-'+hex.slice(12,16)+'-'+hex.slice(16,20)+'-'+hex.slice(20);
}
export const base = book => book.versions.at(-1).project;
export const active = book => book.pending?.project ?? base(book);
export const isNewDocument = book => !!book.blank && book.buffer==null &&
  active(book).source === book.versions[0].project.source;
export function isUntouchedBlank(book) {
  if (!book || book.persisted || !book.blank || book.name !== '新课件.html') return false;
  if (!isNewDocument(book) || book.pending != null || book.versions.length !== 1) return false;
  if (book.git.commits.length !== 1 || book.git.branches.length !== 1) return false;
  if (active(book).assets.length > 0) return false;
  if (book.messages?.length) return false;
  const ws = book.workspace;
  if (!ws) return true;
  if (ws.goal || (ws.instructions && ws.instructions.trim())) return false;
  return ws.chats.every(c =>
    !c.items.length && !c.pinned && !c.archived && !c.folder && !c.customName && c.name === '新对话'
  );
}
export function newBook(project, label, options = {}) {
  const entry = {project:assertProject(project), label:String(label || '初始版本'), at:Date.now(), n:1};
  const git = linearGit([entry]);
  return {id:newID(), name:project.name, git, versions:currentVersions(git), pending:null,
          example:!!options.example, blank:!!options.blank, persisted:false, buffer:null, messages:[], truncated:false};
}
export function stage(book, project, label){
  assertProject(project);
  book.pending = sameProject(base(book),project) ? null : {
    project, at:Date.now(), label:limit(label,110), n:book.git.commits.at(-1).n + 1
  };
  book.buffer = null;
}
export function accept(book, label){
  if(!book.pending) return;
  if(book.buffer != null) throw new Error('请先预览源码修改，再提交当前版本。');
  const entry = commitProject(book,{...book.pending,label:label ?? book.pending.label});
  book.pending = null;
  book.buffer = null;
  return entry;
}
export function reject(book){ book.pending=null; book.buffer=null; }
export function restore(book, number) {
  if(!Number.isSafeInteger(number)) throw new Error('请选择需要恢复的版本。');
  const entry = getCommit(book, number);
  stage(book,entry.project,'恢复版本 '+number);
  if (book.pending) book.pending.needsCheck = !!entry.needsCheck;
}

// Assets and unchanged source strings are interned across revisions. Credentials never enter the book.
export function snapshotBook(book) {
  validateGit(book.git);
  const urls = new Map(), sources = new Map();
  const intern = (map,value) => {
    if(!map.has(value)) map.set(value,map.size);
    return map.get(value);
  };
  const pack = revision => {
    if(!revision) return null;
    const {project,label,n,at,parents}=revision;
    let files;
    if (project.files && typeof project.files === 'object') {
      files = {};
      for (const [filePath, content] of Object.entries(project.files)) {
        files[filePath] = intern(sources, content);
      }
    }
    return {label,n,at,parents,chatID:revision.chatID,needsCheck:!!revision.needsCheck,source:intern(sources,project.source),warnings:project.warnings,
            ...(files ? { files } : {}),
            ...(project.stack ? { stack: project.stack } : {}),
            assets:project.assets.map(a=>({id:a.id,name:a.name,mime:a.mime,data:intern(urls,a.url)}))};
  };
  const {current,branches,commits} = book.git;
  const messages = branches.find(b=>b.name===current).workspace ? [] : book.messages;
  const raw = {
    format:2,id:book.id,name:book.name,example:book.example,blank:book.blank,
    truncated:book.truncated, git:{current,branches:branches.map(branchRecord),commits:commits.map(pack)},pending:pack(book.pending),
    buffer:book.buffer == null ? null : intern(sources,book.buffer),
    sources:[...sources.keys()],urls:[...urls.keys()],
    messages:messages.slice(-18).map(m=>({role:m.role,text:limit(m.text,6000),status:m.status,
      demo:!!m.demo,usage:limit(m.usage,200),
      steps:m.steps?.slice(-28).map(s=>({id:s.id,name:s.name,title:s.title,status:s.status,detail:limit(s.detail,240)}))}))
  };
  const payload = JSON.stringify(raw);
  const bytes = new TextEncoder().encode(payload).length;
  // A parent may be referenced by another branch. Never drop it to make room.
  if (bytes > 64*1024*1024) throw new Error('副本超过 64 MiB，当前更改未保存。请导出 HTML 并打开新副本，原有提交仍保留。');
  return {payload,versions:book.versions,truncated:book.truncated};
}
export const encodeBook=book=>snapshotBook(book).payload;

export function decodeBook(payload, id) {
  const raw = JSON.parse(payload);
  const legacy = raw?.format === 1;
  const entries = legacy ? raw.versions : raw?.git?.commits;
  if ((!legacy && raw?.format !== 2) || raw.id !== id || !Array.isArray(entries) || !entries.length ||
      (legacy ? entries.length > 12 : !Array.isArray(raw.git.branches)) ||
      !Array.isArray(raw.urls) || !Array.isArray(raw.sources) || !Array.isArray(raw.messages ?? []))
    throw new Error('无法识别此副本。');
  const read = (list, index) => {
    if (!Number.isInteger(index) || index < 0 || typeof list[index] !== 'string') throw new Error('缺少版本所需的源码或素材。');
    return list[index];
  };
  const unpack = r => {
    if (!Number.isSafeInteger(r?.n) || typeof r.label!=='string' || !Array.isArray(r.assets)) throw new Error('无效的版本信息。');
    let files;
    if (r.files && typeof r.files === 'object' && !Array.isArray(r.files)) {
      files = {};
      for (const [filePath, idx] of Object.entries(r.files)) {
        files[filePath] = read(raw.sources, idx);
      }
    }
    const project = {name:raw.name,source:read(raw.sources,r.source),warnings:r.warnings || [],
      ...(files ? { files } : {}),
      ...(typeof r.stack === 'string' && r.stack ? { stack: r.stack } : {}),
      assets:r.assets.map(a=>({id:a.id,name:a.name,mime:a.mime,url:read(raw.urls,a.data)}))};
    return {label:r.label,n:r.n,at:r.at,parents:r.parents,chatID:typeof r.chatID==='string'?r.chatID:undefined,needsCheck:!!r.needsCheck,project:assertProject(project)};
  };
  const commits = entries.map(unpack);
  const git = legacy ? linearGit(commits) : {current:raw.git.current,branches:raw.git.branches.map(branchRecord),commits};
  validateGit(git);
  const book = {id,name:raw.name,example:!!raw.example,blank:!!raw.blank,persisted:true,truncated:!!raw.truncated,
    git,versions:currentVersions(git),pending:raw.pending == null ? null : unpack(raw.pending),
    buffer:raw.buffer == null?null:read(raw.sources,raw.buffer),messages:raw.messages || []};
  if (book.pending && book.pending.n !== commits.at(-1).n+1) throw new Error('待提交的版本编号无效。');
  for (const m of book.messages) {
    if(m.status==='busy') {
      m.status='error'; m.text='上次操作已中断，请查看保留的副本。';
      for(const step of m.steps||[]) if(step.status==='busy') step.status='error';
    }
  }
  return book;
}
