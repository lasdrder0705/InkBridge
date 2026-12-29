import {test} from 'node:test';
import assert from 'node:assert/strict';
import {runTask} from '../src/agent.js';
import {accessFor} from '../src/development.js';
import {editingTask,recoverAssistantDraft} from '../src/jobs.js';
import {createBranch,getCommit,switchBranch} from '../src/localgit.js';
import {notebookActivity,openNotebook} from '../src/notebook.js';
import {fromHTML} from '../src/project.js';
import {accept,active,decodeBook,encodeBook,isUntouchedBlank,newBook,restore,stage} from '../src/revisions.js';
import {blankHTML} from '../src/example.js';
import {attachWorkspace,currentChat,newChat,restoreConversation,syncWorkspace} from '../src/workspaces.js';

const doc=title=>fromHTML('课件.html','<html><body><h1>'+title+'</h1></body></html>');
function original(){
  const book=newBook(doc('初稿'));
  attachWorkspace(book);
  return book;
}
function reopen(book){
  syncWorkspace(book);
  const loaded=decodeBook(encodeBook(book),book.id);
  attachWorkspace(loaded);
  return loaded;
}
function undo(book){
  const entry=book.versions.at(-1);
  restore(book,entry.parents[0]);
  accept(book,'撤回助手版本 '+entry.n);
}

function start(jobs,owner,name){
  const chat=currentChat(owner);
  chat.name=name;
  const job={owner,chat,stop:()=>assert.fail('返回不能停止任务')};
  jobs.set(chat.id,job);
  return job;
}

function card(job,count,resumable=false){
  return {name:job.owner.name,title:job.chat.name,draftID:job.owner.id,chatID:job.chat.id,count,resumable};
}

test('每稿只保存一次，收起优先当前任务，完成后定位余下对话并保留先前失败',async()=>{
  const a=original(),b=original(),jobs=new Map(),events=[];
  a.name='课件甲';b.name='课件乙';
  const first=start(jobs,a,'同课件任务');
  newChat(a,null,true);
  const focus=start(jobs,a,'当前任务'),last=start(jobs,b,'最新任务');
  const activity=notebookActivity({jobs,persist:owners=>events.push([...owners]),canResume:()=>true,
    notify:(method,args)=>events.push([method,args])});
  await Promise.all([activity.minimize(a),activity.minimize(a)]);
  assert.deepEqual(events,[[a,b],['inkMinimize',card(focus,3)]]);
  assert.equal(jobs.size,3);
  await activity.finished(first,true,true);
  await activity.finished(focus,false,true);
  await activity.finished(last,false,true);
  assert.deepEqual(events.slice(2),[card(focus,2),card(last,1),card(last,0,true)].map(data=>['inkActivity',{...data,needsReview:true}]));
  assert.deepEqual(activity.resume(),{owner:b,chatID:last.chat.id});
  assert.equal(activity.active,false);
  assert.equal(activity.resume(),undefined);
});

test('当前页无任务时恢复最后启动的对话，即使保存期间该课件已运行完毕',async()=>{
  const viewing=original(),a=original(),b=original(),jobs=new Map(),events=[];
  b.name='另一份课件';
  const first=start(jobs,a,'原任务'),last=start(jobs,b,'最近任务');
  newChat(b,null,true);
  let release;
  const gate=new Promise(resolve=>{release=resolve});
  const activity=notebookActivity({jobs,persist:owners=>{assert.deepEqual([...owners],[viewing,a,b]);return gate},
    notify:(method,args)=>events.push([method,args])});
  const pending=activity.minimize(viewing);
  await activity.finished(first,false,true);
  await activity.finished(last,false,true);
  assert.deepEqual(events,[]);
  release();await pending;
  const expected=card(last,0);
  assert.deepEqual(events,[['inkMinimize',expected],['inkActivity',{...expected,needsReview:false}]]);
  const target=activity.resume();
  assert.equal(target.owner,b);
  restoreConversation(target.owner,target.chatID);
  assert.equal(currentChat(b),last.chat);
});

test('正在运行的会话改变时，点开卡片立即定位到剩余任务',async()=>{
  const a=original(),b=original(),jobs=new Map(),events=[];
  const first=start(jobs,a,'先完成'),last=start(jobs,b,'仍在运行');
  const activity=notebookActivity({jobs,persist:()=>{},canResume:()=>true,
    notify:(method,args)=>events.push([method,args])});
  await activity.minimize(a);
  await activity.finished(first,false,true);
  assert.deepEqual(events.at(-1),['inkActivity',{...card(last,1),needsReview:false}]);
  assert.deepEqual(activity.resume(),{owner:b,chatID:last.chat.id});
  assert.equal(jobs.get(last.chat.id),last);
  await activity.finished(last,false,true);
  assert.equal(events.length,2);
});

test('仅当所有任务均已落盘且没有待处理输入时，才允许释放已收起编辑器',async()=>{
  for(const [saved,ready] of [[true,true],[false,true],[true,false],[undefined,true]]){
    const a=original(),b=original(),jobs=new Map(),events=[];
    const first=start(jobs,a,'先完成'),last=start(jobs,b,'后完成');
    let release;
    const gate=new Promise(resolve=>{release=resolve});
    const activity=notebookActivity({jobs,persist:()=>gate,canResume:()=>ready,
      notify:(method,args)=>events.push([method,args])});
    const pending=activity.minimize(a);
    await activity.finished(first,!saved,saved);
    await activity.finished(last,false,true);
    release();await pending;
    const expected=card(last,0,!!saved&&ready);
    assert.deepEqual(events,[['inkMinimize',expected],['inkActivity',{...expected,needsReview:!saved}]]);
  }
});

test('保存或宿主收起失败仍在原任务中，重新收起后立刻返回不会收到旧完成提醒',async()=>{
  const book=original(),jobs=new Map(),events=[];
  const job=start(jobs,book,'继续运行');
  let step=0,release;
  const gate=new Promise(resolve=>{release=resolve});
  const activity=notebookActivity({jobs,
    persist:()=>{if(!step++)throw new Error('保存失败')},
    notify:(method,args)=>{
      events.push([method,args]);
      if(step===2)throw new Error('收起失败');
      return gate;
    }});
  await assert.rejects(activity.minimize(book),/保存失败/);
  assert.equal(events.length,0);
  await assert.rejects(activity.minimize(book),/收起失败/);
  assert.equal(activity.active,false);
  assert.equal(jobs.get(job.chat.id),job);
  const hiding=activity.minimize(book);
  await Promise.resolve();
  assert.equal(activity.resume().chatID,job.chat.id);
  await activity.finished(job,true);
  release();await hiding;
  assert.deepEqual(events.map(([method])=>method),['inkMinimize','inkMinimize']);
});

test('书架打开指定聊天只读取目标草稿，跨分支定位，找不到目标时不改开别的课件',async t=>{
  const book=original(),target=currentChat(book),calls=[];
  book.messages.push({role:'user',text:'原任务'},{role:'assistant',status:'error',text:'任务已停止。'});
  target.unread=true;
  newChat(book,null,true);
  syncWorkspace(book);createBranch(book,'新分支');attachWorkspace(book);syncWorkspace(book);
  const payload=encodeBook(book);
  const doc=globalThis.document,host=globalThis.window;
  t.after(()=>{
    if(doc)globalThis.document=doc;else delete globalThis.document;
    if(host)globalThis.window=host;else delete globalThis.window;
  });
  globalThis.document={getElementById:()=>({classList:{add(){}},lastElementChild:{},setAttribute(){}})};
  globalThis.window={webkit:{messageHandlers:{lab:{postMessage:({method,args})=>{
    calls.push([method,args.id]);
    return payload;
  }}}}};
  const params={mode:'drafts',restoreID:book.id,restoreChatID:target.id};
  const {next,restoreChatID,showList}=await openNotebook(params);
  assert.equal(showList,undefined);
  attachWorkspace(next);
  restoreConversation(next,restoreChatID);
  assert.equal(currentChat(next).id,target.id);
  assert.equal(next.git.current,'main');
  assert.equal(currentChat(next).unread,false);
  assert.deepEqual(next.messages,target.items);
  assert.throws(()=>restoreConversation(next,'已移除的对话'),/对话/);
  assert.equal(currentChat(next).id,target.id);
  await assert.rejects(openNotebook({...params,restoreID:null}),/课件/);
  await assert.rejects(openNotebook({...params,restoreID:'其他稿件'}),/读取/);
  assert.deepEqual(calls,[['read',book.id],['read','其他稿件']]);
});

// Run the real SDK with local replies. Never call a network model or publish to a notebook.
for(const permission of ['workspace','full'])for(const result of ['通过','检查失败','手动停止']){
  test(permission+' · '+result+'后保存已有修改，重开可撤回到修改前的手稿',async()=>{
    const book=original(),access=accessFor(book,{permission});
    stage(book,doc('上次手写'),'手动编辑源码');
    const task=editingTask(book),token=new AbortController();
    const chat=currentChat(book);
    const answer={role:'assistant',text:'修改标题',status:'busy'};
    chat.items.push(answer);
    let requests=0,checks=0;
    const job=runTask({
      prompt:'修改标题',project:active(book),config:{provider:'openai',model:'local'},
      automatic:access.automatic,readOnly:access.readOnly,signal:token.signal,
      transmit:async()=>{
        const edit=++requests===1;
        const message={role:'assistant',content:edit?null:'完成'};
        if(edit)message.tool_calls=[{id:'write',type:'function',function:{name:'replace_text',
          arguments:JSON.stringify({changes:[{before:'上次手写',after:'助手的修改'}]})}}];
        return {status:200,body:JSON.stringify({id:'test',model:'local',created:0,
          choices:[{index:0,message,finish_reason:edit?'tool_calls':'stop'}]})};
      },
      onChange(project){
        assert.ok(task.write(project,'助手修改课件'));
        book.pending.chatID=chat.id;
        if(result==='手动停止')token.abort();
      },
      runTests:async(_,o)=>{checks++;return {...o,ok:result==='通过',checks:[],errors:[],warnings:[]}},
      onReport(r){if(book.pending)book.pending.needsCheck=!r.ok}
    });
    if(result==='手动停止'){
      await assert.rejects(job,/停止|abort/i);
      assert.equal(checks,0);
    }else{
      const response=await job;
      assert.ok(checks>0);
      assert.equal(response.report.ok,result==='通过');
    }
    assert.equal(task.protect(result==='通过'),undefined);
    answer.version=task.complete(result==='通过').n;
    answer.status=result==='通过'?'ok':'error';
    assert.equal(task.complete(result==='通过'),null);
    const saved=reopen(book);
    assert.equal(saved.pending,null);
    assert.equal(active(saved).source,doc('助手的修改').source);
    assert.equal(getCommit(saved).needsCheck,result!=='通过');
    assert.equal(currentChat(saved).items.at(-1).version,getCommit(saved).n);
    undo(saved);
    const restored=reopen(saved);
    assert.equal(active(restored).source,doc('上次手写').source);
    assert.equal(getCommit(restored,answer.version).project.source,doc('助手的修改').source);
    assert.equal(getCommit(restored,1).project.source,doc('初稿').source);
  });
}

test('重开中断草稿时只恢复发起对话的助手改动，保留先前手稿且不会重复提交',()=>{
  const book=original();
  stage(book,doc('手稿'),'手动编辑');
  const first=currentChat(book);
  first.items.push({role:'assistant',text:'运行中',status:'busy'});
  const task=editingTask(book);
  task.write(doc('中途修改'),'助手修改课件');
  book.pending.chatID=first.id;
  newChat(book,null,true);
  const saved=reopen(book);
  assert.ok(recoverAssistantDraft(saved));
  assert.equal(saved.pending,null);
  assert.equal(getCommit(saved).needsCheck,true);
  assert.equal(active(saved).source,doc('中途修改').source);
  const originalChat=saved.workspace.chats.find(chat=>chat.id===first.id);
  assert.equal(originalChat.items.at(-1).version,getCommit(saved).n);
  assert.equal(originalChat.items.at(-1).status,'error');
  assert.deepEqual(currentChat(saved).items,[]);
  assert.equal(recoverAssistantDraft(reopen(saved)),false);
  undo(saved);
  assert.equal(active(saved).source,doc('手稿').source);
});

test('并发改稿后保留各自结果，手动停止的分支仍可撤回，主任务可继续写入',()=>{
  const book=original();
  stage(book,doc('共同手稿'),'手动编辑');
  const first=editingTask(book),other=editingTask(book);
  assert.ok(first.write(doc('先改'),'任务甲'));
  assert.equal(other.write(doc('后改'),'任务乙'),false);
  const branch=other.protect(false);
  assert.match(branch,/^并行修改-/);
  assert.equal(other.complete(false),null);
  assert.equal(reopen(book).pending.n,book.git.commits.at(-1).n+1);
  assert.ok(first.write(doc('最终'),'任务甲'));
  book.pending.needsCheck=false;
  first.complete(true);
  const loaded=reopen(book);
  assert.equal(active(loaded).source,doc('最终').source);
  switchBranch(loaded,branch);
  assert.equal(active(loaded).source,doc('后改').source);
  assert.equal(getCommit(loaded).needsCheck,true);
  undo(loaded);
  assert.equal(active(loaded).source,doc('共同手稿').source);
  switchBranch(loaded,'main');
  assert.equal(active(loaded).source,doc('最终').source);
});

test('未预览的手动输入与人工候选稿不被自动恢复或任务覆盖',()=>{
  const book=original();
  stage(book,doc('手稿'),'手动编辑');
  assert.equal(recoverAssistantDraft(book),false);
  const task=editingTask(book);
  book.buffer='<html><body>未完成';
  assert.equal(task.write(doc('模型结果'),'助手修改课件'),false);
  const branch=task.protect(true);
  const loaded=reopen(book);
  assert.equal(recoverAssistantDraft(loaded),false);
  assert.equal(loaded.buffer,book.buffer);
  assert.equal(loaded.pending.project.source,doc('手稿').source);
  const side=loaded.git.branches.find(b=>b.name===branch);
  assert.equal(getCommit(loaded,side.head).project.source,doc('模型结果').source);
});

test('另一对话开始手动输入后，原任务停止仍保存此前修改并标记待复核，输入区保持原样',()=>{
  const book=original(),owner=currentChat(book),task=editingTask(book);
  assert.ok(task.write(doc('助手写入'),'修改课件'));
  book.pending.chatID=owner.id;
  // An early test passed, but the user stopped the task before its final checks.
  book.pending.needsCheck=false;
  const second=newChat(book,null,true);
  const manual='<html>还没写完';
  book.buffer=manual;
  assert.equal(task.owns(),false);
  assert.equal(task.protect(false),undefined);
  const saved=task.complete(false);
  assert.equal(saved.needsCheck,true);
  assert.equal(book.buffer,manual);
  const loaded=reopen(book);
  assert.equal(loaded.pending,null);
  assert.equal(loaded.buffer,manual);
  assert.equal(currentChat(loaded).id,second.id);
  assert.equal(loaded.git.branches.length,1);
  assert.equal(active(loaded).source,doc('助手写入').source);
  assert.equal(getCommit(loaded).needsCheck,true);
});

test('mode=resume 优先续接历史对话，无历史时才打开未落盘的空白新课件',async t=>{
  const linkedBook=original(),linkedChat=currentChat(linkedBook);
  linkedBook.name='三角函数.html';
  linkedChat.name='绘制正弦图像';
  linkedBook.messages.push({role:'user',text:'画正弦函数'},{role:'assistant',text:'已完成',status:'ok'});
  syncWorkspace(linkedBook);
  const payload=encodeBook(linkedBook);
  const docGlobal=globalThis.document,winGlobal=globalThis.window;
  t.after(()=>{
    if(docGlobal)globalThis.document=docGlobal;else delete globalThis.document;
    if(winGlobal)globalThis.window=winGlobal;else delete globalThis.window;
  });
  globalThis.document={getElementById:()=>({classList:{add(){}},lastElementChild:{},setAttribute(){}})};
  let modeData={list:[],conversations:[]};
  globalThis.window={webkit:{messageHandlers:{lab:{postMessage:({method,args})=>{
    if(method==='listConversations')return modeData.conversations;
    if(method==='list')return modeData.list;
    if(method==='read'&&args.id===linkedBook.id)return payload;
    throw new Error('找不到草稿');
  }}}}};

  // 1. 原生已返回 autoResume + restoreID 时直接恢复
  const direct=await openNotebook({mode:'resume',restoreID:linkedBook.id,restoreChatID:linkedChat.id,autoResume:true});
  assert.equal(direct.next.id,linkedBook.id);
  assert.equal(direct.restoreChatID,linkedChat.id);
  assert.equal(direct.autoResume,true);
  assert.equal(direct.fresh,false);

  // 2. autoResume 目标损坏时自动回退到 listConversations 中的下一条未归档对话
  modeData={
    conversations:[
      {id:'archived-1',projectID:'broken',archived:true},
      {id:linkedChat.id,projectID:linkedBook.id,archived:false,linked:true}
    ],
    list:[{id:linkedBook.id,name:linkedBook.name,linked:true}]
  };
  const fallback=await openNotebook({mode:'resume',restoreID:'broken',restoreChatID:'missing',autoResume:true});
  assert.equal(fallback.next.id,linkedBook.id);
  assert.equal(fallback.restoreChatID,linkedChat.id);

  // 3. 磁盘完全无项目时打开空白画布，且标记为未落盘空白稿
  modeData={conversations:[],list:[]};
  const empty=await openNotebook({mode:'resume'});
  assert.equal(empty.fresh,false);
  assert.equal(empty.next.name,'新课件.html');
  assert.equal(isUntouchedBlank(empty.next),true);
});

test('空白新课件仅在首次真实交互、编辑或显式保存后才允许落盘，不误伤已落盘历史文件',()=>{
  const blank=newBook(fromHTML('新课件.html',blankHTML),'空白课件',{blank:true});
  attachWorkspace(blank);
  assert.equal(isUntouchedBlank(blank),true);

  // 仅打开、切换标签不变更状态
  const withMessage=newBook(fromHTML('新课件.html',blankHTML),'空白课件',{blank:true});
  attachWorkspace(withMessage);
  withMessage.messages.push({role:'user',text:'做一个几何课件'});
  assert.equal(isUntouchedBlank(withMessage),false);

  const withBuffer=newBook(fromHTML('新课件.html',blankHTML),'空白课件',{blank:true});
  attachWorkspace(withBuffer);
  withBuffer.buffer='<!doctype html><h1>手动编辑</h1>';
  assert.equal(isUntouchedBlank(withBuffer),false);

  const withAsset=newBook(fromHTML('新课件.html',blankHTML),'空白课件',{blank:true});
  attachWorkspace(withAsset);
  const edited={...active(withAsset),assets:[{id:'a1',name:'a.png',mime:'image/png',url:'data:image/png;base64,AA=='}]};
  stage(withAsset,edited,'添加图片');
  assert.equal(isUntouchedBlank(withAsset),false);

  const namedBlank=newBook(fromHTML('勾股定理.html',blankHTML),'空白课件',{blank:true});
  attachWorkspace(namedBlank);
  assert.equal(isUntouchedBlank(namedBlank),false);

  // 从磁盘读回的历史空白文件 persisted === true，绝不阻止保存或触发清理
  syncWorkspace(blank);
  const fromDisk=decodeBook(encodeBook(blank),blank.id);
  attachWorkspace(fromDisk);
  assert.equal(fromDisk.persisted,true);
  assert.equal(isUntouchedBlank(fromDisk),false);
});

test('手写源码与后台持续写入交错时，两份自动版本都保留，手写缓冲区不被覆盖',()=>{
  const book=original(),task=editingTask(book);
  task.write(doc('首次写入'),'修改');
  book.pending.chatID=currentChat(book).id;
  book.buffer='正在打字';
  assert.equal(task.write(doc('最终写入'),'修改'),false);
  const branch=task.protect(true);
  const saved=reopen(book);
  assert.equal(saved.buffer,'正在打字');
  assert.equal(saved.pending,null);
  assert.equal(active(saved).source,doc('首次写入').source);
  const side=saved.git.branches.find(b=>b.name===branch);
  assert.equal(getCommit(saved,side.head).project.source,doc('最终写入').source);
});
