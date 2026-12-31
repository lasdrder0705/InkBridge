import {active,stage,accept,sameProject,newID} from './revisions.js';
import {createBranch,switchBranch} from './localgit.js';
import {preserveDraft} from './development.js';

// A running conversation keeps its own inputs and tests. If the user or a
// second conversation has moved the draft, keep both results in the local Git graph.
export function editingTask(book) {
  const branch=book.git.current, parent=book.versions.at(-1).n;
  const before={project:active(book),pending:book.pending};
  let pending=book.pending,head=parent,latest,detached=false;
  const ownsHead=()=>!detached&&book.git.current===branch&&
    book.versions.at(-1).n===head&&book.pending===pending;
  const owns=()=>book.buffer==null&&ownsHead();
  function write(project,label) {
    latest=project;
    if(!owns()){
      // Another tab started typing while our first edit was staged. Preserve
      // its base and its buffer before routing the rest to a side branch.
      if(ownsHead()&&pending&&pending!==before.pending)commitWorkingCopy(book,false);
      detached=true;
      return false;
    }
    preserveDraft(book,before);
    head=book.versions.at(-1).n;
    stage(book,project,label);
    pending=book.pending;
    if(pending)pending.needsCheck=true;
    return true;
  }
  function protect(passed) {
    if(!latest||owns()||sameProject(latest,before.project)||sameProject(latest,active(book)))return;
    const name='并行修改-'+newID().slice(0,10);
    const side={...book,pending:null,buffer:null};
    createBranch(side,name,parent);
    // Do not duplicate the parent conversation or a chat-specific permission.
    delete side.git.branches.find(b=>b.name===name).workspace;
    if(before.pending){
      stage(side,before.project,'并行修改前的草稿');
      accept(side);
    }
    stage(side,latest,'并行任务的结果');
    if(side.pending)side.pending.needsCheck=!passed;
    accept(side,passed?'并行任务 · 已通过检查':'并行任务 · 待复核');
    switchBranch(side,book.git.current);
    book.git=side.git;
    // All branches allocate from one revision sequence. Retain the pending
    // object so its running owner still recognises it after the side commit.
    if(book.pending)book.pending.n=book.git.commits.at(-1).n+1;
    return name;
  }
  // Commit once per run, including a stopped or failed run with useful edits.
  // Checks describe the result but never block saving the working copy.
  function complete(verified){
    if(!latest||!ownsHead()||!book.pending||sameProject(before.project,latest))return null;
    const entry=commitWorkingCopy(book,verified);
    head=entry.n;
    pending=null;
    return entry;
  }
  return {before,write,owns,protect,complete,get modified(){return !!latest}};
}

function commitWorkingCopy(book,verified){
  const copy={...book,buffer:null,pending:{...book.pending,needsCheck:!verified}};
  const entry=accept(copy,verified?'助手修改课件 · 检查通过':book.pending.label);
  book.git=copy.git;
  book.versions=copy.versions;
  book.pending=null;
  return entry;
}

// A previous release or an interrupted autosave may have left an agent's
// draft on disk. Never consume a manual edit or an active writer's draft.
export function recoverAssistantDraft(book){
  if(!book.pending?.chatID)return false;
  const chat=book.workspace?.chats.find(c=>c.id===book.pending.chatID);
  const message=chat?.items.findLast(m=>m.role==='assistant');
  const version=commitWorkingCopy(book,false);
  if(message&&!message.version)message.version=version.n;
  return true;
}
export function transcript(blocks,cap=80000) {
  const rows=[];
  for(const b of Array.isArray(blocks)?blocks:[]){
    if(!b||typeof b.text!=='string'||!b.text.trim())continue;
    const remaining=cap-b.text.length;
    rows.push({afterStep:Number.isSafeInteger(b.afterStep)?Math.max(0,b.afterStep):0,kind:b.kind==='summary'?'summary':'text',agent:String(b.agent||'').slice(0,42),
      ...(Number.isSafeInteger(b.order)&&b.order>0?{order:b.order}:{}),
      text:remaining<0?b.text.slice(0,cap)+'\n（此处之后的内容未存入历史）':b.text});
    if(remaining<=0||rows.length>=128)break;
    cap=remaining;
  }
  return rows;
}

// 为正在运行的任务提供「首次优雅停止 + 超时/二次点击强制脱困」保险：
// 即使底层网络或原生桥接异常挂死，也绝不允许 jobs 泄漏把界面永久锁死在「生成中」。
export function createRunStopper({
  job,
  jobs,
  chatID,
  token,
  graceMs = 2500,
  onAbort = null,
  onNativeStop = null,
  onBeforeDelete = null,
  onForceRelease = null
}) {
  let graceTimer = null;
  let forceReleased = false;
  let stopRequested = false;

  const cancelGraceTimer = () => {
    if (graceTimer != null) {
      clearTimeout(graceTimer);
      graceTimer = null;
    }
  };

  const forceRelease = () => {
    cancelGraceTimer();
    if (forceReleased || job.settled) return false;
    forceReleased = true;
    job.settling = true;
    job.settled = true;
    try { onBeforeDelete?.(); } catch {}
    if (jobs.get(chatID) === job) jobs.delete(chatID);
    try { onForceRelease?.(); } catch {}
    return true;
  };

  const stop = () => {
    if (job.settled) {
      if (jobs.get(chatID) === job) jobs.delete(chatID);
      return;
    }
    const repeated = stopRequested;
    stopRequested = true;
    job.stopRequested = true;
    try { token.abort(); } catch {}
    try { onAbort?.(); } catch {}
    try { Promise.resolve(onNativeStop?.()).catch(() => {}); } catch {}
    if (repeated) {
      forceRelease();
      return;
    }
    if (graceTimer == null && Number.isFinite(graceMs) && graceMs > 0) {
      graceTimer = setTimeout(() => {
        graceTimer = null;
        if (!job.settled && jobs.get(chatID) === job) forceRelease();
      }, graceMs);
    }
  };

  return {
    stop,
    cancelGraceTimer,
    forceRelease,
    get forceReleased() { return forceReleased; }
  };
}

// 三段式铁壁结算：任意一步抛错或超时都绝不阻断最终的 jobs 释放与 UI 状态恢复。
export async function settleJobLifecycle({
  job,
  jobs,
  chatID,
  cancelGraceTimer = null,
  wasForceReleased = () => false,
  beforeCleanup = null,
  cleanupSteps = [],
  onCleanupError = null,
  guaranteeRelease = null
}) {
  job.settling = true;
  try { cancelGraceTimer?.(); } catch {}
  try {
    try { beforeCleanup?.(); } catch (err) { onCleanupError?.(err); }
    for (const step of cleanupSteps) {
      if (typeof step !== 'function') continue;
      try { await step(); }
      catch (err) { onCleanupError?.(err); }
    }
  } finally {
    job.settled = true;
    try { cancelGraceTimer?.(); } catch {}
    const replaced = jobs.has(chatID) && jobs.get(chatID) !== job;
    if (!replaced && jobs.get(chatID) === job) jobs.delete(chatID);
    if (!wasForceReleased() && !replaced) {
      try { guaranteeRelease?.(); } catch (err) { onCleanupError?.(err); }
    }
  }
}

// 排队续发调度器：仅当任务正常结束（!aborted）且因 busy==='file' 延后时才登记 deferredFollowUpChats，
// 确保手动停止后留在队列中的待发消息，绝不会在后续「保留版本/撤回/导出/切换对话」等任意 fileOperation 结束时意外发出。
export function createFollowUpScheduler({
  followUpQueues,
  jobs,
  getBusy,
  isLeaving = () => false,
  getBook,
  getChatID,
  canSubmitNow,
  onDispatch
}) {
  const deferredFollowUpChats = new Set();
  const pendingMicrotasks = new Map();

  const clearDeferred = chatID => {
    if (!chatID) return;
    deferredFollowUpChats.delete(chatID);
    pendingMicrotasks.delete(chatID);
  };

  const schedule = ({
    targetOwner = getBook(),
    targetChatID = getChatID(),
    aborted = false,
    canSubmit = canSubmitNow()
  } = {}) => {
    if (!targetChatID) return;
    if (aborted || !canSubmit || !targetOwner || !followUpQueues.list(targetChatID).length) {
      clearDeferred(targetChatID);
      return;
    }
    if (getBusy() === 'file') {
      pendingMicrotasks.delete(targetChatID);
      deferredFollowUpChats.add(targetChatID);
      return;
    }
    const token = Symbol('follow-up');
    pendingMicrotasks.set(targetChatID, token);
    queueMicrotask(() => {
      if (pendingMicrotasks.get(targetChatID) !== token) return;
      pendingMicrotasks.delete(targetChatID);
      if (isLeaving() || getBook() !== targetOwner || getChatID() !== targetChatID || !canSubmitNow()) {
        return;
      }
      if (jobs.has(targetChatID) || !followUpQueues.list(targetChatID).length) {
        deferredFollowUpChats.delete(targetChatID);
        return;
      }
      if (getBusy() === 'file') {
        deferredFollowUpChats.add(targetChatID);
        return;
      }
      if (getBusy()) return;
      deferredFollowUpChats.delete(targetChatID);
      const nextItem = followUpQueues.shiftNext(targetChatID, {
        aborted: false,
        leaving: isLeaving(),
        canSubmit: canSubmitNow()
      });
      if (!nextItem) return;
      onDispatch(nextItem, targetChatID);
    });
  };

  const onFileOperationFinished = () => {
    const activeChatID = getChatID();
    const shouldResume = !getBusy() && !!activeChatID && deferredFollowUpChats.delete(activeChatID);
    deferredFollowUpChats.clear();
    if (shouldResume) {
      schedule({
        targetOwner: getBook(),
        targetChatID: activeChatID,
        aborted: false,
        canSubmit: canSubmitNow()
      });
    }
  };

  return {
    schedule,
    onFileOperationFinished,
    clearDeferred,
    hasDeferred: chatID => deferredFollowUpChats.has(chatID)
  };
}
