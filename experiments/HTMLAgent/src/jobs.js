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
