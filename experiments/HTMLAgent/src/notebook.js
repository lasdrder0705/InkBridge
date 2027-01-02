import { native } from './bridge.js';
import { $, btn, el, field, input, toast } from './ui.js';
import { fromHTML, materialize, materializeOffline, missingImages, linkPackageImages } from './project.js';
import { active, accept, decodeBook, newBook, stage } from './revisions.js';
import { blankHTML } from './example.js';

export const titleOf = name => String(name || '').replace(/\.html?$/i,'').replace(/[/\\:*?"<>|\r\n]+/g,' ').trim().slice(0,90);
export const linkedTo = (ink, book) =>
  !!(ink?.note && book && (ink.note.id === book.id || (book.notebookID && ink.note.notebookID === book.notebookID)));

// The notebook keeps this editor and all of its runs alive while hidden.
// Follow the selected task, then the newest remaining one. Retain the last
// target once all jobs have left the map so the shelf can reopen its result.
export function notebookActivity({jobs,persist,notify=native,canResume=()=>false}){
  let state=null;
  function activity(s){
    const {owner,chat}=s;
    return {title:chat.name,name:owner.name,draftID:owner.id,chatID:chat.id,count:jobs.size,
      resumable:!jobs.size&&s.saved&&canResume()===true};
  }
  function report(s){
    const data={...activity(s),needsReview:s.needsReview};
    // Deliver count changes in order. A late completion must not change
    // the shelf after the user resumed or minimized a different task.
    const update=s.queue.then(()=>{
      if(state===s&&s.hidden)return notify('inkActivity',data);
    });
    s.queue=update.catch(()=>{});
    return update;
  }
  return {
    get active(){return state!==null},
    async minimize(book){
      if(state||!jobs.size)return;
      const running=[...jobs.values()];
      const target=running.find(j=>j.owner===book&&j.chat.id===book.workspace.activeChat)??running.at(-1);
      const s=state={owner:target.owner,chat:target.chat,needsReview:false,saved:true,hidden:false,queue:Promise.resolve()};
      try{
        await persist(new Set([book,...running.map(j=>j.owner)]));
        if(state!==s)return;
        const request=activity(s);
        await notify('inkMinimize',request);
        if(state!==s)return;
        s.hidden=true;
        // Runs can finish while saving or while the host is dismissing.
        if(!jobs.size||s.needsReview||jobs.size!==request.count)await report(s);
      }catch(error){
        if(state===s&&!s.hidden)state=null;
        throw error;
      }
    },
    async finished(job,failed,saved=false){
      if(jobs.get(job.chat.id)!==job)return;
      jobs.delete(job.chat.id);
      const s=state;
      if(!s)return;
      s.needsReview ||= failed;
      s.saved &&= saved===true;
      if(s.chat===job.chat&&jobs.size){
        const next=[...jobs.values()].at(-1);
        s.owner=next.owner;s.chat=next.chat;
      }
      if(s.hidden)await report(s);
    },
    resume(){
      const s=state;
      state=null;
      if(s)return {owner:s.owner,chatID:s.chat.id};
    }
  };
}

// The preview receives an HTTP UTF-8 header, while WKWebView.loadFileURL
// otherwise guesses the device's legacy encoding for a bare local file.
export function notebookSource(source) {
  if(source.startsWith('\ufeff')||!/[^\x00-\x7f]/.test(source))return source;
  const header=source.slice(0,1024).replace(/<!--[\s\S]*?(?:-->|$)/g,'');
  return /<meta\b[^>]*\bcharset\s*=\s*["']?utf-?8\b/i.test(header)?source:'\ufeff'+source;
}

// 旧版同步的是未加运行时的源码。只因升级而多出的离线资源不算用户编辑，
// 也不能因此把整个打包结果作为外部修改倒灌回项目。
export function matchesNotebookHTML(doc, html) {
  return materialize(doc) === html || materializeOffline(doc) === html;
}

export function updatePublishButton(ink, book, doc = null) {
  const publish = $('note-publish');
  if (!publish || !ink) return;
  const bound = linkedTo(ink, book);
  if (bound) {
    const currentDoc = doc || (book ? active(book) : null);
    const changed = !currentDoc || !ink.note?.html || !matchesNotebookHTML(currentDoc, ink.note.html) || book?.buffer != null;
    publish.textContent = changed ? '更新原 HTML' : '已同步原 HTML';
    publish.title = changed
      ? '直接原位覆盖更新原 HTML 笔记（保留笔迹与历史备份）'
      : '当前内容已与书架原 HTML 同步';
    publish.classList.toggle('synced', !changed);
  } else {
    publish.textContent = '放入书架';
    publish.title = '原地晋升为书架 HTML 项目文件夹（保留当前编辑与全部对话）';
    publish.classList.remove('synced');
  }
}

function syncExternalHTMLIntoBook(next, note, images = null, externalChange = note?.externalChange) {
  if (!externalChange || !note?.html) return false;
  if (matchesNotebookHTML(active(next), note.html)) return false;
  const doc = fromHTML(next.name || ((titleOf(note.name) || '课件') + '.html'), note.html);
  if (images?.size) linkPackageImages(doc, images);
  stage(next, doc, '同步书架最新 HTML');
  accept(next, '同步书架最新 HTML');
  return true;
}

export async function openNotebook(ink) {
  const fromNote = ink.openedFromNote ?? !!ink.note;
  ink.openedFromNote = fromNote;
  if (!ink.note && ink.activeFolderNote) {
    ink.note = ink.activeFolderNote;
  }
  const { note, mode } = ink;
  const back = $('note-back'), workBack = $('work-note-back');
  const label = fromNote ? '返回笔记' : '返回书架';
  $('app').classList.add('notebook');
  back.lastElementChild.textContent = label;
  back.title = label;
  back.setAttribute('aria-label', label);
  if (workBack) {
    workBack.title = label;
    workBack.setAttribute('aria-label', label);
    workBack.hidden = false;
  }
  back.hidden = $('note-publish').hidden = false;
  const read = async id => decodeBook(await native('read', { id }), id);
  if (ink.restoreID != null || ink.restoreChatID != null) {
    if (!ink.restoreID) throw new Error('找不到这条对话所属的课件，请从书架重新选择。');
    try {
      const next = await read(ink.restoreID);
      if (note && next.id === note.id) next.notebookID = note.notebookID;
      return { next, fresh: false, restoreChatID: ink.restoreChatID, autoResume: !!ink.autoResume };
    } catch {
      if (!ink.autoResume) throw new Error('无法读取指定的课件草稿。请从书架重新选择，原稿已保留。');
    }
  }
  if (fromNote && note) {
    if (note.separateWindow) toast(note.resume ? '已在独立副本中恢复对话和课件。' : '已为这个窗口创建独立草稿。');
    if (note.resume) {
      try {
        const next = await read(note.id);
        next.notebookID = note.notebookID;
        const synced = syncExternalHTMLIntoBook(next, note);
        if (synced) toast('书架原 HTML 已有更新，已同步为本文件夹新版本并保留全部历史对话。');
        return { next, fresh: synced };
      } catch {
        // Never reuse a damaged workspace's ID. The original remains on disk.
        note.id = await native('inkFresh', { id: note.id });
        toast('草稿读取失败，已保留原草稿，另从笔记创建新副本。', true);
      }
    }
    const next = newBook(fromHTML((titleOf(note.name) || '课件') + '.html', note.html), '从笔记打开');
    next.id = note.id;
    next.notebookID = note.notebookID;
    if (note.externalChange) toast('已载入最新原 HTML，并在同一项目文件夹内继续演进。');
    return { next, fresh: true };
  }
  if (mode === 'resume') {
    try {
      const conversations = await native('listConversations');
      if (Array.isArray(conversations)) {
        for (const item of conversations) {
          if (item.archived || !item.projectID) continue;
          try {
            const next = await read(item.projectID);
            if (note && next.id === note.id) {
              next.notebookID = note.notebookID;
              const synced = syncExternalHTMLIntoBook(next, note);
              if (synced) toast('书架原 HTML 已有更新，已同步为本文件夹新版本。');
              return { next, fresh: synced, restoreChatID: item.id, autoResume: true };
            }
            return { next, fresh: false, restoreChatID: item.id, autoResume: true };
          } catch {}
        }
      }
    } catch {}
    for (const item of await native('list')) {
      try {
        const next = await read(item.id);
        if (note && next.id === note.id) next.notebookID = note.notebookID;
        return { next, fresh: false, autoResume: true };
      } catch {}
    }
    return { next: newBook(fromHTML('新课件.html', blankHTML), '空白课件', { blank: true }), fresh: false };
  }
  if (mode === 'drafts') {
    for (const item of await native('list')) {
      try { return { next: await read(item.id), fresh: false, showList: true }; } catch {}
    }
    toast('还没有可打开的独立草稿。可在左侧直接选择任意 HTML 项目文件夹。');
  }
  return { next: newBook(fromHTML('新课件.html', blankHTML), '空白课件', { blank: true }), fresh: false };
}

// 1 HTML = 1 项目文件夹：打开或懒加载书架中的任意 HTML 项目文件夹
export function openShelfFolderBook(ink, opened) {
  if (!opened?.projectID || !opened?.note) {
    throw new Error('无法打开目标 HTML 项目文件夹。');
  }
  const images = new Set(opened.images || []);
  ink.note = opened.note;
  ink.images = images;
  ink.usesPackage = !!opened.usesPackage;
  if (opened.exists && opened.payload) {
    const next = decodeBook(opened.payload, opened.projectID);
    next.notebookID = opened.notebookID;
    const synced = syncExternalHTMLIntoBook(next, opened.note, images, Boolean(opened.externalChange || opened.note?.externalChange));
    if (synced) toast('书架原 HTML 已有外部更新，已同步为本文件夹新版本并保留全部历史对话。');
    return { next, fresh: synced };
  }
  const entryName = (titleOf(opened.note.name) || '课件') + '.html';
  const doc = fromHTML(entryName, opened.note.html || blankHTML);
  if (images.size) linkPackageImages(doc, images);
  const next = newBook(doc, '从书架打开');
  next.id = opened.projectID;
  next.notebookID = opened.notebookID;
  return { next, fresh: true };
}

export async function selectNotebook(ink, next) {
  const selection = await native('inkSelect', { id: next.id });
  const paths = new Set(selection.images);
  const bound = linkedTo(ink, next);
  ink.images = paths;
  ink.usesPackage = selection.usesPackage;
  if (selection.usesPackage && paths.size) {
    for (const entry of [...next.git.commits, next.pending]) {
      if (entry) linkPackageImages(entry.project, paths);
    }
  }
  updatePublishButton(ink, next, active(next));
  if (!selection.usesPackage) return null;
  return bound ? { page: ink.note.page || 0, title: next.name, anchor: '', selected: '' } : null;
}

// Parse in an inert template. User HTML never enters the editor's live DOM.
const norm=text=>String(text||'').trim().toLowerCase()
  .replace(/[\s/\\|:：·•—–()（）【】\[\]《》<>.,，。;；!！?？'"\x60~@#%^&*+=]+/g,'-')
  .replace(/-+/g,'-').replace(/^-|-$/g,'').slice(0,88);
function pageKeys(html){
  const sandbox=document.createElement('template');
  sandbox.innerHTML=html;
  const doc=sandbox.content;
  const counts=new Map();
  const add=key=>counts.set(key,(counts.get(key)||0)+1);
  const pages=doc.querySelectorAll('.slide,section[data-slide],section[data-slide-index],[data-page-index],.page');
  for(const page of pages){
    // Match InkHTMLBridgeScript's scene key independently of the DOM anchor.
    const raw=(page.getAttribute('data-slide-index')||page.getAttribute('data-slide')||'').trim();
    const isSlide=raw&&page.matches('.slide')&&page.parentElement?.matches('main,[role=main],.deck,.deck-viewport,.slides,.slides-container');
    if(isSlide)add('slide:'+raw);
    if(page.id)add('id:'+page.id);
    const index=page.getAttribute('data-page-index');
    if(index!=null)add('page:'+index);
    if(page.id&&isSlide)add('binding:'+JSON.stringify([page.id,raw]));
  }
  const headingSelector='h1,h2,h3,[role=heading],.stage-heading,.problem-title';
  const headings=new Set(Array.from(doc.querySelectorAll(headingSelector),h=>norm(h.textContent)).filter(Boolean));
  const roots=[doc.querySelector('.stage:not([hidden]),[data-stage]:not([hidden])'),
    doc.querySelector('main,[role=main],.stage-scroll,.main-container'),doc].filter(Boolean);
  const concealed=heading=>{
    for(let n=heading;n;n=n.parentElement){
      if(n.hidden||n.getAttribute('aria-hidden')==='true'||n.style?.display==='none'||
        n.style?.visibility==='hidden'||n.style?.opacity==='0')return true;
    }
    return false;
  };
  let first='';
  outer:for(const root of roots){
    for(const h of root.querySelectorAll(headingSelector)){
      if(concealed(h)||(root===doc&&h.closest('header.topbar,header.site-header,nav,aside,.sidebar')))continue;
      first=norm(h.textContent);
      if(first)break outer;
    }
  }
  return {counts,headings,first,pages:pages.length,title:norm(doc.querySelector('title')?.textContent)||'default'};
}

export function removedPages(before,after,markedKeys=[]){
  const old=pageKeys(before), next=pageKeys(after);
  if(next.pages<old.pages)return true;
  // An added page cannot take over an existing slide ID, even if a second
  // element keeps that ID. Reordering retained unique pages is safe.
  for(const [key,count] of old.counts)if(next.counts.get(key)!==count)return true;
  for(const key of markedKeys){
    if(key.startsWith('heading:')&&old.first!==next.first)return true;
    if(key.startsWith('heading:')&&old.headings.has(key.slice(8))&&!next.headings.has(key.slice(8)))return true;
    if(key==='doc:'+old.title&&(old.title!==next.title||(!old.first&&next.first)))return true;
  }
  return false;
}

// 已绑定 HTML 遇到带笔迹页面变动或检查提醒时的可确认警告弹窗（不再硬阻断，也不默认改名另存副本）
export function confirmUnsafeOverwriteDialog({
  note,
  doc,
  issues,
  unsafe,
  running = false,
  modal,
  close,
  commitOverwrite,
  openSaveAsCopy,
  restore,
  original
}) {
  const content = [];
  if (unsafe) {
    content.push(el('p', 'dialog-text',
      '检测到「' + note.name + '」中有已批注的课件页或页面锚点发生变化。原位更新会覆盖原 HTML，原手写笔迹仍保留在原图层，且自动保留上一次 HTML 备份以供随时恢复。'));
  } else {
    content.push(el('p', 'dialog-text',
      '准备原位更新「' + note.name + '」的 HTML（不会产生重复副本，并保留历史备份与全部对话）。'));
  }
  const missing = missingImages(doc).length;
  if (missing || issues) {
    const warning = [missing ? '仍有 ' + missing + ' 张本地图片未找到。' : '', issues ? '有检查未完成或未通过。' : ''].join('');
    content.push(el('p', 'error', warning + '建议核对后再更新，或确认后继续原位覆盖。'));
  }
  if (!running) {
    const restoreRow = [];
    if (original) restoreRow.push(btn('重新载入书架当前版本', original, 'mini', 'document'));
    if (restore) {
      const previous = btn('预览上次更新前版本', restore, 'mini', 'history');
      previous.id = 'note-previous';
      restoreRow.push(previous);
    }
    if (restoreRow.length) content.push(...restoreRow);
  }
  const actions = [btn('取消', close)];
  if (!running && openSaveAsCopy) {
    const copyBtn = btn('另存为新笔记副本', () => { close(); openSaveAsCopy(); }, 'secondary');
    copyBtn.id = 'note-copy';
    actions.push(copyBtn);
  }
  const applyBtn = btn('仍原位更新原 HTML（保留笔迹与备份）', commitOverwrite, 'primary');
  applyBtn.id = 'note-apply';
  actions.push(applyBtn);
  modal('确认原位更新原 HTML', content, actions);
}

// 暂存草稿原地晋升为书架 HTML 项目文件夹（不关闭编辑器）
export function promoteStagingDialog({ book, doc, issues, modal, close, commitPromote }) {
  const title = input(titleOf(book.name) || '新课件', 'HTML 项目名称');
  title.maxLength = 96;
  title.id = 'note-title';
  const content = [
    el('p', 'dialog-text', '将当前暂存草稿放入书架，原地升级为专属 HTML 项目文件夹。所有对话与 Git 版本将随该 HTML 一并保留，编辑器保持打开。')
  ];
  const missing = missingImages(doc).length;
  if (missing || issues) {
    const warning = [missing ? '仍有 ' + missing + ' 张本地图片未找到。' : '', issues ? '有检查未完成或未通过。' : ''].join('');
    content.push(el('p', 'error', warning + '建议先回到预览核对。'));
  }
  content.push(field('HTML 项目名称', title, '放入书架后即可在笔记中书写批注，后续修改将直接原位更新此 HTML。'));
  const submit = () => {
    const name = titleOf(title.value);
    if (!name) throw new Error('请输入 HTML 项目名称。');
    return commitPromote({ name });
  };
  title.onkeydown = e => { if (e.key === 'Enter' && !e.isComposing) { e.preventDefault(); submit().catch(() => {}); } };
  const promoteBtn = btn('放入书架', submit, 'primary');
  promoteBtn.id = 'note-copy';
  modal('放入书架', content, [btn('取消', close), promoteBtn]);
  title.focus();
  title.select();
}

// 显式「另存为新笔记副本」（仅从次要工具菜单或警告弹窗主动触发，不影响原文件夹绑定）
export function saveAsCopyDialog({ book, doc, issues, modal, close, commitCopy }) {
  const title = input((titleOf(book.name) || '新课件') + ' 副本', '新笔记副本名称');
  title.maxLength = 96;
  title.id = 'note-title';
  const content = [
    el('p', 'dialog-text', '将当前 HTML 另存为书架中的一份独立新笔记。原 HTML 项目文件夹、笔迹与对话归属保持不变。')
  ];
  const missing = missingImages(doc).length;
  if (missing || issues) {
    const warning = [missing ? '仍有 ' + missing + ' 张本地图片未找到。' : '', issues ? '有检查未完成或未通过。' : ''].join('');
    content.push(el('p', 'error', warning));
  }
  content.push(field('新笔记副本名称', title, '另存后会复制当前 HTML 与关联素材到新笔记。'));
  const submit = () => {
    const name = titleOf(title.value);
    if (!name) throw new Error('请输入新笔记副本名称。');
    return commitCopy({ name });
  };
  const copyBtn = btn('确认另存为副本', submit, 'primary');
  copyBtn.id = 'note-copy';
  modal('另存为新笔记副本', content, [btn('取消', close), copyBtn]);
  title.focus();
  title.select();
}

// 保留兼容导出：按绑定状态路由至对应原位更新或暂存晋升弹窗
export function publishDialog({ink,book,doc,issues,running=false,modal,close,commit,restore,original,saveAsCopy}) {
  const note=linkedTo(ink,book)?ink.note:null;
  const html=materializeOffline(doc);
  if(!note){
    return promoteStagingDialog({
      book, doc, issues, modal, close,
      commitPromote: ({ name }) => commit({ id: book.id, name, html, replace: false, keepOpen: true })
    });
  }
  const changed = note.html !== html;
  const unsafe = !!(note.hasInk && changed && removedPages(note.html, html, note.markedKeys));
  return confirmUnsafeOverwriteDialog({
    note, doc, issues, unsafe, running, modal, close, restore, original,
    openSaveAsCopy: saveAsCopy,
    commitOverwrite: () => commit({ id: book.id, name: note.name, html, replace: true, keepOpen: true })
  });
}
