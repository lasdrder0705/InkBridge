/*!
 * DSH Go's SessionsDrawer._showOwnedActions, showMoveToFolderSheet and
 * SessionDeleteTile adapted for the WebKit editor on 2026-12-26. AGPL-3.0.
 * https://github.com/ccch1mneyyy/dsh-Go/tree/9a2c6fe1f1323c2e1cf013cd44e453a0ef8190f2/app/lib/ui/shell
 * Here an archive only hides a conversation. It never cancels its tools.
 */
import {btn,box,el,input,field} from '../ui.js';
import {conversationTitleLimit} from '../workspaces.js';

export function conversationMenu({
  book,
  chat,
  modal,
  close,
  saveSoon,
  refresh,
  choose,
  remove,
  busy,
  allFolders=[],
  applyChanges=null,
  isActive=null,
  isAvailable=null,
  deleteProject=null
}){
  const active=isActive||(()=>book?.workspace?.activeChat===chat.id);
  const available=isAvailable||(()=>!!book?.workspace?.chats?.includes(chat));
  const removable=()=>available()&&!active()&&!busy&&!(chat.items?.some(m=>m.status==='busy'));
  const back=()=>btn('返回',show,'quiet','back');
  function row(action,title,glyph,run){
    const item=btn(title,run,'menu-item',glyph);
    item.dataset.chatAction=action;
    return item;
  }
  async function update(changes){
    if(!available())throw new Error('对话已更改，请重新打开列表。');
    if(applyChanges){
      await applyChanges(changes);
      close();
      if(changes.archived===false)await choose(chat.id);
      return refresh();
    }
    Object.assign(chat,changes);
    close();
    if(changes.archived&&active()){
      const next=book.workspace.chats.filter(c=>!c.archived).sort((a,b)=>b.updatedAt-a.updatedAt)[0];
      choose(next?.id??'new');
    }else if(changes.archived===false)choose(chat.id);
    saveSoon(0);
    return refresh();
  }
  function edit(title,label,value,max,save,previous=show){
    const control=input(value,label);
    control.maxLength=max;
    const apply=btn('保存',()=>save(control.value.trim()),'primary');
    control.oninput=()=>{apply.disabled=!control.value.trim()};
    control.oninput();
    control.onkeydown=e=>{
      if(e.key==='Enter'&&!e.isComposing){e.preventDefault();apply.click()}
    };
    modal(title,[field(label,control)],[btn('返回',previous,'quiet','back'),apply]);
    control.focus();control.select();
  }
  function confirmDelete(){
    if(!removable())return;
    modal('删除对话？',[
      el('p','dialog-text','将永久删除「'+chat.name+'」的本机对话记录。课件和已保存的版本会保留。')
    ],[btn('取消',show),btn('删除对话',async()=>{
      // Recheck the live selection and the exact object after the confirmation.
      if(!removable())throw new Error('对话状态已变化，请重新打开列表。');
      await remove(chat.id);
      close();
      if(!applyChanges)saveSoon(0);
      await refresh();
    },'danger')]);
  }
  function confirmDeleteProject(){
    if(!deleteProject?.canDelete||busy)return;
    modal('删除独立课件草稿？',[
      el('p','dialog-text','将永久删除本机独立草稿「'+deleteProject.name+'」及其全部对话和版本。已放入笔记的课件不受影响。')
    ],[btn('取消',show),btn('删除草稿',async()=>{
      if(!deleteProject?.canDelete||busy)throw new Error('草稿状态已变化，请重新打开列表。');
      await deleteProject.remove();
      close();
      await refresh();
    },'danger')]);
  }
  function show(){
    const list=box('command-list conversation-actions',
      row('pin',chat.pinned?'取消置顶':'置顶','presets',()=>update({pinned:!chat.pinned})),
      row('rename','重命名','compose',()=>edit('重命名对话','对话名称',chat.name,conversationTitleLimit,
        name=>update({name,customName:true}))),
      row('unread',chat.unread?'标为已读':'标为未读',chat.unread?'tick':'chat',()=>update({unread:!chat.unread})),
      row('archive',chat.archived?'恢复并打开':'归档',chat.archived?'undo':'context',
        ()=>update({archived:!chat.archived}))
    );
    if(removable()){
      const item=row('delete','删除对话','trash',confirmDelete);
      item.classList.add('danger-link');
      list.append(item);
    }
    if(deleteProject?.canDelete&&!busy){
      const item=row('delete-project','删除独立课件草稿','trash',confirmDeleteProject);
      item.classList.add('danger-link');
      list.append(item);
    }
    modal(chat.name,[list],[]);
  }
  show();
}
