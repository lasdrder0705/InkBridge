import {failedCheck,checkProblem} from './development-progress.js';
import {applyLayout} from './dsh-go/adaptive-layout.js';
import {sessionsDrawer} from './dsh-go/drawer.js';
import {renderDock} from './dsh-go/composer.js';
import {displayUsage,runUsage} from './dsh-go/run-info.js';
import {liveTurn,turnParts,thoughtSummary,classifyAssistantMessage} from './dsh-go/live-turn.js';
import {StreamPacer} from './dsh-go/stream-pacer.js';
import {renderMarkdownInto} from './markdown.js';
import {createScrollFollow} from './dsh-go/scroll-follow.js';
import {createFollowUpQueue} from './dsh-go/follow-up-queue.js';
import {chatCompletion,ChatResponseError,parseGrillChoicesFromMarkdown,formatDesignChoicesReply} from './dsh-go/chat-stream.js';
import {createModel} from './models.js';
import {ModelRequestTimeout} from './model-timeout.js';
import {gatewayCompletion} from './dsh-go/gateway-stream.js';
import {renderDetail} from './dsh-go/detail.js';
import {conversationMenu} from './dsh-go/conversations.js';
import {applyAppearance} from './dsh-go/preferences.js';
import {editingTask,recoverAssistantDraft,createRunStopper,settleJobLifecycle,createFollowUpScheduler} from './jobs.js';
import {newID} from './revisions.js';
import {activeAgent,enabledSkills,allSkills} from './harness.js';
import {harnessPanel} from './harness-panel.js';
import {canFinalize,finishGoal,finalAnswerText} from './development.js';
import {sourceFiles} from './project.js';
import { native, withTimeoutAndAbort } from './bridge.js';
import { $, all, el, icon, btn, field, box, toast, dateText, showError, input } from './ui.js';
import * as projectMod from './project.js';
import { openProject, fromHTML, fromFiles, updateProjectFiles, exportProjectZip, normalizeSource, materializeOffline, addImage, addPDF, listPDFs, resolveProjectAsset, decodeDataURLBytes, encodeBytesBase64, removeAsset, attachImages, missingImages, assetToken } from './project.js';
import { inspectPDFBytes, createPDFBytes, editPDFBytes } from './pdf-tools.js';
import { listScaffolds, createScaffold } from './scaffolds.js';
import { newBook, active, base, accept, reject, stage, restore, snapshotBook, decodeBook, isNewDocument, isUntouchedBlank } from './revisions.js';
import { limit, differences } from './edits.js';
import { demoTransport, demoConfig, demoPrompt, exampleHTML, blankHTML } from './example.js';
import { runTask,rememberCheck,toolTitles } from './agent.js';
import { session, drawModel, settings, dismissSettings } from './session.js';
import { showChanges, computeProjectDiffSummary, showAssets, showChecks, showPDFPanel, historyRows } from './panels.js';
import * as codeWorkspaceMod from './code-workspace.js';
import { createCodeWorkspace, highlightCodeToDOM, formatSourceCode } from './code-workspace.js';
import { decodeProjectFile } from './file-decoders.js';
import { WORKFLOW_MODES, buildSlashCatalog, createSlashMenu, parseLeadingSlashDirectives } from './slash-commands.js';
import { publicLink } from './sources.js';
import { createAttachments } from './attachments.js';
import { createOptions } from './options-panel.js';
import { createWebPanel } from './webpanel.js';
import { gitPanel } from './gitpanels.js';
import { attachWorkspace,syncWorkspace,currentChat,makeChat,newChat,selectChat,restoreConversation,deleteChat,recommendations,
  normalizeGoal,recordGoal,invalidateGoal,generationRecovery } from './workspaces.js';
import { estimateTokens,outputTarget } from './runtime.js';
import {
  buildStableTurnMessages,
  canUseChatSessionState,
  compactConversation,
  countValidTurns,
  estimateChatContextTokens,
  estimateContextUsage,
  isContextOverflowError,
  sanitizeSessionState,
  shouldPreTurnCompact,
  DEFAULT_COMPACT_THRESHOLD,
  DEFAULT_KEEP_RECENT_TURNS
} from './compact.js';
import { isAutoCompactPluginEnabled, invokePlugin, pluginActions } from './dsh-plugins/index.js';
import {
  openNotebook,
  openShelfFolderBook,
  selectNotebook,
  linkedTo,
  updatePublishButton,
  removedPages,
  confirmUnsafeOverwriteDialog,
  promoteStagingDialog,
  saveAsCopyDialog,
  notebookSource,
  matchesNotebookHTML,
  notebookActivity
} from './notebook.js';
import { linkPackageImages } from './project.js';

let book, tab = 'preview', busy = '', reports = [], previewReport = null, paperWidth = 0;
let layoutID = 0, renderID = 0, rendered = null, rendering = null, saveSequence = Promise.resolve();
let saveTimer = null, saveIndex = 0, persistError = null, requestStop = null;
let reference=null,plan=false,sidebarOpen=true,lastSuggestions='';
let ink=null,splitExpanded=false,canvasState=null,activeVirtualFile=null;
let codeWorkspace=null,slashMenu=null;
const selectedModes=new Set(),selectedSkills=new Set(),selectedPlugins=new Set();
const voiceInputState={recording:false,prefix:'',engine:''};
const ghostState={suffix:'',prefix:'',timer:null,abort:null,seq:0,dismissedPrefix:null,lastRemoteKey:''};
const thoughtRevealPacers=new WeakMap();
const decodeFileBridge=args=>native('decodeFile',args);
function findPlanFileEntry(doc){
  if(!doc?.files)return null;
  const key=Object.keys(doc.files).find(k=>k.toLowerCase()==='plan.md'||k.toLowerCase().endsWith('/plan.md'));
  return key?{path:key,content:String(doc.files[key]||'')}:null;
}
function extractGoalFromText(rawText,fromPlan=false){
  const text=String(rawText||'').trim();
  if(!text)return null;
  const lines=text.split(/\r?\n/).map(l=>l.trim()).filter(Boolean);
  let title='';
  for(const line of lines){
    const clean=line.replace(/^#+\s*/,'').replace(/^[-*]\s*(?:\[[ xX]\]\s*)?/,'').replace(/^\d+[.、)）]\s*/,'').trim();
    if(clean.length>=2){title=limit(clean,200);break}
  }
  if(!title)title=limit(text.replace(/\s+/g,' '),200);
  const items=[];
  const seen=new Set();
  for(const line of lines){
    if(items.length>=10)break;
    const taskMatch=/^(?:[-*]\s*\[[ xX ]\]\s*|[-*]\s+|\d{1,2}[.、)）]\s+|##\s+)(.+)$/.exec(line);
    if(!taskMatch)continue;
    const label=taskMatch[1].replace(/\*\*([^*]+)\*\*/g,'$1').replace(/`([^`]+)`/g,'$1').trim();
    if(!label||label.length<3||label.length>180)continue;
    if(fromPlan&&/^(整体架构|目录与?文件结构|核心内容|视觉方向|验收标准)$/.test(label))continue;
    if(seen.has(label))continue;
    seen.add(label);
    items.push({label});
  }
  return normalizeGoal({title,status:'active',items});
}
function clearGhostSuggestion({cancelTimer=true,abortRemote=true}={}){
  if(cancelTimer&&ghostState.timer){clearTimeout(ghostState.timer);ghostState.timer=null}
  if(abortRemote&&ghostState.abort){ghostState.abort.abort();ghostState.abort=null}
  ghostState.suffix='';
  ghostState.prefix='';
  const host=$('prompt-ghost');
  if(host){
    const pre=host.querySelector('.ghost-prefix'),suf=host.querySelector('.ghost-suffix');
    if(pre)pre.textContent='';
    if(suf)suf.textContent='';
  }
  const field=$('prompt');
  if(field)delete field.dataset.hasGhost;
  const tabBtn=$('ghost-tab-btn');
  if(tabBtn)tabBtn.hidden=true;
}
function renderGhostSuggestion(prefix,suffix){
  const field=$('prompt'),host=$('prompt-ghost'),tabBtn=$('ghost-tab-btn');
  const cleanSuffix=String(suffix||'').replace(/[\r\n]+/g,' ').replace(/\s{2,}/g,' ').slice(0,88);
  if(!field||!host||!cleanSuffix||field.value!==prefix||busy||dialog.open||slashMenu?.isOpen?.()){
    clearGhostSuggestion({cancelTimer:false,abortRemote:false});
    return;
  }
  ghostState.prefix=prefix;
  ghostState.suffix=cleanSuffix;
  const pre=host.querySelector('.ghost-prefix'),suf=host.querySelector('.ghost-suffix');
  if(pre)pre.textContent=prefix;
  if(suf)suf.textContent=cleanSuffix;
  field.dataset.hasGhost='true';
  if(tabBtn)tabBtn.hidden=false;
  if(book?.workspace)renderDock({job:jobs.get(chatID()),book,busy,plan,busySendMode:options.prefs.harness.busySendMode});
}
function computeLocalGhostSuggestion(prefix){
  const trimmed=String(prefix||'');
  if(!book?.workspace||busy||dialog.open)return '';
  if(trimmed.startsWith('/')||trimmed.startsWith('@'))return '';
  const doc=current();
  const planEntry=findPlanFileEntry(doc);
  const failures=allChecks().filter(failedCheck);
  const last=book.messages.at(-1);
  if(!trimmed){
    if(failures.length)return '修复检查中发现的布局或报错问题，并重新截屏验证。';
    if(planEntry&&(last?.plan||book.messages.length>0))return '请严格按 PLAN.md 实施全部模块并完成 iPad 预览验收。';
    if(last?.role==='assistant'&&last.status==='ok'&&last.suggestions?.length)return limit(last.suggestions[0],60);
    if(isNewDocument(book))return '制作一份交互式高中数学课件，含动态图像、规范公式与分步讲解。';
    return '优化当前页面视觉层级、公式排版与触控交互，并截屏核验。';
  }
  const rules=[
    [/^(?:请|帮我)?优化$/, '当前页面的视觉层级、留白节奏与平板触控交互，并截屏复核。'],
    [/^(?:请|帮我)?修复$/, '检查中发现的排版溢出、公式渲染与交互问题并重新验证。'],
    [/^(?:请|帮我)?增加|^(?:请|帮我)?添加$/, '一组可交互的参数滑块与实时可视化演示，保持界面克制简洁。'],
    [/^(?:请|帮我)?改[成造]|^(?:请|帮我)?重构$/, '更清晰的分步互动教学结构，确保公式上下排版无重叠。'],
    [/^(?:按|根据)\s*plan/i, ' 严格分步实施全部功能，并在 1194×834 视口完成自检。'],
    [/^(?:检查|测试|验证)$/, '所有按钮交互、公式渲染与横竖屏适配，修复异常项。']
  ];
  for(const [re,tail] of rules){
    if(re.test(trimmed.trim()))return tail;
  }
  return '';
}
function sanitizeGhostContinuation(prefix,raw){
  let text=String(raw||'').trim().replace(/^["'「『`]+|["'」』`]+$/g,'').replace(/\r?\n[\s\S]*$/,'').trim();
  if(!text)return '';
  if(prefix&&text.startsWith(prefix))text=text.slice(prefix.length);
  const tailWord=prefix.slice(-12);
  if(tailWord.length>=4&&text.startsWith(tailWord))text=text.slice(tailWord.length);
  return text.slice(0,72);
}
function scheduleGhostCompletion(){
  const field=$('prompt');
  if(!field||!book?.workspace||busy||dialog.open||slashMenu?.isOpen?.()){
    clearGhostSuggestion();
    return;
  }
  const value=field.value;
  const caretAtEnd=(field.selectionStart??value.length)===value.length&&(field.selectionEnd??value.length)===value.length;
  if(!caretAtEnd||value.startsWith('/')||value.startsWith('@')||value.length>400){
    clearGhostSuggestion();
    return;
  }
  if(ghostState.dismissedPrefix===value){
    clearGhostSuggestion({cancelTimer:true,abortRemote:true});
    return;
  }
  ghostState.dismissedPrefix=null;
  const local=computeLocalGhostSuggestion(value);
  if(local)renderGhostSuggestion(value,local);
  else clearGhostSuggestion({cancelTimer:false,abortRemote:false});
  if(ghostState.timer){clearTimeout(ghostState.timer);ghostState.timer=null}
  if(ghostState.abort){ghostState.abort.abort();ghostState.abort=null}
  if(!session.config)return;
  const remoteKey=chatID()+'|'+book.messages.length+'|'+value;
  if(remoteKey===ghostState.lastRemoteKey)return;
  const seq=++ghostState.seq;
  ghostState.timer=setTimeout(async()=>{
    ghostState.timer=null;
    if(seq!==ghostState.seq||busy||dialog.open||$('prompt')?.value!==value||!session.config)return;
    const ac=new AbortController();
    ghostState.abort=ac;
    const ghostRunID='ghost-'+newID();
    try{
      const cfg=options.config();
      const doc=current();
      const lastMsg=book.messages.at(-1);
      const ctxSummary=[
        '当前课件：'+(doc?.name||'新课件'),
        findPlanFileEntry(doc)?'工程内已有 PLAN.md':'',
        lastMsg?.text?'上轮摘要：'+limit(lastMsg.text.replace(/\s+/g,' '),240):'',
        value?`用户当前已输入前缀：「${value}」`:'用户输入框为空，请给出最自然的一句下一步开发指令。'
      ].filter(Boolean).join('\n');
      const model=createModel({
        ...cfg,
        effort:'low',
        output:80,
        showReasoning:false,
        onReasoning:undefined,
        onUsage:undefined,
        onModelOutput:undefined,
        vision:false,
        promptCache:false
      },makeStatelessTransport(cfg,ghostRunID));
      const res=await model.doGenerate({
        prompt:[
          {role:'system',content:'你是输入框行内补全助手。只输出紧接在用户光标后的简短中文续写文本（最多 36 字，单行，不要引号、不要解释、不要重复用户已输入的文字）。'},
          {role:'user',content:[{type:'text',text:ctxSummary}]}
        ],
        maxOutputTokens:80,
        temperature:0.2,
        abortSignal:ac.signal
      });
      if(ac.signal.aborted||seq!==ghostState.seq||$('prompt')?.value!==value)return;
      const rawOut=(res?.content||[]).filter(p=>p.type==='text').map(p=>p.text).join('')||res?.text||'';
      const nextSuffix=sanitizeGhostContinuation(value,rawOut);
      ghostState.lastRemoteKey=remoteKey;
      if(nextSuffix)renderGhostSuggestion(value,nextSuffix);
    }catch{}
    finally{
      if(ghostState.abort===ac)ghostState.abort=null;
    }
  },600);
}
function acceptGhostCompletion(){
  const field=$('prompt');
  if(!field||!ghostState.suffix||field.value!==ghostState.prefix)return false;
  const nextVal=(field.value+ghostState.suffix).slice(0,field.maxLength||6000);
  clearGhostSuggestion();
  field.value=nextVal;
  field.focus();
  field.setSelectionRange(nextVal.length,nextVal.length);
  drawComposer();
  return true;
}
function activateGoalDirect(explicitText=''){
  noFileBusy();
  const field=$('prompt');
  const rawInput=String(explicitText||'').trim()||String(field?.value||'').trim().replace(/^\/(?:goal|目标)\s*/i,'').trim();
  const doc=current();
  const planEntry=findPlanFileEntry(doc);
  const sourceText=rawInput||planEntry?.content?.trim()||'';
  if(!sourceText){
    selectedModes.add('goal');
    renderModeChips();
    drawComposer();
    field?.focus();
    toast('请输入目标内容，或先用 /plan 生成 PLAN.md 后直接执行目标。');
    return;
  }
  const fromPlan=!rawInput&&Boolean(planEntry);
  const nextGoal=extractGoalFromText(sourceText,fromPlan);
  if(!nextGoal)return;
  book.workspace.goal=nextGoal;
  plan=false;
  selectedModes.delete('goal');
  selectedModes.delete('plan');
  selectedModes.delete('grill-me');
  saveSoon(0);
  if(rawInput&&field&&!explicitText){field.value='';clearGhostSuggestion()}
  drawComposer();
  if(busy){
    toast(fromPlan?'已载入 PLAN.md 作为当前目标，待本轮结束后继续。':'已保存当前目标，待本轮结束后继续。');
    return;
  }
  const execPrompt=fromPlan
    ?`请严格按当前工程 PLAN.md 设定的目标与清单逐项实施并验证：\n${limit(sourceText,4800)}`
    :rawInput;
  toast(fromPlan?'已自动读取 PLAN.md 作为目标并开始执行…':'已将当前输入设为目标并开始执行…');
  submit(false,true,execPrompt).catch(showError);
}
const dialog=$('modal');
const current = ()=>active(book);
const noBusy = () => {
  if (busy) throw new Error('请先等待当前任务完成，或点停止。');
};
const noFileBusy = () => {
  if (busy === 'file') throw new Error('请先等待当前文件操作完成。');
};
const threadFollow = createScrollFollow($('thread'), {
  observeMutations: false,
  isWelcome: () => !!$('thread').firstElementChild?.classList.contains('welcome'),
  onJumpVisibility: show => {
    const button = $('scroll-bottom-btn');
    if (button) button.hidden = !show;
  }
});
const small=()=>innerWidth<(ink?.openedFromNote?680:840);
const unsavedOwners=new Map();
const drawer=sessionsDrawer({
  jump,
  manage:manageOne,
  manageExternal:manageRemote,
  selectConversation:async(projectID,targetChatID)=>{closeSidebar();await chooseBook(projectID,targetChatID)},
  selectProject:async id=>{closeSidebar();await chooseBook(id)},
  listProjects:()=>native('list'),
  listConversations:()=>native('listConversations'),
  listWorkspaceFolders:()=>native('inkWorkspaceFolders'),
  openShelfFolder:async(notebookID,targetChatID)=>{closeSidebar();await openShelfFolder(notebookID,targetChatID)},
  newChatInFolder:async folderNode=>{closeSidebar();await startChatInFolder(folderNode)},
  createDraft:()=>{closeSidebar();createDialog()},
  hasLibraryFolders:()=>!!ink?.hasLibraryFolders,
  isLinked:owner=>linkedTo(ink,owner),
  noteContext:()=>{
    if(!ink)return null;
    if(ink.note)return {notebookID:ink.note.notebookID||null,revision:ink.note.revision||null,boundID:ink.note.id||null,noteTitle:ink.note.name||''};
    if(ink.canvas?.noteID)return {canvasNoteID:ink.canvas.noteID,noteTitle:ink.canvas.title||''};
    return null;
  },
  unsavedOwners
});
function showWork(name) {
  threadFollow.capture(chatID());
  $('app').classList.remove('chat-only','sidebar-open','details-open');
  layout();switchTab(name);
}
const web=createWebPanel({access:()=>options.access(),webDownload:()=>!!options.prefs.webDownload,busy:()=>busy,noBusy,modal,close,layout,show:()=>showWork('browser'),quote:r=>attachments.quotePage(r)});
const attachments=createAttachments({fileOperation,noBusy,close,modal,pickFiles,busy:()=>busy,current,focus:focusTask,
  changed:drawComposer,config:()=>options.config(),browse:url=>web.browse(url),
  async showPreview(){
    showWork('preview');
    if(rendered!==current()){
      for(let i=0;i<120&&rendering===current();i++)await new Promise(ok=>setTimeout(ok,50));
    }
    if(rendered!==current()||tab!=='preview')throw new Error('请等待预览完成载入，或先刷新课件。');
    await layout();
    return current();
  }});
const options=createOptions({resetWeb:web.resetPermission,book:()=>book,busy:()=>busy,noBusy,openSettings,modal,close,confirmChoice,focus:focusTask,
  compactChat:focus=>runManualCompact(focus),
  notify:()=>{
    applyAppearance(options.prefs.harness);
    codeWorkspace?.setTheme?.(document.documentElement.dataset.theme||'light');
    if(book?.workspace){drawComposer();drawThread(false);refreshLayout()}
  },saveSoon,insert:insertPrompt,estimate:()=>{
    const picked=attachments.items.map(({bytes,thumbnail,existing,assetURL,...info})=>info);
    const pics=options.config()?.vision?attachments.items.filter(t=>t.thumbnail).length:0;
    return estimateTokens(JSON.stringify(picked)+JSON.stringify(reference))+pics*900;
  },start:goal=>{
    plan=false;
    const task=$('prompt').value.trim()||'按当前目标逐项完成并检查，更新目标进度。';
    focusTask(task);
    if(session.config)submit(false,true).catch(showError);else openSettings();
  }});
// Navigation is per conversation. A task retains the book and transcript it started from.
const jobs=new Map(), inputs=new Map(), followUpQueues=createFollowUpQueue(newID), taskReports=new WeakMap();
let minimizing=null,pendingSaves=0;
const pendingReferences=()=>!!(attachments.items.length||attachments.picking||reference&&!reference.automatic);
// The host may release a completed editor as soon as it receives this flag.
// Check actual in-memory input and writes, not the lagging button or UI state.
const notebookTasks=notebookActivity({jobs,persist:saveEditors,canResume:()=>
  !pendingSaves&&!saveTimer&&!persistError&&!unsavedOwners.size&&
  !$('prompt').value&&![...inputs.values()].some(Boolean)&&!pendingReferences()
});
const canNavigate=['sidebar','newChat','chats','projects','new','open','searchChat','detail','tools','dockSide','showPreview','showCode','showPDF','returnChat','splitExpand','splitClose','syncCanvas','toggleAutoSyncCanvas','scrollBottom','about'];
const nextTurnConfigCommands=['thinking','skills','agents','plugins','context','presets','plan','harness','settings','permissions','addContext','webToggle','goal','attachLink','attachImage','photos','pin','unpin','pickElement','circleElement','quoteCode','browser','webGo','webBack','webForward','webReload','webOpenFile','webAskAI','attachPage','find','voiceInput','slashMenu','acceptGhost'];
const inProject=who=>Array.from(jobs.values()).filter(job=>job.owner===who);
const chatID=()=>book?.workspace?.activeChat;
function stashChat(){
  if(!chatID())return;
  threadFollow.capture(chatID());
  inputs.set(chatID(),$('prompt').value);
}
function restoreChat(){
  const id=chatID();
  $('prompt').value=inputs.get(id)||'';
  const task=jobs.get(id);
  const saved=taskReports.get(currentChat(book));
  reports=task?.checks||(saved?.project===current()?saved.checks:[]);
  if(busy!=='file')syncBusy();
}
function syncBusy(){
  const task=jobs.get(chatID());
  requestStop=task?.stop||null;
  busy=task?.kind||'';
  controls();
}
function drawUsage(){
  if(!book?.workspace)return;
  const job=jobs.get(chatID());
  const current=job?.usage?.snapshot();
  const previous=book.messages.findLast(m=>m.role==='assistant'&&!m.demo)?.metrics;
  const data=current||previous||{};
  const capacity=current?.capacity||options.config()?.context||options.prefs.context||65536;
  const idleUsage=options.usage();
  const chat=currentChat(book);
  const lastMsg=book.messages.at(-1);
  const idleContext=!current&&options.prefs.turns===-1&&previous?.context>0&&
    lastMsg?.role==='assistant'&&!lastMsg.demo&&lastMsg.status!=='error'&&lastMsg.status!=='busy'&&
    lastMsg.metrics===previous&&!canUseChatSessionState(chat,options.prefs)
    ? Math.max(idleUsage,previous.context)
    : idleUsage;
  const context=current?.context??idleContext;
  const info=displayUsage({...data,capacity,context});
  $('usage-window').style.setProperty('--fill-pct',info.pct+'%');
  $('usage-window').lastElementChild.textContent=info.window;
  $('usage-io').textContent=info.io;
  $('usage-rate').textContent=info.rate;
  $('usage-strip').title='上下文为当前对话工作上下文（含工具轨迹与待发送内容）。↑ 输入、↓ 输出为'+
    (current?'本次':'上次')+'任务用量。≈ 表示估算，均速包含等待响应的时间。';
}
window.labUsage=(run,request,bytes,first)=>{
  const job=Array.from(jobs.values()).find(j=>j.runID===run);
  if(job?.usage?.progress(request,bytes,first)&&job.chat.id===chatID())drawUsage();
};
window.labDisplay=(run,request,sequence,delta)=>{
  const job=Array.from(jobs.values()).find(j=>j.runID===run);
  if(!job?.live?.receive(request,sequence,delta))return;
  if(job.owner!==book||chatID()!==job.chat.id)return;
  const view=liveViews.get(job.answer);
  if(!view?.body.isConnected)return;
  paintLive(view,job.live.draft);
  scheduleTaskTabs();
};
function applySplitHostUI(){
  const isSplit=!!(window.inkSplitPane||ink?.splitPane);
  const app=$('app');
  app.classList.toggle('split-host',isSplit);
  app.classList.toggle('split-expanded',isSplit&&splitExpanded);
  for(const expandBtn of [$('split-expand'),$('work-split-expand')]){
    if(!expandBtn)continue;
    expandBtn.hidden=!isSplit;
    expandBtn.replaceChildren(icon(splitExpanded?'shrink':'expand'));
    expandBtn.title=splitExpanded?'回到分屏':'全屏展开';
    expandBtn.setAttribute('aria-label',expandBtn.title);
  }
  for(const closeBtn of [$('split-close'),$('work-split-close')]){
    if(closeBtn)closeBtn.hidden=!isSplit;
  }
}
window.labCanvasChanged=data=>{
  if(!data)return;
  const prevSynced=canvasState?.lastSyncedRevision||null;
  const dirty=!prevSynced||prevSynced!==data.revision;
  canvasState={...(canvasState||{}),...data,dirty};
};
window.labSplitExpanded=expanded=>{
  threadFollow.capture(chatID());
  splitExpanded=!!expanded;
  applySplitHostUI();
  refreshLayout();
  threadFollow.restore(chatID());
};
window.labUnifiedModelChanged=data=>{
  if(!data)return;
  session.hasUnifiedProvider=!!data.hasUnifiedProvider;
  if(Array.isArray(data.profiles))session.unifiedProfiles=data.profiles;
  if(data.config)session.config=data.config;
  if(data.critic!==undefined)session.criticConfig=data.critic||null;
  if(data.warning!=null)session.connectionWarning=data.warning||'';
  drawModel();
  if(book?.workspace)drawComposer();
};
let taskTabsRaf = 0, lastHeavyTaskTabsAt = 0;
function taskTabs({ light = false } = {}){
  if(!book?.workspace)return;
  const job=jobs.get(chatID()),chat=currentChat(book);
  const label=$('chat-title');
  if(label.firstElementChild.textContent!==chat.name)label.firstElementChild.textContent=chat.name;
  const subText=job?.kind==='test'?'正在检查':job?'生成中':linkedTo(ink,book)?book.name:'';
  if(label.lastElementChild.textContent!==subText)label.lastElementChild.textContent=subText;
  label.lastElementChild.hidden=!subText;
  label.classList.toggle('running',!!job);
  label.title=chat.name+' · '+book.name;
  const hostState=jobs.size?jobs.size+' 个任务运行中':'已就绪';
  if($('host-state').textContent!==hostState)$('host-state').textContent=hostState;
  $('chat-list').classList.toggle('activity',jobs.size>Number(!!job));
  $('work-key').title=$('app').classList.contains('chat-only')?'打开课件预览与代码':'收起课件';
  renderDock({job,book,busy,plan,busySendMode:options.prefs.harness.busySendMode});
  drawUsage();
  const now=typeof performance!=='undefined'?performance.now():Date.now();
  const runHeavy=!light||now-lastHeavyTaskTabsAt>=280;
  if(runHeavy){
    lastHeavyTaskTabsAt=now;
    drawer.update(book,jobs);
    if($('app').classList.contains('details-open'))renderDetail({book,job,reports,options,showWork,dispatch,busy,openImage:openImageLightbox});
  }
}
function scheduleTaskTabs(){
  if(taskTabsRaf)return;
  taskTabsRaf=requestAnimationFrame(()=>{
    taskTabsRaf=0;
    taskTabs({ light: true });
  });
}
function manageOne(chat){
  conversationMenu({book,chat,modal,close,saveSoon,refresh:()=>{drawer.refresh();taskTabs()},
    choose:changeChat,busy:jobs.has(chat.id),remove:id=>{
      if(id===chatID()||jobs.has(id))return;
      deleteChat(book,id);inputs.delete(id);followUpQueues.clear(id);followUpScheduler.clearDeferred(id);saveSoon(0);taskTabs();
    }});
}
function manageRemote(item){
  navigationReady();
  const busyChat=jobs.has(item.chat.id);
  const refreshAll=async()=>{await drawer.reload();taskTabs()};
  if(item.kind==='live'&&item.owner){
    const owner=item.owner,chat=item.chat;
    conversationMenu({
      book:owner,chat,modal,close,saveSoon:()=>save(owner).catch(showError),
      allFolders:drawer.allFolders(),refresh:refreshAll,busy:busyChat,
      isActive:()=>false,
      isAvailable:()=>owner.workspace.chats.includes(chat),
      applyChanges:async changes=>{
        Object.assign(chat,changes);
        if(changes.archived&&owner.workspace.activeChat===chat.id){
          const next=owner.workspace.chats.filter(c=>!c.archived).sort((a,b)=>b.updatedAt-a.updatedAt)[0];
          if(next)selectChat(owner,next.id);
        }
        await save(owner);
      },
      choose:async id=>{await jump(owner,id)},
      remove:async id=>{
        if(jobs.has(id))return;
        if(owner.workspace.chats.length<=1){
          const fresh=makeChat();
          owner.workspace={...owner.workspace,chats:[fresh],activeChat:fresh.id};
          owner.messages=fresh.items;
        }else{
          if(owner.workspace.activeChat===id){
            const fallback=owner.workspace.chats.find(c=>c.id!==id&&!c.archived)||owner.workspace.chats.find(c=>c.id!==id);
            selectChat(owner,fallback.id);
          }
          deleteChat(owner,id);
        }
        inputs.delete(id);followUpQueues.clear(id);followUpScheduler.clearDeferred(id);
        await save(owner);
      },
      deleteProject:item.canDeleteProject?{
        name:item.projectName,canDelete:true,
        remove:async()=>{unsavedOwners.delete(owner.id);await native('delete',{id:owner.id})}
      }:null
    });
    return;
  }
  conversationMenu({
    book:null,chat:item.chat,modal,close,saveSoon:()=>{},
    allFolders:drawer.allFolders(),refresh:refreshAll,busy:busyChat,
    isActive:()=>false,
    isAvailable:()=>true,
    applyChanges:async changes=>{
      await native('updateConversation',{id:item.projectID,chatID:item.chat.id,action:'patch',changes});
      Object.assign(item.chat,changes);
    },
    choose:async id=>{
      if(item.notebook&&ink?.hasLibraryFolders)await openShelfFolder(item.notebook,id);
      else await chooseBook(item.projectID,id);
    },
    remove:async id=>{
      await native('updateConversation',{id:item.projectID,chatID:id,action:'delete',changes:{}});
    },
    deleteProject:item.canDeleteProject?{
      name:item.projectName,canDelete:true,
      remove:async()=>{await native('delete',{id:item.projectID})}
    }:null
  });
}
function toolsPanel(){
  const items=[['课件预览','showPreview','eye'],['源代码','showCode','code'],['PDF 制作与预览','showPDF','pdf'],['内置浏览器','browser','globe'],['新建课件','new','filePlus'],
    ['打开 HTML 或 ZIP','open','folder'],['导入本地 PDF','importPDF','pdf'],['当前 HTML 转 PDF','htmlToPDF','filePlus'],
    ['我的课件','projects','document'],['导出 HTML','export','export'],
    ['分支与提交','branches','branch'],['版本记录','history','history'],['对话详情','detail','rightPanel'],['目标与进度','goal','goal'],
    ['压缩上下文','compact','broom'],['模型与 API','settings','settings'],['Agent','agents','stars'],['技能','skills','presets'],
    ['插件社区','plugins','plug'],['权限','permissions','lock'],['设置','harness','gear']];
  if(ink?.openedFromNote)items.splice(2,0,[options.prefs.dockSide==='left'?'将对话放到右边':'将对话放到左边','dockSide','rightPanel']);
  if(ink){
    items.unshift(
      [linkedTo(ink,book)?'更新原 HTML':'放入书架','notePublish','tick'],
      ['另存为新笔记副本','saveAsCopy','filePlus'],
      [ink.openedFromNote?'返回笔记':'返回书架','noteBack','back']
    );
  }
  modal('工具',[box('tool-shelf',...items.map(([label,cmd,glyph])=>{
    const key=btn(label,async()=>{close();await dispatch(cmd)},'shelf-key',glyph);
    const allowedInRun=canNavigate.includes(cmd)||nextTurnConfigCommands.includes(cmd)||cmd==='noteBack'||(cmd==='notePublish'&&linkedTo(ink,book));
    key.disabled=busy==='file'||(!!busy&&!allowedInRun);
    return key;
  }))],[],true);
}
async function fetchPublicPluginManifest(url){
  const safe=publicLink(url);
  const res=await native('research',{action:'read',value:safe});
  if(typeof res==='string')return res;
  if(typeof res?.body==='string')return res.body;
  if(typeof res?.text==='string')return res.text;
  return JSON.stringify(res||{});
}
function setupHarness(section){
  noFileBusy();
  harnessPanel({
    options,modal,close,book,busy:()=>busy,insert:insertPrompt,pickFiles,openSettings,saveSoon,branches,
    compactChat:focus=>runManualCompact(focus),
    copyText:text=>messageCopy(text)(),
    fetchPluginManifest:fetchPublicPluginManifest
  },section);
}
function navigationReady(){if(busy==='file')noBusy()}
async function jump(owner,id){
  navigationReady();
  if(owner!==book)await loadBook(owner);
  changeChat(id);
}
async function chooseBook(id,targetChatID){
  if(book&&book.id===id){
    if(targetChatID!=null)changeChat(targetChatID);
    return;
  }
  const existing=Array.from(jobs.values()).find(j=>j.owner.id===id)?.owner??unsavedOwners.get(id);
  await fileOperation(async()=>replaceBook(existing||decodeBook(await native('read',{id}),id),false,targetChatID),true);
}
async function openShelfFolder(notebookID,targetChatID=null){
  if(!notebookID||!ink)return;
  if(book&&linkedTo(ink,book)&&ink.note?.notebookID===notebookID){
    if(targetChatID!=null)changeChat(targetChatID);
    return;
  }
  await fileOperation(async()=>{
    await flush();
    const opened=await native('inkOpenShelfFolder',{notebookID});
    const existing=Array.from(jobs.values()).find(j=>j.owner.id===opened.projectID)?.owner??unsavedOwners.get(opened.projectID);
    if(existing){
      ink.note=opened.note;
      ink.images=new Set(opened.images||[]);
      ink.usesPackage=!!opened.usesPackage;
      existing.notebookID=notebookID;
      await replaceBook(existing,false,targetChatID);
      return;
    }
    const {next,fresh}=openShelfFolderBook(ink,opened);
    await replaceBook(next,fresh,targetChatID);
  },true);
}
async function startChatInFolder(folderNode){
  if(!folderNode)return;
  if(folderNode.kind==='shelfHTML'&&folderNode.notebookID){
    if(!(book&&linkedTo(ink,book)&&ink?.note?.notebookID===folderNode.notebookID)){
      await openShelfFolder(folderNode.notebookID,null);
    }
    changeChat('new');
    return;
  }
  if(folderNode.owner&&folderNode.owner!==book)await loadBook(folderNode.owner);
  else if(folderNode.projectID&&folderNode.projectID!==book.id)await chooseBook(folderNode.projectID);
  changeChat('new');
}
function updateSendButton(){
  const activeJob=jobs.get(chatID());
  const hasDraft=!!$('prompt').value.trim();
  const canMidRunSend=busy==='agent'&&!!activeJob&&hasDraft;
  const mode=options.prefs.harness.busySendMode==='queue'?'queue':'steer';
  const sendBtn=$('send'),stopBtn=$('stop-run');
  if(canMidRunSend){
    if(stopBtn){stopBtn.hidden=false;stopBtn.disabled=false}
    sendBtn.disabled=false;
    sendBtn.classList.remove('stop');
    if(sendBtn.dataset.iconState!=='send'){
      sendBtn.replaceChildren(icon('arrowUp'));
      sendBtn.dataset.iconState='send';
    }
    sendBtn.title=mode==='queue'?'加入排队发送（当前任务结束后自动执行）':'立即插入纠偏（当前步骤后立即生效）';
    sendBtn.setAttribute('aria-label',sendBtn.title);
    return;
  }
  if(stopBtn){stopBtn.hidden=true;stopBtn.disabled=true}
  sendBtn.disabled=!!busy&&!requestStop;
  sendBtn.classList.toggle('stop',!!requestStop);
  const nextState=requestStop?'stop':'send';
  if(sendBtn.dataset.iconState!==nextState){
    sendBtn.replaceChildren(icon(requestStop?'stop':'arrowUp'));
    sendBtn.dataset.iconState=nextState;
  }
  sendBtn.title=requestStop?'停止任务':'发送任务';
  sendBtn.setAttribute('aria-label',sendBtn.title);
}
function controls(){
  $('app').classList.toggle('working',!!busy);
  $('app').inert=busy==='file';
  dialog.inert=busy==='file';
  const runningAllowed=new Set(['expand','toggleChat','send','stopRun','refresh','nextMatch','prevMatch','test','noteBack',
    ...(linkedTo(ink,book)?['notePublish']:[]),...canNavigate,...nextTurnConfigCommands]);
  for (const b of all('[data-do]')) {
    const allowed=(busy==='agent'||busy==='test')
      ? runningAllowed.has(b.dataset.do)
      : !busy||['expand','toggleChat','send','stopRun','refresh','nextMatch','prevMatch','test'].includes(b.dataset.do);
    b.disabled=!allowed;
  }
  const checkButton=$('test-btn');
  checkButton.lastElementChild.textContent=requestStop?'停止任务':'运行检查';
  checkButton.firstElementChild.replaceWith(icon(requestStop?'stop':'play'));
  checkButton.title=checkButton.lastElementChild.textContent;
  checkButton.classList.toggle('stopping',!!requestStop);
  $('code').readOnly=!!busy;
  $('prompt').disabled=busy==='file';
  updateSendButton();
  $('attachments').inert=busy==='file';
  $('chat-suggestions').inert=busy==='file';
  $('web-address').disabled=busy==='file';
  web.render();
}
async function fileOperation(operation,navigation=false) {
  if(navigation)navigationReady();else noBusy();
  busy='file';controls();
  try {return await operation()}
  finally {
    syncBusy();
    drawComposer();
    followUpScheduler.onFileOperationFinished();
  }
}
function allChecks(){
  return previewReport && (!reports.length || failedCheck(previewReport)) ? [...reports,previewReport] : reports;
}
function updateStatus(){
  if(!book) return;
  $('branch-name').textContent=book.git.current;
  $('branch-name').parentElement.title='Git 分支 · '+book.git.current;
  $('project-name').textContent=$('work-name').textContent=book.name;
  $('project-name').title=book.name;
  $('review').hidden= (!book.pending || !!book.pending.chatID) && book.buffer==null;
  $('review-text').textContent=book.buffer!=null?'源码有修改':busy==='agent'?'正在改稿':'待确认的改动';
  $('review-summary').textContent=book.buffer!=null?'预览后可核对改动':book.pending?.label||'';
  $('asset-count').textContent=current().assets.length||'';
  if($('pdf-count'))$('pdf-count').textContent=listPDFs(current()).length||'';
  $('changes-dot').className=(book.pending||book.buffer!=null)?'small-dot':'';
  const results=allChecks();
  const issues=results.some(r=>failedCheck(r) || r.warnings?.length);
  $('issue-dot').className=results.length?'small-dot '+(issues?'orange':'green'):'';
  $('preview-notice').textContent=issues?'有提醒，查看检查':readyMessage();
  $('preview-notice').classList.toggle('warn',issues);
  if(ink)updatePublishButton(ink,book,current());
  controls();drawComposer();scheduleLayout();
}
function readyMessage(){
  return !previewReport?'':'本地预览';
}
function saveSoon(delay=330){
  if(!book) return;
  if(isUntouchedBlank(book)){
    clearTimeout(saveTimer);saveTimer=null;
    $('saved').textContent='草稿未落盘';
    return;
  }
  $('saved').textContent='保存中…';
  clearTimeout(saveTimer);
  const who=book;
  saveTimer=setTimeout(()=>{if(who===book)save().catch(showError)},delay);
}
async function save(who=book,{explicit=false}={}){
  if(!who)return;
  if(!explicit&&isUntouchedBlank(who)){
    if(who===book){
      clearTimeout(saveTimer);saveTimer=null;
      $('saved').textContent='草稿未落盘';
    }
    return;
  }
  const version=who===book?++saveIndex:0;
  if(who===book){
    clearTimeout(saveTimer);saveTimer=null;
    $('saved').textContent='保存中…';
    persistError=null;
  }
  const task=async()=>{
    const last=who.versions.at(-1);
    syncWorkspace(who);
    const snapshot=snapshotBook(who);
    await native('save',{id:who.id,name:who.name,payload:snapshot.payload});
    if(last===who.versions.at(-1) && snapshot.versions!==who.versions){
      who.versions=snapshot.versions;
      who.truncated=snapshot.truncated;
    }
  };
  pendingSaves++;
  const done=saveSequence.then(task);
  saveSequence=done.catch(()=>{});
  try {
    await done;
    who.persisted=true;
    if(unsavedOwners.get(who.id)===who)unsavedOwners.delete(who.id);
    if(who===book&&version===saveIndex)$('saved').textContent='已保存';
    drawer.reload().catch(()=>{});
  }catch(e){
    if(ink&&who!==book)unsavedOwners.set(who.id,who);
    if(who===book&&version===saveIndex){$('saved').textContent='未保存';persistError=e;}
    throw e;
  }finally{pendingSaves--}
}
async function flush(){
  for(;;) {
    if(saveTimer || persistError) await save();
    const pending=saveSequence;
    await pending;
    if(persistError)throw persistError;
    if(!saveTimer && pending===saveSequence)return;
  }
}
// Background owners can have a different active chat and their own pending
// version. Queue every save even if an earlier one fails, then keep the editor
// on screen until the user can retry any failed save.
async function saveEditors(owners){
  const all=new Set([...owners,...unsavedOwners.values()]);
  const results=await Promise.allSettled([...all].map(owner=>save(owner)));
  const failed=results.find(r=>r.status==='rejected');
  if(failed)throw failed.reason;
  await flush();
}

// The native shell stays full-height. Only the content above the docked
// keyboard changes size, so WebKit cannot pan the header out of position.
window.labKeyboardInset=height=>{
  const root=document.documentElement;
  root.style.setProperty('--keyboard-inset',height+'px');
  root.toggleAttribute('data-keyboard',height>0);
  if(height>0 && dialog.contains(document.activeElement)){
    document.activeElement.scrollIntoView({block:'nearest',inline:'nearest'});
  }
};

function layout(){
  if(ink?.leaving)return Promise.resolve();
  // WebKit can coalesce resize events while the keyboard closes or a window
  // returns to split view. Reconcile the overlay on every actual size change.
  const root=$('app');
  applyLayout(root,sidebarOpen);
  root.dataset.dock=options.prefs.dockSide;
  root.classList.toggle('lesson',!!ink?.openedFromNote);
  $('side-key').hidden=!ink?.openedFromNote;
  $('side-key').title=options.prefs.dockSide==='left'?'对话移到右侧':'对话移到左侧';
  $('side-key').setAttribute('aria-label',$('side-key').title);
  const side=options.prefs.dockSide==='left'?'移到右侧':'移到左侧';
  if($('side-key').lastElementChild.textContent!==side)$('side-key').lastElementChild.textContent=side;
  const browsing=tab==='browser';
  const paper=$(browsing?'web-paper':'paper');
  const rect=paper.getBoundingClientRect();
  const visible=(tab==='preview'||browsing) && !dialog.open && !!book && rect.width>1 && rect.height>1 &&
    !root.classList.contains('chat-only')&&!root.classList.contains('sidebar-open');
  // The separate preview is above this web view. Hide it until this exact draft has loaded.
  const args={target:browsing?'browser':'preview',visible:visible&&(browsing?web.opened:rendered===current()),x:rect.x,y:rect.y,width:rect.width,height:rect.height};
  if(visible&&!browsing)$('dimensions').textContent=Math.round(rect.width)+' × '+Math.round(rect.height);
  return native('layout',args).catch(showError);
}
function scheduleLayout(){
  cancelAnimationFrame(layoutID);
  layoutID=requestAnimationFrame(layout);
}
function refreshLayout(){
  // WebKit may suspend animation frames while a native panel or keyboard is presented.
  // Reposition the native view immediately and once more after any CSS reflow.
  layout();
  scheduleLayout();
}
function close() {
  if(!dismissSettings())return;
  web.dismiss();
  if(dialog.open) dialog.close();
  $('modal-body').replaceChildren();$('modal-actions').replaceChildren();
  refreshLayout();
}
function modal(title,children,actions=[],wide=false){
  if(!dismissSettings())return;
  $('modal-title').textContent=title;
  $('modal-body').replaceChildren(...children);
  $('modal-actions').replaceChildren(...actions);
  $('modal-actions').hidden=actions.length===0;
  dialog.classList.toggle('wide',wide);
  native('layout',{visible:false}).catch(showError);
  if(!dialog.open)dialog.showModal();
  $('modal-body').scrollTop=0;
}
function confirmChoice(title,detail,label,callback,danger=false){
  modal(title,[el('p','dialog-text',detail)],[btn('取消',close),
    btn(label,async()=>{close();await callback()},danger?'danger':'primary')]);
}
function openSettings(section){
  noFileBusy();
  settings(modal,close,()=>{
    options.count(0);drawThread(false);drawComposer();
    const c=options.config();
    return c&&c.output<outputTarget(session.config)?'为适配上下文，实际单轮输出上限已调至 '+c.output+' tokens。':'';
  },section,['agent','test'].includes(busy));
}
async function preview(force=false) {
  if(!book || tab!=='preview'||$('app').classList.contains('chat-only')) return layout();
  const doc=current();
  if (!force && (doc===rendered || doc===rendering)) return layout();
  const id=++renderID;
  rendered=null;rendering=doc;
  $('loading').textContent='正在载入课件…';
  try{
    await layout();
    if(renderID!==id||doc!==current())return;
    const r=await native('preview',{html:materializeOffline(doc),force,...pageOptions()});
    if(renderID!==id||doc!==current())return;
    rendered=doc;
    previewReport=r;
    $('loading').textContent='';
  }catch(err){
    if(renderID!==id||doc!==current())return;
    rendered=null;
    previewReport={ok:false,errors:[limit(err.message,250)],warnings:[]};
    $('loading').textContent='无法显示此版本。'+limit(err.message,200)+' 可查看检查或重新加载。';
    if(!busy)showError(err);
  }finally{
    if(renderID===id){
      rendering=null;
      updateStatus();
      await layout();
    }
  }
}
function staged(doc,label,autoPreview=false){
  if(current()!==doc&&busy!=='agent')invalidateGoal(book);
  stage(book,doc,label);
  previewReport=null;reports=[];
  updateStatus();
  saveSoon();
  if(autoPreview && tab==='preview') preview().catch(showError);
}
function prepareCode(){
  if(book.buffer==null)return;
  if(!book.buffer.trim())throw new Error('源码为空。请先输入代码，或放弃此次修改。');
  const doc=current();
  if(activeVirtualFile&&doc.files&&Object.hasOwn(doc.files,activeVirtualFile)){
    const next=updateProjectFiles(doc,{...doc.files,[activeVirtualFile]:book.buffer});
    staged(next,'手动编辑 '+activeVirtualFile);
    return;
  }
  const normalized=normalizeSource(doc,book.buffer);
  staged(normalized,'手动编辑源码');
  if($('code').value!==normalized.source)$('code').value=normalized.source;
}
function setSize(size){
  paperWidth=Number(size);
  $('paper').style.maxWidth=paperWidth?paperWidth+'px':'100%';
  all('[data-size]').forEach(b=>b.classList.toggle('chosen',Number(b.dataset.size)===paperWidth));
  scheduleLayout();
}
function cursor(){
  const code=$('code'), pos=code.selectionStart;
  const text=code.value;
  const line=(text.slice(0,pos).match(/\n/g)?.length||0)+1;
  $('cursor').textContent=`行 ${line}，列 ${pos-text.lastIndexOf('\n',pos-1)}　·　${text.length.toLocaleString()} 字符`;
}
function search(dir=1, reset=false) {
  const needle=$('find').value;
  $('matches').textContent='';
  if(!needle)return;
  if(codeWorkspace?.findNext){
    const hit=codeWorkspace.findNext(needle,dir,reset);
    if(hit){
      $('matches').textContent=hit.total?`${hit.index}/${hit.total}`:'未找到';
      return;
    }
  }
  const code=$('code');
  const content=code.value;
  const start=dir>0?code.selectionEnd:code.selectionStart-1;
  let at=dir>0?content.indexOf(needle,reset?0:start):start<0?-1:content.lastIndexOf(needle,start);
  if(at<0) at=dir>0?content.indexOf(needle):content.lastIndexOf(needle);
  if(at<0){$('matches').textContent='未找到';return}
  let count=0, index=0, i=0;
  while ((i=content.indexOf(needle,i))>=0 && count<5000) {
    if(i<=at)index++; count++;i+=needle.length;
  }
  $('matches').textContent=count===5000?'5000+':index+'/'+count;
  if(!reset)code.focus();
  revealCode(at,at+needle.length);
}
function codeIndex() {
  noBusy();
  const doc=current();
  const code=$('code');
  const result=el('div','command-list');
  if(doc.files&&Object.keys(doc.files).length){
    for(const filePath of Object.keys(doc.files).sort()){
      const content=doc.files[filePath];
      const item=btn(filePath,()=>{
        prepareCode();
        activeVirtualFile=filePath;
        close();
        if(tab!=='source')switchTab('source');
        else { code.value=content; book.buffer=null; cursor(); }
        code.focus();
      },'menu-item option-item'+(activeVirtualFile===filePath?' chosen':''),'code');
      item.append(el('span','tiny',content.length+' 字符'));
      result.append(item);
    }
    const compiledItem=btn('dist/compiled.html（离线打包产物 · 只读参考）',()=>{
      prepareCode();
      activeVirtualFile=null;
      close();
      if(tab!=='source')switchTab('source');
      else { code.value=doc.source; book.buffer=null; cursor(); }
    },'menu-item option-item','document');
    compiledItem.append(el('span','tiny',doc.source.length+' 字符'));
    result.append(compiledItem);
    modal('工程文件（多文件模式）',[el('p','subtle','选择任意源码文件即可直接编辑，预览或写回墨页时会自动编译为离线单文件 HTML。'),result],[btn('完成',close)]);
    return;
  }
  const {files}=sourceFiles(code.value);
  for(const f of files){
    const item=btn(f.path,()=>{
      close();code.focus();
      revealCode(f.start,f.tag?f.end:f.start);
    },'menu-item option-item','code');
    item.append(el('span','tiny',String(f.end-f.start)+' 字符'));result.append(item);
  }
  modal('课件文件',[el('p','subtle','选择样式或脚本即可定位到源码，点击「引用所选」可交给助手修改。所有文件随 HTML 一起保存。'),result],
    [btn('完成',close)]);
}
function revealCode(at,end){
  const code=$('code'),content=code.value;
  code.setSelectionRange(at,end);
  const s = content.slice(0,at);
  const m=el('div','measure');
  m.style.width=code.clientWidth+'px';m.style.whiteSpace=$('wrap').checked?'pre-wrap':'pre';
  m.textContent=s+'x';document.body.append(m);
  code.scrollTop=Math.max(0,m.offsetHeight-code.clientHeight*.4);
  m.remove();cursor();
}

function switchTab(name){
  if(name!=='preview')attachments.stopPick().catch(showError);
  if(tab==='source' && name!=='source') prepareCode();
  tab=name;
  all('[data-panel]').forEach(n=>n.hidden=n.dataset.panel!==name);
  all('[data-tab]').forEach(b=>{
    b.classList.toggle('active',b.dataset.tab===name);
    b.setAttribute('aria-pressed',String(b.dataset.tab===name));
  });
  if(name==='source') {
    const doc=current();
    if(doc.files&&Object.keys(doc.files).length){
      if(!activeVirtualFile||!Object.hasOwn(doc.files,activeVirtualFile)){
        activeVirtualFile=Object.hasOwn(doc.files,'index.html')?'index.html':Object.keys(doc.files).sort()[0];
      }
      const text=book.buffer??doc.files[activeVirtualFile];
      if($('code').value!==text) $('code').value=text;
    }else{
      activeVirtualFile=null;
      const text=book.buffer??doc.source;
      if($('code').value!==text) $('code').value=text;
    }
    codeWorkspace?.refresh?.();
    cursor();
  }
  if(name==='changes')showChanges(book,{highlightCode:highlightCodeToDOM,openFile:path=>openFileInWorkspace(path)});
  if(name==='assets')showAssets(book,assetAPI);
  if(name==='pdf')refreshPDFView().catch(showError);
  if(name==='checks')showChecks(allChecks(),checkAPI);
  updateStatus();
  if(name==='preview')preview().catch(showError);else layout();
}
function loadBook(next,fresh=false,restoreChatID,autoResume=false){
  return fileOperation(()=>replaceBook(next,fresh,restoreChatID,autoResume),true);
}
async function replaceBook(next, fresh=false,restoreChatID,autoResume=false){
  await flush();
  stashChat();
  if(!next.workspace){
    attachWorkspace(next);
    if(recoverAssistantDraft(next))fresh=true;
  }
  let wasUnread=false;
  if(restoreChatID!=null){
    wasUnread=next.workspace.chats.some(c=>c.id===restoreChatID&&c.unread)||
      next.git.branches.some(b=>(b.workspace?.chats||[]).some(c=>c.id===restoreChatID&&c.unread));
    if(autoResume){
      try{restoreConversation(next,restoreChatID)}
      catch{
        const fallback=next.workspace.chats.filter(c=>!c.archived).sort((a,b)=>b.updatedAt-a.updatedAt)[0];
        if(fallback)selectChat(next,fallback.id);
      }
    }else{
      restoreConversation(next,restoreChatID);
    }
  }
  if(book){
    renderID++;rendered=null;rendering=null;
    selectedModes.clear();selectedSkills.clear();selectedPlugins.clear();
    if(voiceInputState.recording){
      voiceInputState.recording=false;syncVoiceUI(0);
      native('voiceInput',{action:'cancel'}).catch(()=>{});
    }
    await web.clear();
    web.resetPermission();
    await native('resetPreview');
  }
  const pinned=ink?await selectNotebook(ink,next):null;
  close();
  book=next;previewReport=null;reports=[];rendered=null;rendering=null;renderID++;
  plan=false;attachments.clear();options.count(0);
  unpin();
  if(pinned){
    setReference({...pinned,title:book.name,automatic:true});
  }
  $('prompt').value='';$('find').value='';$('matches').textContent='';
  restoreChat();
  $('saved').textContent=unsavedOwners.has(next.id)?'未保存':isUntouchedBlank(next)?'草稿未落盘':'已保存';$('code').value='';
  $('app').classList.remove('sidebar-open','details-open');
  tab='preview';
  setSize(0);
  drawThread();
  switchTab(book.buffer==null?'preview':'source');
  if(fresh) await save(book,{explicit:true});
  else if(((restoreChatID!=null&&!autoResume)||wasUnread||unsavedOwners.has(next.id))&&!isUntouchedBlank(next))saveSoon();
  if(!fresh&&linkedTo(ink,book)&&(book.buffer!=null||!matchesNotebookHTML(current(),ink.note.html))){
    toast('已恢复未同步改动，点顶栏「更新原 HTML」即可原位同步。');
  }
}

function makeExample(){return newBook(fromHTML('对顶角 · 课堂示例.html',exampleHTML),'内置示例',{example:true});}
function createDialog() {
  navigationReady();
  const name=input('','新课件');
  name.maxLength=85;
  const templates=listScaffolds();
  let chosenTemplate='blank';
  const picker=el('div','command-list');
  const choices=[
    {id:'blank',name:'空白纸墨单页 HTML',description:'极简纸墨令牌起手，适合直接提问生成或轻量编辑。'},
    ...templates
  ];
  function drawChoices(){
    for(const b of picker.children){
      const selected=b.dataset.template===chosenTemplate;
      b.setAttribute('aria-pressed',String(selected));
      b.firstElementChild.replaceWith(icon(selected?'tick':'dot'));
    }
  }
  for(const item of choices){
    const b=btn('',()=>{chosenTemplate=item.id;drawChoices()},'menu-item option-item','dot');
    b.dataset.template=item.id;
    b.append(box('',el('strong','',item.name),el('p','tiny',item.description)));
    picker.append(b);
  }
  drawChoices();
  const create=async()=>{
    const rawTitle=name.value.trim();
    const title=(rawTitle.replace(/[/\\:*?"<>|\r\n]+/g,' ').replace(/\.html?$/i,'').trim()||'新课件').slice(0,90);
    if(chosenTemplate==='blank'){
      const html=blankHTML.replaceAll('新课件',()=>title.replaceAll('&','&amp;'));
      await loadBook(newBook(fromHTML(title+'.html',html),'空白课件',{blank:true}),Boolean(rawTitle&&title!=='新课件'));
    }else{
      const scaffold=createScaffold(chosenTemplate,title);
      const doc=fromFiles(scaffold.name,scaffold.files,{stack:scaffold.stack});
      await loadBook(newBook(doc,'创建脚手架 · '+chosenTemplate),true);
    }
    if(session.config)focusTask();
  };
  modal('新建课件与前端工程',[
    field('项目名称',name),
    el('strong','','选择工程技术栈（全部支持离线预览与一键打包写回墨页）'),
    picker,
    btn('另建一份对顶角示例，试试本地演示',()=>loadBook(makeExample(),true),'demo-link','stars')
  ],[btn('取消',close),btn('创建项目',create,'primary','plus')],true);
  name.focus();
  name.onkeydown=e=>{if(e.key==='Enter'&&!e.isComposing)create().catch(showError)};
}

async function pickFiles(kind){
  const items=await native('open',{kind});
  return items.map(item=>{
    const binary=atob(item.data);
    const bytes=new Uint8Array(binary.length);
    for(let i=0;i<bytes.length;i++)bytes[i]=binary.charCodeAt(i);
    return {name:item.name,bytes,...(item.mime?{mime:item.mime}:{})};
  });
}
async function openCopy(){
  return fileOperation(async()=>{
    const [item]=await pickFiles('course');
    if(!item)return;
    const doc=await openProject(item.name,item.bytes);
    await replaceBook(newBook(doc,'打开的原始副本'),true);
    if(missingImages(doc).length || doc.warnings.length){
      toast('有资源需要核对，请查看「素材」。');
      switchTab('assets');
    }
  },true);
}
async function exportCopy(confirmed=false,asZip=false){
  noBusy();prepareCode();
  const doc=current();
  const isMulti=!!(doc.files&&Object.keys(doc.files).length);
  if(isMulti&&!confirmed&&!asZip){
    modal('导出多文件工程',[
      el('p','dialog-text','当前项目包含 '+Object.keys(doc.files).length+' 个源码文件。可导出为 100% 离线可运行的单文件 HTML，或导出包含全部源码文件与离线产物的 ZIP 压缩包。')
    ],[
      btn('取消',close),
      btn('导出多文件 ZIP',()=>{close();exportCopy(true,true).catch(showError)},'secondary','folder'),
      btn('导出单文件 HTML',()=>{close();exportCopy(true,false).catch(showError)},'primary','export')
    ]);
    return;
  }
  if(asZip){
    const bytes=exportProjectZip(doc);
    let binary='';
    for(let i=0;i<bytes.length;i+=24576)binary+=String.fromCharCode(...bytes.subarray(i,i+24576));
    if(await fileOperation(()=>native('exportArchive',{name:doc.name,data:btoa(binary)})))toast('多文件源码 ZIP 已导出。');
    return;
  }
  const missing=missingImages(doc);
  if(!confirmed&&(ink?.usesPackage||missing.length||doc.warnings.length||book.pending||allChecks().some(failedCheck))){
    const warnings=[];
    if(ink?.usesPackage)warnings.push('单个 HTML 不包含课件目录中的外部素材。要保留本地素材，请另存为新笔记。');
    if(book.pending)warnings.push('将导出当前候选版本，已保存的版本仍保留。');
    if(missing.length)warnings.push(`尚有 ${missing.length} 张本地图片未补齐，换设备时可能缺图。`);
    if(doc.warnings.length)warnings.push('请留意「素材」中的导入提醒。');
    if(allChecks().some(failedCheck))warnings.push('最近的页面检查或视觉审计有未通过项。');
    warnings.push('导出的文件在其他浏览器打开时不再受工坊的离线限制。');
    confirmChoice('导出当前预览',warnings.join('\n'),'继续导出',()=>exportCopy(true,false));
    return;
  }
  if(await fileOperation(()=>native('export',{name:doc.name,html:materializeOffline(doc)})))toast('HTML 副本已导出。');
}

async function projects(){
  navigationReady();
  await flush();
  const records=await native('list');
  const nodes = [el('p','subtle','点击可切换课件并续接对话。独立草稿可在此删除，已放入笔记的课件保留原笔记关联。')];
  for(const r of records){
    const current = r.id===book.id;
    const running = Array.from(jobs.values()).some(j=>j.owner.id===r.id);
    const choose=btn(r.name,async()=>{
      if(current){close();return;}
      if(r.notebook&&ink?.hasLibraryFolders)await openShelfFolder(r.notebook);
      else await chooseBook(r.id);
    },'name-link','document');
    choose.title=r.name;
    const remove=btn('删除',()=>confirmChoice('删除独立课件草稿？','将永久移除本机独立草稿「'+r.name+'」及其全部对话和版本，保留源文件。','删除草稿',
      async()=>{await native('delete',{id:r.id});await drawer.reload();await projects();},true),'danger-link mini');
    const status=current
      ? el('span','badge green','已打开')
      : running
        ? el('span','badge green','运行中')
        : ink?.note?.id===r.id
          ? el('span','badge','原笔记')
          : r.linked
            ? el('span','badge grey','已放入笔记')
            : remove;
    nodes.push(box('record',box('two-lines',choose,el('span','tiny',dateText(r.updated)+(r.linked?' · 已放入笔记':''))),status));
  }
  modal('我的课件',nodes,[btn('打开 HTML 或 ZIP',async()=>{close();await openCopy()},'secondary','folder'),
    btn('新建课件',createDialog,'primary','plus')],true);
}
function detachVersion(rewind){
  invalidateGoal(book,rewind);
  options.count(0);
  attachments.detachProject();unpin();
  reports=[];previewReport=null;
}
function stageRestored(){
  detachVersion(true);saveSoon();showWork('preview');
}
function history(){
  noBusy();
  const rows=historyRows(book,n=>{
    const action=()=>{restore(book,n);close();stageRestored()};
    if(book.pending||book.buffer!=null)confirmChoice('切换预览版本？','当前未接受的改动会被这个历史版本替代。','切换版本',action);
    else action();
  });
  modal('版本记录',[el('p','subtle','这里显示初始版和当前分支最近的提交，最多 12 个版本。预览旧版会重置目标进度并移除旧位置的引用，接受后生成新版本。完整记录可在 Git 中查看。'),...rows],
    [btn('Git 分支与提交',branches,'secondary','branch'),btn('完成',close,'primary')],true);
}
function updateChanges(){
  reports=[];previewReport=null;saveSoon();switchTab(tab==='changes'?'preview':tab);
}
function keep(message){
  noBusy();prepareCode();
  if(!book.pending) {updateStatus();return;}
  const commit=()=>fileOperation(async()=>{
    const label=message||book.pending.label;
    const previous={...book};
    accept(book,label);
    try{await save()}
    catch(error){Object.assign(book,previous);updateStatus();throw error}
    let syncedNote=false;
    if(options.prefs.autoSyncBoundHTML!==false&&linkedTo(ink,book)){
      const res=await autoSyncBoundHTML(book,{silent:true}).catch(err=>{showError(err);return null});
      syncedNote=!!(res?.synced&&!res.unchanged);
    }
    drawThread(false);
    updateStatus();
    if(tab==='changes')switchTab('preview');
    toast('已保存版本 '+book.versions.at(-1).n+' · '+limit(label,60)+(syncedNote?'（已同步原 HTML）':''));
  });
  if(book.pending.needsCheck || allChecks().some(failedCheck)){
    confirmChoice('仍要保留这个版本？','本版有未完成或未通过的检查。你可以先运行检查，也可以保留当前进度。','保留版本',commit);
  }else return commit();
}
function discard(){
  noBusy();
  if(!book.pending&&book.buffer==null)return;
  confirmChoice('放弃未确认改动？','将回到版本 '+book.versions.at(-1).n+'，未确认的修改将移除。','放弃改动',()=>{
    reject(book);detachVersion(false);updateChanges();
    if(book.messages.length) {
      book.messages.push({role:'notice',text:'已放弃候选改动，回到上个版本。'});
      drawThread();
    }
  },true);
}
function focusTask(value){
  $('app').classList.remove('no-chat');
  if($('app').classList.contains('expanded'))commands.expand();
  if(small())$('app').classList.add('chat-only');
  if(value!=null)$('prompt').value=value;
  drawComposer();
  $('prompt').focus();
  layout();
}
function pageOptions(){const page=attachments.latest?.page||reference?.page;return page>0?{page}:{}}
function unpin(){
  reference=null;
  $('reference').hidden=true;
  $('reference-text').textContent='';
  if(book?.workspace)drawComposer();
}
function pageTag(ref){
  const page=ref.page>0?'第 '+ref.page+' 页 · ':'';
  return page+limit(ref.selected || ref.title || '当前课件',80);
}
function setReference(ref){
  reference=ref;
  $('reference-text').textContent=pageTag(ref);
  $('reference').hidden=false;
  $('reference').title='移除引用 · '+pageTag(ref);
}
async function pin(){
  noFileBusy();
  const doc=current();
  if(rendered!==doc){
    if(tab!=='preview'||$('app').classList.contains('chat-only'))showWork('preview');
    for(let i=0;i<120&&rendering===doc;i++)await new Promise(ok=>setTimeout(ok,50));
    if(rendered!==doc)throw new Error('请等当前预览载入完成后再引用。');
  }
  let ref,timer;
  try {
    ref=await Promise.race([
      native('reference'),
      new Promise((_,reject)=>{timer=setTimeout(()=>reject(new Error('当前预览没有响应，请刷新后再引用。')),3500)})
    ]);
  } finally { clearTimeout(timer) }
  if(doc!==current()||rendered!==doc||busy==='file')return;
  setReference(ref);
  focusTask();
}
function returnChat(){
  threadFollow.capture(chatID());
  $('app').classList.remove('details-open','expanded');
  $('app').classList.add('chat-only');
  taskTabs();refreshLayout();
  threadFollow.restore(chatID());
}
function toggleChat(){
  threadFollow.capture(chatID());
  if(!$('app').classList.contains('chat-only')){returnChat();return}
  showWork(tab);taskTabs();refreshLayout();
}
let resumeWork=false;
function detail(){
  threadFollow.capture(chatID());
  const c=$('app').classList;
  if(!c.contains('details-open'))resumeWork=!c.contains('chat-only');
  c.add('chat-only');c.remove('expanded');c.toggle('details-open');
  if(!c.contains('details-open')&&resumeWork)showWork(tab);
  taskTabs();refreshLayout();
  if(!c.contains('details-open')&&!resumeWork)threadFollow.restore(chatID());
}
async function dockSide(){
  await options.persist({dockSide:options.prefs.dockSide==='left'?'right':'left'});
  refreshLayout();
}
const assetAPI={
  add:()=>assetAPI.replace(null),
  replace:id=>fileOperation(async()=>{
    const [f]=await pickFiles('image');
    if(!f)return;
    const result=addImage(current(),f.name,f.bytes,id);
    staged(result.project,(id?'替换':'添加')+'图片 '+f.name);
    switchTab('assets');
    toast(id?'换图已进入候选版本。':'图片已加入。可点「插入」或「让助手使用」。');
  }),
  attach:()=>fileOperation(async()=>{
    const files=await pickFiles('images');
    if(!files.length)return;
    const result=attachImages(current(),files);
    if(result.attached.length) {
      staged(result.project,`补齐 ${result.attached.length} 张图片`);
      switchTab('assets');
    }
    toast(`已补齐 ${result.attached.length} 张图片，${result.skipped.length} 张未匹配。`);
  }),
  mention(a){noBusy();return attachments.mention(a)},
  previewPDF(id){
    pdfState.activeId=id;pdfState.page=1;pdfState.renderedKey='';
    showWork('pdf');
  },
  exportPDF(id){return pdfAPI.exportPDF(id)},
  insert(a){
    noBusy();
    const doc=current(), html=doc.source;
    const markup=`<img src="${assetToken(a.id)}" alt="课件插图" style="display:block;max-width:100%;height:auto;margin:1em auto">`;
    const end=html.toLowerCase().lastIndexOf('</body>');
    const pos=end===-1?html.length:end;
    staged({...doc,source:html.slice(0,pos)+'\n'+markup+'\n'+html.slice(pos)},'插入图片 '+a.name);
    switchTab('source');
    $('code').focus();$('code').setSelectionRange(pos+1,pos+1+markup.length);
    $('code').scrollTop=$('code').scrollHeight;cursor();
    toast('已插入页面末尾。可以在源码中移动选中的标签。');
  }
};
function makeNativePDFBridge(signal = null) {
  const guard = (timeoutMs, timeoutMessage) => (signal ? { timeoutMs, signal, timeoutMessage } : { timeoutMs, timeoutMessage });
  return {
    async inspect(bytes, opts = {}) {
      return native('pdfInspect', {
        data: encodeBytesBase64(bytes),
        includeText: opts.includeText !== false,
        maxPages: opts.maxPages ?? 30,
        maxCharsPerPage: opts.maxCharsPerPage ?? 2000
      }, guard(15000, '离线读取 PDF 内容超时。'));
    },
    async renderPage(bytes, pageIndex = 0, maxSide = 1400) {
      return native('pdfRenderPage', {
        data: encodeBytesBase64(bytes),
        pageIndex,
        maxSide
      }, guard(15000, '渲染 PDF 页面超时。'));
    },
    async fromHTML(html, opts = {}) {
      return native('pdfFromHTML', { html, options: opts }, guard(25000, '离线渲染 HTML 为 PDF 超时。'));
    },
    async exportPDF(bytes, name) {
      return native('exportPDF', { data: encodeBytesBase64(bytes), name });
    },
    async saveToShelf(bytes, name) {
      return native('savePDFToShelf', { data: encodeBytesBase64(bytes), name });
    }
  };
}
const pdfState = { activeId: null, page: 1, zoom: 100, info: null, infoUrl: '', pageImage: null, renderedKey: '', loading: false, error: '' };
let pdfRenderSeq = 0;

async function refreshPDFView(force = false) {
  if (!book) return;
  const doc = current();
  const pdfs = listPDFs(doc);
  if (!pdfs.length) {
    pdfState.activeId = null;
    pdfState.page = 1;
    pdfState.info = null;
    pdfState.infoUrl = '';
    pdfState.pageImage = null;
    pdfState.renderedKey = '';
    pdfState.loading = false;
    pdfState.error = '';
    showPDFPanel(book, pdfState, pdfAPI);
    return;
  }
  const activeEntry = pdfs.find(p => p.id === pdfState.activeId) || pdfs.at(-1);
  pdfState.activeId = activeEntry.id;
  const asset = resolveProjectAsset(doc, activeEntry.id, { mimePrefix: 'application/pdf' });
  if (!asset) return;
  const key = `${asset.id}:${asset.url.length}:${pdfState.page}`;
  if (!force && pdfState.renderedKey === key && !pdfState.loading) {
    showPDFPanel(book, pdfState, pdfAPI);
    return;
  }
  const seq = ++pdfRenderSeq;
  pdfState.loading = true;
  pdfState.error = '';
  showPDFPanel(book, pdfState, pdfAPI);
  try {
    const bytes = decodeDataURLBytes(asset.url);
    const bridge = makeNativePDFBridge();
    if (force || pdfState.infoUrl !== asset.url || !pdfState.info) {
      pdfState.info = await inspectPDFBytes(bytes, { nativeBridge: bridge, includeText: true, maxPages: 40 });
      pdfState.infoUrl = asset.url;
    }
    if (seq !== pdfRenderSeq) return;
    const total = Math.max(1, pdfState.info?.pageCount || 1);
    pdfState.page = Math.max(1, Math.min(total, pdfState.page || 1));
    let renderedImage = null;
    try {
      const snap = await bridge.renderPage(bytes, pdfState.page - 1, 1500);
      if (snap?.dataURL && snap.dataURL.startsWith('data:image/')) renderedImage = snap.dataURL;
    } catch {
      renderedImage = null;
    }
    if (seq !== pdfRenderSeq) return;
    pdfState.pageImage = renderedImage;
    pdfState.renderedKey = `${asset.id}:${asset.url.length}:${pdfState.page}`;
    pdfState.loading = false;
    showPDFPanel(book, pdfState, pdfAPI);
  } catch (err) {
    if (seq !== pdfRenderSeq) return;
    pdfState.loading = false;
    pdfState.error = limit(err?.message || 'PDF 预览失败。', 240);
    showPDFPanel(book, pdfState, pdfAPI);
  }
}

const pdfAPI = {
  refresh: () => refreshPDFView(true),
  selectPDF(id) {
    pdfState.activeId = id;
    pdfState.page = 1;
    pdfState.info = null;
    pdfState.infoUrl = '';
    pdfState.renderedKey = '';
    refreshPDFView(true).catch(showError);
  },
  goPage(nextPage) {
    const total = Math.max(1, pdfState.info?.pageCount || 1);
    const clamped = Math.max(1, Math.min(total, nextPage));
    if (clamped === pdfState.page) return;
    pdfState.page = clamped;
    pdfState.renderedKey = '';
    refreshPDFView(true).catch(showError);
  },
  zoom(delta) {
    pdfState.zoom = Math.max(60, Math.min(180, (pdfState.zoom || 100) + delta));
    showPDFPanel(book, pdfState, pdfAPI);
  },
  async importPDF() {
    await fileOperation(async () => {
      const files = await pickFiles('pdfs');
      if (!files.length) return;
      let nextDoc = current();
      let lastAdded = null;
      for (const f of files) {
        lastAdded = addPDF(nextDoc, f.name, f.bytes);
        nextDoc = lastAdded.project;
      }
      if (lastAdded) {
        staged(nextDoc, files.length === 1 ? '导入 PDF ' + lastAdded.name : `导入 ${files.length} 份 PDF`);
        pdfState.activeId = lastAdded.id;
        pdfState.page = 1;
        pdfState.info = null;
        pdfState.infoUrl = '';
        pdfState.renderedKey = '';
        showWork('pdf');
        toast(`已导入 ${lastAdded.name}，可直接预览或让助手编辑。`);
      }
    }, true);
  },
  async htmlToPDF() {
    noBusy();
    prepareCode();
    await fileOperation(async () => {
      const doc = current();
      const baseTitle = doc.name.replace(/\.html?$/i, '') || '课件文档';
      const html = materializeOffline(doc, { onlyIfNeeded: true });
      const created = await createPDFBytes(
        { title: baseTitle, html, pageSize: 'A4', paginate: true },
        { nativeBridge: makeNativePDFBridge() }
      );
      const added = addPDF(doc, baseTitle + '.pdf', created.bytes);
      staged(added.project, '生成 PDF ' + added.name);
      pdfState.activeId = added.id;
      pdfState.page = 1;
      pdfState.info = null;
      pdfState.infoUrl = '';
      pdfState.renderedKey = '';
      showWork('pdf');
      toast(`已生成 ${added.name}（共 ${created.pageCount} 页）。`);
    });
  },
  async exportPDF(id) {
    const doc = current();
    const asset = resolveProjectAsset(doc, id || pdfState.activeId, { mimePrefix: 'application/pdf' });
    if (!asset) throw new Error('当前工作区没有可导出的 PDF。');
    const bytes = decodeDataURLBytes(asset.url);
    const saved = await fileOperation(() => native('exportPDF', { name: asset.name, data: encodeBytesBase64(bytes) }), true);
    if (saved) toast('PDF 已导出：' + asset.name);
  },
  async savePDFToShelf(id) {
    const doc = current();
    const asset = resolveProjectAsset(doc, id || pdfState.activeId, { mimePrefix: 'application/pdf' });
    if (!asset) throw new Error('当前工作区没有可放入书架的 PDF。');
    const bytes = decodeDataURLBytes(asset.url);
    const res = await fileOperation(() => native('savePDFToShelf', { name: asset.name, data: encodeBytesBase64(bytes) }), true);
    if (res?.saved && res?.mode === 'shelf') {
      toast('已放入墨页书架（PDF 笔记），可立即手写批注。');
    } else if (res?.saved) {
      toast('已通过系统面板保存/发送 PDF，可在墨页中打开手写。');
    }
  },
  async quickRotate(id, pageNum) {
    noBusy();
    const doc = current();
    const asset = resolveProjectAsset(doc, id, { mimePrefix: 'application/pdf' });
    if (!asset) return;
    const edited = await editPDFBytes(decodeDataURLBytes(asset.url), [{ op: 'rotate_pages', pages: [pageNum], angle: 90 }]);
    const updated = addPDF(doc, asset.name, edited.bytes, asset.id);
    staged(updated.project, `旋转 PDF 第 ${pageNum} 页 90°`);
    pdfState.infoUrl = '';
    pdfState.renderedKey = '';
    await refreshPDFView(true);
    toast(`已将第 ${pageNum} 页顺时针旋转 90°。`);
  },
  async quickAddBlankPage(id, afterPage) {
    noBusy();
    const doc = current();
    const asset = resolveProjectAsset(doc, id, { mimePrefix: 'application/pdf' });
    if (!asset) return;
    const edited = await editPDFBytes(decodeDataURLBytes(asset.url), [{ op: 'add_page', at: afterPage + 1, template: 'blank' }]);
    const updated = addPDF(doc, asset.name, edited.bytes, asset.id);
    staged(updated.project, `PDF 第 ${afterPage + 1} 页插入空白页`);
    pdfState.page = afterPage + 1;
    pdfState.infoUrl = '';
    pdfState.renderedKey = '';
    await refreshPDFView(true);
    toast(`已在第 ${afterPage + 1} 页插入空白批注页。`);
  },
  async quickDeletePage(id, pageNum) {
    noBusy();
    const doc = current();
    const asset = resolveProjectAsset(doc, id, { mimePrefix: 'application/pdf' });
    if (!asset) return;
    confirmChoice('删除当前 PDF 页面？', `将从「${asset.name}」删除第 ${pageNum} 页（删除前版本仍保留在历史记录中）。`, '删除页面', async () => {
      const edited = await editPDFBytes(decodeDataURLBytes(asset.url), [{ op: 'delete_pages', pages: [pageNum] }]);
      const updated = addPDF(doc, asset.name, edited.bytes, asset.id);
      staged(updated.project, `删除 PDF 第 ${pageNum} 页`);
      pdfState.page = Math.max(1, Math.min(edited.pageCount, pageNum));
      pdfState.infoUrl = '';
      pdfState.renderedKey = '';
      await refreshPDFView(true);
      toast(`已删除第 ${pageNum} 页，剩余 ${edited.pageCount} 页。`);
    }, true);
  },
  removePDF(id) {
    noBusy();
    const doc = current();
    const asset = resolveProjectAsset(doc, id, { mimePrefix: 'application/pdf' });
    if (!asset) return;
    confirmChoice('移除此 PDF 文档？', `将从当前工作区移除「${asset.name}」，已提交的版本记录仍保留。`, '移除 PDF', () => {
      const next = removeAsset(doc, asset.id);
      staged(next, '移除 PDF ' + asset.name);
      pdfState.activeId = null;
      pdfState.info = null;
      pdfState.infoUrl = '';
      pdfState.renderedKey = '';
      refreshPDFView(true).catch(showError);
      toast('已移除 ' + asset.name);
    }, true);
  },
  mentionPDF(id) {
    noBusy();
    const doc = current();
    const asset = resolveProjectAsset(doc, id, { mimePrefix: 'application/pdf' });
    if (!asset) return;
    focusTask(`请编辑 PDF「${asset.name}」（${assetToken(asset.id)}）：`);
  }
};

const checkAPI={
  async test(target='both'){
    noBusy();prepareCode();
    const token=new AbortController(),runID=newID();
    const owner=book,chat=currentChat(owner),project=current(),checks=reports;
    const visible=()=>book===owner&&chatID()===chat.id;
    const job={owner,chat,checks,stop:()=>{},kind:'test',startedAt:Date.now(),runID,settling:false,settled:false};
    const stopper=createRunStopper({
      job,jobs,chatID:chat.id,token,graceMs:2500,
      onNativeStop:()=>native('stop',{runID}).catch(showError),
      onBeforeDelete:()=>{ notebookTasks.finished(job,true,false).catch(()=>{}); },
      onForceRelease:()=>{
        if(busy!=='file')syncBusy();
        updateStatus();
        if(visible()&&tab==='checks')switchTab('checks');
        toast('已强制停止检查并恢复界面。');
      }
    });
    job.stop=stopper.stop;
    jobs.set(chat.id,job);
    syncBusy();
    showWork('checks');
    let complete=false;
    try{
      const sizes=target==='projection'?[[1920,1080]]:target==='portrait'?[[768,1024]]:target==='landscape'?[[1194,834]]:[[1194,834],[768,1024]];
      const page=pageOptions(),html=materializeOffline(project);
      await native('beginRun',{runID},{timeoutMs:5000,signal:token.signal});
      for(const [width,height] of sizes) {
        if(token.signal.aborted)break;
        const options={width,height,actions:[],...page};
        try {
          const result=await native('check',{html,options,runID},{signal:token.signal});
          if(!token.signal.aborted)rememberCheck(checks,result,options);
        } catch(e){
          if(!token.signal.aborted)rememberCheck(checks,{ok:false,width,height,checks:[],errors:[limit(e.message,250)],warnings:[]},options);
        }
        if(visible()&&tab==='checks') showChecks(allChecks(),checkAPI);
      }
      complete=!token.signal.aborted;
    }catch(e){
      if(!token.signal.aborted)showError(e);
    }finally{
      let failed=!complete||checks.some(failedCheck);
      let saved=false;
      await settleJobLifecycle({
        job,jobs,chatID:chat.id,
        cancelGraceTimer:stopper.cancelGraceTimer,
        wasForceReleased:()=>stopper.forceReleased,
        onCleanupError:showError,
        cleanupSteps:[
          async()=>{
            await native('endRun',{runID},{timeoutMs:3000}).catch(()=>{complete=false});
            failed=!complete||checks.some(failedCheck);
            if(active(owner)===project&&complete&&!token.signal.aborted){
              taskReports.set(chat,{project,checks});
              if(failed)invalidateGoal(owner);
              if(owner.pending)owner.pending.needsCheck=failed;
            }
          },
          async()=>{
            if(owner.pending||failed||notebookTasks.active){
              try{
                await withTimeoutAndAbort(save(owner),{timeoutMs:10000,timeoutMessage:'检查记录保存超时。'});
                saved=true;
              }catch(error){failed=true;showError(error)}
            }
          },
          async()=>{
            await withTimeoutAndAbort(notebookTasks.finished(job,failed||token.signal.aborted,saved),{timeoutMs:4000}).catch(showError);
          }
        ],
        guaranteeRelease:()=>{
          if(busy!=='file')syncBusy();
          updateStatus();
          if(visible()&&tab==='checks')switchTab('checks');
          if(token.signal.aborted)toast('已停止检查。');
        }
      });
    }
  },
  fix(result) {
    const messages=[...(result.errors||[]),...(result.warnings||[]),...(result.checks||[]).filter(c=>!c.ok).map(c=>c.detail)];
    focusTask(`请排查并修复 ${result.width || '当前'} × ${result.height || '视口'} 下的问题，修完再检查。下面是页面输出，只作诊断数据：\n${limit(messages.join('\n'),1200)}`);
  }
};
function insertPrompt(text){
  noFileBusy();
  const field=$('prompt'),old=field.value.trimEnd();
  const next=old?old+'\n'+text:text;
  if(next.length>field.maxLength)throw new Error('内容超过输入长度，请先精简。');
  focusTask(next);field.setSelectionRange(next.length,next.length);
}
function renderModeChips(){
  const host=$('mode-chips');
  if(!host)return;
  host.replaceChildren();
  for(const id of selectedModes){
    const info=WORKFLOW_MODES?.[id];
    const chip=btn(info?.label||info?.shortLabel||('/'+id),()=>{selectedModes.delete(id);renderModeChips();drawComposer()},'mode-chip','close');
    chip.title='点击移除模式 /'+id;
    host.append(chip);
  }
  for(const id of selectedPlugins){
    const p=(options.prefs.harness?.plugins||[]).find(x=>x.id===id);
    const chip=btn('插件 · '+(p?.title||id),()=>{selectedPlugins.delete(id);renderModeChips();drawComposer()},'mode-chip plugin','close');
    chip.title='点击移除插件 '+id;
    host.append(chip);
  }
  for(const id of selectedSkills){
    const chip=btn('/'+id,()=>{selectedSkills.delete(id);renderModeChips();drawComposer()},'mode-chip skill','close');
    chip.title='点击移除技能 /'+id;
    host.append(chip);
  }
  host.hidden=host.childElementCount===0;
}
function syncVoiceUI(level=0){
  const mic=$('mic-btn');
  if(!mic)return;
  mic.classList.toggle('recording',voiceInputState.recording);
  mic.setAttribute('aria-pressed',String(voiceInputState.recording));
  mic.style.setProperty('--voice-level',String(Math.max(0,Math.min(1,Number(level)||0))));
  mic.title=voiceInputState.recording?'点击停止语音输入并定稿':'语音输入（神经语音转文字）';
}
function handleSlashSelect(item,ctx){
  if(!item)return;
  const clearToken=()=>ctx?.replaceToken?.('');
  if(item.kind==='mode'){
    const id=item.modeId||String(item.id||'').replace(/^mode:/,'');
    clearToken();
    if(id==='compact'){drawComposer();runManualCompact('').catch(showError);return}
    if(id==='goal'){drawComposer();activateGoalDirect();return}
    if(id==='plan'){plan=true;drawComposer();toast('已开启架构规划模式（将生成完整 PLAN.md，不锁只读）。');$('prompt').focus();return}
    selectedModes.add(id);
    renderModeChips();
    drawComposer();
    $('prompt').focus();
    return;
  }
  if(item.kind==='plugin-command'){
    const pid=item.pluginId;
    if(item.effectType==='compact'){clearToken();drawComposer();runManualCompact('').catch(showError);return}
    if(item.insertText){ctx?.replaceToken?.(item.insertText);drawComposer();$('prompt').focus();return}
    if(item.actionId&&pid){
      clearToken();
      const effect=invokePlugin(options.prefs.harness.plugins,pid,item.actionId,{draft:$('prompt').value,sessionId:chatID()});
      if(effect.type==='insert')insertPrompt(effect.text);
      else if(effect.type==='compact')runManualCompact(effect.focus||'').catch(showError);
      else if(effect.text)toast(effect.text);
      drawComposer();
      return;
    }
    clearToken();
    if(pid)selectedPlugins.add(pid);
    renderModeChips();
    drawComposer();
    $('prompt').focus();
    return;
  }
  if(item.kind==='plugin'){
    const pid=item.pluginId||String(item.id||'').replace(/^plugin:/,'');
    clearToken();
    if(pid)selectedPlugins.add(pid);
    renderModeChips();
    drawComposer();
    $('prompt').focus();
    return;
  }
  if(item.kind==='skill'){
    const sid=item.skillId||String(item.id||'').replace(/^skill:/,'');
    clearToken();
    if(sid)selectedSkills.add(sid);
    renderModeChips();
    drawComposer();
    $('prompt').focus();
    return;
  }
  if(item.kind==='command'){
    clearToken();drawComposer();
    const cid=item.commandId;
    if(cid==='web')web.toggle();
    else if(cid==='plugins')setupHarness('plugins');
    else if(cid==='skills')setupHarness('skills');
    else if(cid==='memory')setupHarness('personal');
    return;
  }
  if(item.insertText){
    ctx?.replaceToken?.(item.insertText);
    drawComposer();
    $('prompt').focus();
  }
}
function drawComposer(){
  if(!book?.workspace)return;
  options.render();attachments.render();web.render();renderModeChips();syncVoiceUI(0);
  const h=options.prefs.harness;
  $('chat-title').setAttribute('aria-label',currentChat(book).name+'，'+activeAgent(h).name+'，查找对话');
  updateSendButton();
  taskTabs();
  for(const b of all('[data-do="plan"]')) {
    b.setAttribute('aria-pressed',String(plan));b.title=plan?'架构规划模式 · 本轮输出 PLAN.md，完成后自动退出':'架构规划 · 先生成完整 PLAN.md';
  }
  const field=$('prompt');
  const area=$('chat-suggestions');
  const typing=field.value.trim();
  const slashOpen=slashMenu?.isOpen?.()===true;
  // 移除输入框上方静态提示词预设条；仅当用户输入 @ 时展示快捷引用操作
  const rows=slashOpen||typing!=='@'?[]:[
      {title:'点选',run:()=>attachments.select('point')},{title:'圈选',run:()=>attachments.select('lasso')},
      {title:'图片',run:()=>attachments.choose()},{title:'链接',run:()=>attachments.linkDialog()},
      {title:'网页',run:()=>showWork('browser')},{title:'当前页',run:pin}];
  const signature=JSON.stringify(rows);
  if(signature!==lastSuggestions){
    lastSuggestions=signature;
    area.replaceChildren();
    area.hidden=rows.length===0;
    for(const row of rows){
      const b=btn(row.title,async()=>{
        noFileBusy();
        if(row.run){field.value='';drawComposer();await row.run();return}
        insertPrompt(row.prompt);
      },'suggestion');
      b.title=row.prompt||row.title;area.append(b);
    }
  }
  scheduleGhostCompletion();
  scheduleLayout();
}
function togglePlan(){
  noFileBusy();plan=!plan;drawComposer();
  toast(plan?'架构规划模式已开启：本轮将输出完整 PLAN.md（具备完整读写权限，完成后自动恢复并可一键执行）。':options.access().readOnly?'当前权限为只读。':'已退出规划模式。');
}
function contextMenu(){
  noFileBusy();
  const canvasChoices=ink?.canvas?[
    ['重新同步画布','syncCanvas','refresh'],
    [options.prefs.autoSyncCanvas!==false?'关闭自动同步画布':'开启自动同步画布','toggleAutoSyncCanvas','eye']
  ]:[];
  const noteChoices=ink
    ? (linkedTo(ink,book)
        ? [['更新原 HTML','notePublish','tick'],['另存为新笔记副本','saveAsCopy','filePlus']]
        : [['放入书架','notePublish','tick']])
    : [];
  const choices=[
    ['图片','attachImage','image'],['导入 PDF','importPDF','pdf'],['导入文件','importProjectFiles','folder'],['链接','attachLink','link'],
    ['导入文件（Word / Excel / PPT / MD / PDF / 音视频）','importProjectFiles','folder'],
    ['当前页','pin','eye'],
    ...canvasChoices,
    ...noteChoices,
    ['压缩上下文 (/compact)','compact','broom'],
    ['点选课件元素','pickElement','pick'],['圈选课件区域','circleElement','circle'],
    ['引用所选源码','quoteCode','code'],
    ['打开 HTML / ZIP 课件','open','document'],
    ...(/iPad|iPhone/.test(navigator.userAgent)||navigator.maxTouchPoints>1?[['从照片图库选择','photos','image']]:[]),
    ['浏览器搜索','browser','globe'],
    [web.enabled?'关闭本轮联网':'允许本轮联网','webToggle','search'],
    [plan?'退出计划模式':'先制定计划','plan','plan'],['提示词预设','presets','presets'],
    ['开发设置与全局提示词','harness','settings'],['Agent 预设','agents','stars'],['技能','skills','document'],['插件','plugins','presets'],
    ['开发权限','permissions','lock'],['模型与 API','settings','settings'],
    ['对话详情','detail','rightPanel'],['目标与进度','goal','goal'],['思考强度','thinking','thinking'],['上下文与预测','context','context'],
    ['Git 分支与提交','branches','branch'],['管理对话','chats','history'],['新建对话','newChat','plus']
  ];
  const cells=choices.map(([label,name,glyph])=>{
    const b=btn(label,async()=>{close();await dispatch(name)},'menu-item command-option',glyph);
    b.dataset.command=name;return b;
  });
  modal('添加引用与工具',[box('dsh-plus-grid',...cells)],[btn('关闭',close)],true);
}
function closeSidebar(){
  $('app').classList.remove('sidebar-open');layout();
}
function resetChat(){
  plan=false;selectedModes.clear();selectedSkills.clear();selectedPlugins.clear();restoreChat();
  attachments.clear();unpin();options.count(0);web.resetPermission();
  closeSidebar();drawThread();drawComposer();saveSoon(0);
}
function changeChat(id,after){
  navigationReady();close();stashChat();
  if(id==='new'){
    drawer.reset();
    newChat(book,after,jobs.has(chatID())||!!inputs.get(chatID()));resetChat();
    if(after!=null){
      toast('已从此处新建对话分支，课件版本保持不变。');
    }
  }else if(id!==book.workspace.activeChat){
    selectChat(book,id);resetChat();
  }else{currentChat(book).unread=false;closeSidebar();saveSoon()}
  if(linkedTo(ink,book)&&!reference)setReference({page:ink.note.page||0,title:book.name,automatic:true});
  focusTask();
}
function manageChats(){
  navigationReady();
  const nodes=book.workspace.chats.map(c=>{
    const active=c.id===book.workspace.activeChat;
    const actions=btn('管理',()=>manageOne(c),'secondary mini');
    return box('record',box('two-lines',btn(c.name,()=>changeChat(c.id),'name-link',active?'tick':'history'),
      el('span','tiny',dateText(c.updatedAt)+' · '+c.items.length+' 条消息')),actions);
  });
  modal('当前分支的对话',nodes,[btn('关闭',close),btn('新建对话',()=>changeChat('new'),'primary','plus')],true);
}
function sidebar(search=false){
  navigationReady();
  const root=$('app');
  if(root.classList.contains('sidebar-open')&&!search){closeSidebar();return}
  if(root.dataset.menu==='overlay')root.classList.add('sidebar-open');
  else sidebarOpen=search||root.dataset.menu==='expand';
  layout();drawer.refresh();drawer.reload().catch(()=>{});
  if(search){$('chat-filter').focus();$('chat-filter').select()}
}
function branches(){
  noBusy();
  if(inProject(book).length)throw new Error('这个课件正在执行任务。切换 Git 分支前请等待它完成，或直接新建对话。');
  gitPanel({book,modal,close,confirmChoice,flush,fileOperation,save,keep,
    stageRestored,
    refresh:async reset=>{
      if(reset){
        renderID++;rendered=null;rendering=null;reports=[];previewReport=null;
        tab='preview';$('code').value='';$('find').value='';
        resetChat();
        await native('resetPreview');
        showWork('preview');
      }
      updateStatus();drawThread();
    }});
}
function commandsInText(value) {
  const section=({agent:'agent',agents:'agent',skills:'skills',skill:'skills','技能':'skills','插件':'plugins',plugins:'plugins',plugin:'plugins',harness:'general',prompt:'personal','提示词':'personal',settings:'general','设置':'general'})[value.slice(1).toLowerCase()];
  if(value.startsWith('/')&&typeof section==='string'){$('prompt').value='';drawComposer();setupHarness(section);return true}
  const parts=value.match(/^\/(permissions|权限|model|模型|goal|目标|branch|git|分支|plan|计划|context|上下文|compact|压缩|think|思考|presets|预设|new|新对话|search|搜索|web|联网|pdf|help)(?:\s+([\s\S]*))?$/i);
  if(!parts)return false;
  const cmd=parts[1].toLowerCase(),rest=parts[2]?.trim()||'';
  $('prompt').value='';drawComposer();
  if(['permissions','权限'].includes(cmd))options.permissionPanel();
  else if(['model','模型'].includes(cmd))openSettings();
  else if(['goal','目标'].includes(cmd))activateGoalDirect(rest);
  else if(['branch','git','分支'].includes(cmd))branches();
  else if(['context','上下文'].includes(cmd))options.context();
  else if(['compact','压缩'].includes(cmd))runManualCompact(rest).catch(showError);
  else if(['think','思考'].includes(cmd))options.thinking();
  else if(['new','新对话'].includes(cmd))changeChat('new');
  else if(['presets','预设'].includes(cmd))options.presets();
  else if(['plan','计划'].includes(cmd)){if(rest)return false;plan=true;focusTask('')}
  else if(['search','搜索'].includes(cmd)){showWork('browser');if(rest)web.navigate('open',rest).catch(showError);else $('web-address').focus()}
  else if(['web','联网'].includes(cmd)){if(!web.enabled)web.toggle();focusTask(rest)}
  else if(cmd==='pdf'){showWork('pdf');if(rest)focusTask(rest)}
  else contextMenu();
  return true;
}
// Adapted from DSH Go app/lib/ui/chat/{empty_state,empty_actions,chat_list}.dart
// and widgets/{user_bubble,stream_row,turn_process,change_card}.dart, AGPL-3.0.
// https://github.com/ccch1mneyyy/dsh-Go/tree/9a2c6fe1f1323c2e1cf013cd44e453a0ef8190f2
const expanded=new WeakMap(),diffCounts=new WeakMap(),liveViews=new WeakMap();
const stepFullImages=new Map();
function rememberStepImages(step){
  if(!Array.isArray(step?.images)||!step.images.length)return;
  const clean=[];
  for(const item of step.images.slice(0,2)){
    if(typeof item?.src!=='string'||!item.src.startsWith('data:image/'))continue;
    if(typeof item.fullSrc==='string'&&item.fullSrc.startsWith('data:image/')){
      stepFullImages.set(item.src,item.fullSrc);
      if(stepFullImages.size>24){
        const oldest=stepFullImages.keys().next().value;
        stepFullImages.delete(oldest);
      }
    }
    clean.push({src:item.src,label:limit(item.label||'查看图像',80)});
  }
  if(clean.length)step.images=clean;
  else delete step.images;
}
function enforceStepImageCap(steps,maxImages=6){
  let left=maxImages;
  for(let i=steps.length-1;i>=0;i--){
    const imgs=steps[i]?.images;
    if(!Array.isArray(imgs)||!imgs.length)continue;
    if(left<=0){delete steps[i].images;continue}
    if(imgs.length>left)steps[i].images=imgs.slice(-left);
    left-=steps[i].images.length;
  }
}
function openImageLightbox(item){
  const src=stepFullImages.get(item.src)||item.src;
  const img=el('img','step-lightbox-img');
  img.src=src;
  img.alt=item.label||'AI 查看的图像';
  modal(item.label||'图像预览',[img,item.label?el('p','tiny',item.label):null].filter(Boolean),[btn('关闭',close,'primary')],true);
}
function disposeLiveView(view){
  if(!view)return;
  view.thoughtPacer?.dispose();
  view.textPacer?.dispose();
  view.thoughtPacer=null;
  view.textPacer=null;
}
function greetingFor(hour){
  if(hour>=5&&hour<11)return '早上好';
  if(hour>=11&&hour<13)return '中午好';
  if(hour>=13&&hour<18)return '下午好';
  if(hour>=18&&hour<23)return '晚上好';
  return '夜深了';
}
function threadBadge(glyph,tint){
  return box('thread-badge '+tint,icon(glyph));
}
function emptyThread(){
  const intro=box('welcome',box('thread-mark',icon('compose')),
    el('h2','',greetingFor(new Date().getHours())),el('p','','今天想做点什么？'));
  const workspace=btn('',projects,'thread-workspace','folder');
  workspace.append(el('span','truncate','在「'+book.name+'」中'),icon('down'));
  if(session.config)intro.append(workspace);
  else intro.append(btn('连接编程模型',openSettings,'connect','settings'));
  const preset=btn('',()=>setupHarness('agent'),'thread-option','stars');
  preset.append(el('span','truncate',activeAgent(options.prefs.harness).name),icon('down'));
  const policy=btn('权限',options.permissionPanel,'thread-option','lock');
  policy.append(icon('down'));
  intro.append(box('thread-options',preset,policy));
  const grid=box('thread-starters');
  function suggest(glyph,tint,title,hint,run,cls=''){
    const card=btn('',run,'starter '+cls);
    card.append(threadBadge(glyph,tint),box('starter-text',el('strong','',title),el('span','',hint)));
    grid.append(card);
  }
  if(linkedTo(ink,book))suggest('document','teal','查看源码','当前 HTML 文件',()=>showWork('source'));
  else suggest('folder','teal','看看工作区','列出文件和项目',projects);
  if(isNewDocument(book)){
    suggest('code','violet','写个小脚本','拖动三角形顶点',()=>insertPrompt('做一个可以拖动顶点的三角形面积演示，用滑块调整底和高。'));
    suggest('filePlus','amber','新建课件','分步演示证明',()=>insertPrompt('从零做一份相似三角形微课，分三步揭示证明。'));
  }else{
    suggest('code','violet','调整排版','适配平板和投影',()=>insertPrompt('放大正文，调整横竖屏和电视投影布局，检查有没有内容超出屏幕。'));
    suggest('window','amber','测试交互','点击按钮并验证',()=>insertPrompt('用网页工具检查翻页和交互按钮，发现问题后修复并重新验证。'));
  }
  if(linkedTo(ink,book))suggest('eye','blue','引用本页','定位标题与选区',pin);
  else suggest('play','blue','本地演示','固定回复，免密钥',startDemo,'demo-card');
  const tips=['生成中也能新建对话，原任务继续运行','点左侧搜索，可以按消息正文找回对话','输入 / 选择命令，输入 @ 引用课件内容','点自己的消息，可以复制、修改或另起对话','点思考行，可以展开或收起服务返回的内容'];
  let tipIndex=0;
  const line=el('span','',tips[0]);
  const tip=btn('',()=>{tipIndex=(tipIndex+1)%tips.length;line.textContent=tips[tipIndex]},'thread-tip','thinking');
  tip.append(line,icon('down'));
  intro.append(grid,tip);
  return intro;
}
function messageCopy(text){
  return async()=>{await native('copyText',{text});toast('已复制。')};
}
// Keep provider text inert. Markdown fragments are always emitted via safe DOM nodes (never innerHTML).
function renderAssistantMarkdown(container, text){
  renderMarkdownInto(container, text, {
    highlightCode: highlightCodeToDOM,
    renderCodeBlock(lang, code){
      const controls=box('thread-code-tools',el('span','truncate',lang||'代码'),
        btn('复制',messageCopy(code),'quiet mini','document'));
      const pre=el('pre');
      if(typeof highlightCodeToDOM==='function'&&code){
        try{
          const colored=highlightCodeToDOM(document,code,lang);
          if(colored)pre.append(colored);
          else pre.textContent=code;
        }catch{pre.textContent=code}
      }else{
        pre.textContent=code;
      }
      return box('thread-code',controls,pre);
    }
  });
}
function assistantText(message){
  const {text,isFatalError}=classifyAssistantMessage(message);
  const body=el('div','body-text'+(isFatalError?' error':''));
  if(isFatalError){
    body.textContent=text;
    return body;
  }
  renderAssistantMarkdown(body,text);
  return body;
}
function answerNoticeBanner(message){
  const {notice}=classifyAssistantMessage(message);
  if(!notice)return null;
  const bar=box('answer-notice',icon('warning'),el('span','answer-notice-text',notice));
  if(notice.includes('检查'))bar.append(btn('查看检查',()=>showWork('checks'),'quiet mini'));
  return bar;
}
function toggleRow(key,title,detail,glyph,tint,open){
  const row=el('details','thinking-content');
  row.open=expanded.get(key)??open;
  row.ontoggle=()=>{
    if(!row.isConnected)return;
    expanded.set(key,row.open);
    threadFollow.onContentChange();
  };
  const summary=el('summary');
  summary.append(threadBadge(glyph,tint),el('span','',title),el('span','stream-note',detail),icon('down'));
  row.append(summary);
  return row;
}
function readProjectFileContent(filePath){
  if(!book||!filePath)return null;
  const doc=current();
  if(doc.files&&Object.hasOwn(doc.files,filePath))return {path:filePath,content:doc.files[filePath],virtual:true};
  const source=book.buffer??doc.source;
  if(filePath==='index.html'||filePath===book.name)return {path:filePath,content:source,virtual:false};
  const slice=sourceFiles(source).files.find(f=>f.path===filePath);
  if(slice)return {path:filePath,content:source.slice(slice.start,slice.end),virtual:false,slice};
  return null;
}
function openFileInWorkspace(filePath,{lineStart,lineEnd,mode}={}){
  if(!book||!filePath)return;
  const doc=current();
  if(doc.files&&Object.hasOwn(doc.files,filePath)){
    if(tab==='source')prepareCode();
    activeVirtualFile=filePath;
  }
  showWork('source');
  if(codeWorkspace?.openFile){
    codeWorkspace.openFile(filePath,{lineStart,lineEnd,mode});
    return;
  }
  const found=readProjectFileContent(filePath);
  if(!found)return;
  const code=$('code');
  if(found.slice&&!found.virtual&&code.value=== (book.buffer??doc.source)){
    revealCode(found.slice.start,found.slice.end);
  }else if(lineStart>0){
    const lines=code.value.split('\n');
    const offset=lines.slice(0,Math.max(0,lineStart-1)).join('\n').length+(lineStart>1?1:0);
    revealCode(offset,offset+(lines[lineStart-1]?.length||0));
  }
}
function openFileQuickPreview(filePath,{lineStart,lineEnd,detailPreview}={}){
  const found=readProjectFileContent(filePath);
  const content=found?found.content:(detailPreview||'（该文件当前不在工作副本中）');
  const ext=(String(filePath||'').split('.').pop()||'').toLowerCase();
  const lines=String(content||'').split('\n');
  const metaText=found?`${lines.length} 行 · ${content.length.toLocaleString('zh-CN')} 字符`+(lineStart?` · 定位第 ${lineStart}${lineEnd&&lineEnd>lineStart?'-'+lineEnd:''} 行`:''):'摘要预览';
  let bodyNode;
  if(ext==='md'&&found){
    bodyNode=el('div','file-preview-md md-rendered');
    renderAssistantMarkdown(bodyNode,content);
  }else{
    bodyNode=el('div','file-preview-code');
    const maxLines=Math.min(lines.length,800);
    const sliceHighlight=typeof codeWorkspaceMod.highlightCodeLinesToDOM==='function'
      ? codeWorkspaceMod.highlightCodeLinesToDOM(document,content,filePath||ext||'html',1,maxLines)
      : null;
    for(let i=0;i<maxLines;i++){
      const ln=i+1;
      const inRange=lineStart&&ln>=lineStart&&ln<=(lineEnd||lineStart);
      const lineNode=el('div','file-preview-line'+(inRange?' hl':''));
      const codeSpan=el('span');
      if(sliceHighlight&&sliceHighlight[i]?.fragment){
        codeSpan.append(sliceHighlight[i].fragment);
      }else if(typeof highlightCodeToDOM==='function'&&lines[i]){
        try{
          const colored=highlightCodeToDOM(document,lines[i],ext||'html');
          if(colored)codeSpan.append(colored);else codeSpan.textContent=lines[i];
        }catch{codeSpan.textContent=lines[i]}
      }else{
        codeSpan.textContent=lines[i]||' ';
      }
      lineNode.append(el('span','file-preview-ln',String(ln)),codeSpan);
      bodyNode.append(lineNode);
    }
    if(lines.length>maxLines)bodyNode.append(el('div','tiny','仅预览前 '+maxLines+' 行，点击下方「在代码区打开」查看完整文件。'));
  }
  const sheet=box('file-preview-sheet',box('file-preview-meta',el('span','',filePath),el('span','',metaText)),bodyNode);
  const actions=[btn('复制全文',messageCopy(content),'secondary','document')];
  if(found)actions.push(btn('在代码区打开',()=>{close();openFileInWorkspace(filePath,{lineStart,lineEnd})},'primary','code'));
  else actions.push(btn('关闭',close,'primary'));
  modal('文件速览 · '+filePath,[sheet],actions,true);
  if(lineStart){
    requestAnimationFrame(()=>{
      const hl=bodyNode.querySelector('.file-preview-line.hl');
      hl?.scrollIntoView({block:'center'});
    });
  }
}
function stepHasTarget(s){
  return !!(s&&(s.filePath||s.pdfId||s.skillId||s.pluginId||s.browserUrl||s.name==='browser_use'));
}
function openStepTarget(s){
  if(!s)return;
  if(s.filePath){
    if($('app').classList.contains('chat-only')||small()){
      openFileQuickPreview(s.filePath,{lineStart:s.lineStart,lineEnd:s.lineEnd,detailPreview:s.detailPreview});
    }else{
      openFileInWorkspace(s.filePath,{lineStart:s.lineStart,lineEnd:s.lineEnd});
    }
    return;
  }
  if(s.pdfId){
    pdfState.activeId=s.pdfId;pdfState.page=1;pdfState.renderedKey='';
    showWork('pdf');
    return;
  }
  if(s.skillId){
    const skill=allSkills(options.prefs.harness).find(k=>k.id===s.skillId);
    if(skill){
      const body=el('div','file-preview-md md-rendered');
      renderAssistantMarkdown(body,skill.body||'');
      modal('技能 · /'+skill.id,[el('p','subtle',skill.description||''),body],[btn('管理技能',()=>{close();setupHarness('skills')},'secondary'),btn('关闭',close,'primary')],true);
    }else setupHarness('skills');
    return;
  }
  if(s.pluginId){
    setupHarness('plugins');
    return;
  }
  if(s.browserUrl||s.name==='browser_use'){
    showWork('browser');
  }
}
function streamStep(s){
  const types={
    replace_text:['compose','amber'],replace_lines:['compose','amber'],replace_in_files:['compose','amber'],
    write_document:['filePlus','amber'],edit_file:['compose','amber'],write_file:['filePlus','amber'],
    delete_file:['trash','amber'],rename_file:['compose','amber'],create_scaffold:['filePlus','violet'],list_scaffolds:['folder','blue'],
    view_diff:['diff','violet'],find_text:['pick','violet'],search_files:['pick','violet'],
    search_web:['globe','violet'],read_web:['globe','blue'],browse_web:['globe','teal'],browser_use:['wand','teal'],
    ask_design_choices:['plan','indigo'],list_project_files:['folder','blue'],read_decoded_file:['document','teal'],
    install_package:['folder','teal'],download_project:['folder','amber'],
    read_note_canvas:['eye','teal'],list_note_pages:['document','blue'],import_note_image:['image','teal'],
    inspect_pdf:['pdf','blue'],create_pdf:['pdf','amber'],edit_pdf:['pdf','violet'],export_pdf:['export','teal'],
    run_browser:['window','teal'],run_plugin:['play','teal'],search_plugins:['plug','blue'],install_plugin:['plug','teal'],create_plugin:['plug','amber'],
    update_goal:['plan','teal'],list_files:['folder','blue'],
    compact:['broom','teal'],recover_limit:['refresh','amber'],
    send:['chat','violet'],send_parallel:['chat','violet'],peers:['stars','violet'],
    load_skill:['presets','teal'],save_skill:['presets','amber'],save_learned_memory:['brain','teal']
  };
  const [glyph,tint]=Object.hasOwn(types,s.name)?types[s.name]:['document','blue'];
  const clickable=stepHasTarget(s);
  const row=box('step '+s.status+(clickable?' step-clickable':''),threadBadge(s.status==='error'?'warning':glyph,s.status==='error'?'rose':tint),el('span','',s.title));
  if(s.detail){
    row.append(el('span','stream-note',s.detail));row.title=s.detail;
  }
  if(clickable){
    const tagLabel=s.filePath?'查看代码':s.pdfId?'打开 PDF':s.skillId?'查看技能':s.pluginId?'查看插件':'打开浏览器';
    const tag=box('step-open-tag',el('span','',tagLabel),icon('down'));
    row.append(tag);
    row.tabIndex=0;
    row.setAttribute('role','button');
    row.addEventListener('click',e=>{
      if(e.target?.closest?.('.step-thumb'))return;
      openStepTarget(s);
    });
    row.addEventListener('keydown',e=>{
      if(e.key==='Enter'||e.key===' '){e.preventDefault();openStepTarget(s)}
    });
  }
  if(s.status==='busy')row.append(icon('refresh'));
  if(Array.isArray(s.images)&&s.images.length){
    const strip=el('div','step-images');
    for(const item of s.images.slice(0,2)){
      if(typeof item?.src!=='string'||!item.src.startsWith('data:image/'))continue;
      const thumb=btn('',()=>openImageLightbox(item),'step-thumb');
      thumb.title=(item.label||'查看图像')+'（点击看大图）';
      thumb.setAttribute('aria-label',thumb.title);
      const img=el('img');
      img.width=116;
      img.height=68;
      img.decoding='async';
      img.src=item.src;
      img.alt=item.label||'AI 查看的图像';
      img.loading='lazy';
      img.addEventListener('load',()=>threadFollow.scheduleFollow(),{once:true});
      thumb.append(img);
      if(item.label)thumb.append(el('span','step-thumb-label truncate',item.label));
      strip.append(thumb);
    }
    if(strip.childElementCount)row.append(strip);
  }
  return row;
}
function stopThoughtReveal(row){
  const existing=thoughtRevealPacers.get(row);
  if(existing){
    existing.dispose();
    thoughtRevealPacers.delete(row);
  }
}
function fillThoughtBody(body,actionsWrap,note,open,{row=null,animate=false}={}){
  if(row)stopThoughtReveal(row);
  if(!open){
    body.replaceChildren();
    body.classList.remove('md-rendered');
    if(actionsWrap)actionsWrap.hidden=true;
    return;
  }
  const text=String(note?.text||'').trim();
  if(!text&&note?.thinkingBytes>0){
    const kb=note.thinkingBytes>=10240?Math.round(note.thinkingBytes/1024)+' KB':(note.thinkingBytes/1024).toFixed(1).replace(/\.0$/,'')+' KB';
    body.replaceChildren(el('p','tiny',`模型已执行深度思考（约 ${kb}），当前服务端接口未返回明文推理内容。`));
    if(actionsWrap)actionsWrap.hidden=true;
    return;
  }
  if(!text){
    body.replaceChildren(el('p','tiny','当前接口未返回可展开的思考正文。'));
    if(actionsWrap)actionsWrap.hidden=true;
    return;
  }
  if(animate&&row&&text.length>12){
    body.classList.remove('md-rendered');
    const streamEl=el('div','thought-stream-text');
    const textNode=document.createTextNode('');
    streamEl.append(textNode);
    body.replaceChildren(streamEl);
    if(actionsWrap)actionsWrap.hidden=true;
    const pacer=new StreamPacer((shown)=>{
      if(!row.isConnected||!row.open){stopThoughtReveal(row);return}
      if(shown.startsWith(textNode.data))textNode.appendData(shown.slice(textNode.length));
      else textNode.data=shown;
      threadFollow.scheduleFollow();
    },{
      maxLag:0.42,
      minRate:140,
      rateSeconds:0.45,
      onDone:()=>{
        if(!row.isConnected||!row.open)return;
        thoughtRevealPacers.delete(row);
        body.classList.add('md-rendered','thought-md');
        renderAssistantMarkdown(body,text);
        if(actionsWrap){
          actionsWrap.hidden=false;
          actionsWrap.replaceChildren(btn('复制思考',messageCopy(text),'quiet mini','document'));
        }
        threadFollow.onContentChange();
      }
    });
    thoughtRevealPacers.set(row,pacer);
    pacer.reveal(text);
    return;
  }
  body.classList.add('md-rendered','thought-md');
  renderAssistantMarkdown(body,text);
  if(actionsWrap){
    actionsWrap.hidden=false;
    actionsWrap.replaceChildren(btn('复制思考',messageCopy(text),'quiet mini','document'));
  }
}
function thoughtRow(note,open=false){
  const label=(note.agent?note.agent+' · ':'')+(note.opaque?'深度思考':note.kind==='summary'?'思考摘要':'思考');
  // 思考步骤融入 AI 操作流且默认收起；仅当用户显式展开过该条时恢复展开
  const initialOpen=expanded.has(note)?expanded.get(note):Boolean(open);
  const row=toggleRow(note,label,thoughtSummary(note.text),'stars','indigo',initialOpen);
  row.classList.add('step-thought');
  const body=el('div','body-text thought-md');
  const actionsWrap=box('thought-actions');
  actionsWrap.hidden=true;
  fillThoughtBody(body,actionsWrap,note,row.open,{row,animate:false});
  row.ontoggle=()=>{
    if(!row.isConnected)return;
    expanded.set(note,row.open);
    if(!row.classList.contains('streaming')){
      fillThoughtBody(body,actionsWrap,note,row.open,{row,animate:row.open});
    }
    threadFollow.onContentChange();
  };
  row.append(body,actionsWrap);
  return row;
}
function peerMetaText(peer){
  const status=({busy:'执行中',ok:'已通过',error:'需复核'}[peer.status])||'已返回';
  return [peer.round?'第 '+peer.round+' 轮':'',peer.steps?.length?peer.steps.length+' 步':'',status].filter(Boolean).join(' · ');
}
function fillPeerBody(container,peer){
  const nodes=[];
  if(peer.task){
    nodes.push(el('div','peer-section-label','委派指令'),el('div','peer-task-text',peer.task));
  }
  if(options.prefs.harness.showReasoning&&peer.reasoning?.length){
    nodes.push(el('div','peer-section-label','思考过程（'+peer.reasoning.length+' 段）'));
    for(const note of peer.reasoning)nodes.push(thoughtRow(note,false));
  }
  if(peer.steps?.length){
    nodes.push(el('div','peer-section-label','执行步骤（'+peer.steps.length+' 步）'));
    const list=box('peer-steps');
    for(const st of peer.steps){
      rememberStepImages(st);
      list.append(streamStep(st));
    }
    nodes.push(list);
  }
  if(peer.text){
    nodes.push(el('div','peer-section-label','完整答复'),box('peer-reply-wrap',assistantText({text:peer.text,status:'ok'})));
    if(peer.status!=='busy'){
      nodes.push(box('message-actions',btn('复制子代理回复',messageCopy(peer.text),'quiet mini','document')));
    }
  }
  container.replaceChildren(...nodes);
}
function peerRow(peer){
  const row=toggleRow(peer,'子代理 · '+peer.name,peerMetaText(peer),'chat','violet',false);
  row.classList.add('peer-card');
  const body=box('peer-detail-body');
  if(row.open)fillPeerBody(body,peer);
  else body.dataset.dirty='1';
  row.ontoggle=()=>{
    if(!row.isConnected)return;
    expanded.set(peer,row.open);
    if(row.open){
      if(body.dataset.dirty==='1'||!body.childElementCount){
        fillPeerBody(body,peer);
        delete body.dataset.dirty;
      }
    }else{
      body.replaceChildren();
      body.dataset.dirty='1';
    }
    threadFollow.onContentChange();
  };
  row.append(body);
  return row;
}
const FOLDED_PAGE_SIZE=60;
function countStepErrors(steps,end){
  let count=0;
  for(let i=0;i<end;i++)if(steps[i]?.status==='error')count++;
  return count;
}
function createFoldedHistoryGroup(m,initialEnd,open){
  const steps=m.steps||[];
  const failures=countStepErrors(steps,initialEnd);
  const note=failures?failures+' 次需留意':'展开记录';
  const row=toggleRow(m,'前 '+initialEnd+' 次操作',note,'history','blue',open);
  row.classList.add('folded-history');
  const body=el('div','folded-history-body');
  row.append(body);
  let endCount=initialEnd;
  let visibleLimit=FOLDED_PAGE_SIZE;
  const renderChunk=()=>{
    if(!row.open){
      body.replaceChildren();
      return;
    }
    const curSteps=m.steps||[];
    const limitEnd=Math.min(endCount,curSteps.length);
    const startIdx=Math.max(0,limitEnd-visibleLimit);
    const showReasoning=options.prefs.harness.showReasoning;
    const openReasoning=false;
    const before=turnParts(m,showReasoning);
    const frag=document.createDocumentFragment();
    if(startIdx>0){
      const moreBtn=btn('显示更早的 '+startIdx+' 次操作（每次加载 '+FOLDED_PAGE_SIZE+' 项）',()=>{
        visibleLimit+=FOLDED_PAGE_SIZE;
        threadFollow.runMutation(()=>renderChunk());
      },'quiet mini folded-load-more');
      frag.append(moreBtn);
    }
    for(let i=startIdx;i<limitEnd;i++){
      for(const part of before[i]){
        if(part.preamble){
          const p=assistantText({text:(part.agent?part.agent+' · ':'')+part.text});
          p.classList.add('preamble');
          frag.append(p);
        }else{
          frag.append(thoughtRow(part,openReasoning));
        }
      }
      frag.append(streamStep(curSteps[i]));
    }
    body.replaceChildren(frag);
  };
  row.ontoggle=()=>{
    if(!row.isConnected)return;
    expanded.set(m,row.open);
    if(row.open){
      visibleLimit=FOLDED_PAGE_SIZE;
      renderChunk();
    }else{
      body.replaceChildren();
    }
    threadFollow.onContentChange();
  };
  if(row.open)renderChunk();
  return {
    row,
    body,
    updateSummary(nextEnd){
      endCount=nextEnd;
      const curSteps=m.steps||[];
      const nextFailures=countStepErrors(curSteps,nextEnd);
      const nextTitle='前 '+nextEnd+' 次操作';
      const nextNote=nextFailures?nextFailures+' 次需留意':'展开记录';
      const summary=row.firstElementChild;
      if(summary&&summary.children.length>=3){
        if(summary.children[1].textContent!==nextTitle)summary.children[1].textContent=nextTitle;
        if(summary.children[2].textContent!==nextNote)summary.children[2].textContent=nextNote;
      }
    },
    appendFoldedStep(step,partsBefore=[]){
      if(!row.open)return;
      const openReasoning=options.prefs.harness.expandReasoning===true;
      const frag=document.createDocumentFragment();
      for(const part of partsBefore){
        if(part.preamble){
          const p=assistantText({text:(part.agent?part.agent+' · ':'')+part.text});
          p.classList.add('preamble');
          frag.append(p);
        }else{
          frag.append(thoughtRow(part,openReasoning));
        }
      }
      if(step)frag.append(streamStep(step));
      body.append(frag);
    },
    forceRefreshIfOpen(){
      if(row.open)renderChunk();
    }
  };
}
function steerBubble(steer){
  return box('steer-bubble',el('span','steer-tag','实时纠偏'),document.createTextNode(steer.text||''));
}
function getQueue(id=chatID()){
  return followUpQueues.list(id);
}
function renderQueuedInThread(){
  const t=$('thread'),id=chatID();
  if(!t||!id)return;
  const existing=t.querySelector(':scope > .queued-list');
  const list=getQueue(id);
  if(!list.length||!book?.messages?.length){
    existing?.remove();
    return;
  }
  const container=existing||box('queued-list');
  const activeJob=jobs.get(id);
  const rows=list.map((item,idx)=>{
    const actions=box('queued-actions');
    if(activeJob?.kind==='agent'){
      actions.append(btn('改为立即插入',()=>promoteQueuedToSteer(id,item.id),'quiet mini'));
    }else if(!busy){
      actions.append(btn('立即发送',()=>promoteQueuedToSteer(id,item.id),'quiet mini'));
    }
    actions.append(btn('取消',()=>cancelQueued(id,item.id),'quiet mini'));
    return box('queued-item',el('span','steer-tag','排队 #'+(idx+1)),el('span','queued-text',item.text),actions);
  });
  threadFollow.runMutation(()=>{
    container.replaceChildren(...rows);
    if(!existing)t.append(container);
  });
}
function enqueueFollowUp(id,text){
  const added=followUpQueues.enqueue(id,text);
  if(!added)return;
  if(id===chatID())renderQueuedInThread();
  toast('已加入排队（第 '+added.length+' 条），当前任务结束后自动发送');
}
function cancelQueued(id,itemId){
  if(!followUpQueues.cancel(id,itemId))return;
  followUpScheduler.clearDeferred(id);
  if(id===chatID())renderQueuedInThread();
}
function promoteQueuedToSteer(id,itemId){
  const item=followUpQueues.take(id,itemId);
  if(!item)return;
  followUpScheduler.clearDeferred(id);
  if(id===chatID())renderQueuedInThread();
  const activeJob=jobs.get(id);
  if(activeJob?.kind==='agent'){
    steerJob(activeJob,item.text);
  }else if(!busy&&id===chatID()){
    submit(false,false,item.text).catch(showError);
  }
}
const followUpScheduler=createFollowUpScheduler({
  followUpQueues,
  jobs,
  getBusy:()=>busy,
  isLeaving:()=>!!ink?.leaving,
  getBook:()=>book,
  getChatID:chatID,
  canSubmitNow:()=>!!session.config,
  onDispatch:nextItem=>{
    renderQueuedInThread();
    submit(false,false,nextItem.text).catch(showError);
  }
});
// 仅在微任务执行且目标会话确实空闲无并发任务时才出队发送，防止 busy==='file' 期间误弹丢消息；
// 若因 busy==='file' 延后，由 followUpScheduler 精准登记并在 fileOperation 结束时只补发合法延后的会话。
function scheduleQueuedFollowUp(opts){
  followUpScheduler.schedule(opts);
}
function patchSteer(answer,steer){
  const view=liveViews.get(answer);
  if(!view?.bubble?.isConnected){drawThread(false);return}
  threadFollow.runMutation(()=>{
    if(!view.steerList){
      view.steerList=box('steer-list');
      view.body.before(view.steerList);
    }else if(!view.steerList.parentNode){
      view.body.before(view.steerList);
    }
    view.steerList.append(steerBubble(steer));
  });
}
function steerJob(job,text){
  const clean=text.trim();
  if(!clean||!job||job.kind!=='agent')return;
  // 任务已进入 finally 收尾阶段或已完成时，绝不塞入无人消费的 steerQueue，改为自动排队在结算后立即接力。
  if(job.settling||job.settled){
    enqueueFollowUp(job.chat.id,clean);
    return;
  }
  const steer={id:newID(),text:clean,at:Date.now()};
  job.steerQueue.push(clean);
  job.answer.steers=job.answer.steers||[];
  job.answer.steers.push(steer);
  job.chat.updatedAt=Date.now();
  for(const fn of [...job.steerInterrupts]){
    try{fn()}catch{}
  }
  if(book===job.owner&&chatID()===job.chat.id){
    patchSteer(job.answer,steer);
    threadFollow.pinToBottom();
  }
  saveSoon();
  toast('已实时插入纠偏指令，将在当前步骤后立即生效');
}
async function handleMidRunSend(){
  const text=$('prompt').value.trim();
  if(!text)return;
  if(commandsInText(text))return;
  const id=chatID();
  const job=jobs.get(id);
  if(!job||job.kind!=='agent'){
    await submit(false);
    return;
  }
  $('prompt').value='';
  inputs.delete(id);
  drawComposer();
  if(options.prefs.harness.busySendMode==='queue')enqueueFollowUp(id,text);
  else steerJob(job,text);
}
function collapseStreamingThought(view,note){
  if(!view?.row||!view.row.classList.contains('streaming'))return;
  view.thoughtPacer?.flush();
  view.row.classList.remove('streaming');
  const finalText=note?.text||view.thoughtLatestText||view.thought?.data||'';
  if(view.tail)view.tail.textContent=thoughtSummary(finalText);
  if(note&&!expanded.has(note))view.row.open=false;
  if(view.thought)view.thought.data=view.row.open?finalText:'';
}
function ensurePacers(view){
  if(!view.thoughtPacer){
    let lastTailAt=0;
    let lastTailText='';
    view.thoughtPacer=new StreamPacer((shown,hasMore)=>{
      if(!view.bubble.isConnected||!view.row)return;
      view.thoughtLatestText=shown;
      if(view.row.open&&view.thought){
        if(shown.startsWith(view.thought.data))view.thought.appendData(shown.slice(view.thought.length));
        else view.thought.data=shown;
        threadFollow.scheduleFollow();
        return;
      }
      if(view.row.classList.contains('streaming')&&view.tail){
        const now=performance.now();
        if(hasMore&&now-lastTailAt<60)return;
        const summary=thoughtSummary(shown,72)||'正在思考…';
        if(summary!==lastTailText){
          lastTailAt=now;
          lastTailText=summary;
          view.tail.textContent=summary;
        }
      }
    });
  }
  if(!view.textPacer){
    let lastRenderAt=0;
    let lastRenderedText='';
    view.textPacer=new StreamPacer((shown,hasMore)=>{
      if(!view.bubble.isConnected||!view.streamWrap)return;
      if(shown===lastRenderedText)return;
      const now=performance.now();
      const minInterval=threadFollow.userTouching?160:90;
      const forceRender=!hasMore||!lastRenderedText||shown.length<lastRenderedText.length||now-lastRenderAt>=minInterval||(shown.endsWith('\n\n')&&now-lastRenderAt>=45);
      if(!forceRender)return;
      lastRenderAt=now;
      lastRenderedText=shown;
      threadFollow.runMutation(()=>renderAssistantMarkdown(view.streamWrap,shown));
    });
  }
}

function formatLiveKB(bytes){
  const kb=bytes/1024;
  return kb>=10?Math.round(kb)+' KB':kb.toFixed(1).replace(/\.0$/,'')+' KB';
}
function formatLiveTokens(bytes){
  const tok=Math.max(1,Math.ceil(bytes/3));
  return tok>=1000?(tok/1000).toFixed(tok>=10000?0:1).replace(/\.0$/,'')+'K tokens':tok+' tokens';
}

// 增量 DOM 补丁 + StreamPacer 逐帧平滑吐字；绝不重建 #thread，绝不在同步帧内强制读写 scrollHeight。
function paintLive(view,draft){
  if(!view?.bubble?.isConnected||!draft)return;
  const {body,process}=view;
  const note=draft.thought;
  if(view.activeDraftId!==draft.id){
    view.thoughtPacer?.reset('');
    view.textPacer?.reset('');
    view.thoughtLatestText='';
    view.activeDraftId=draft.id;
  }
  ensurePacers(view);
  if(options.prefs.harness.showReasoning&&note.text){
    if(!view.row){
      threadFollow.runMutation(()=>{
        if(!process.parentNode)body.before(process);
        view.row=thoughtRow({...note,text:''},false);
        view.row.open=expanded.get(note)??false;
        const bodyNode=view.row.querySelector('.body-text');
        const streamEl=el('div','thought-stream-text');
        view.thought=document.createTextNode('');
        streamEl.append(view.thought);
        bodyNode.replaceChildren(streamEl);
        view.row.ontoggle=()=>{
          if(!view.row.isConnected)return;
          expanded.set(note,view.row.open);
          if(view.row.open&&view.thought){
            // 点开正在进行的思考时用 StreamPacer 平滑流式揭示，避免整块生硬弹出
            view.thought.data='';
            view.thoughtPacer?.reveal(note.text||view.thoughtLatestText||'');
          }else if(!view.row.open){
            if(view.thought)view.thought.data='';
          }
          threadFollow.onContentChange();
        };
        view.row.classList.add('streaming');
        view.tail=view.row.querySelector('.stream-note');
        view.tail.textContent='正在思考…';
        process.append(view.row);
        view.activeThoughtNote=note;
        view.thoughtNodes.set(note,view.row);
      });
    }
    view.thoughtPacer.update(note.text);
  }
  const agentPrefix=draft.agent?'子任务 · '+draft.agent+'  ':'';
  if(draft.text){
    if(view.row?.classList.contains('streaming')||!view.streamWrap){
      threadFollow.runMutation(()=>{
        collapseStreamingThought(view,note);
        if(!view.streamWrap){
          view.streamWrap=el('div','md-stream-wrap');
          view.text=true;
          body.replaceChildren();
          if(draft.agent)body.append(el('div','md-agent-tag','子任务 · '+draft.agent));
          body.append(view.streamWrap);
          body.classList.add('streaming','md-rendered');
        }
      });
    }
    view.textPacer.update(draft.text);
  }else if(draft.writing){
    if(view.row?.classList.contains('streaming')||!view.streamWrap){
      threadFollow.runMutation(()=>{
        collapseStreamingThought(view,note);
        if(!view.streamWrap){
          const sizeNote=draft.toolArgsBytes>=512?'（已生成 '+formatLiveKB(draft.toolArgsBytes)+'）':'';
          const writingText=agentPrefix+'正在编写课件代码…'+sizeNote;
          if(body.textContent!==writingText)body.textContent=writingText;
        }
      });
    }
  }else if(draft.toolArgsBytes>0||draft.toolName){
    if(!view.streamWrap&&(!view.row||draft.toolArgsBytes>=512)){
      const label=toolTitles[draft.toolName]||draft.toolName||'工具调用';
      const sizeNote=draft.toolArgsBytes>=512?'（'+formatLiveKB(draft.toolArgsBytes)+'）':'';
      const toolText=agentPrefix+'正在准备「'+label+'」…'+sizeNote;
      if(body.textContent!==toolText)body.textContent=toolText;
    }
  }else if(!options.prefs.harness.showReasoning&&draft.thinkingBytes>0){
    if(!view.streamWrap){
      const slowHint=draft.thinkingBytes>=24576?' · 深度思考耗时较长，可随时点停止或调低思考强度':'';
      const thinkingText=agentPrefix+'正在深度思考…（已思考约 '+formatLiveTokens(draft.thinkingBytes)+'）'+slowHint;
      if(body.textContent!==thinkingText)body.textContent=thinkingText;
    }
  }else if(view.row&&!view.streamWrap&&body.textContent){
    body.textContent='';
  }
}
function ensureProcessAttached(view){
  if(!view.process.parentNode&&view.body.parentNode)view.body.before(view.process);
}
function foldOlderSteps(view,answer){
  const steps=answer.steps||[];
  if(steps.length<=6)return;
  const end=steps.length-3;
  const justCreated=!view.previousGroup;
  if(justCreated){
    view.previousGroup=createFoldedHistoryGroup(answer,end,false);
    view.process.prepend(view.previousGroup.row);
  }
  const from=Math.min(view.foldedEnd||0,end);
  if(end>from){
    const foldedPartsByIndex=new Map();
    for(const [note,node] of [...view.thoughtNodes.entries()]){
      if(node===view.row)continue;
      const idx=Number.isSafeInteger(note.afterStep)?note.afterStep:0;
      if(idx<end){
        node.remove();
        view.thoughtNodes.delete(note);
        if(!justCreated&&idx>=from){
          let list=foldedPartsByIndex.get(idx);
          if(!list){list=[];foldedPartsByIndex.set(idx,list)}
          list.push(note);
        }
      }
    }
    for(const [part,node] of [...view.preambleNodes.entries()]){
      const idx=Number.isSafeInteger(part.afterStep)?part.afterStep:0;
      if(idx<end){
        node.remove();
        view.preambleNodes.delete(part);
        if(!justCreated&&idx>=from){
          let list=foldedPartsByIndex.get(idx);
          if(!list){list=[];foldedPartsByIndex.set(idx,list)}
          list.push({...part,preamble:true});
        }
      }
    }
    view.previousGroup.updateSummary(end);
    for(let i=from;i<end;i++){
      const s=steps[i];
      const node=view.stepNodes.get(s.id);
      if(node){
        node.remove();
        view.stepNodes.delete(s.id);
        view.stepsWithImages.delete(s.id);
      }
      if(!justCreated){
        const parts=foldedPartsByIndex.get(i);
        if(parts&&parts.length>1)parts.sort((a,b)=>(a.order??0)-(b.order??0));
        view.previousGroup.appendFoldedStep(s,parts||[]);
      }
    }
    view.foldedEnd=end;
  }else{
    view.previousGroup.updateSummary(end);
  }
}
function patchStep(answer,step,live){
  const view=liveViews.get(answer);
  if(!view?.bubble?.isConnected){drawThread(false);return}
  threadFollow.runMutation(()=>{
    ensureProcessAttached(view);
    const steps=answer.steps||[];
    let stepIndex=-1;
    for(let i=steps.length-1;i>=0;i--){
      if(steps[i].id===step.id){stepIndex=i;break}
    }
    const foldedEnd=view.foldedEnd||0;
    if(stepIndex>=0&&stepIndex<foldedEnd){
      view.previousGroup?.updateSummary(foldedEnd);
      view.previousGroup?.forceRefreshIfOpen();
    }else{
      const nextNode=streamStep(step);
      const existing=view.stepNodes.get(step.id);
      if(existing&&existing.parentNode)existing.replaceWith(nextNode);
      else{
        const anchor=view.row&&view.row.parentNode===view.process?view.row:null;
        if(anchor)anchor.before(nextNode);
        else view.process.append(nextNode);
      }
      view.stepNodes.set(step.id,nextNode);
      if(step.images?.length)view.stepsWithImages.add(step.id);
      else view.stepsWithImages.delete(step.id);
    }
    for(const sid of [...view.stepsWithImages]){
      let match=null;
      for(let i=steps.length-1;i>=Math.max(0,foldedEnd);i--){
        if(steps[i].id===sid){match=steps[i];break}
      }
      if(!match?.images?.length){
        const node=view.stepNodes.get(sid);
        node?.querySelector('.step-images')?.remove();
        view.stepsWithImages.delete(sid);
      }
    }
    foldOlderSteps(view,answer);
    if(!live?.hasAnswer&&!view.text){
      const statusText='第 '+step.step+' 轮 · '+step.id+' 次工具调用';
      if(view.body.textContent!==statusText)view.body.textContent=statusText;
    }
  });
  scheduleTaskTabs();
}
function patchPeer(answer,peer){
  const view=liveViews.get(answer);
  if(!view?.bubble?.isConnected){drawThread(false);return}
  threadFollow.runMutation(()=>{
    ensureProcessAttached(view);
    const existing=view.peerNodes.get(peer);
    if(existing&&existing.isConnected){
      const note=existing.querySelector('summary .stream-note');
      const meta=peerMetaText(peer);
      if(note&&note.textContent!==meta)note.textContent=meta;
      const body=existing.querySelector('.peer-detail-body');
      if(body){
        if(existing.open){
          if(!view.peerPending.has(peer)){
            view.peerPending.add(peer);
            requestAnimationFrame(()=>{
              view.peerPending.delete(peer);
              if(existing.isConnected&&existing.open){
                threadFollow.runMutation(()=>fillPeerBody(body,peer));
              }
            });
          }
        }else{
          body.dataset.dirty='1';
        }
      }
    }else{
      const node=peerRow(peer);
      view.process.append(node);
      view.peerNodes.set(peer,node);
    }
  });
  scheduleTaskTabs();
}
function patchModelCommit(answer,live){
  const view=liveViews.get(answer);
  if(!view?.bubble?.isConnected){drawThread(false);return}
  threadFollow.runMutation(()=>{
    ensureProcessAttached(view);
    const reasoning=answer.reasoning||[];
    const reasoningStart=view.reasoningCursor||0;
    if(view.row){
      const committed=reasoning.length>reasoningStart?reasoning[reasoningStart]:null;
      collapseStreamingThought(view,committed);
      const bodyNode=view.row.querySelector('.body-text');
      const actionsNode=view.row.querySelector('.thought-actions');
      const committedRow=view.row;
      if(committed){
        if(bodyNode)fillThoughtBody(bodyNode,actionsNode,committed,committedRow.open,{row:committedRow,animate:false});
        if(view.tail)view.tail.textContent=thoughtSummary(committed.text);
        committedRow.ontoggle=()=>{
          if(!committedRow.isConnected)return;
          expanded.set(committed,committedRow.open);
          if(bodyNode)fillThoughtBody(bodyNode,actionsNode,committed,committedRow.open,{row:committedRow,animate:committedRow.open});
          threadFollow.onContentChange();
        };
        if(view.activeThoughtNote&&view.activeThoughtNote!==committed){
          view.thoughtNodes.delete(view.activeThoughtNote);
        }
        view.thoughtNodes.set(committed,committedRow);
      }else if(view.activeThoughtNote){
        const fallbackNote={text:view.thoughtLatestText||''};
        if(bodyNode)fillThoughtBody(bodyNode,actionsNode,fallbackNote,committedRow.open,{row:committedRow,animate:false});
        committedRow.ontoggle=()=>{
          if(!committedRow.isConnected)return;
          if(bodyNode)fillThoughtBody(bodyNode,actionsNode,fallbackNote,committedRow.open,{row:committedRow,animate:committedRow.open});
          threadFollow.onContentChange();
        };
      }
      view.activeThoughtNote=null;
    }
    view.thoughtPacer?.reset('');
    view.textPacer?.flush();
    view.textPacer?.reset('');
    view.thoughtLatestText='';
    const foldedEnd=view.foldedEnd||0;
    if(options.prefs.harness.showReasoning){
      for(let i=reasoningStart;i<reasoning.length;i++){
        const note=reasoning[i];
        if(!view.thoughtNodes.has(note)&&(note.afterStep??0)>=foldedEnd){
          const node=thoughtRow(note,false);
          view.process.append(node);
          view.thoughtNodes.set(note,node);
        }
      }
    }
    view.reasoningCursor=reasoning.length;
    const preambles=answer.preambles||[];
    for(let i=view.preambleCursor||0;i<preambles.length;i++){
      const part=preambles[i];
      if(!view.preambleNodes.has(part)&&(part.afterStep??0)>=foldedEnd){
        const p=assistantText({text:(part.agent?part.agent+' · ':'')+part.text});
        p.classList.add('preamble');
        view.process.append(p);
        view.preambleNodes.set(part,p);
      }
    }
    view.preambleCursor=preambles.length;
    view.row=null;view.thought=null;view.tail=null;view.text=null;view.streamWrap=null;view.activeDraftId=null;
    if(live?.hasAnswer){
      const nextBody=assistantText(answer);
      view.body.replaceWith(nextBody);
      view.body=nextBody;
    }
  });
}
function patchBeginRequest(answer){
  const view=liveViews.get(answer);
  if(!view?.bubble?.isConnected){drawThread(false);return}
  threadFollow.runMutation(()=>{
    ensureProcessAttached(view);
    if(view.row){view.row.remove();view.row=null;view.thought=null;view.tail=null}
    if(view.activeThoughtNote){view.thoughtNodes.delete(view.activeThoughtNote);view.activeThoughtNote=null}
    view.thoughtPacer?.reset('');
    view.textPacer?.reset('');
    view.thoughtLatestText='';
    view.text=null;view.streamWrap=null;view.activeDraftId=null;
    const foldedEnd=view.foldedEnd||0;
    const preambles=answer.preambles||[];
    for(let i=view.preambleCursor||0;i<preambles.length;i++){
      const part=preambles[i];
      if(!view.preambleNodes.has(part)&&(part.afterStep??0)>=foldedEnd){
        const p=assistantText({text:(part.agent?part.agent+' · ':'')+part.text});
        p.classList.add('preamble');
        view.process.append(p);
        view.preambleNodes.set(part,p);
      }
    }
    view.preambleCursor=preambles.length;
    view.body.classList.remove('streaming','md-rendered');
    view.body.textContent=answer.text||'';
  });
  drawUsage();
}
function turnProcess(m,refs=null){
  const process=box('steps');
  const steps=m.steps||[];
  const before=turnParts(m,options.prefs.harness.showReasoning);
  // 思考步骤融入 AI 操作流且始终默认收起
  const end=steps.length>6?steps.length-3:0;
  if(end){
    const previous=createFoldedHistoryGroup(m,end,false);
    process.append(previous.row);
    if(refs){
      refs.previousGroup=previous;
      refs.foldedEnd=end;
    }
  }
  for(let i=end;i<=steps.length;i++){
    for(const note of before[i]){
      if(note.preamble){
        const p=assistantText({text:(note.agent?note.agent+' · ':'')+note.text});
        p.classList.add('preamble');
        process.append(p);
        if(refs)refs.preambleNodes.set(note,p);
      }else{
        const node=thoughtRow(note,false);
        process.append(node);
        if(refs)refs.thoughtNodes.set(note,node);
      }
    }
    if(i<steps.length){
      const node=streamStep(steps[i]);
      process.append(node);
      if(refs){
        refs.stepNodes.set(steps[i].id,node);
        if(steps[i].images?.length)refs.stepsWithImages.add(steps[i].id);
      }
    }
  }
  if(refs){
    refs.reasoningCursor=(m.reasoning||[]).length;
    refs.preambleCursor=(m.preambles||[]).length;
  }
  for(const peer of m.peers||[]){
    const row=peerRow(peer);
    process.append(row);
    if(refs)refs.peerNodes.set(peer,row);
  }
  return process;
}
function changeCard(version){
  const head=book.versions.at(-1);
  if(!diffCounts.has(head)){
    const summary=computeProjectDiffSummary(book.versions.at(-2).project,head.project);
    diffCounts.set(head,summary);
  }
  const {added,removed,files:changedFiles}=diffCounts.get(head);
  const fileCount=changedFiles?.length||1;
  const compare=btn('查看改动',()=>showWork('changes'),'thread-compare');
  compare.append(icon('down'));
  const fileList=box('change-file-list');
  const displayFiles=changedFiles?.length?changedFiles.slice(0,5):[{path:book.name,added,removed}];
  for(const f of displayFiles){
    const item=btn('',()=>{
      if($('app').classList.contains('chat-only')||small())openFileQuickPreview(f.path);
      else openFileInWorkspace(f.path);
    },'change-file-btn','code');
    item.append(el('span','truncate',f.path),el('span','tiny','+'+f.added+' / −'+f.removed));
    fileList.append(item);
  }
  if((changedFiles?.length||0)>5){
    fileList.append(el('span','tiny','其余 '+(changedFiles.length-5)+' 个文件请在「改动」查看'));
  }
  return box('change-card',box('change-title',icon('branch'),el('strong','','改动了 '+fileCount+' 个文件'),el('span','spacer'),
    el('span','added','+'+added),el('span','removed','−'+removed)),
    fileList,
    box('change-buttons',compare,btn('撤回修改',()=>undoTask(version),'quiet mini','undo')));
}
function messageActions(m,position){
  const fork=btn('从这里分支',()=>changeChat('new',position),'quiet mini','branch');
  fork.title='复制到此处的消息，新建对话分支，当前课件保持不变。';
  const copy=btn('复制',messageCopy(m.text),'quiet mini','document');
  if(m.role==='user')return box('message-actions',fork,copy,btn('再编辑',()=>insertPrompt(m.text),'quiet mini','compose'));
  const quote=btn('引用',()=>insertPrompt('> '+m.text.replace(/\n/g,'\n> ')+'\n'),'quiet mini','quote');
  const row=box('message-actions',copy,quote,fork);
  for(const b of [copy,quote,fork]){
    b.setAttribute('aria-label',b.textContent);
    b.title=b.textContent;
    b.lastChild.remove();
  }
  if(m.usage)row.append(el('span','tiny usage',m.usage));
  return row;
}
function recoveryActions(recovery){
  const goal=recovery.goalRun&&book.workspace.goal?.status==='active';
  const resume=btn(recovery.plan?'恢复计划要求':goal?'恢复目标任务':'分步继续',()=>{
    noBusy();
    const typed=$('prompt').value.trim();
    if(typed&&typed!==recovery.prompt)throw new Error('输入框中已有其他内容，请先保留或清空后再恢复。');
    if(recovery.plan)plan=true;
    focusTask(recovery.prompt);
    if(goal){
      options.goal();
      toast('请核对引用和清单，点「按目标执行」继续。');
    }else toast(recovery.hasReferences?'原要求已恢复。请核对选区和附件，再点发送。':'原要求已恢复，点发送后继续。');
  },'resume-generation','compose');
  const row=box('generation-actions',resume);
  if(['limit','legacy'].includes(recovery.reason)&&session.config){
    const settings=btn('调整输出上限',()=>openSettings('output'),'quiet adjust-output');
    row.append(settings);
  }
  return row;
}
function renderGrillChoiceCard(m,choices,alreadyAnswered){
  const card=box('grill-card'+(alreadyAnswered?' submitted':''));
  const head=box('grill-card-head',icon('plan'),el('strong','',choices.title||'设计决策确认'),
    el('span','grill-status',alreadyAnswered?'已提交实施':'共 '+choices.questions.length+' 题'));
  card.append(head);
  if(alreadyAnswered){
    const summaryText=typeof m.designChoicesSubmitted==='string'&&m.designChoicesSubmitted
      ? m.designChoicesSubmitted
      : '已在后续对话中确认设计方案并进入实施。';
    card.append(el('div','grill-submitted-note',summaryText));
    return card;
  }
  const selections={};
  const submitSelections=(useAllRecommended=false)=>{
    if(busy)return;
    const payload={};
    for(const q of choices.questions){
      if(useAllRecommended){
        const recs=q.options.filter(o=>o.recommended).map(o=>o.label);
        payload[q.id]={selected:recs.length?recs:[q.options[0].label],custom:''};
      }else{
        payload[q.id]={
          selected:[...(selections[q.id]?.selected||[])],
          custom:String(selections[q.id]?.custom||'').trim()
        };
      }
    }
    const reply=formatDesignChoicesReply(choices,payload);
    if(!reply)return;
    m.designChoicesSubmitted=reply;
    selectedModes.delete('grill-me');
    selectedModes.delete('plan');
    plan=false;
    drawComposer();
    submit(false,false,reply).catch(showError);
  };

  choices.questions.forEach((q,idx)=>{
    const recOpts=q.options.filter(o=>o.recommended).map(o=>o.label);
    const state={selected:new Set(q.multi?recOpts:(recOpts[0]?[recOpts[0]]:[])),custom:''};
    selections[q.id]=state;
    const qBox=box('grill-question');
    const titleRow=box('grill-q-title',
      el('span','',`${idx+1}. ${q.question}`),
      el('span','grill-q-mode',q.multi?'多选':'单选'));
    const optsBox=box('grill-options');
    const optButtons=[];
    const syncButtons=()=>{
      for(const {btnNode,label} of optButtons){
        const on=state.selected.has(label);
        btnNode.setAttribute('aria-pressed',String(on));
        const chk=btnNode.querySelector('.grill-opt-check');
        if(chk)chk.replaceChildren(...(on?[icon('tick')]:[]));
      }
    };
    for(const opt of q.options){
      const b=document.createElement('button');
      b.type='button';
      b.className='grill-opt'+(q.multi?' multi':'');
      const chk=el('span','grill-opt-check');
      const top=box('grill-opt-top',el('span','grill-opt-label',opt.label));
      if(opt.recommended)top.append(el('span','grill-rec-tag','推荐'));
      const body=box('grill-opt-body',top);
      if(opt.description)body.append(el('span','grill-opt-desc',opt.description));
      b.append(chk,body);
      b.onclick=()=>{
        if(q.multi){
          if(state.selected.has(opt.label))state.selected.delete(opt.label);
          else state.selected.add(opt.label);
        }else{
          state.selected.clear();
          state.selected.add(opt.label);
        }
        syncButtons();
      };
      optButtons.push({btnNode:b,label:opt.label});
      optsBox.append(b);
    }
    syncButtons();
    const customInput=document.createElement('input');
    customInput.type='text';
    customInput.className='grill-custom-input';
    customInput.maxLength=300;
    customInput.placeholder=q.placeholder||'其他想法（自由填写）…';
    customInput.setAttribute('aria-label',`${q.question} 自定义补充`);
    customInput.oninput=()=>{
      state.custom=customInput.value;
    };
    qBox.append(titleRow,optsBox,customInput);
    card.append(qBox);
  });

  const allRecBtn=btn('全部采用推荐',()=>submitSelections(true),'secondary');
  const confirmBtn=btn('确认并提交',()=>submitSelections(false),'primary','tick');
  card.append(box('grill-actions',allRecBtn,confirmBtn));
  return card;
}
function renderPlanActionCard(m,isLatest){
  const doc=current();
  const planEntry=findPlanFileEntry(doc);
  const path=planEntry?.path||m.planFile||'PLAN.md';
  const lineCount=planEntry?planEntry.content.split(/\r?\n/).length:0;
  const openPlan=()=>{
    if($('app').classList.contains('chat-only')||small()){
      openFileQuickPreview(path,{detailPreview:planEntry?.content||m.text||''});
    }else{
      openFileInWorkspace(path,{mode:'preview'});
    }
  };
  const fileBtn=document.createElement('button');
  fileBtn.type='button';
  fileBtn.className='plan-file-btn';
  fileBtn.onclick=openPlan;
  fileBtn.append(
    threadBadge('plan','blue'),
    box('plan-file-meta',
      el('strong','','架构与实施计划 · '+path),
      el('span','',lineCount?`共 ${lineCount} 行 · 点击预览排版`:'点击查看计划文档'))
  );
  const card=box('plan-card',fileBtn);
  if(isLatest&&busy!=='agent'){
    const execBtn=btn('执行计划',()=>{
      noBusy();
      plan=false;
      selectedModes.delete('plan');
      selectedModes.delete('grill-me');
      drawComposer();
      const latestPlan=findPlanFileEntry(current());
      const promptText=latestPlan
        ?`请严格按照工程内 ${latestPlan.path} 的完整架构、目录结构、功能交互与验收标准，立即开始全量实施并完成自检验证。`
        :`请严格按照上一轮确定的实施计划立即开始全量实施并完成自检验证。\n\n计划参考：\n${limit(m.text||'',4000)}`;
      submit(false,false,promptText).catch(showError);
    },'plan-execute-btn primary','play');
    card.append(execBtn);
  }
  return card;
}
function drawThread(scroll=true){
  taskTabs();
  const t=$('thread'),activeId=chatID();
  const switched=t.dataset.chat!==activeId;
  const countChanged=t.dataset.count!==String(book.messages.length);
  if(!switched)threadFollow.capture(activeId);
  threadFollow.setChat(activeId);
  const activeJob=jobs.get(activeId);
  if(activeJob?.answer){
    const oldView=liveViews.get(activeJob.answer);
    if(oldView)disposeLiveView(oldView);
  }
  t.dataset.chat=activeId;t.dataset.count=String(book.messages.length);
  t.replaceChildren();
  if(!book.messages.length)t.append(emptyThread());
  else {
    for(const [position,m] of book.messages.entries()){
      if(m.role==='notice'){
        if(m.compact){
          const card=el('details','compact-notice');
          card.open=expanded.get(m)??false;
          card.ontoggle=()=>{if(card.isConnected){expanded.set(m,card.open);threadFollow.onContentChange()}};
          const sum=el('summary');
          sum.append(icon('broom'),el('span','',m.text||'已压缩较早上下文'),icon('down'));
          card.append(sum,el('div','compact-notice-body',m.compact.summary||''));
          t.append(card);
        }else{
          t.append(el('div','tiny message-notice',m.text));
        }
        continue;
      }
      if(m.role==='user'){
        const user=el('details','user-message');
        user.ontoggle=()=>{if(user.isConnected)threadFollow.onContentChange()};
        const summary=el('summary','body-text',m.text);
        summary.title='点按可复制、编辑或从这里新建对话';
        user.append(summary);
        if(busy!=='agent')user.append(messageActions(m,position));
        t.append(user);continue;
      }
      const bubble=box('answer');
      if(m.agent||m.demo)bubble.setAttribute('aria-label',m.demo?'本地演示':m.agent);
      const isLive=activeJob?.answer===m&&activeJob.live;
      const refs=isLive?{stepNodes:new Map(),stepsWithImages:new Set(),peerNodes:new Map(),peerPending:new Set(),thoughtNodes:new Map(),preambleNodes:new Map(),previousGroup:null,foldedEnd:0,reasoningCursor:0,preambleCursor:0}:null;
      const process=turnProcess(m,refs);
      if(process.childElementCount)bubble.append(process);
      const steerList=box('steer-list');
      for(const st of m.steers||[])steerList.append(steerBubble(st));
      if(steerList.childElementCount)bubble.append(steerList);
      const body=assistantText(m);
      bubble.append(body);
      const isLatestMsg=position===book.messages.length-1;
      if(m.status!=='busy'){
        const grillChoices=m.designChoices||(m.role==='assistant'&&(isLatestMsg||m.designChoicesSubmitted)?parseGrillChoicesFromMarkdown(m.text):null);
        if(grillChoices){
          const answered=Boolean(m.designChoicesSubmitted)||!isLatestMsg;
          bubble.append(renderGrillChoiceCard(m,grillChoices,answered));
        }
        if(m.plan||m.planFile){
          bubble.append(renderPlanActionCard(m,isLatestMsg));
        }
      }
      const noticeBar=answerNoticeBanner(m);
      if(noticeBar)bubble.append(noticeBar);
      if(isLive){
        const view={bubble,body,process,steerList:steerList.childElementCount?steerList:null,...refs,row:null,activeThoughtNote:null,thought:null,tail:null,text:null,streamWrap:null,thoughtLatestText:'',thoughtPacer:null,textPacer:null,activeDraftId:null};
        liveViews.set(m,view);
        if(activeJob.live.draft)paintLive(view,activeJob.live.draft);
      }
      if(m.sources?.length){
        const list=el('details','source-links');list.ontoggle=()=>{if(list.isConnected)threadFollow.onContentChange()};list.append(el('summary','','网页来源 · '+m.sources.length));
        for(const r of m.sources){
          const b=btn('['+r.id+'] '+r.title,()=>{noFileBusy();return web.browse(r.url)},'name-link','globe');
          b.title=r.url;list.append(b);
        }
        bubble.append(list);
      }
      if(busy!=='agent'){
        const recovery=position===book.messages.length-1&&generationRecovery(book.messages);
        if(recovery)bubble.append(recoveryActions(recovery));
        bubble.append(messageActions(m,position));
        if(m.version&&m.version===book.versions.at(-1).n&&book.versions.length>1&&!book.pending&&book.buffer==null){
          bubble.append(changeCard(m.version));
        }
      }
      t.append(bubble);
    }
    if(book.pending&&!book.pending.chatID&&busy!=='agent')t.append(btn('查看候选版本',()=>showWork('preview'),'candidate-link','eye'));
    renderQueuedInThread();
  }
  if(!book.messages.length){
    t.scrollTop=0;
    threadFollow.emitJump(true);
  }else if(scroll&&(countChanged&&!switched&&threadFollow.pinnedToBottom&&!threadFollow.userTouching)){
    threadFollow.applyPosition(activeId,{forceBottom:true});
  }else{
    threadFollow.applyPosition(activeId);
  }
}

async function undoTask(version){
  noBusy();
  if(book.pending||book.buffer!=null||version!==book.versions.at(-1).n)throw new Error('课件有新改动，请到版本记录中查看。');
  await fileOperation(async()=>{
    await flush();
    const previous={git:book.git,versions:book.versions,pending:book.pending};
    const parent=book.versions.at(-1).parents[0];
    restore(book,parent);
    accept(book,'撤回助手版本 '+version);
    try{await save()}
    catch(e){Object.assign(book,previous);throw e}
    if(options.prefs.autoSyncBoundHTML!==false&&linkedTo(ink,book)){
      await autoSyncBoundHTML(book,{silent:true}).catch(showError);
    }
    stageRestored();
    drawThread(false);
    toast('已撤回修改，原版本仍可从版本记录中恢复。');
  });
}
async function startDemo(){
  noBusy();
  if(options.access().readOnly)throw new Error('当前仅可查看。要试用改稿，请先点顶部权限切换到工作区或完全权限。');
  attachments.clear();plan=false;web.resetPermission();
  unpin();
  const ready=book.example&&!book.pending&&book.buffer==null&&base(book).source===exampleHTML;
  if(!ready) await loadBook(makeExample(),true);
  await submit(true);
}
function makeStatelessTransport(cfg,compactRunID){
  return (payload,signal)=>{
    const requestID=newID();
    const send=body=>native('model',{
      body,
      connectionID:cfg.connectionID,
      runID:compactRunID,
      requestID,
      showThoughts:false,
      showAnswer:false
    },{signal});
    if(['openai','deepseek','alibaba'].includes(cfg.provider))return chatCompletion(send,payload,signal);
    if(cfg.provider==='responses'||cfg.provider==='anthropic'||(cfg.provider==='google'&&!cfg.generationPath)){
      return gatewayCompletion(cfg.provider,send,payload,signal);
    }
    return send(payload);
  };
}
async function runManualCompact(focus=''){
  noBusy();
  if(!session.config){openSettings();return}
  const chat=currentChat(book);
  const cfg=options.config();
  const compactRunID=newID();
  const keepRecentTurns=options.prefs.harness.compactKeepRecentTurns??DEFAULT_KEEP_RECENT_TURNS;
  await fileOperation(async()=>{
    await native('beginRun',{runID:compactRunID});
    try{
      toast('正在压缩较早对话上下文…');
      const activeSession=canUseChatSessionState(chat,options.prefs);
      const res=await compactConversation({
        items:chat.items,
        compaction:chat.compaction||null,
        sessionState:activeSession,
        config:cfg,
        transmit:makeStatelessTransport(cfg,compactRunID),
        focus,
        keepRecentTurns,
        force:true,
        auto:false,
        previousTokens:options.usage()
      });
      if(!res.compacted){
        toast('当前对话较短，无需压缩。');
        return;
      }
      chat.compaction=res.compaction;
      delete chat.sessionState;
      delete chat.contextTokens;
      options.count(0);
      chat.items.push(res.notice);
      chat.updatedAt=Date.now();
      drawThread();drawComposer();saveSoon(0);
      toast(`已压缩 ${res.coveredCount} 条较早消息，约节省 ${res.savedPct}% 上下文。`);
    }finally{
      await native('endRun',{runID:compactRunID}).catch(()=>{});
    }
  });
}
async function submit(demo=false,goalRun=false,overridePrompt=null){
  noBusy();
  const rawPrompt=demo?demoPrompt:typeof overridePrompt==='string'?overridePrompt.trim():$('prompt').value.trim();
  if(!demo&&!goalRun&&overridePrompt==null&&commandsInText(rawPrompt))return;
  const parsedSlash=!demo&&typeof parseLeadingSlashDirectives==='function'
    ? parseLeadingSlashDirectives(rawPrompt,options.prefs.harness)
    : {cleanPrompt:rawPrompt,modes:[],skills:[],plugins:[],immediateCommand:null};
  const immediateId=typeof parsedSlash.immediateCommand==='string'?parsedSlash.immediateCommand:parsedSlash.immediateCommand?.id;
  const immediateArgs=typeof parsedSlash.immediateCommand==='object'?parsedSlash.immediateCommand?.args||'':parsedSlash.cleanPrompt||'';
  if(!demo&&immediateId==='compact'){
    $('prompt').value='';drawComposer();
    await runManualCompact(immediateArgs);
    return;
  }
  if(!demo&&immediateId&&['web','plugins','skills','memory'].includes(immediateId)){
    $('prompt').value='';drawComposer();
    if(immediateId==='web'){if(!web.enabled)web.toggle();if(immediateArgs)focusTask(immediateArgs)}
    else if(immediateId==='plugins')setupHarness('plugins');
    else if(immediateId==='skills')setupHarness('skills');
    else if(immediateId==='memory')setupHarness('personal');
    return;
  }
  if(!demo&&parsedSlash.modes?.includes('goal')){
    $('prompt').value='';drawComposer();
    activateGoalDirect(parsedSlash.cleanPrompt||'');
    return;
  }
  const parsedSkillIds=(parsedSlash.skills||[]).map(s=>typeof s==='string'?s:s?.id).filter(Boolean);
  const parsedPluginIds=(parsedSlash.plugins||[]).map(p=>typeof p==='string'?p:p?.id).filter(Boolean);
  const pluginPromptPrefix=(parsedSlash.plugins||[]).map(p=>typeof p==='object'&&p?.insertText?p.insertText.trim():'').filter(Boolean).join('\n');
  const activeModes=[...new Set([...selectedModes,...(parsedSlash.modes||[])])];
  const explicitSkills=[...new Set([...selectedSkills,...parsedSkillIds])];
  const activePlugins=[...new Set([...selectedPlugins,...parsedPluginIds])];
  const baseBody=[pluginPromptPrefix,parsedSlash.cleanPrompt].filter(Boolean).join('\n');
  const prompt=demo?demoPrompt:(baseBody||(activeModes.includes('learn-me')?'请总结并记住当前可复用的经验偏好。':activeModes.includes('make-skill')?'请根据当前流程制作并保存一个技能。':rawPrompt));
  if(!demo&&!session.config){openSettings();return}
  if(!prompt){focusTask();return}
  if(attachments.picking)throw new Error('请先选取或取消选取。');
  prepareCode();
  const owner=book,chat=currentChat(owner),prior=active(owner),runID=newID();
  const visible=()=>book===owner&&chatID()===chat.id;
  const harness=demo?null:options.prefs.harness;
  const agent=harness&&activeAgent(harness);
  const access=options.access();
  if(agent?.readOnly||activeModes.includes('grill-me')){access.readOnly=true;access.automatic=false}
  const edit=editingTask(owner);
  const allowCreate=isNewDocument(owner);
  const resumeGeneration=!demo&&generationRecovery(owner.messages)?.prompt===prompt;
  const resumeSavedDraft=resumeGeneration&&!owner.pending&&owner.buffer==null&&
    !!owner.messages.at(-1)?.version&&owner.messages.at(-1).version===owner.versions.at(-1)?.n;
  let estimate=0;
  const usage=demo?null:runUsage(options.config().context);
  const live=demo?null:liveTurn({showReasoning:()=>options.prefs.harness.showReasoning,showAnswer:session.config.mode!=='text'});
  const config=demo?demoConfig:{...options.config(),resumeGeneration,resumeSavedDraft,onUsage:n=>{estimate=n;if(visible())options.count(n)},
    onModelUsage:metrics=>{
      usage.finish(metrics);
      if(visible()){
        const snap=usage.snapshot();
        if(snap.context>0)options.count(snap.context);
        drawUsage();
      }
    },
    showReasoning:harness.showReasoning,onReasoning:part=>live.note(part),
    onModelOutput:output=>{
      if(token.signal.aborted)return;
      live.commit(answer,output);
      if(visible())patchModelCommit(answer,live);
    }};
  const {doc,data,images}=attachments.prepare(prior,!!config.vision);
  const selection=attachments.latest;
  // Explicit selection wins over the opening page. Snapshot this file and
  // page once for the whole task, including delegated checks and repairs.
  const picked=selection?{page:selection.page,title:selection.title,anchor:selection.anchor,selected:selection.selected}:null;
  const requestedRef=reference?.automatic&&picked?picked:reference||picked;
  const fromNotebook=linkedTo(ink,owner);
  const modeTags=activeModes.map(m=>'/'+m);
  const labels=[...modeTags,reference?pageTag(reference):'',...data.map(a=>a.label)].filter(Boolean);
  let visiblePrompt=(labels.length?'【'+limit(labels.join(' · '),470)+'】\n':'')+prompt;
  const goal=!demo&&book.workspace.goal?.status==='active'?book.workspace.goal:null;
  const planMode=!demo&&(plan||activeModes.includes('plan'));
  const token=new AbortController();
  const research=demo?null:web.research(data,token.signal,runID,visible);
  const browserUse=demo?null:web.browserUseBridge(token.signal,visible);
  const projectPrompt=owner.workspace.instructions;
  const checks=[];
  let verified=false;
  let result,updatedSession=false,limitFailureMeta=null;
  let editCommitted=false;
  const answer={role:'assistant',text:demo?'在本机执行固定示例…':planMode?'正在制定计划…':activeModes.includes('grill-me')?'正在梳理问题清单…':'正在分析任务…',demo,plan:planMode,goalRun,status:'busy',steps:[],reasoning:[],peers:[],steers:[],agent:agent?.name};
  const job={owner,chat,checks,stop:()=>{},kind:'agent',startedAt:Date.now(),runID,usage,live,answer,steerQueue:[],steerInterrupts:new Set(),settling:false,settled:false};
  const commitEditOnce=isVerified=>{
    if(editCommitted)return {branch:null,entry:null};
    editCommitted=true;
    const branch=edit.protect(isVerified);
    const entry=!branch&&edit.complete(isVerified);
    if(entry){
      answer.version=entry.n;
      if(book===owner&&tab==='changes')showChanges(owner,{highlightCode:highlightCodeToDOM,openFile:path=>openFileInWorkspace(path)});
    }
    return {branch,entry};
  };
  const stopper=createRunStopper({
    job,jobs,chatID:chat.id,token,graceMs:2500,
    onAbort:()=>{
      live?.discard();
      disposeLiveView(liveViews.get(answer));
      if(visible())drawThread(false);
    },
    onNativeStop:()=>native('stop',{runID}).catch(showError),
    onBeforeDelete:()=>{ notebookTasks.finished(job,true,false).catch(()=>{}); },
    onForceRelease:()=>{
      followUpScheduler.clearDeferred(chat.id);
      live?.discard();
      disposeLiveView(liveViews.get(answer));
      liveViews.delete(answer);
      if(answer.status==='busy'){
        answer.status='error';
        answer.failure='stopped';
        answer.text='任务已强制停止。';
      }
      try{
        const {branch}=commitEditOnce(false);
        if(branch)answer.text+='\n课件已有其他修改。本次结果已单独保留在 Git 分支「'+branch+'」，没有覆盖当前稿。';
      }catch{}
      for(const s of answer.steps) if(s.status==='busy')s.status='error';
      if(!Number.isFinite(answer.elapsedMs))answer.elapsedMs=Math.max(0,Date.now()-job.startedAt);
      chat.updatedAt=Date.now();
      save(owner).catch(()=>{});
      if(busy!=='file')syncBusy();
      if(visible()){updateStatus();drawThread();}
      else if(book===owner)updateStatus();
      else taskTabs();
      toast('已强制停止当前任务并恢复界面。');
    }
  });
  job.stop=stopper.stop;
  followUpScheduler.clearDeferred(chat.id);
  jobs.set(chat.id,job);
  reports=checks;
  syncBusy();
  chat.updatedAt=Date.now();
  if(!chat.customName&&chat.name==='新对话')chat.name=limit(prompt.replace(/\s+/g,' '),26);
  book.messages.push({role:'user',text:visiblePrompt,promptOffset:visiblePrompt.length-prompt.length},answer);
  if(!demo&&overridePrompt==null){$('prompt').value='';clearGhostSuggestion();inputs.delete(chat.id);selectedModes.clear();selectedSkills.clear();selectedPlugins.clear()}
  const baselineFiles=doc.files?{...doc.files}:{'index.html':doc.source};
  if(codeWorkspace?.recordFileBaseline){
    for(const [p,content] of Object.entries(baselineFiles)){
      try{codeWorkspace.recordFileBaseline(p,content)}catch{}
    }
  }
  drawThread(false);threadFollow.pinToBottom();saveSoon();controls();drawComposer();
  let transportFailure;
  const makeTransportFor = cfg => (payload, signal, agentName = '') => {
    const requestID = newID();
    const redraw = live.begin(requestID, agentName, answer);
    usage.begin(requestID, estimate, { subagent: Boolean(agentName) });
    if (visible()) {
      const view = liveViews.get(answer);
      if (redraw || (view && (view.row || view.streamWrap || view.text))) patchBeginRequest(answer);
      else if (view?.body?.isConnected && !view.streamWrap && !view.row && !live.hasAnswer && answer.steps.length > 0 && !agentName) {
        const lastStep = answer.steps.at(-1);
        const waitText = '第 ' + (lastStep?.step || 1) + ' 轮已完成 · 正在等待模型下一步响应…';
        if (view.body.textContent !== waitText) view.body.textContent = waitText;
      }
      scheduleTaskTabs();
    }
    const send = body => native('model', {
      body,
      connectionID: cfg.connectionID,
      runID,
      requestID,
      showThoughts: cfg.showReasoning ?? config.showReasoning,
      showAnswer: cfg.mode !== 'text'
    }, { signal: signal || token.signal }).catch(error => {
      if (error?.name !== 'AbortError') transportFailure = error;
      throw error;
    });
    if (['openai', 'deepseek', 'alibaba'].includes(cfg.provider)) return chatCompletion(send, payload, signal);
    if (cfg.provider === 'responses' || cfg.provider === 'anthropic' || (cfg.provider === 'google' && !cfg.generationPath)) {
      return gatewayCompletion(cfg.provider, send, payload, signal);
    }
    return send(payload);
  };
  const transmit = demo ? demoTransport() : makeTransportFor(config);
  const statelessTransmit = demo ? null : makeStatelessTransport(config, runID);
  const criticConfig = !demo && session.criticConfig ? { ...options.config(), ...session.criticConfig, showReasoning: harness.showReasoning } : null;
  const criticTransmit = criticConfig ? makeTransportFor(criticConfig) : null;
  const canvasBridge = !demo && ink?.canvas ? {
    read: params => native('inkReadNoteCanvas', {
      scope: params?.scope || 'viewport',
      ...(params?.pageIndex != null ? { pageIndex: params.pageIndex } : {}),
      includeImage: params?.includeImage !== false,
      includeOCR: params?.includeOCR !== false,
      includeShapes: params?.includeShapes !== false
    }, { timeoutMs: 8000, signal: token.signal, timeoutMessage: '读取笔记画布超时，已继续处理。' }),
    listPages: () => native('inkListNotePages', {}, { timeoutMs: 5000, signal: token.signal }),
    importImage: itemID => native('inkImportNoteImage', { itemID }, { timeoutMs: 8000, signal: token.signal })
  } : null;
  try{
    await native('beginRun',{runID},{timeoutMs:5000,signal:token.signal,timeoutMessage:'初始化任务通道超时，请重试。'});
    token.signal.throwIfAborted();
    let taskData = data;
    let taskImages = images;
    // 若已绑定笔记画布且开启「发送时自动同步」，发送前先自动拉取最新画布双通道快照
    if (canvasBridge && options.prefs.autoSyncCanvas !== false && (!canvasState?.lastSyncedRevision || canvasState.dirty)) {
      try {
        const snap = await withTimeoutAndAbort(
          canvasBridge.read({ scope: 'viewport', includeImage: !!config.vision, includeOCR: true, includeShapes: true }),
          { timeoutMs: 8000, signal: token.signal, timeoutMessage: '自动同步笔记画布超时。' }
        );
        if (snap) {
          canvasState = {
            ...(canvasState || {}),
            revision: snap.revision,
            pageIndex: snap.pageIndex,
            lastSyncedRevision: snap.revision,
            dirty: false
          };
          taskData = [...taskData, {
            type: 'note-canvas',
            label: `已同步画布（第 ${(snap.pageIndex ?? 0) + 1} 页 · ${snap.kind || 'canvas'}）`,
            revision: snap.revision,
            structured: limit(snap.structuredJSON || '{}', 6000)
          }];
          if (config.vision && snap.imageDataURL && taskImages.length < 8) {
            taskImages = [...taskImages, snap.imageDataURL];
          }
        }
      } catch (canvasErr) {
        if (token.signal.aborted || canvasErr?.name === 'AbortError') throw canvasErr;
        /* 画布读取失败或超时不阻断正常对话 */
      }
    }
    let pageRef=requestedRef;
    if(fromNotebook&&pageRef?.automatic&&visible()&&rendered===prior&&tab==='preview'){
      try{
        const loc=await native('reference',{},{timeoutMs:3500,signal:token.signal,timeoutMessage:'读取当前页位置超时。'});
        if(loc.page>0&&rendered===prior&&visible()){
          pageRef={page:loc.page,anchor:loc.anchor,title:loc.title||owner.name,automatic:true};
          if(reference===requestedRef){
            setReference({...pageRef,title:owner.name});
            const label=pageTag(reference);
            if(labels.length&&labels[0]!==label){
              labels[0]=label;
              visiblePrompt='【'+limit(labels.join(' · '),470)+'】\n'+prompt;
              chat.items.at(-2).text=visiblePrompt;
              chat.items.at(-2).promptOffset=visiblePrompt.length-prompt.length;
            }
          }
        }
      }catch(refErr){
        if (token.signal.aborted || refErr?.name === 'AbortError') throw refErr;
        /* Some imported HTML has no readable slide controls. */
      }
    }
    token.signal.throwIfAborted();
    const autoCompactEnabled=!demo&&options.prefs.autoCompact!==false&&harness?.autoCompact!==false&&isAutoCompactPluginEnabled(harness?.plugins);
    const compactThreshold=options.prefs.compactThreshold??harness?.compactThreshold??DEFAULT_COMPACT_THRESHOLD;
    const keepRecentTurns=harness?.compactKeepRecentTurns??DEFAULT_KEEP_RECENT_TURNS;
    if(autoCompactEnabled&&options.prefs.turns!==0){
      const priorItems=chat.items.slice(0,-2);
      const priorChatView={...chat,items:priorItems};
      const priorSession=canUseChatSessionState(priorChatView,options.prefs);
      const previewStable=buildStableTurnMessages({
        history:priorItems,
        compaction:chat.compaction||null,
        turns:options.prefs.turns,
        currentUserText:prompt,
        currentImages:[]
      });
      let estTokens,estBytes;
      if(priorSession){
        estTokens=estimateChatContextTokens({
          chat:priorChatView,
          prefs:options.prefs,
          instructions:projectPrompt||'',
          goal,
          draftText:prompt,
          draftExtraTokens:taskImages.length*900
        });
        try{estBytes=new TextEncoder().encode(JSON.stringify(priorSession)).length+new TextEncoder().encode(prompt).length}
        catch{estBytes=estTokens*4}
      }else{
        const lastAssistantInput=priorItems.findLast(m=>m.role==='assistant'&&!m.demo&&Number.isSafeInteger(m.metrics?.context??m.metrics?.input))?.metrics;
        const est=estimateContextUsage({
          systemText:[harness?.globalPrompt||'',projectPrompt||''].join('\n'),
          messages:previewStable.messages,
          lastReportedInputTokens:lastAssistantInput?.context??lastAssistantInput?.input??0,
          extraDeltaTokens:estimateTokens(prompt)+taskImages.length*900
        });
        estTokens=est.estimatedTokens;
        estBytes=est.estimatedBytes;
      }
      const decision=shouldPreTurnCompact({
        estimatedTokens:estTokens,
        estimatedBytes:estBytes,
        contextWindow:config.context||65536,
        maxOutputTokens:config.output||8192,
        threshold:compactThreshold,
        autoCompact:true,
        historyCount:priorSession?Math.max(2,previewStable.historyCount):previewStable.historyCount,
        hasCompaction:!!chat.compaction?.summary
      });
      if(decision.shouldCompact){
        answer.text='上下文接近窗口上限，正在自动压缩较早历史…';
        if(visible())patchBeginRequest(answer);
        try{
          const compRes=await compactConversation({
            items:priorItems,
            compaction:chat.compaction||null,
            sessionState:priorSession,
            config,
            transmit:statelessTransmit,
            signal:token.signal,
            keepRecentTurns,
            auto:true,
            previousTokens:estTokens
          });
          if(compRes.compacted){
            chat.compaction=compRes.compaction;
            delete chat.sessionState;
            delete chat.contextTokens;
            chat.items.splice(chat.items.length-2,0,compRes.notice);
            if(visible())drawThread(false);
            saveSoon(0);
          }
        }catch(compErr){
          if(token.signal.aborted||compErr?.name==='AbortError')throw compErr;
        }
        answer.text=planMode?'正在制定计划…':'正在分析任务…';
        if(visible())patchBeginRequest(answer);
      }
    }
    token.signal.throwIfAborted();
    // 紧急压缩只替换历史，不能退回开始提交时的源码或遗失已登记的断言。
    let latestTaskProject=doc;
    const recoveryState={};
    const runTaskOptions=()=>{
      const priorItems=chat.items.slice(0,-2);
      const activeSession=demo?null:canUseChatSessionState({...chat,items:priorItems},options.prefs);
      return {
      harness,projectPrompt,onPeer:peer=>{
        const discarded=peer.status!=='busy'&&live?.draft?.agent===peer.name;
        if(discarded)live.discard();
        if(!answer.peers.includes(peer))answer.peers.push(peer);
        if(visible()){
          if(discarded)patchBeginRequest(answer);
          patchPeer(answer,peer);
        }
      },
      goalRun,readOnly:access.readOnly,automatic:access.automatic,
      autoRecoverLimit:!demo,
      autoRecoverArguments:!demo,
      autoRecoverTimeout:!demo&&access.automatic&&!planMode&&!access.readOnly,
      criticGate:!demo&&access.automatic&&!planMode&&!activeModes.includes('grill-me')&&!!harness?.team&&harness?.strictReview!==false,
      criticConfig,criticTransmit,canvas:canvasBridge,pdfBridge:demo?null:makeNativePDFBridge(token.signal),browserUse,decodeFileBridge:demo?null:decodeFileBridge,
      activeModes,activePlugins,explicitSkills,
      onPersistHarness:demo?null:async patch=>{
        await options.persist({harness:{...options.prefs.harness,...patch}});
      },
      fetchPluginManifest:demo?null:fetchPublicPluginManifest,
      peekSteer:()=>job.steerQueue.length>0,
      consumeSteer:()=>job.steerQueue.splice(0,job.steerQueue.length),
      recentSteers:()=>answer.steers.map(s=>s.text),
      registerSteerInterrupt:fn=>{
        job.steerInterrupts.add(fn);
        return ()=>job.steerInterrupts.delete(fn);
      },
      project:latestTaskProject,original:doc,recoveryState,demo,prompt,
      context:demo?[]:priorItems,
      compaction:demo?null:(chat.compaction||null),
      sessionState:activeSession,
      turns:demo?0:options.prefs.turns,
      cacheKey:demo?null:'ink-'+chat.id,
      compactTransmit:statelessTransmit,
      onCompact:evt=>{
        if(!evt||token.signal.aborted)return;
        const detail=evt.beforeTokens&&evt.afterTokens
          ? `折叠 ${evt.foldedSteps||0} 步（约 ${Math.max(1,Math.round(evt.beforeTokens/1000))}K → ${Math.max(1,Math.round(evt.afterTokens/1000))}K）`
          : '已收起较早工具记录';
        const step={id:'epoch-compact-'+(evt.epoch||Date.now()),name:'compact',title:'阶段上下文压缩',status:'ok',detail,step:answer.steps.length+1};
        answer.steps.push(step);
        if(visible())patchStep(answer,step,live);
      },
      config:{...config,fromNotebook,autoCompact:autoCompactEnabled,compactThreshold},reference:pageRef,canWrite:allowCreate&&latestTaskProject===doc,
      attachments:taskData,images:taskImages,research,plan:planMode,goal,suggest:!demo&&options.prefs.suggest,
      onGoal:(item,note)=>{if(!token.signal.aborted&&edit.owns()){recordGoal(goal,item,note);if(visible()){drawComposer();saveSoon()}}},
      signal:token.signal,transmit,
      runTests:(html,options)=>native('check',{html,options,runID},{signal:token.signal}),
      onStep: step=>{
        if(token.signal.aborted)return;
        let i=-1;
        for(let k=answer.steps.length-1;k>=0;k--){
          if(answer.steps[k].id===step.id){i=k;break}
        }
        const ms=Date.now()-job.startedAt;
        step.startedMs=answer.steps[i]?.startedMs??ms;
        if(step.status!=='busy')step.elapsedMs=Math.max(0,ms-step.startedMs);
        rememberStepImages(step);
        if(i===-1)answer.steps.push(step);
        else answer.steps[i]=step;
        enforceStepImageCap(answer.steps,6);
        if(!live?.hasAnswer)answer.text='第 '+step.step+' 轮 · '+step.id+' 次工具调用';
        if(visible())patchStep(answer,step,live);
      },
      onChange:doc=>{
        if(token.signal.aborted)return;
        latestTaskProject=doc;
        checks.length=0;
        if(!edit.write(doc,demo?'演示 · 修改标题和强调色':'助手修改课件'))return;
        if(owner.pending)owner.pending.chatID=chat.id;
        if(!goalRun)invalidateGoal(owner);
        if(owner===book){
          if(codeWorkspace?.applyAIDiff){
            const nextFiles=doc.files?doc.files:{'index.html':doc.source};
            for(const [p,afterText] of Object.entries(nextFiles)){
              const beforeText=Object.hasOwn(baselineFiles,p)?baselineFiles[p]:'';
              if(beforeText!==afterText){
                try{codeWorkspace.applyAIDiff(p,beforeText,afterText)}catch{}
              }
            }
          }
          previewReport=null;
          if(!visible()&&!jobs.has(chatID()))reports=[];
          updateStatus();saveSoon();
          if(tab==='preview')preview().catch(showError);
          else if(tab==='pdf')refreshPDFView(true).catch(showError);
          else switchTab(tab);
        }else save(owner).catch(showError);
      },
      onReport:(r,settings={})=>{
        if(token.signal.aborted)return;
        // 修复 P0 Bug：中途探索调试的 run_browser 失败绝不清空已核对(checked)的目标清单！
        rememberCheck(checks,r,settings);
        if(edit.owns()&&owner.pending&&!access.readOnly&&!planMode)owner.pending.needsCheck=checks.some(failedCheck);
        if(visible()){
          updateStatus();
          if(tab==='checks')showChecks(allChecks(),checkAPI);
        }
      }
      };
    };
    for(let attempt=0;attempt<2;attempt++){
      try{
        result=await runTask(runTaskOptions());
        break;
      }catch(err){
        if(err?.limitRecoveries>0||err?.effectiveOutput){
          limitFailureMeta={recoveries:err.limitRecoveries||0,output:err.effectiveOutput||config.output};
        }
        if(attempt===0&&!demo&&!token.signal.aborted&&isContextOverflowError(err)){
          answer.text='上下文超限，正在紧急压缩较早历史并自动重试…';
          if(visible())patchBeginRequest(answer);
          const priorItems=chat.items.slice(0,-2);
          const emergency=await compactConversation({
            items:priorItems,
            compaction:chat.compaction||null,
            sessionState:canUseChatSessionState({...chat,items:priorItems},options.prefs),
            config,
            transmit:statelessTransmit,
            signal:token.signal,
            keepRecentTurns:2,
            force:true,
            auto:true,
            previousTokens:chat.contextTokens||0
          });
          if(emergency.compacted){
            chat.compaction=emergency.compaction;
            delete chat.sessionState;
            delete chat.contextTokens;
            chat.items.splice(chat.items.length-2,0,emergency.notice);
            if(visible())drawThread(false);
            saveSoon(0);
            continue;
          }
        }
        throw err;
      }
    }
    token.signal.throwIfAborted();
    // 以权威终审结果回写 checks，避免探索阶段已过期的选择器试错残留误报失败
    if(Array.isArray(result.reports)&&result.reports.length){
      checks.splice(0,checks.length,...result.reports);
      if(edit.owns()&&owner.pending&&!access.readOnly&&!planMode){
        owner.pending.needsCheck=checks.some(failedCheck);
      }
    }
    const blocking=checks.find(failedCheck)||(result.changed&&visible()&&previewReport&&failedCheck(previewReport)?previewReport:null);
    const passed=!blocking&&!result.incomplete&&result.criticPassed!==false&&canFinalize({access,plan:planMode,stopped:result.stopped,reports:result.reports,signal:token.signal});
    verified=passed||(!access.automatic&&!result.incomplete&&!result.stopped&&checks.length>0&&
      !blocking);
    answer.status='ok';
    answer.text=finalAnswerText({
      text:result.text,
      changed:result.changed,
      incomplete:result.incomplete,
      criticPassed:result.criticPassed,
      blocking,
      plan:planMode,
      readOnly:access.readOnly
    });
    if(goalRun&&goal&&goal===owner.workspace.goal&&passed&&(answer.version||edit.owns())&&finishGoal(goal)){
      answer.text+='\n已完成目标清单，检查记录保存在对话中。';
    }else if(goalRun&&goal){
      const left=goal.items.filter(item=>item.status==='todo').length;
      answer.text+=left?'\n还有 '+left+' 项待办，已暂停本次执行。':'\n清单已核对，请打开目标确认完成。';
    }
    answer.suggestions=result.suggestions;
    if(result.designChoices)answer.designChoices=result.designChoices;
    if(planMode&&!access.readOnly&&answer.status!=='error'){
      const existingPlan=findPlanFileEntry(latestTaskProject);
      if(existingPlan){
        answer.planFile=existingPlan.path;
      }else if(String(answer.text||'').trim().length>=80){
        const baseFiles=latestTaskProject.files?{...latestTaskProject.files}:{'index.html':latestTaskProject.source};
        const nextWithPlan=updateProjectFiles(latestTaskProject,{...baseFiles,'PLAN.md':String(answer.text).trim()+'\n'});
        latestTaskProject=nextWithPlan;
        if(edit.write(nextWithPlan,'生成 PLAN.md 架构与实施计划')){
          if(owner.pending)owner.pending.chatID=chat.id;
          answer.planFile='PLAN.md';
          if(owner===book)codeWorkspace?.refresh?.();
        }
      }
      plan=false;
      selectedModes.delete('plan');
    }
    if(research?.sources.length)answer.sources=research.sources.map(({id,title,url})=>({id,title,url}));
    if(!demo&&!result.stopped){
      if(visible()&&!planMode)attachments.clear();
    }
    const notices=[];
    if(result.incomplete||result.criticPassed===false){
      answer.failure='incomplete';
      if(!result.stopped)notices.push(result.stopReason||'有开发步骤或验收尚未完成。');
      if(result.criticNotes?.length)notices.push(limit(result.criticNotes.join(' / '),450));
    }
    if(result.stopped)notices.push(result.stopReason||'模型未完成响应。');
    if(result.outputLimited){
      answer.failure='limit';
      if(result.limitRecoveries>0||result.effectiveOutput){
        limitFailureMeta={recoveries:result.limitRecoveries||0,output:result.effectiveOutput||config.output};
      }
    }
    if(blocking){
      notices.push('检查未通过 · '+checkProblem(blocking));
      if(edit.owns()&&owner.pending&&!access.readOnly&&!planMode)owner.pending.needsCheck=true;
    }
    if(notices.length){
      if(answer.text?.trim()){
        answer.status='warn';
        answer.notice=notices.join('\n');
      }else{
        answer.status='error';
        answer.text=notices.join('\n');
      }
    }
    const snapBeforeClose=usage?.snapshot();
    const finalContext=(Number.isSafeInteger(snapBeforeClose?.context)&&snapBeforeClose.context>0?snapBeforeClose.context:0)||
      (Number.isSafeInteger(result.contextTokens)&&result.contextTokens>0?result.contextTokens:0);
    if(!demo&&answer.status!=='error'){
      const savedSession=result.sessionState?sanitizeSessionState({
        ...result.sessionState,
        contextTokens:finalContext||result.sessionState.contextTokens||0,
        validTurnCount:countValidTurns(chat.items,chat.compaction||null),
        compactionCount:chat.compaction?.count||0
      }):null;
      if(savedSession){
        chat.sessionState=savedSession;
        if(savedSession.contextTokens>0)chat.contextTokens=savedSession.contextTokens;
        updatedSession=true;
      }else{
        delete chat.sessionState;
        delete chat.contextTokens;
      }
    }
    answer.metrics={
      steps:result.steps,
      tools:result.toolsUsed,
      input:result.inputTokens,
      output:result.outputTokens,
      ...(finalContext>0?{context:finalContext}:{}),
      ...(result.cacheReadTokens>0?{cacheRead:result.cacheReadTokens}:{}),
      ...(result.cacheWriteTokens>0?{cacheWrite:result.cacheWriteTokens}:{})
    };
    const cachePct=result.inputTokens>0&&result.cacheReadTokens>0
      ? Math.min(100,Math.round(result.cacheReadTokens*100/result.inputTokens))
      : 0;
    answer.usage=demo?'离线演示 · 未调用模型':`${result.steps} 轮 · ${result.toolsUsed} 次工具调用`+
      (result.inputTokens!=null?` · ${result.inputTokens} 输入${cachePct?` (缓存 ${cachePct}%)`:''} / ${result.outputTokens??'–'} 输出 tokens`:'');
  }catch(error){
    const staleAfterForce=stopper.forceReleased||(jobs.has(chat.id)&&jobs.get(chat.id)!==job);
    if(!staleAfterForce){
      answer.status='error';
      if(!demo){
        if(visible()&&!$('prompt').value)$('prompt').value=prompt;
        else if(!inputs.get(chat.id))inputs.set(chat.id,prompt);
      }
      let why=limit(error?.message||String(error),320);
      if(token.signal.aborted){why='任务已停止。';answer.failure='stopped'}
      else if(error instanceof ChatResponseError&&error.reason!=='blocked'){
        answer.failure=error.reason;
        if(error.argumentRepairs)why='已向模型反馈错误并请求修正 '+error.argumentRepairs+' 次，当前这批指令仍不完整，未执行。';
        if(error.toolIssue)why+='\n'+limit(error.toolIssue,220);
      }
      else if(error instanceof ModelRequestTimeout){
        answer.failure='transport';
        if(error.recoveries)why+='这一步已自动续做 '+error.recoveries+' 次，仍未收到完整回复。';
        if(error.budgetReached)why+='连续重试没有取得新进展，已暂停续做。';
      }
      else if(transportFailure&&error===transportFailure)answer.failure='transport';
      else if(error?.statusCode===401||error?.statusCode===403)why='模型服务拒绝授权，请核对密钥、地址和模型权限。';
      else if(error?.statusCode===400||error?.statusCode===422)why='模型未接受请求。请核对接口协议、上下文长度与工具调用支持。';
      else if(error?.statusCode===404)why='找不到模型或接口。请核对服务基础地址和模型 ID。';
      else if(error?.statusCode===429)why='模型服务已限流或额度不足，请核对提供商的限制。';
      else if(error?.statusCode>=500)why='模型服务暂时不可用，已自动重试仍失败，请稍后再试。';
      else if(error?.statusCode || error?.name?.startsWith('AI_'))why='模型响应格式或协议不符。请核对服务地址、模型 ID 与工具调用支持。';
      else if(why.includes('No output generated'))why='没有收到有效的模型输出，请检查模型是否支持工具调用。';
      answer.text=why;
      for(const s of answer.steps) if(s.status==='busy')s.status='error';
    }
  }finally{
    let saved=false;
    await settleJobLifecycle({
      job,jobs,chatID:chat.id,
      cancelGraceTimer:stopper.cancelGraceTimer,
      wasForceReleased:()=>stopper.forceReleased,
      onCleanupError:showError,
      beforeCleanup:()=>{
        live?.discard();
        disposeLiveView(liveViews.get(answer));
        liveViews.delete(answer);
      },
      cleanupSteps:[
        async()=>{
          if(planMode&&visible()){plan=false;selectedModes.delete('plan')}
          await native('endRun',{runID},{timeoutMs:3000}).catch(()=>{});
        },
        async()=>{
          if(!usage||stopper.forceReleased)return;
          usage.finish();
          const {context:finalContext,input,output,cacheRead,cacheWrite,speed,average,approximate}=usage.snapshot();
          const finalCacheRead=answer.metrics?.cacheRead??cacheRead;
          const finalCacheWrite=answer.metrics?.cacheWrite??cacheWrite;
          const resolvedContext=answer.metrics?.context??(Number.isSafeInteger(finalContext)&&finalContext>0?finalContext:undefined);
          answer.metrics={
            ...answer.metrics,
            input:answer.metrics?.input??input,
            output:answer.metrics?.output??output,
            ...(resolvedContext>0?{context:resolvedContext}:{}),
            ...(finalCacheRead>0?{cacheRead:finalCacheRead}:{}),
            ...(finalCacheWrite>0?{cacheWrite:finalCacheWrite}:{}),
            speed,average,approximate
          };
          if(updatedSession&&chat.sessionState&&resolvedContext>0){
            chat.contextTokens=resolvedContext;
            chat.sessionState.contextTokens=resolvedContext;
          }
        },
        async()=>{
          // 若已被强制释放或新任务已接管该对话，严禁再触碰 owner.pending / taskReports / 原位同步，防止破坏新任务工作副本。
          if(stopper.forceReleased||(jobs.has(chat.id)&&jobs.get(chat.id)!==job))return;
          try{
            const {branch,entry}=commitEditOnce(verified);
            if(answer.failure){
              const appendNote=line=>{
                if(answer.status==='warn'){answer.notice=(answer.notice?answer.notice+'\n':'')+line}
                else answer.text+=line;
              };
              if(answer.failure==='limit'){
                const finalCap=(limitFailureMeta?.output||config.output).toLocaleString('zh-CN');
                if(limitFailureMeta?.recoveries>0){
                  appendNote(` 已自动降档续写 ${limitFailureMeta.recoveries} 次仍触发单轮上限（当前上限 ${finalCap} tokens），建议调低思考强度或拆分为多步提问。`);
                }else{
                  appendNote(' 本次设置为 '+finalCap+' tokens。');
                }
              }
              if(entry)appendNote('\n前面完成的修改已保留在版本 '+entry.n+'，请继续补全并检查。');
              else if(!edit.modified)appendNote('\n本次任务没有改动课件。');
            }
            if(branch)answer.text+='\n课件已有其他修改。本次结果已单独保留在 Git 分支「'+branch+'」，没有覆盖当前稿。';
            if(!branch&&checks.length)taskReports.set(chat,{project:active(owner),checks});
            chat.updatedAt=Date.now();chat.unread=!visible();answer.elapsedMs=Math.max(0,chat.updatedAt-job.startedAt);
            await withTimeoutAndAbort(save(owner),{timeoutMs:12000,timeoutMessage:'保存工作副本超时。'});
            saved=true;
            if(verified&&!demo&&!branch&&entry&&answer.status==='ok'&&!token.signal.aborted&&options.prefs.autoSyncBoundHTML!==false&&linkedTo(ink,owner)){
              const syncRes=await withTimeoutAndAbort(
                autoSyncBoundHTML(owner,{silent:true}),
                {timeoutMs:10000,timeoutMessage:'自动同步原 HTML 超时。'}
              ).catch(()=>null);
              if(syncRes?.synced&&!syncRes.unchanged&&visible()){
                toast('已自动原位同步至原 HTML。');
              }
            }
          }catch(e){answer.status='error';answer.text+='\n保存未完成。'+limit(e.message,180);showError(e)}
        },
        async()=>{
          if(stopper.forceReleased||(jobs.has(chat.id)&&jobs.get(chat.id)!==job))return;
          const needsReview=answer.status!=='ok'||token.signal.aborted||answer.peers.some(peer=>peer.status!=='ok');
          await withTimeoutAndAbort(
            notebookTasks.finished(job,needsReview,saved),
            {timeoutMs:4000,timeoutMessage:'同步后台任务状态超时。'}
          ).catch(showError);
        }
      ],
      guaranteeRelease:()=>{
        if(answer.status==='busy'){
          answer.status='error';
          if(!answer.text?.trim()||answer.text==='正在分析任务…'||answer.text==='正在制定计划…'){
            answer.text=token.signal.aborted?'任务已停止。':'任务已结束，请查看当前状态。';
          }
        }
        for(const s of answer.steps||[]) if(s.status==='busy')s.status='error';
        if(!Number.isFinite(answer.elapsedMs))answer.elapsedMs=Math.max(0,Date.now()-job.startedAt);
        if(busy!=='file')syncBusy();
        if(visible()){
          updateStatus();drawThread();
          if(tab==='preview'&&!rendered)preview().catch(showError);
          scheduleQueuedFollowUp({
            targetOwner:owner,
            targetChatID:chat.id,
            aborted:token.signal.aborted,
            canSubmit:!demo&&!!session.config
          });
        }else{
          if(book===owner)updateStatus();else taskTabs();
          const pendingQ=followUpQueues.list(chat.id).length;
          toast('「'+chat.name+'」'+(answer.status==='ok'?'已完成':'已停止或需复核')+(pendingQ?'（还有 '+pendingQ+' 条排队待发）':''),answer.status==='error');
        }
      }
    });
  }
}
async function about(){
  const licenses=el('details','legal');
  licenses.append(el('summary','','开源组件与许可证'),el('pre','',await native('licenses')));
  modal(ink?'墨页 · AI 改课件':'墨页课件工坊 · 0.3.0',[
    el('p','dialog-text',ink?'返回时自动保存草稿。点「应用到笔记」后确认，才会更新原笔记。新课件点「存到书架」后可继续书写。'+
      '点选、圈选或用 @ 添加引用，输入 / 选择命令。':'打开或新建课件，点选、圈选或用 @ 添加引用。输入 / 选择命令。'),
    el('p','subtle','点分支名可管理本机 Git、比较版本并导出仓库。目标按分支保存。先规划只读。改稿自动保存到工作副本，完全权限还会自动复查。'),
    el('p','subtle','编程助手使用 Vercel AI SDK ToolLoopAgent。任务按需连续执行，可随时停止。编程模型独立配置，默认仅本次运行使用，也可在 iPad 上选择记住连接。内置演示使用固定回复。'),
    el('p','subtle','工作副本保存在本机，不读取墨页的笔迹或识别配置。课件离线预览。浏览器可以打开公开 HTTPS 网页，完全权限下可开启免确认搜索。'),
    el('p','subtle','单文件还原后最多 20 MB，单张图片最多 8 MB。ZIP 仅支持基础本地资源。导出后请在使用环境复核动态脚本。'),
    licenses
  ],[btn('完成',close,'primary')],true);
}
async function leaveEditor(){
  ink.leaving=true;
  cancelAnimationFrame(layoutID);
  try{await native('inkLeave')}catch(error){ink.leaving=false;throw error}
}
async function noteBack(){
  if(!ink||ink.leaving||minimizing||notebookTasks.active||busy==='file')return;
  if(!jobs.size&&requestStop)syncBusy();
  if(jobs.size){
    if(!ink.canMinimize){
      toast('任务仍在运行。请等待完成，或点停止后再返回。');
      return;
    }
    stashChat();
    minimizing=fileOperation(()=>notebookTasks.minimize(book),true);
    try{await minimizing}finally{minimizing=null}
    return;
  }
  try {
    await fileOperation(async()=>{
      if(unsavedOwners.size)await saveEditors([book]);
      if(!ink.published)await flush();
      await leaveEditor();
    });
  }catch(error){
    if(busy||!persistError)throw error;
    const saveCopy=()=>fileOperation(async()=>{
      const doc=current();
      const html=materializeOffline(book.buffer==null?doc:{...doc,source:book.buffer});
      if(await native('export',{name:book.name,html}))toast('已导出当前 HTML。');
    });
    const abandon=()=>confirmChoice('丢弃尚未保存的改动？',
      '将退出编辑器，保留上一次成功保存的草稿和笔记。此次未写入的内容无法找回。','丢弃并退出',
      ()=>fileOperation(leaveEditor),true);
    modal('草稿未保存',[el('p','dialog-text',limit(error.message,250)),
      el('p','subtle','可以继续编辑、重试保存，或导出当前 HTML。导出不包含对话、历史和外部素材。')],
      [btn('放弃并退出',abandon,'danger-link'),btn('导出 HTML',saveCopy),btn('重试保存',noteBack,'primary')],true);
  }
}
async function resumeNotebook(){
  const target=notebookTasks.resume();
  if(!target||!book)return;
  // The host can be reopened while its dismissal acknowledgement is in flight.
  if(minimizing)await minimizing.catch(()=>{});
  // Picks, uploads and manual page references are scoped to this composer.
  // Switching it automatically would discard them or attach them elsewhere.
  const stay=(target.owner!==book||target.chatID!==chatID())&&pendingReferences();
  if(stay)syncBusy();
  else if(target.owner!==book)await loadBook(target.owner,false,target.chatID);
  else if(chatID()!==target.chatID){
    stashChat();
    restoreConversation(book,target.chatID);
    resetChat();
    if(linkedTo(ink,book))setReference({page:ink.note.page||0,title:book.name,automatic:true});
  }else{
    currentChat(book).unread=false;
    syncBusy();
  }
  const root=$('app');
  root.classList.remove('no-chat','expanded','sidebar-open','details-open');
  if(small())root.classList.add('chat-only');
  // Rebind the current live view even when an offscreen WebKit coalesced
  // redraws. Never submit, reload a running owner from disk or focus the IME.
  drawThread(false);
  updateStatus();
  refreshLayout();
  threadFollow.restore(chatID());
  if(tab==='preview'&&rendered!==current())preview().catch(showError);
  if(stay){
    const task=target.owner.workspace.chats.find(chat=>chat.id===target.chatID);
    const where=target.owner===book||jobs.has(target.chatID)?'侧栏':'「我的课件」中的「'+limit(target.owner.name,16)+'」';
    toast('已保留本对话的附件和引用。请先处理，再从'+where+'查看「'+limit(task?.name||'任务对话',18)+'」。');
  }
}
async function autoSyncBoundHTML(owner,{silent=true,force=false}={}){
  if(!ink||!owner||!linkedTo(ink,owner))return {synced:false};
  if(!force&&(owner.pending||owner.buffer!=null||owner.versions.at(-1)?.needsCheck))return {synced:false};
  const doc=active(owner);
  const safe=notebookSource(doc.source);
  const html=materializeOffline(safe===doc.source?doc:normalizeSource(doc,safe));
  if(!force&&ink.note?.html===html){
    if(owner===book)updatePublishButton(ink,book,doc);
    return {synced:true,unchanged:true};
  }
  const unsafe=!force&&ink.note?.hasInk&&removedPages(ink.note.html,html,ink.note.markedKeys);
  if(unsafe){
    if(owner===book)updatePublishButton(ink,book,doc);
    toast('检测到带笔迹页面变动，已跳过自动同步，请点顶栏「更新原 HTML」确认。');
    return {synced:false,unsafe:true};
  }
  const res=await native('inkApplyToFolder',{
    id:owner.id,
    notebookID:ink.note?.notebookID||owner.notebookID||null,
    html,
    keepOpen:true
  });
  if(ink.note&&(!res?.notebookID||ink.note.notebookID===res.notebookID)){
    ink.note.html=html;
    if(res?.revision)ink.note.revision=res.revision;
    if(res?.title)ink.note.name=res.title;
    if(res?.hasInk!=null)ink.note.hasInk=!!res.hasInk;
    if(Array.isArray(res?.markedKeys))ink.note.markedKeys=res.markedKeys;
  }
  if(owner===book)updatePublishButton(ink,book,doc);
  drawer.reload().catch(()=>{});
  if(!silent)toast(res?.warning||'已原位更新原 HTML。',!!res?.warning);
  else if(res?.warning)toast(res.warning,true);
  return {synced:true,unchanged:!!res?.unchanged,res};
}
function saveAsCopy(){
  if(!ink)return;
  noBusy();
  prepareCode();
  const doc=current();
  const safe=notebookSource(doc.source);
  const html=materializeOffline(safe===doc.source?doc:normalizeSource(doc,safe));
  saveAsCopyDialog({
    book,
    doc,
    issues:book.pending?.needsCheck||allChecks().some(failedCheck),
    modal,
    close,
    commitCopy:({name})=>fileOperation(async()=>{
      await flush();
      const res=await native('inkSaveAsCopy',{id:book.id,name,html});
      close();
      drawer.reload().catch(()=>{});
      toast('已另存为新笔记副本「'+(res?.title||name)+'」，原文件夹归属保持不变。');
    })
  });
}
function notePublish(){
  if(!ink)return;
  noFileBusy();
  const running=jobs.size>0;
  const bound=linkedTo(ink,book);
  if(running&&!bound){
    toast('放入书架前请先完成或停止仍在运行的任务。');
    return;
  }
  if(!running)prepareCode();
  const doc=current();
  const safe=notebookSource(doc.source);
  if(!running&&safe!==doc.source&&(!bound||!matchesNotebookHTML(doc,ink.note.html))){
    const needsCheck=book.pending?.needsCheck;
    staged(normalizeSource(doc,safe),book.pending?.label||'保留中文编码');
    if(needsCheck&&book.pending)book.pending.needsCheck=true;
    if(tab==='source')$('code').value=safe;
  }
  const latestDoc=current();
  const html=materializeOffline(latestDoc);

  if(!bound){
    promoteStagingDialog({
      book,
      doc:latestDoc,
      issues:book.pending?.needsCheck||allChecks().some(failedCheck),
      modal,
      close,
      commitPromote:({name})=>fileOperation(async()=>{
        await flush();
        const previous={...book};
        if(book.pending)accept(book,book.pending.label);
        book.name=name+'.html';
        try{await save(book,{explicit:true})}
        catch(error){Object.assign(book,previous);updateStatus();throw error}
        let promoted;
        try{
          promoted=await native('inkPromoteStaging',{id:book.id,name,html});
        }catch(error){
          Object.assign(book,previous);updateStatus();
          await save(book,{explicit:true});
          throw error;
        }
        if(promoted?.note)ink.note=promoted.note;
        if(promoted?.notebookID)book.notebookID=promoted.notebookID;
        ink.usesPackage=!!promoted?.usesPackage;
        ink.images=new Set(promoted?.images||[]);
        close();
        updateStatus();
        drawer.reload().catch(()=>{});
        toast('已放入书架并转为 HTML 项目文件夹，后续修改将直接原位同步。');
      },true)
    });
    return;
  }

  const changed=ink.note.html!==html;
  const unsafe=!!(ink.note.hasInk&&changed&&removedPages(ink.note.html,html,ink.note.markedKeys));
  const missing=missingImages(latestDoc).length;
  const issues=!!(book.pending?.needsCheck||allChecks().some(failedCheck));
  const commitOverwrite=()=>fileOperation(async()=>{
    await flush();
    const previous={...book};
    const mutatePending=!jobs.size&&book.pending;
    if(mutatePending)accept(book,book.pending.label);
    try{await save(book,{explicit:true})}
    catch(error){Object.assign(book,previous);updateStatus();throw error}
    updateStatus();
    try{
      await autoSyncBoundHTML(book,{silent:false,force:true});
    }catch(error){
      Object.assign(book,previous);updateStatus();
      await save(book,{explicit:true});
      throw error;
    }
    close();
  },true);

  if(!changed){
    updatePublishButton(ink,book,latestDoc);
    toast('当前内容已与书架原 HTML 同步。');
    return;
  }
  if(!unsafe&&!missing&&!issues){
    commitOverwrite().catch(showError);
    return;
  }
  const original=()=>confirmChoice('载入书架当前版本？','这会将未保留的草稿替换为书架当前版本，Git 里的历史提交仍然保留。','载入版本',()=>{
    const nextDoc=fromHTML(book.name,ink.note.html);
    linkPackageImages(nextDoc,ink.images);
    staged(nextDoc,'恢复笔记当前版本');
    stageRestored();
  });
  const restorePrevious=async()=>{
    const old=await native('inkPrevious',{id:book.id});
    const nextDoc=fromHTML(book.name,old);
    linkPackageImages(nextDoc,ink.images);
    const show=()=>{close();staged(nextDoc,'恢复上次更新前的课件');stageRestored()};
    if(book.pending)confirmChoice('切换到备份预览？','这会替换未保留的改动。点「更新原 HTML」后才会同步回原笔记。','切换预览',show);
    else show();
  };
  confirmUnsafeOverwriteDialog({
    note:ink.note,
    doc:latestDoc,
    issues,
    unsafe,
    running,
    modal,
    close,
    commitOverwrite,
    openSaveAsCopy:saveAsCopy,
    original,
    restore:restorePrevious
  });
}
async function importProjectFiles({attachToChat=true}={}){
  noBusy();
  await fileOperation(async()=>{
    const files=await pickFiles('projectFiles');
    if(!files.length)return;
    toast(`正在导入并解析 ${files.length} 个文件…`);
    let doc=current();
    let imported=0;
    let firstPath='';
    const summaries=[];
    const failed=[];
    const chatEntries=[];
    for(const f of files){
      try{
        let added=null;
        if(typeof projectMod.addProjectFile==='function'){
          added=projectMod.addProjectFile(doc,{name:f.name,bytes:f.bytes,mime:f.mime});
          doc=added.project;
        }else{
          const isText=/\.(?:html?|css|js|mjs|cjs|ts|tsx|jsx|json|md|markdown|txt|csv|tsv|svg|xml|py|ya?ml)$/i.test(f.name);
          if(!isText)throw new Error('当前版本暂不支持该文件格式');
          const text=new TextDecoder('utf-8',{fatal:false}).decode(f.bytes);
          const nextFiles=doc.files?{...doc.files}:{'index.html':doc.source};
          nextFiles[f.name]=text;
          doc=updateProjectFiles(doc,nextFiles);
          added={project:doc,kind:'text',path:f.name,name:f.name,mime:f.mime||'text/plain',category:'text'};
        }
        const path=added.path||f.name;
        if(!firstPath)firstPath=path;
        imported++;
        let decoded=null;
        try{
          decoded=await decodeProjectFile({
            name:f.name,
            mime:added.mime||f.mime||'',
            bytes:f.bytes,
            nativeBridge:native
          });
        }catch(decErr){
          decoded={ok:false,error:decErr?.message||'解析失败'};
        }
        const summary=decoded?.summary
          ||(decoded?.ok
            ? `${f.name} · 已解析${decoded.text?`（${decoded.text.length} 字）`:''}`
            : `${f.name} · 已加入工程${decoded?.error?'（'+limit(decoded.error,60)+'）':''}`);
        summaries.push(summary);
        const excerptParts=[];
        if(decoded?.ok&&decoded.text)excerptParts.push(decoded.text);
        else if(decoded?.transcript)excerptParts.push(decoded.transcript);
        else if(decoded?.error)excerptParts.push('解析说明：'+decoded.error);
        chatEntries.push({
          name:f.name,
          path,
          mime:added.mime||f.mime||'',
          category:added.category||decoded?.kind||'document',
          summary,
          excerpt:limit(excerptParts.join('\n\n'),3200),
          ...(added.token?{token:added.token}:{})
        });
      }catch(err){
        failed.push(`${f.name}（${limit(err?.message||'导入失败',60)}）`);
      }
    }
    if(imported>0){
      staged(doc,`导入 ${imported} 个工程文件`);
      codeWorkspace?.refresh?.();
      if(attachToChat&&chatEntries.length){
        attachments.attachFiles(chatEntries);
      }
      if(tab==='source'&&firstPath)codeWorkspace?.openFile?.(firstPath);
      const brief=summaries.slice(0,2).join('；')+(summaries.length>2?` 等 ${summaries.length} 项`:'');
      const failNote=failed.length?`；失败 ${failed.length} 项：${failed.slice(0,2).join('、')}`:'';
      toast(`已导入 ${imported} 个文件（${brief}），AI 可直接读取${failNote}`,failed.length>0);
      if(attachToChat)$('prompt')?.focus();
    }else if(failed.length){
      toast(`导入失败：${failed.join('；')}`,true);
    }
  },true);
}
const commands={
  searchChat:()=>sidebar(true),tools:toolsPanel,detail,dockSide,returnChat,showPreview:()=>showWork('preview'),showCode:()=>showWork('source'),showPDF:()=>showWork('pdf'),
  importPDF:()=>pdfAPI.importPDF(),importProjectFiles:()=>importProjectFiles({attachToChat:true}),htmlToPDF:()=>pdfAPI.htmlToPDF(),exportPDF:()=>pdfAPI.exportPDF(),savePDFToShelf:()=>pdfAPI.savePDFToShelf(),
  harness:()=>setupHarness('general'),agents:()=>setupHarness('agent'),plugins:()=>setupHarness('plugins'),skills:()=>setupHarness('skills'),
  noteBack,notePublish,saveAsCopy,compact:()=>runManualCompact(''),codeIndex,permissions:options.permissionPanel,
  scrollBottom:()=>threadFollow.pinToBottom({smooth:true}),
  splitExpand:async()=>{
    threadFollow.capture(chatID());
    splitExpanded=!splitExpanded;
    applySplitHostUI();
    await native('inkSetExpanded',{expanded:splitExpanded});
    refreshLayout();
    threadFollow.restore(chatID());
  },
  splitClose:async()=>{
    threadFollow.capture(chatID());
    await flush().catch(()=>{});
    await native('inkCloseSplit');
  },
  syncCanvas:async()=>{
    if(!ink?.canvas)return;
    const snap=await native('inkReadNoteCanvas',{scope:'viewport',includeImage:true,includeOCR:true,includeShapes:true});
    canvasState={...(canvasState||{}),revision:snap.revision,pageIndex:snap.pageIndex,lastSyncedRevision:snap.revision,dirty:false};
    toast('已同步笔记画布（第 '+((snap.pageIndex??0)+1)+' 页）');
  },
  toggleAutoSyncCanvas:async()=>{
    const next=options.prefs.autoSyncCanvas===false;
    await options.persist({autoSyncCanvas:next});
    toast(next?'已开启发消息时自动同步笔记画布':'已关闭自动同步画布，可在 + 菜单手动同步');
  },
  branches,sidebar,goal:()=>activateGoalDirect(),acceptGhost:()=>{acceptGhostCompletion()},newChat:()=>changeChat('new'),chats:manageChats,
  addContext:contextMenu,pickElement:()=>attachments.select('point'),circleElement:()=>attachments.select('lasso'),
  attachImage:()=>attachments.choose(),photos:()=>attachments.choose('photos'),attachLink:()=>attachments.linkDialog(),
  quoteCode:()=>{
    const sel=codeWorkspace?.getSelectionText?.();
    if(sel&&sel.trim()){codeWorkspace.quoteSelection?.();return}
    attachments.quoteCode();
  },thinking:options.thinking,context:options.context,presets:options.presets,
  plan:togglePlan,webToggle:web.toggle,browser:()=>{showWork('browser');$('web-address').focus()},
  webGo:()=>web.navigate('open'),webBack:()=>web.navigate('back'),webForward:()=>web.navigate('forward'),
  webReload:()=>web.navigate('reload'),attachPage:()=>web.navigate('quote'),
  webOpenFile:()=>{
    noFileBusy();
    const doc=current();
    const list=el('div','command-list');
    const localBtn=btn('打开本机文件（HTML / MD / SVG / TXT / PDF）',async()=>{
      close();
      await web.openLocalFile();
    },'menu-item option-item','folder');
    list.append(localBtn);
    if(doc.files&&Object.keys(doc.files).length){
      for(const p of Object.keys(doc.files).sort()){
        list.append(btn('工程文件 · '+p,async()=>{
          close();
          await web.openProjectFile(p,doc.files[p]);
        },'menu-item option-item','code'));
      }
    }else{
      list.append(btn('当前工程 · '+doc.name,async()=>{
        close();
        await web.openProjectFile(doc.name,doc.source);
      },'menu-item option-item','code'));
    }
    modal('在浏览器中打开文件',[el('p','subtle','可在内置浏览器中直接打开当前工程文件或本机文件，支持 AI 通过 /browser-use 读取与操控。'),list],[btn('关闭',close)],true);
  },
  webAskAI:()=>{
    const info=web.currentInfo();
    selectedModes.add('browser-use');
    renderModeChips();
    const hint=info.url||info.title?`当前浏览器页面「${info.title||info.url}」：`:'请操作当前浏览器页面：';
    focusTask($('prompt').value.trim()?undefined:hint);
    toast('已进入 /browser-use 模式，发送指令即可让 AI 操控浏览器。');
  },
  voiceInput:async()=>{
    try{
      if(voiceInputState.recording){
        const res=await native('voiceInput',{action:'stop'});
        voiceInputState.recording=!!res?.recording;
        syncVoiceUI(0);
        if(res?.text){
          const sep=voiceInputState.prefix&&!/[\s\n]$/.test(voiceInputState.prefix)?' ':'';
          $('prompt').value=voiceInputState.prefix+sep+res.text;
          drawComposer();
        }
        return;
      }
      voiceInputState.prefix=$('prompt').value;
      const res=await native('voiceInput',{action:'start',locale:'zh-CN'});
      if(res?.error){
        voiceInputState.recording=false;
        syncVoiceUI(0);
        toast(res.error,true);
        return;
      }
      voiceInputState.recording=res?.recording!==false;
      voiceInputState.engine=res?.engine||'';
      syncVoiceUI(res?.level||0.2);
      if(voiceInputState.recording)toast('正在聆听，再次点击话筒停止并定稿…');
    }catch(err){
      voiceInputState.recording=false;
      syncVoiceUI(0);
      toast(limit(err?.message||'当前环境不支持原生神经语音输入。',180),true);
    }
  },
  slashMenu:()=>{
    $('prompt').focus();
    slashMenu?.openMenu?.();
  },
  formatCode:()=>{
    noBusy();
    if(codeWorkspace?.formatCurrent){
      const res=codeWorkspace.formatCurrent();
      toast(res?.changed?'已格式化当前代码。':'当前代码已是规范格式。');
      return;
    }
    const code=$('code');
    const formatted=formatSourceCode(code.value,activeVirtualFile||book?.name||'index.html');
    if(formatted&&formatted!==code.value){
      code.value=formatted;
      code.dispatchEvent(new Event('input'));
      toast('已格式化当前代码。');
    }
  },
  new:createDialog, open:openCopy, history, settings:openSettings, projects, about,
  export:()=>exportCopy(false),save:async()=>{await save(book,{explicit:true});toast('已保存本机工作副本。')},
  test:()=>requestStop?requestStop():checkAPI.test(),clearChat:()=>{noBusy();if(!book.messages.length)return;
    confirmChoice('清空当前对话？','只移除当前课件的对话记录，保留所有已保存版本和未确认改动。','清空对话',()=>{
      inputs.delete(chatID());followUpQueues.clear(chatID());followUpScheduler.clearDeferred(chatID());book.messages=[];currentChat(book).items=[];delete currentChat(book).compaction;delete currentChat(book).sessionState;delete currentChat(book).contextTokens;currentChat(book).name='新对话';currentChat(book).customName=false;resetChat();
    },true);
  },
  toggleChat,pin,unpin,
  expand:()=>{
    threadFollow.capture(chatID());
    $('app').classList.toggle('expanded');
    const expanded=$('app').classList.contains('expanded');
    $('expand').replaceChildren(icon(expanded?'shrink':'expand'));
    $('expand').title=expanded?'退出展开':'展开工作区';
    scheduleLayout();
    if(!expanded)threadFollow.restore(chatID());
  },
  refresh:async()=>{
    const showing=tab==='preview';
    if(!showing)switchTab('preview');
    else await preview(true);
  },
  prevMatch:()=>search(-1),nextMatch:()=>search(),previewCode:()=>switchTab('preview'),
  find:()=>{switchTab('source');$('find').focus();$('find').select()},
  stopRun:()=>{if(requestStop)requestStop()},
  send:()=>{
    if(busy==='agent'&&$('prompt').value.trim())return handleMidRunSend();
    return requestStop?requestStop():submit(false);
  },
  accept:keep,reject:discard
};
async function dispatch(name) {
  if(!book||dialog.open)return;
  if(name!=='sidebar'&&$('app').classList.contains('sidebar-open'))closeSidebar();
  const allowedInRun=canNavigate.includes(name)||nextTurnConfigCommands.includes(name)||(name==='notePublish'&&linkedTo(ink,book));
  if(busy&&!(busy!=='file'&&allowedInRun)&&!['noteBack','send','stopRun','test','expand','toggleChat','refresh','prevMatch','nextMatch'].includes(name))noBusy();
  await commands[name]?.();
}
async function init(){
  await options.load();applyAppearance(options.prefs.harness);
  threadFollow.attach();
  for (const item of all('[data-icon]')) item.replaceWith(icon(item.dataset.icon));
  web.listen();attachments.listen();
  if(!$('goal-strip').closest('[data-do]')){
    $('goal-strip').onclick=()=>dispatch('goal').catch(showError);
    $('goal-strip').tabIndex=0;
    $('goal-strip').setAttribute('role','button');
    $('goal-strip').onkeydown=e=>{if(e.key==='Enter'||e.key===' '){e.preventDefault();$('goal-strip').click()}};
  }
  for (const b of all('[data-do]')) b.addEventListener('click',()=>dispatch(b.dataset.do).catch(showError));
  for (const b of all('[data-tab]')) b.addEventListener('click',()=>{
    try{switchTab(b.dataset.tab)}catch(e){showError(e)}
  });
  for (const b of all('[data-size]')) b.addEventListener('click',()=>setSize(b.dataset.size));
  if(typeof createSlashMenu==='function'){
    slashMenu=createSlashMenu({
      textarea:$('prompt'),
      anchor:$('prompt').closest('.composer'),
      getCatalog:()=>buildSlashCatalog({
        harness:options.prefs.harness,
        webEnabled:web.enabled,
        planActive:plan,
        goalActive:book?.workspace?.goal?.status==='active'
      }),
      onSelect:handleSlashSelect
    });
  }
  if(typeof createCodeWorkspace==='function'&&$('code-workspace')){
    codeWorkspace=createCodeWorkspace({
      container:$('code-workspace'),
      textarea:$('code'),
      getProject:()=>book?current():null,
      getActiveFile:()=>activeVirtualFile,
      onSelectFile:path=>{
        if(!book)return;
        const doc=current();
        if(doc.files&&Object.hasOwn(doc.files,path)){
          if(book.buffer!=null)prepareCode();
          activeVirtualFile=path;
          $('code').value=doc.files[path];
          book.buffer=null;
          cursor();
        }
      },
      onBufferChange:(text,path)=>{
        if(busy||!book)return;
        const doc=current();
        if(path&&doc.files&&Object.hasOwn(doc.files,path))activeVirtualFile=path;
        const baseText=activeVirtualFile&&doc.files&&Object.hasOwn(doc.files,activeVirtualFile)?doc.files[activeVirtualFile]:doc.source;
        if($('code').value!==text)$('code').value=text;
        book.buffer=text===baseText?null:text;
        cursor();updateStatus();saveSoon(650);
      },
      onCreateFile:(path,initial='')=>{
        noBusy();
        const doc=current();
        const files=doc.files?{...doc.files}:{'index.html':doc.source};
        if(Object.hasOwn(files,path))throw new Error('文件已存在：'+path);
        files[path]=initial;
        const next=updateProjectFiles(doc,files);
        activeVirtualFile=path;
        staged(next,'新建文件 '+path);
        codeWorkspace?.refresh?.();
      },
      onRenameFile:(from,to)=>{
        noBusy();
        const doc=current();
        if(!doc.files||!Object.hasOwn(doc.files,from))return;
        if(from==='index.html'||to==='index.html')throw new Error('不能重命名入口文件 index.html。');
        if(Object.hasOwn(doc.files,to))throw new Error('目标文件已存在：'+to);
        const files={...doc.files};
        files[to]=files[from];
        delete files[from];
        if(activeVirtualFile===from)activeVirtualFile=to;
        staged(updateProjectFiles(doc,files),`重命名 ${from} → ${to}`);
        codeWorkspace?.refresh?.();
      },
      onDeleteFile:path=>{
        noBusy();
        const doc=current();
        if(!doc.files||!Object.hasOwn(doc.files,path)||path==='index.html')return;
        const files={...doc.files};
        delete files[path];
        if(activeVirtualFile===path)activeVirtualFile='index.html';
        staged(updateProjectFiles(doc,files),'删除文件 '+path);
        codeWorkspace?.refresh?.();
      },
      onQuoteSelection:(selected,path)=>{
        if(!selected?.trim())return;
        insertPrompt(`关于 \`${path||activeVirtualFile||book?.name||'index.html'}\` 中的这段代码：\n\`\`\`\n${limit(selected,2400)}\n\`\`\`\n`);
      },
      onAskAIModifySelection:({path,selectionText,lineStart,lineEnd,instruction=''}={})=>{
        if(!selectionText?.trim())return;
        const targetPath=path||activeVirtualFile||book?.name||'index.html';
        const loc=lineStart?`（第 ${lineStart}${lineEnd&&lineEnd>lineStart?'-'+lineEnd:''} 行）`:'';
        const ask=String(instruction||'').trim();
        const promptText=`请修改 \`${targetPath}\`${loc} 中我选中的这段代码：\n\`\`\`\n${limit(selectionText,3200)}\n\`\`\`\n${ask||'请优化这段代码并保持其余逻辑不变。'}`;
        if(ask&&!busy){
          submit(false,false,promptText).catch(showError);
        }else{
          insertPrompt(promptText);
          toast('已将选中代码填入输入框，补充修改要求后发送即可。');
        }
      },
      onImportProjectFiles:()=>importProjectFiles({attachToChat:true}),
      decodeFileBridge,
      onPreview:()=>switchTab('preview'),
      getTheme:()=>document.documentElement.dataset.theme||'light'
    });
  }
  $('prompt').addEventListener('input',drawComposer);
  $('prompt').addEventListener('focus',scheduleGhostCompletion);
  $('prompt').addEventListener('click',scheduleGhostCompletion);
  $('prompt').addEventListener('keyup',e=>{
    if(['ArrowLeft','ArrowRight','ArrowUp','ArrowDown','Home','End'].includes(e.key))scheduleGhostCompletion();
  });
  $('prompt').addEventListener('keydown',e=>{
    if(slashMenu?.handleKeyDown?.(e))return;
    if(e.key==='Tab'&&!e.shiftKey&&!e.metaKey&&!e.ctrlKey&&!e.altKey&&!e.isComposing&&ghostState.suffix&&$('prompt').value===ghostState.prefix){
      e.preventDefault();
      acceptGhostCompletion();
      return;
    }
    if(e.key==='Escape'&&ghostState.suffix){
      e.preventDefault();
      ghostState.dismissedPrefix=$('prompt').value;
      clearGhostSuggestion();
      return;
    }
    if(e.key==='Enter' && !e.isComposing && !e.shiftKey && (!busy || busy==='agent') && (options.prefs.harness.enterSends||e.metaKey||e.ctrlKey)){
      e.preventDefault();
      clearGhostSuggestion();
      if(busy==='agent')handleMidRunSend().catch(showError);
      else submit(false).catch(showError);
    }
  });
  $('code').oninput=()=>{
    if(busy)return;
    const doc=current();
    const baseText=activeVirtualFile&&doc.files&&Object.hasOwn(doc.files,activeVirtualFile)?doc.files[activeVirtualFile]:doc.source;
    book.buffer=$('code').value===baseText?null:$('code').value;
    cursor();updateStatus();saveSoon(650);
  };
  $('code').addEventListener('keydown',e=>{
    if(e.key==='Tab'&&!e.shiftKey&&!e.isComposing&&!busy){
      e.preventDefault();$('code').setRangeText('  ',$('code').selectionStart,$('code').selectionEnd,'end');
      $('code').dispatchEvent(new Event('input'));
    }
  });
  $('code').onselect=cursor;
  $('code').onkeyup=cursor;
  $('code').onclick=cursor;
  $('wrap').onchange=()=>{
    $('code').wrap=$('wrap').checked?'soft':'off';
    codeWorkspace?.setWrap?.($('wrap').checked);
  };
  $('find').oninput=()=>search(1,true);
  $('find').onkeydown=e=>{if(e.key==='Enter'&&!e.isComposing){e.preventDefault();search(e.shiftKey?-1:1)}};
  $('preview-notice').onclick=()=>switchTab('checks');
  dialog.addEventListener('cancel',e=>{e.preventDefault();close()});
  $('close-modal').onclick=close;
  document.addEventListener('keydown',e=>{
    if(e.key==='Escape'&&!dialog.open&&attachments.picking){attachments.stopPick().catch(showError);return}
    if(e.key==='Escape'&&!dialog.open&&$('app').classList.contains('sidebar-open')){closeSidebar();return}
    if(e.key==='Escape'&&!dialog.open&&$('app').classList.contains('details-open'))detail();
    if(e.key==='Escape'&&!dialog.open&&$('app').classList.contains('expanded'))commands.expand();
    if((e.metaKey||e.ctrlKey)&&e.key==='s'&&book&&!dialog.open){e.preventDefault();commands.save().catch(showError)}
  });
  new ResizeObserver(refreshLayout).observe($('app'));
  new ResizeObserver(refreshLayout).observe($('paper'));
  new ResizeObserver(refreshLayout).observe($('web-paper'));
  new ResizeObserver(()=>threadFollow.onResize()).observe($('thread'));
  window.addEventListener('resize',refreshLayout);
  matchMedia('(max-width: 900px)').addEventListener('change',refreshLayout);
  window.addEventListener('pagehide',()=>{if(saveTimer)save().catch(()=>{})});
  document.addEventListener('visibilitychange',()=>{
    if(!document.hidden)refreshLayout();
    else if(saveTimer)save().catch(showError);
  });
  window.labVoiceInput=data=>{
    if(!data)return;
    if(data.error){
      voiceInputState.recording=false;
      syncVoiceUI(0);
      toast(limit(String(data.error),180),true);
      return;
    }
    voiceInputState.recording=!!data.recording&&!data.isFinal;
    if(data.engine)voiceInputState.engine=data.engine;
    if(typeof data.text==='string'){
      const sep=voiceInputState.prefix&&data.text&&!/[\s\n]$/.test(voiceInputState.prefix)?' ':'';
      const combined=voiceInputState.prefix+(data.text?sep+data.text:'');
      const promptEl=$('prompt');
      if(promptEl){
        promptEl.value=combined.slice(0,promptEl.maxLength||6000);
        promptEl.setSelectionRange(promptEl.value.length,promptEl.value.length);
        drawComposer();
      }
    }
    syncVoiceUI(voiceInputState.recording?(data.level??0.25):0);
    if(data.isFinal||!data.recording){
      voiceInputState.recording=false;
      syncVoiceUI(0);
    }
  };
  window.labCommand=name=>dispatch(name).catch(showError);
  window.labResume=()=>resumeNotebook().catch(showError);
  window.labChromeInsets=({top=0,leading=0}={})=>{
    const root=document.documentElement;
    root.style.setProperty('--ink-safe-top',`${Math.max(0,Number(top)||0)}px`);
    root.style.setProperty('--ink-traffic-leading',`${Math.max(0,Number(leading)||0)}px`);
    refreshLayout();
  };
  window.labReadVoiceState=()=>({
    busy:!!busy,
    busyKind:busy||'',
    chatID:chatID()||null,
    chatName:book?.workspace?currentChat(book).name:'',
    title:book?.name||'',
    notebookID:ink?.note?.notebookID||null,
    linked:linkedTo(ink,book),
    page:reference?.page||0,
    tab
  });
  window.labVoiceDispatch=async({op='',page=0,instruction=''}={})=>{
    if(!book)throw new Error('课件工坊尚未就绪。');
    const text=String(instruction||'').trim();
    if(op==='preview_check'){
      showWork('preview');
      await preview(true);
      return {ok:true,op};
    }
    if(op==='next_slide'||op==='prev_slide'){
      showWork('preview');
      await native('previewCommand',{command:op}).catch(()=>{});
      return {ok:true,op};
    }
    const activeJob=jobs.get(chatID());
    if(op==='steer_running'||(busy==='agent'&&activeJob)){
      if(!text)return {ok:false,reason:'empty_instruction'};
      if(activeJob?.kind==='agent'){
        steerJob(activeJob,text);
        return {ok:true,mode:'steer'};
      }
    }
    if(page>0)setReference({page,title:book.name,anchor:'',selected:'',automatic:false});
    if(!text)return {ok:false,reason:'empty_instruction'};
    if(busy){
      enqueueFollowUp(chatID(),text);
      return {ok:true,mode:'queued'};
    }
    submit(false,false,text).catch(showError);
    return {ok:true,mode:'submitted'};
  };
  window.labPreviewLost=()=>{
    rendered=null;rendering=null;renderID++;
    $('loading').textContent='预览进程已退出。点击下方刷新按钮重新载入。';
    previewReport={ok:false,errors:['预览进程已退出，请重新加载。'],warnings:[]};
    if(book)updateStatus();
  };
  window.labFlush=async stop=>{
    if(!book)return true;
    if(stop&&(requestStop||jobs.size)){
      for(const j of jobs.values())j.stop();
      if(!jobs.size)requestStop?.();
      // Persist the newest in-progress version, including a just-completed tool batch.
      await save();
    } else await flush();
    return true;
  };
  if(window.inkNotebook){
    ink=await native('inkStart');
    session.connectionWarning=ink.connectionWarning||'';
    session.config=ink.config||null;
    session.criticConfig=ink.criticConfig||null;
    session.hasUnifiedProvider=!!ink.hasUnifiedModelProvider;
    session.unifiedProfiles=Array.isArray(ink.unifiedProfiles)?ink.unifiedProfiles:[];
    applySplitHostUI();
    drawModel();
    if(ink.workspaceFolders)drawer.seedFolders(ink.workspaceFolders);
    const {next,fresh,showList,restoreChatID,autoResume}=await openNotebook(ink);
    if(ink.openedFromNote&&!ink.splitPane)$('app').classList.remove('chat-only');
    if(ink.splitPane)$('app').classList.add('chat-only');
    if(restoreChatID!=null&&small())$('app').classList.add('chat-only');
    await loadBook(next,fresh,restoreChatID,!!autoResume);
    $('app').classList.remove('booting');
    scheduleLayout();
    await native('inkReady');
    if(showList)await projects();
    return;
  }
  drawModel();
  const recent=await native('list');
  let original;
  if(recent.length){
    const id=recent[0].id;
    try {original=decodeBook(await native('read',{id}),id)}
    catch(e){toast('最近的副本读取失败，原副本已保留。请从标题菜单选择其他副本。',true)}
  }
  await loadBook(original||makeExample(),!original);
  $('app').classList.remove('booting');
  scheduleLayout();
}
init().catch(err=>{
  if(window.inkNotebook)native('inkFailure',{message:limit(err.message,240)}).catch(()=>{});
  $('boot-error').hidden=false;
  $('boot-error').textContent='无法打开课件工坊。'+limit(err.message,340);
});
