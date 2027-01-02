// Only the trusted editor chooses a policy. None of these settings are model arguments.
import {isBypassMode,isAutoApprovablePermission} from './dsh-go/modes.js';
import {accept} from './revisions.js';
import {failedCheck} from './development-progress.js';

export const permissions={read:'只读',workspace:'工作区',full:'完全权限'};
export function accessFor(book,prefs) {
  const chat=book?.workspace?.activeChat;
  const override=prefs.chatAccess?.find(row=>row.id===chat);
  const setting=override?.permission??prefs.permission;
  const mode=Object.hasOwn(permissions,setting)?setting:'workspace';
  const automatic=isBypassMode(mode==='full'?'full-access':mode)&&isAutoApprovablePermission({requestId:chat||'default',toolName:'HTML'});
  return {mode,automatic,readOnly:mode==='read',local:!!override,
    online:mode==='full'&&(override?.online??prefs.online)===true};
}
export function accessChanges(prefs,id,permission,online,scope) {
  if(!Object.hasOwn(permissions,permission)||!id)throw new Error('无法设置当前对话的权限。');
  const entries=prefs.chatAccess.filter(row=>row.id!==id);
  const setting={permission,online:permission==='full'&&online===true};
  if(scope==='chat')return {chatAccess:[...entries,{id,...setting}]};
  return {...setting,chatAccess:scope==='all'?[]:entries};
}
export const targets=[[1194,834]];
export function canFinalize({access,plan,stopped,reports,signal}) {
  return access.automatic&&!plan&&!stopped&&!signal?.aborted&&reports.length>0&&
    !reports.some(failedCheck);
}

// Create the parent before staging the first edit, including a change back to
// the original or an interrupted task. Never commit a draft just for reading it.
export function preserveDraft(book,before) {
  if(before.pending&&book.pending===before.pending)accept(book,'自动修改前的草稿');
}
export function finishGoal(goal) {
  if(!goal||goal.status!=='active'||goal.items.some(i=>i.status==='todo'))return false;
  for(const item of goal.items)item.status='done';
  goal.status='done';
  return true;
}

export function finalAnswerText({ text, changed, incomplete, criticPassed, blocking, plan, readOnly }) {
  if (!plan && !readOnly && (blocking || incomplete || criticPassed === false)) {
    return changed ? '已修改工作副本，当前版本尚未通过全部验收。' : '当前版本尚未通过全部验收，未确认完成。';
  }
  return text;
}
