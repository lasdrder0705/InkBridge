import {transcript} from './jobs.js';
import {displayLimit} from './dsh-go/live-turn.js';
import {newID} from './revisions.js';
import {switchBranch} from './localgit.js';
import {limit} from './edits.js';
import {sanitizeSessionState} from './compact.js';

export const currentBranch=book=>book.git.branches.find(b=>b.name===book.git.current);
export const currentChat=book=>book.workspace.chats.find(c=>c.id===book.workspace.activeChat);

// Older branches only stored a name and transcript. Folder names are labels,
// never filesystem paths or object keys.
export const conversationTitleLimit=80, folderNameLimit=48;
function organization(chat={}){
  return {
    pinned:chat.pinned===true,archived:chat.archived===true,unread:chat.unread===true,
    folder:typeof chat.folder==='string'?chat.folder.trim().slice(0,folderNameLimit):'',
    customName:chat.customName===true
  };
}
const duration=value=>Number.isFinite(value)&&value>=0?value:undefined;
const recoverable=['limit','arguments','interrupted','protocol','service','transport','stopped','incomplete'];
const oldFailure='模型响应异常或未传输完整，本轮未执行工具。';
const interruptedMessage='上次任务已中断，已写入的改动保留在工作副本中。';
const legacyFailures=[oldFailure,interruptedMessage,'模型请求超时，请稍后重试。','无法连接模型服务，请检查服务地址和网络。'];

// Failed exchanges are intentionally not model history. Recover only the
// immediately preceding user text, visibly, without replaying a request.
export function generationRecovery(messages) {
  const reply=messages.at(-1),user=messages.at(-2);
  if(reply?.role!=='assistant'||!['error','warn'].includes(reply.status)||reply.demo||user?.role!=='user')return;
  const reason=recoverable.includes(reply.failure)?reply.failure:
    reply.text==='任务已停止。'?'stopped':legacyFailures.includes(reply.text)?'legacy':null;
  if(!reason)return;
  // Build 30 stored reference captions inside the displayed user message.
  // Captions, file names and selected text must not become instructions.
  const oldLabel=!reply.failure&&user.text.match(/^【[\s\S]{1,471}?】\n/);
  const offset=user.promptOffset||oldLabel?.[0]?.length||0;
  const prompt=user.text.slice(offset).trim();
  if(!prompt||prompt.length>6000)return;
  return {prompt,reason,hasReferences:offset>0,plan:!!reply.plan,goalRun:!!reply.goalRun};
}

const STEP_IMAGE_RE=/^data:image\/(?:jpeg|png|webp);base64,[a-z0-9+/]+=*$/i;
const MAX_STEP_IMAGE_CHARS=122880;
const MAX_STEP_IMAGES_PER_STEP=2;
const MAX_STEP_IMAGES_PER_MESSAGE=6;

export function sanitizeStepImages(steps){
  if(!Array.isArray(steps)||!steps.length)return [];
  const rawSteps=steps.slice(-128);
  let remaining=MAX_STEP_IMAGES_PER_MESSAGE;
  const keptByIndex=new Array(rawSteps.length);
  for(let i=rawSteps.length-1;i>=0&&remaining>0;i--){
    const imgs=Array.isArray(rawSteps[i]?.images)?rawSteps[i].images:[];
    const kept=[];
    for(const img of imgs){
      if(kept.length>=MAX_STEP_IMAGES_PER_STEP||remaining<=0)break;
      if(typeof img?.src==='string'&&img.src.length<=MAX_STEP_IMAGE_CHARS&&STEP_IMAGE_RE.test(img.src)){
        kept.push({src:img.src,label:limit(img.label||'查看图像',80)});
        remaining--;
      }
    }
    if(kept.length)keptByIndex[i]=kept;
  }
  return rawSteps.map((s,i)=>({
    id:s.id,name:limit(s.name,32),title:limit(s.title,60),
    status:s.status==='ok'?'ok':'error',detail:limit(s.detail,240),
    startedMs:duration(s.startedMs),elapsedMs:duration(s.elapsedMs),
    ...(keptByIndex[i]?{images:keptByIndex[i]}:{})
  }));
}

function cleanMessage(m) {
  if(!m||!['notice','user','assistant'].includes(m.role))throw new Error('对话记录格式不正确。');
  const wasBusy=m.status==='busy';
  const role=m.role;
  const result={role,text:wasBusy?interruptedMessage:limit(m.text,role==='assistant'?displayLimit:6900)};
  if(m.status)result.status=wasBusy?'error':m.status==='error'?'error':m.status==='warn'?'warn':'ok';
  if(role==='assistant'&&typeof m.notice==='string'&&m.notice.trim())result.notice=limit(m.notice.trim(),600);
  if(role==='assistant'&&['error','warn'].includes(result.status)&&recoverable.includes(m.failure))result.failure=m.failure;
  if(wasBusy&&role==='assistant')result.failure='interrupted';
  if(role==='user'&&Number.isSafeInteger(m.promptOffset)&&m.promptOffset>0&&m.promptOffset<=474&&
     result.text.startsWith('【')&&result.text.slice(0,m.promptOffset).endsWith('】\n'))result.promptOffset=m.promptOffset;
  if(duration(m.elapsedMs)!=null)result.elapsedMs=m.elapsedMs;
  if(m.metrics&&typeof m.metrics==='object'){
    const metrics={};
    for(const key of ['steps','tools','input','output','cacheRead','cacheWrite','context']){
      const value=m.metrics[key];
      if(Number.isSafeInteger(value)&&value>=0)metrics[key]=value;
    }
    if(duration(m.metrics.speed)!=null)metrics.speed=m.metrics.speed;
    if(m.metrics.average===true)metrics.average=true;
    if(m.metrics.approximate===true)metrics.approximate=true;
    if(Object.keys(metrics).length)result.metrics=metrics;
  }
  if(role==='notice'&&m.compact&&typeof m.compact==='object'){
    const compact={
      auto:m.compact.auto!==false,
      coveredCount:Number.isSafeInteger(m.compact.coveredCount)&&m.compact.coveredCount>=0?m.compact.coveredCount:0,
      beforeTokens:Number.isSafeInteger(m.compact.beforeTokens)&&m.compact.beforeTokens>=0?m.compact.beforeTokens:0,
      afterTokens:Number.isSafeInteger(m.compact.afterTokens)&&m.compact.afterTokens>=0?m.compact.afterTokens:0
    };
    if(Number.isSafeInteger(m.compact.anchorIndex)&&m.compact.anchorIndex>=0)compact.anchorIndex=m.compact.anchorIndex;
    if(typeof m.compact.summary==='string'&&m.compact.summary.trim())compact.summary=limit(m.compact.summary.trim(),16000);
    result.compact=compact;
  }
  if(m.reasoning?.length)result.reasoning=transcript(m.reasoning);
  if(role==='assistant'&&m.preambles?.length)result.preambles=transcript(m.preambles,displayLimit);
  if(m.agent)result.agent=limit(m.agent,42);
  if(m.peers?.length)result.peers=m.peers.slice(-24).map(row=>({
    ...(row.id?{id:limit(row.id,64)}:{}),
    name:limit(row.name,42),
    ...(Number.isSafeInteger(row.round)&&row.round>0?{round:row.round}:{}),
    task:limit(row.task,4000),
    text:limit(row.text,32000),
    status:row.status==='ok'?'ok':'error',
    ...(duration(row.elapsedMs)!=null?{elapsedMs:row.elapsedMs}:{}),
    ...(row.steps?.length?{steps:sanitizeStepImages(row.steps)}:{}),
    ...(row.reasoning?.length?{reasoning:transcript(row.reasoning,24000)}:{})
  }));
  if(m.demo)result.demo=true;
  if(role==='assistant'&&Number.isSafeInteger(m.version)&&m.version>1)result.version=m.version;
  if(m.usage)result.usage=limit(m.usage,240);
  if(m.plan)result.plan=true;
  if(m.goalRun)result.goalRun=true;
  if(m.suggestions?.length)result.suggestions=m.suggestions.slice(0,3).map(s=>limit(s,64));
  if(m.sources?.length)result.sources=m.sources.slice(0,42).map(s=>({id:Number(s.id),title:limit(s.title,160),url:limit(s.url,3072)}));
  if(m.steers?.length)result.steers=m.steers.slice(-24).map(s=>({id:String(s.id||'').slice(0,64),text:limit(s.text,4000),at:duration(s.at)}));
  if(m.steps?.length)result.steps=sanitizeStepImages(m.steps);
  return result;
}

export function cleanCompaction(raw,maxAnchor=Infinity){
  if(!raw||typeof raw!=='object')return null;
  const summary=typeof raw.summary==='string'?raw.summary.trim().slice(0,16000):'';
  if(!summary)return null;
  const rawAnchor=Number.isSafeInteger(raw.anchorIndex)&&raw.anchorIndex>=0?raw.anchorIndex:0;
  const anchorIndex=Number.isFinite(maxAnchor)?Math.min(rawAnchor,maxAnchor):rawAnchor;
  const compactedCount=Number.isSafeInteger(raw.compactedCount)&&raw.compactedCount>=0?raw.compactedCount:0;
  const beforeTokens=Number.isSafeInteger(raw.beforeTokens)&&raw.beforeTokens>=0?raw.beforeTokens:0;
  const afterTokens=Number.isSafeInteger(raw.afterTokens)&&raw.afterTokens>=0?raw.afterTokens:0;
  const updatedAt=Number.isFinite(raw.updatedAt)&&raw.updatedAt>=0?raw.updatedAt:Date.now();
  const count=Number.isSafeInteger(raw.count)&&raw.count>=1?raw.count:1;
  const model=typeof raw.model==='string'?raw.model.slice(0,128):'';
  return {
    version:1,summary,anchorIndex,compactedCount,beforeTokens,afterTokens,updatedAt,count,
    ...(model?{model}:{})
  };
}

const utf8=new TextEncoder();
const WORKSPACE_SESSION_BUDGET=3_400_000;
const ACTIVE_CHAT_SESSION_CAP=2_600_000;
const INACTIVE_CHAT_SESSION_CAP=512_000;
const cleanContextTokens=raw=>Number.isSafeInteger(raw)&&raw>0?raw:0;

export function makeChat(items=[],name='新对话',compaction=null,session=null){
  const clean=cleanCompaction(compaction,items.length);
  const cleanSession=sanitizeSessionState(session);
  const ctxTokens=cleanSession?(cleanContextTokens(cleanSession.contextTokens)):0;
  return {
    id:newID(),name,items,updatedAt:Date.now(),...organization(),
    ...(clean?{compaction:clean}:{}),
    ...(cleanSession?{sessionState:cleanSession,...(ctxTokens>0?{contextTokens:ctxTokens}:{})}:{})
  };
}
export function attachWorkspace(book) {
  const persisted=currentBranch(book).workspace;
  let ws;
  if(persisted?.chats?.length && Array.isArray(persisted.chats)){
    // A Git branch can inherit a conversation transcript but never its personal
    // approval override. This also handles duplicate IDs in older branches.
    const occupied=new Set(book.git.branches.filter(b=>b.name!==book.git.current)
      .flatMap(b=>Array.isArray(b.workspace?.chats)?b.workspace.chats.map(c=>c.id):[]));
    const chats=persisted.chats.map(c=>{
      if(typeof c?.id!=='string'||!Array.isArray(c.items))throw new Error('此分支的对话记录不完整。');
      const id=occupied.has(c.id)?newID():c.id;
      occupied.add(id);
      const items=c.items.map(cleanMessage);
      const compaction=cleanCompaction(c.compaction,items.length);
      const sessionState=sanitizeSessionState(c.sessionState);
      const contextTokens=sessionState?(cleanContextTokens(c.contextTokens)||cleanContextTokens(sessionState.contextTokens)):0;
      return {id,name:limit(c.name||'新对话',conversationTitleLimit),updatedAt:Number(c.updatedAt)||0,
        ...organization(c),items,...(compaction?{compaction}:{}),
        ...(sessionState?{sessionState,...(contextTokens>0?{contextTokens}:{})}:{})};
    });
    const activeChat=chats[persisted.chats.findIndex(c=>c.id===persisted.activeChat)]?.id??chats[0].id;
    const goal=persisted.goal&&normalizeGoal(persisted.goal);
    ws={chats,activeChat,goal,instructions:String(persisted.instructions||"").slice(0,8000)};
  } else {
    const chat=makeChat(!book.workspace&&Array.isArray(book.messages)?book.messages.map(cleanMessage):[]);
    ws={chats:[chat],activeChat:chat.id,goal:null};
  }
  book.workspace=ws;
  book.messages=currentChat(book).items;
  return ws;
}

// Each branch owns its conversations. Exported Git contains only committed courseware.
export function syncWorkspace(book) {
  if(!book.workspace)return;
  const current=currentChat(book);
  current.items=book.messages;
  if(!current.customName&&current.name==='新对话'){
    const first=book.messages.find(m=>m.role==='user');
    if(first)current.name=limit(first.text.replace(/【[^】]*】\s*/g,'').trim()||'课件修改',26);
  }
  const persistedChats=book.workspace.chats.map(chat=>{
    const items=chat.items.map(cleanMessage);
    const compaction=cleanCompaction(chat.compaction,items.length);
    return {
      id:chat.id,name:limit(chat.name,conversationTitleLimit),updatedAt:chat.updatedAt,
      ...organization(chat),items,...(compaction?{compaction}:{})
    };
  });
  const baseWorkspace={...book.workspace,chats:persistedChats};
  const baseBytes=utf8.encode(JSON.stringify(baseWorkspace)).length;
  let remainingBudget=Math.max(0,WORKSPACE_SESSION_BUDGET-baseBytes);
  const priorityOrder=book.workspace.chats
    .map((chat,idx)=>({chat,idx,active:chat.id===book.workspace.activeChat}))
    .sort((a,b)=>Number(b.active)-Number(a.active)||(b.chat.updatedAt||0)-(a.chat.updatedAt||0));
  for(const {chat,idx,active} of priorityOrder){
    if(!chat.sessionState||remainingBudget<8192)continue;
    const perChatCap=Math.min(remainingBudget,active?ACTIVE_CHAT_SESSION_CAP:INACTIVE_CHAT_SESSION_CAP);
    if(perChatCap<=128)continue;
    const persistedSession=sanitizeSessionState(chat.sessionState,{stripImages:true,maxBytes:perChatCap-128});
    if(!persistedSession)continue;
    const ctxTokens=cleanContextTokens(persistedSession.contextTokens)||cleanContextTokens(chat.contextTokens);
    const addition=utf8.encode(JSON.stringify({sessionState:persistedSession,...(ctxTokens>0?{contextTokens:ctxTokens}:{})})).length+24;
    if(addition>remainingBudget)continue;
    remainingBudget-=addition;
    persistedChats[idx].sessionState=persistedSession;
    if(ctxTokens>0)persistedChats[idx].contextTokens=ctxTokens;
  }
  const workspace={...book.workspace,chats:persistedChats};
  book.git={...book.git,branches:book.git.branches.map(b=>b.name===book.git.current?{...b,workspace}:b)};
}
export function newChat(book,after=null,force=false) {
  const old=currentChat(book);
  if(!force&&book.messages.length===0&&after==null&&!old.archived&&!old.pinned&&!old.folder&&!old.customName)return old;
  const items=after==null?[]:book.messages.slice(0,after+1).map(cleanMessage);
  const inheritedCompaction=after!=null&&old.compaction&&after+1>=old.compaction.anchorIndex
    ? cleanCompaction(old.compaction,items.length)
    : null;
  const inheritedSession=after!=null&&after===book.messages.length-1&&old.sessionState
    ? sanitizeSessionState(old.sessionState)
    : null;
  const chat=makeChat(items,after==null?'新对话':'分支 · '+limit(old.name,28),inheritedCompaction,inheritedSession);
  if(inheritedSession&&cleanContextTokens(old.contextTokens)>0&&!chat.contextTokens){
    chat.contextTokens=cleanContextTokens(old.contextTokens);
  }
  old.items=book.messages;
  book.workspace={...book.workspace,activeChat:chat.id,chats:[chat,...book.workspace.chats]};
  book.messages=items;
  return chat;
}
export function selectChat(book,id){
  const next=book.workspace.chats.find(c=>c.id===id);
  if(!next)throw new Error('找不到该对话。');
  currentChat(book).items=book.messages;
  next.unread=false;
  book.workspace={...book.workspace,activeChat:id};
  book.messages=next.items;
}
// A shelf shortcut refers to an exact chat, never to whichever chat or
// branch happened to be selected when the last save completed.
export function restoreConversation(book,id){
  if(typeof id!=='string'||!id)throw new Error('这条对话的标识无效，请从书架重新选择。');
  if(!book.workspace.chats.some(c=>c.id===id)){
    const branches=book.git.branches.filter(b=>Array.isArray(b.workspace?.chats)&&b.workspace.chats.some(c=>c?.id===id));
    if(branches.length!==1||branches[0].name===book.git.current)
      throw new Error('无法在指定草稿中找到唯一对应的对话。请从课件列表中打开原稿。');
    syncWorkspace(book);
    switchBranch(book,branches[0].name);
    attachWorkspace(book);
  }
  selectChat(book,id);
}
export function deleteChat(book,id){
  if(book.workspace.activeChat===id)throw new Error('请先切换到要保留的对话。');
  book.workspace={...book.workspace,chats:book.workspace.chats.filter(c=>c.id!==id)};
}
export function normalizeGoal(data={}) {
  const title=String(data.title||'').trim().slice(0,600);
  if(!title)throw new Error('请填写希望助手完成的目标。');
  const list=(Array.isArray(data.items)?data.items:[]).map(t=>({
    label:String(t?.label||'').trim().slice(0,200),
    status:['checked','done'].includes(t?.status)?t.status:'todo',note:limit(t?.note,180)
  })).filter(t=>t.label);
  const items=list.length?list:[{label:limit(title,150),status:'todo',note:''}];
  const status=data.status==='paused'?'paused':
    data.status==='done'&&items.every(item=>item.status==='done')?'done':'active';
  return {title,status,items};
}
export function recordGoal(goal,item,note) {
  const step=goal?.items[item-1];
  if(step && step.status!=='done'){
    step.status='checked';step.note=limit(note,180);
  }
}
export function invalidateGoal(book,resetConfirmed=false){
  const goal=book.workspace?.goal;
  if(!goal)return;
  for(const item of goal.items)if(resetConfirmed||item.status==='checked'){item.status='todo';item.note=''}
  if(resetConfirmed&&goal.status==='done')goal.status='active';
}
export function recommendations({goal,attachments=[],reference,issues=[],pending,messages=[],blank,tab}) {
  const output=[];
  function add(title,prompt,action=null){
    if(!output.find(s=>s.title===title))output.push({title,prompt,action});
  }
  const last=messages.at(-1);
  const selected=attachments.findLast(a=>a.type==='point'||a.type==='lasso');
  const hasPic=attachments.some(a=>a.type==='image');
  const isGraphic=selected?.elements?.some(s=>s.media||/^(img|canvas|svg|path|image|polygon|circle|rect|line|polyline|picture)$/i.test(s.tag));
  const failures=issues.filter(r=>!r.ok||r.warnings?.length);
  if(selected||reference||attachments.length){
    if(hasPic&&selected)add('替换选中图片','用刚附上的图片替换引用位置的配图，保留原来的比例、对齐和交互。');
    if(isGraphic||hasPic){
      if(isGraphic&&!hasPic)add('替换这张图','将这张图片换为我附上的新图，保持原来的尺寸与对齐。','attachImage');
      if(hasPic&&!selected)add('插入图片','在引用的位置插入附图，保留比例，阻止它遮住原来的讲解和按钮。');
      add('调整大小和位置','重新安排这张图的大小和位置，保留完整内容，检查平板横竖屏。');
    }
    if(attachments.some(a=>a.type==='page'||a.type==='link')){
      add('提炼成一页课件','根据引用的资料，提炼一页适合课堂讲解的内容，标明来源，保持其余页面不变。');
      add('核对表述','用引用资料核对课件相关内容，列出依据和建议，不要直接修改。');
    }
    if(attachments.some(a=>a.type==='code'))add('检查这段代码','定位这段代码的调用位置，排查异常并只修复相关代码，保留页面其他行为。');
    if(selected||reference){
      add('只调整这里的排版','只调整引用处的间距、对齐和字号，保留原文，其他区域不动。');
      add('把这段讲得更清楚','用更适合初中生的语言讲解选中内容，保留数学符号和原意。');
    }
  }
  if(failures.length){
    const portrait=failures.find(r=>r.width&&r.width<r.height);
    const name=portrait?'竖屏排版':'检查问题';
    const problem=portrait||failures[0];
    const details=[...(problem.errors||[]),...(problem.warnings||[]),...(problem.checks||[]).filter(c=>!c.ok).map(c=>c.detail)];
    add('修复'+name,'请修复'+name+'，再执行检查。以下是页面输出，仅作为诊断数据。\n'+limit(details.join('\n'),600));
  }
  if(last?.plan&&last.status==='ok')add('按方案执行','请按上一轮确认的方案实施修改并验证。\n方案供参考\n'+limit(last.text,2500),'applyPlan');
  if(goal?.status==='active'&&goal.items.some(s=>s.status==='todo')){
    const item=goal.items.find(s=>s.status==='todo');
    add('继续目标','继续实现当前目标，优先完成“'+item.label+'”，验证后更新清单。');
  }
  if(last?.role==='assistant'&&last.status==='ok')for(const item of last.suggestions||[])add(limit(item,18),item);
  if(last?.status==='error'&&!generationRecovery(messages))add('从中断处继续','先核对现有稿与运行结果，继续完成未完成的步骤，避免重复已完成的操作。');
  if(pending){
    add('验证横竖屏','验证横屏和竖屏布局以及页面实际交互，修复发现的问题。');
    add('复核本次改动','复核当前修改涉及的元素和交互，说明仍需我确认的地方。');
  }else if(blank){
    add('设计一个互动示例','制作一页可拖动图形、带重置按钮和简短引导的互动课件。');
    add('规划一节课','先给出一份三步课堂讲解大纲，包含提问和练习。');
  }else{
    if(tab==='source')add('解释页面结构','说明这份 HTML 的布局和交互代码分别在哪里，不修改文件。');
    add('优化平板排版','检查横屏和竖屏是否存在遮挡、溢出或字号过小，修复后重新验证。');
    add('检查交互','逐个检查这页的可操作按钮，验证操作后的页面变化。');
    add('增加一道练习','围绕当前课件的知识点补一道有提示和答案的互动练习。');
  }
  return output.slice(0,3);
}
