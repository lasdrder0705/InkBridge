import test from 'node:test';
import assert from 'node:assert/strict';
import {conversationMenu} from '../src/dsh-go/conversations.js';
import {sessionsDrawer,sortHtmlFolderNodes,HTML_SORT_STORAGE_KEY} from '../src/dsh-go/drawer.js';
import {fromHTML} from '../src/project.js';
import {newBook,decodeBook,encodeBook} from '../src/revisions.js';
import {attachWorkspace,currentBranch,currentChat,syncWorkspace,newChat,selectChat,deleteChat} from '../src/workspaces.js';
import {createBranch,switchBranch} from '../src/localgit.js';

function fresh(){
  const book=newBook(fromHTML('测试.html','<!doctype html><h1>消息</h1>'));
  attachWorkspace(book);
  return book;
}
function restart(book){
  syncWorkspace(book);
  const restored=decodeBook(encodeBook(book),book.id);
  attachWorkspace(restored);
  return restored;
}

test('旧对话默认未归档，异常标记与错误耗时不会被当成有效数据',()=>{
  const book=fresh();
  currentBranch(book).workspace={activeChat:'a',chats:[
    {id:'a',name:'旧对话',items:[{role:'user',text:'既有记录'}]},
    {id:'b',pinned:1,unread:'是',archived:'false',folder:{},items:[
      {role:'assistant',text:'报告',elapsedMs:-1,metrics:{steps:2,tools:-1,input:'1',output:1.2,other:4},
        steps:[{id:1,name:'run_browser',title:'测试',status:'ok',startedMs:'9',elapsedMs:-1}]}
    ]}
  ]};
  attachWorkspace(book);
  const [a,b]=book.workspace.chats;
  for(const chat of [a,b])assert.deepEqual([chat.archived,chat.pinned,chat.unread,chat.folder],[false,false,false,'']);
  assert.equal(book.messages[0].text,'既有记录');
  assert.deepEqual(b.items[0].metrics,{steps:2});
  assert.equal(b.items[0].elapsedMs,undefined);
  assert.equal(b.items[0].steps[0].elapsedMs,undefined);
  assert.equal(b.items[0].steps[0].startedMs,undefined);
});

test('分支、重启保留对话状态、耗时和计数，分叉不复制置顶等设置',()=>{
  let book=fresh();
  const original=currentChat(book);
  Object.assign(original,{folder:'作业',pinned:true,unread:true,archived:true,name:'新对话',customName:true});
  const metrics={steps:3,tools:0,input:245,output:350};
  book.messages.push({role:'user',text:'不要覆盖我的标题'},
    {role:'assistant',text:'已完成',elapsedMs:830.5,metrics,steps:[
      {id:1,title:'检查',name:'run_browser',status:'ok',startedMs:0,elapsedMs:731}
    ]});
  const fork=newChat(book,1);
  assert.deepEqual([fork.archived,fork.pinned,fork.unread,fork.folder],[false,false,false,'']);
  fork.items[1].metrics.steps=4;
  book=restart(book);
  const saved=book.workspace.chats.find(c=>c.id===original.id);
  assert.deepEqual([saved.name,saved.archived,saved.pinned,saved.unread,saved.folder],['新对话',true,true,true,'作业']);
  const reply=saved.items[1];
  assert.deepEqual(reply.metrics,metrics);
  assert.deepEqual([reply.elapsedMs,reply.steps[0].startedMs,reply.steps[0].elapsedMs],[830.5,0,731]);
  createBranch(book,'副本');attachWorkspace(book);
  const copy=book.workspace.chats.find(c=>c.folder==='作业');
  assert.notEqual(copy.id,saved.id);
  copy.folder='复习';syncWorkspace(book);
  switchBranch(book,'main');attachWorkspace(book);selectChat(book,saved.id);
  assert.equal(currentChat(book).folder,'作业');
  assert.equal(currentChat(book).unread,false);
});

// Only the UI primitives used by this sheet. Exercise the actual menu handlers,
// including the second tap on a confirmation and the return from nested sheets.
function menu(t,book){
  function element(tag){
    return {tag,children:[],dataset:{},classList:{add(){}},setAttribute(){},focus(){},select(){},
      append(...nodes){this.children.push(...nodes)},
      addEventListener(name,fn){this[name]=fn}};
  }
  const saved=globalThis.document;
  globalThis.document={createElement:element,createElementNS:(_,tag)=>element(tag)};
  t.after(()=>{if(saved)globalThis.document=saved;else delete globalThis.document});
  let body,actions;
  return {
    open(chat,busy=false){
      conversationMenu({book,chat,busy,modal:(_,nodes,buttons)=>{body=nodes;actions=buttons},
        close(){},saveSoon:()=>syncWorkspace(book),refresh(){},
        choose:id=>id==='new'?newChat(book):selectChat(book,id),remove:id=>deleteChat(book,id)});
    },
    row:key=>body[0].children.find(n=>n.dataset.chatAction===key),
    async click(key){await this.row(key).click()},
    async apply(text){
      if(text!=null){
        const control=body[0].children.find(n=>n.tag==='input');
        control.value=text;control.oninput();
      }
      await actions.at(-1).click();
    }
  };
}
test('单对话菜单可重命名、归档、恢复、置顶、标为未读，且不显示冲突的「移至文件夹」项',async t=>{
  const book=fresh(),ui=menu(t,book),a=currentChat(book);
  ui.open(a);
  assert.equal(ui.row('folder'),undefined,'「文件夹」保留给 HTML 项目文件夹，单对话菜单不应出现移至文件夹');
  await ui.click('archive');
  assert.notEqual(currentChat(book).id,a.id);
  assert.equal(a.archived,true);
  ui.open(a);await ui.click('archive');
  assert.equal(currentChat(book),a);
  assert.equal(a.archived,false);
  ui.open(a);await ui.click('rename');await ui.apply(' 课前练习 ');
  ui.open(a);await ui.click('pin');
  ui.open(a);await ui.click('unread');
  assert.deepEqual([a.name,a.pinned,a.unread],['课前练习',true,true]);
});
test('跨项目侧栏统一汇总全部历史对话、标记已放入笔记、支持搜索切换及管理独立草稿',async t=>{
  function makeEl(tag,id=''){
    const node={
      tag,id,className:'',textContent:'',value:'',title:'',hidden:false,
      dataset:{},children:[],options:[],
      classList:{
        set:new Set(),
        add(...cs){for(const c of cs)this.set.add(c);node.className=[...this.set].join(' ')},
        contains(c){return this.set.has(c)}
      },
      setAttribute(k,v){this[k]=v},
      getAttribute(k){return this[k]},
      append(...items){
        for(const item of items){
          if(item?.tag==='fragment')this.children.push(...item.children);
          else if(typeof item==='string')this.children.push({tag:'#text',className:'',textContent:item,children:[]});
          else if(item){this.children.push(item);if(tag==='select')this.options.push(item)}
        }
      },
      add(opt){this.children.push(opt);this.options.push(opt)},
      before(){},
      replaceChildren(...items){this.children=[];this.options=[];this.append(...items)},
      addEventListener(name,fn){this[name]=fn},
      querySelector(sel){if(sel==='.side-scroll')return sideScroll;return null},
      get childElementCount(){return this.children.length}
    };
    return node;
  }
  const byId={
    'chat-filter':makeEl('input','chat-filter'),
    'recent-chats':makeEl('div','recent-chats'),
    'recent-projects':makeEl('div','recent-projects'),
    sidebar:makeEl('aside','sidebar')
  };
  const sideScroll=makeEl('div');
  const filterAll=makeEl('button');filterAll.dataset.scope='all';
  const savedDoc=globalThis.document,savedOpt=globalThis.Option;
  globalThis.Option=function(text,value=''){return {tag:'option',textContent:text,value}};
  globalThis.document={
    getElementById:id=>byId[id],
    querySelectorAll:sel=>sel==='.chat-filters button'?[filterAll]:[],
    createElement:tag=>makeEl(tag),
    createElementNS:(_,tag)=>makeEl(tag),
    createDocumentFragment:()=>makeEl('fragment')
  };
  t.after(()=>{
    if(savedDoc)globalThis.document=savedDoc;else delete globalThis.document;
    if(savedOpt)globalThis.Option=savedOpt;else delete globalThis.Option;
  });

  const book=fresh(),localChat=currentChat(book);
  localChat.name='当前课件对话';
  localChat.updatedAt=Date.now()-1000;
  const switched=[],managedExternal=[];
  const remoteLinked={
    id:'chat-linked',projectID:'proj-linked',projectName:'圆锥曲线.html',
    linked:true,canDeleteProject:false,name:'椭圆焦半径推导',
    updatedAt:Date.now()-5000,pinned:true,archived:false,unread:false,
    folder:'解析几何',pending:false,messageCount:4,snippet:'推导焦半径公式'
  };
  const remoteDraft={
    id:'chat-draft',projectID:'proj-draft',projectName:'立体几何.html',
    linked:false,canDeleteProject:true,name:'二面角交互演示',
    updatedAt:Date.now()-9000,pinned:false,archived:false,unread:false,
    folder:'',pending:false,messageCount:2,snippet:'折叠平面演示二面角'
  };
  const drawer=sessionsDrawer({
    jump(){},manage(){},
    manageExternal:item=>managedExternal.push(item),
    selectConversation:(pid,cid)=>switched.push([pid,cid]),
    selectProject:pid=>switched.push([pid,null]),
    listProjects:async()=>[
      {id:book.id,name:book.name,linked:false},
      {id:'proj-linked',name:'圆锥曲线.html',linked:true},
      {id:'proj-draft',name:'立体几何.html',linked:false}
    ],
    listConversations:async()=>[remoteLinked,remoteDraft]
  });

  drawer.update(book,new Map());
  await drawer.reload();

  const textOf=node=>node.textContent+(node.children||[]).map(textOf).join(' ');
  const rows=byId['recent-chats'].children.filter(c=>c.className.includes('drawer-row'));
  assert.equal(rows.length,3);
  // 置顶项排在最前且显示「已放入笔记」标记
  assert.equal(rows[0].children[0].dataset.chat,'chat-linked');
  assert.match(textOf(rows[0]),/椭圆焦半径推导/);
  assert.match(textOf(rows[0]),/圆锥曲线\.html/);
  assert.match(textOf(rows[0]),/已放入笔记/);

  // 一键点击跨项目对话无缝切换对应 book 与 chatID
  await rows[0].children[0].click();
  assert.deepEqual(switched,[['proj-linked','chat-linked']]);

  // 点击跨项目行的「…」触发外部对话管理
  await rows[2].children[1].click();
  assert.equal(managedExternal.length,1);
  assert.equal(managedExternal[0].projectID,'proj-draft');
  assert.equal(managedExternal[0].canDeleteProject,true);

  // 搜索支持按关联课件文件名过滤
  byId['chat-filter'].value='立体几何';
  byId['chat-filter'].oninput();
  const filtered=byId['recent-chats'].children.filter(c=>c.className.includes('drawer-row'));
  assert.equal(filtered.length,1);
  assert.equal(filtered[0].children[0].dataset.chat,'chat-draft');
});

test('跨项目对话菜单支持删除独立草稿且对已放入笔记项目隐藏草稿删除项',async t=>{
  function element(tag){
    return {tag,children:[],dataset:{},classList:{add(){}},setAttribute(){},focus(){},select(){},
      append(...nodes){this.children.push(...nodes)},
      addEventListener(name,fn){this[name]=fn}};
  }
  const saved=globalThis.document;
  globalThis.document={createElement:element,createElementNS:(_,tag)=>element(tag)};
  t.after(()=>{if(saved)globalThis.document=saved;else delete globalThis.document});
  let body,actions,deletedProject=false;
  const openMenu=canDeleteProject=>conversationMenu({
    book:null,
    chat:{id:'c-remote',name:'外部对话',pinned:false,archived:false,unread:false,folder:''},
    busy:false,
    modal:(_,nodes,buttons)=>{body=nodes;actions=buttons},
    close(){},saveSoon(){},refresh(){},choose(){},remove(){},
    isActive:()=>false,isAvailable:()=>true,
    applyChanges:async()=>{},
    deleteProject:canDeleteProject?{name:'独立草稿.html',canDelete:true,remove:async()=>{deletedProject=true}}:null
  });
  openMenu(false);
  assert.equal(body[0].children.find(n=>n.dataset.chatAction==='delete-project'),undefined);
  assert.ok(body[0].children.find(n=>n.dataset.chatAction==='delete'));

  openMenu(true);
  const delProj=body[0].children.find(n=>n.dataset.chatAction==='delete-project');
  assert.ok(delProj);
  await delProj.click();
  assert.equal(deletedProject,false);
  await actions.at(-1).click();
  assert.equal(deletedProject,true);
});

test('禁止删除当前和运行中的对话，删除闲置对话需要确认且保留其他记录',async t=>{
  const book=fresh(),ui=menu(t,book),a=currentChat(book);
  ui.open(a);assert.equal(ui.row('delete'),undefined);
  book.messages.push({role:'user',text:'保留课件'});
  const b=newChat(book);
  ui.open(a,true);assert.equal(ui.row('delete'),undefined);
  ui.open(a);await ui.click('delete');
  assert.equal(book.workspace.chats.length,2);
  await ui.apply();
  assert.deepEqual(book.workspace.chats,[b]);
  assert.equal(book.git.commits.length,1);
});

test('IDE 项目文件夹树按「我的 HTML 项目 / AI 课件暂存」分组展示、支持跨文件夹搜索、新建对话与点击切换',async t=>{
  function makeEl(tag,id=''){
    const node={
      tag,id,className:'',textContent:'',value:'',title:'',hidden:false,
      dataset:{},children:[],options:[],
      classList:{
        set:new Set(),
        add(...cs){for(const c of cs)this.set.add(c);node.className=[...this.set].join(' ')},
        toggle(c,force){if(force===undefined)force=!this.set.has(c);if(force)this.set.add(c);else this.set.delete(c);node.className=[...this.set].join(' ');return force},
        contains(c){return this.set.has(c)}
      },
      setAttribute(k,v){this[k]=v},
      getAttribute(k){return this[k]},
      append(...items){
        for(const item of items){
          if(item?.tag==='fragment')this.children.push(...item.children);
          else if(typeof item==='string')this.children.push({tag:'#text',className:'',textContent:item,children:[]});
          else if(item)this.children.push(item);
        }
      },
      replaceChildren(...items){this.children=[];this.append(...items)},
      addEventListener(name,fn){this[name]=fn},
      querySelector(){return null},
      get childElementCount(){return this.children.length}
    };
    return node;
  }
  const byId={
    app:makeEl('div','app'),
    'chat-filter':makeEl('input','chat-filter'),
    'recent-chats':makeEl('div','recent-chats'),
    'recent-projects':makeEl('div','recent-projects'),
    sidebar:makeEl('aside','sidebar')
  };
  const filterAll=makeEl('button');filterAll.dataset.scope='all';
  const filterArchived=makeEl('button');filterArchived.dataset.scope='archived';
  const savedDoc=globalThis.document;
  globalThis.document={
    getElementById:id=>byId[id],
    querySelectorAll:sel=>sel==='.chat-filters button'?[filterAll,filterArchived]:[],
    createElement:tag=>makeEl(tag),
    createElementNS:(_,tag)=>makeEl(tag),
    createDocumentFragment:()=>makeEl('fragment')
  };
  t.after(()=>{if(savedDoc)globalThis.document=savedDoc;else delete globalThis.document});

  const book=fresh();
  book.notebookID='nb-01';
  currentChat(book).name='第一页排版优化';
  const openedFolders=[],newChatTargets=[];
  const drawer=sessionsDrawer({
    jump(){},manage(){},manageExternal(){},selectConversation(){},selectProject(){},
    hasLibraryFolders:()=>true,
    isLinked:owner=>owner===book,
    noteContext:()=>({notebookID:'nb-01',boundID:book.id}),
    openShelfFolder:(nb,cid)=>openedFolders.push([nb,cid]),
    newChatInFolder:node=>newChatTargets.push(node.notebookID||node.projectID),
    createDraft(){},
    listWorkspaceFolders:async()=>({
      htmlFolders:[
        {
          kind:'shelfHTML',notebookID:'nb-01',projectID:book.id,materialized:true,
          title:'圆锥曲线互动课件',entryFileName:'圆锥曲线互动课件.html',subjectName:'数学',
          hasInk:true,chatCount:1,chats:[]
        },
        {
          kind:'shelfHTML',notebookID:'nb-02',projectID:null,materialized:false,
          title:'电磁感应演示',entryFileName:'电磁感应演示.html',subjectName:'物理',
          hasInk:false,chatCount:0,chats:[]
        },
        {
          kind:'shelfHTML',notebookID:'nb-03',projectID:null,materialized:false,
          title:'   ',entryFileName:'反比例函数图像.html',subjectName:'数学',
          hasInk:false,chatCount:0,chats:[]
        }
      ],
      stagingFolders:[
        {
          kind:'staging',projectID:'stage-1',materialized:true,
          title:'随堂小测草稿',entryFileName:'随堂小测草稿.html',canDeleteProject:true,
          chatCount:1,chats:[{id:'c-stage',name:'生成选择题',updatedAt:Date.now()-5000,pinned:false,archived:false,unread:false,snippet:'添加三道选择题'}]
        }
      ]
    })
  });

  drawer.update(book,new Map());
  await drawer.reload();

  const walk=(node,pred,out=[])=>{
    if(pred(node))out.push(node);
    for(const c of node.children||[])walk(c,pred,out);
    return out;
  };
  const textOf=node=>node.textContent+(node.children||[]).map(textOf).join(' ');
  assert.equal(byId.app.classList.contains('folder-tree-mode'),true);
  const fullText=textOf(byId['recent-chats']);
  assert.match(fullText,/我的 HTML 项目/);
  assert.match(fullText,/AI 课件暂存/);
  assert.match(fullText,/圆锥曲线互动课件/);
  assert.match(fullText,/电磁感应演示/);
  assert.match(fullText,/反比例函数图像/);
  assert.match(fullText,/随堂小测草稿/);
  // 每个 HTML 文件夹节点必须带有非空 .folder-title
  const folderTitles=walk(byId['recent-chats'],n=>n.className.includes('folder-title')).map(n=>n.textContent);
  assert.deepEqual(folderTitles,['圆锥曲线互动课件','电磁感应演示','反比例函数图像','随堂小测草稿']);

  // 点击未实例化的书架 HTML 文件夹应触发 openShelfFolder('nb-02', null)
  const nb2Group=walk(byId['recent-chats'],n=>n.dataset?.notebook==='nb-02'&&n.className.includes('folder-group'))[0];
  assert.ok(nb2Group);
  const nb2OpenBtn=walk(nb2Group,n=>n.className.includes('folder-open-btn'))[0];
  await nb2OpenBtn.click();
  assert.deepEqual(openedFolders,[['nb-02',null]]);

  // 点击文件夹内联 + 应触发 newChatInFolder
  const nb2PlusBtn=walk(nb2Group,n=>n.className.includes('folder-new-chat'))[0];
  await nb2PlusBtn.click();
  assert.deepEqual(newChatTargets,['nb-02']);

  // 跨文件夹搜索：按暂存对话摘要过滤，仅展示命中的暂存文件夹
  byId['chat-filter'].value='选择题';
  byId['chat-filter'].oninput();
  const matchedGroups=walk(byId['recent-chats'],n=>n.className.includes('folder-group'));
  assert.equal(matchedGroups.length,1);
  assert.equal(matchedGroups[0].dataset.project,'stage-1');
});

test('openShelfFolderBook 支持懒创建与外部更新原位 Git 同步（绝不分裂重复 .inklab）及顶栏主按钮状态',async t=>{
  const {openShelfFolderBook,linkedTo,updatePublishButton}=await import('../src/notebook.js');
  const {toast}=await import('../src/ui.js');
  const publishBtn={textContent:'',title:'',classList:{set:new Set(),toggle(c,f){if(f)this.set.add(c);else this.set.delete(c)},remove(c){this.set.delete(c)}}};
  const toastEl={hidden:true,className:'',textContent:''};
  const savedDoc=globalThis.document;
  globalThis.document={getElementById:id=>id==='note-publish'?publishBtn:id==='toast'?toastEl:null};
  t.after(()=>{clearTimeout(toast.timer);if(savedDoc)globalThis.document=savedDoc;else delete globalThis.document});

  const ink={hasLibraryFolders:true,note:null,images:new Set(),usesPackage:false};
  // 1) 懒加载首次实例化书架 HTML 文件夹
  const lazy=openShelfFolderBook(ink,{
    projectID:'proj-nb1',
    notebookID:'nb-1',
    exists:false,
    externalChange:false,
    usesPackage:true,
    images:[],
    note:{id:'proj-nb1',notebookID:'nb-1',name:'函数单调性',html:'<!doctype html><h1>v1</h1>',revision:'r1',hasInk:false,markedKeys:[]}
  });
  assert.equal(lazy.fresh,true);
  assert.equal(lazy.next.id,'proj-nb1');
  assert.equal(lazy.next.notebookID,'nb-1');
  assert.equal(linkedTo(ink,lazy.next),true);

  // 未改动时顶部主按钮显示「已同步原 HTML」
  updatePublishButton(ink,lazy.next);
  assert.equal(publishBtn.textContent,'已同步原 HTML');

  // 2) 书架 HTML 外部更新后，原位在同一个 book 内新增同步版本，完整保留原对话且不分裂 .inklab
  attachWorkspace(lazy.next);
  lazy.next.messages.push({role:'user',text:'历史对话必须保留'});
  syncWorkspace(lazy.next);
  const encoded=encodeBook(lazy.next);
  const synced=openShelfFolderBook(ink,{
    projectID:'proj-nb1',
    notebookID:'nb-1',
    exists:true,
    externalChange:true,
    payload:encoded,
    usesPackage:true,
    images:[],
    note:{id:'proj-nb1',notebookID:'nb-1',name:'函数单调性',html:'<!doctype html><h1>v2-external</h1>',revision:'r2',hasInk:true,markedKeys:[]}
  });
  assert.equal(synced.fresh,true);
  assert.equal(synced.next.id,'proj-nb1','必须保持同一 .inklab ID，严禁分裂');
  assert.equal(synced.next.git.commits.length,2,'外部更新应记录为同一项目的新 Git 提交');
  assert.equal(synced.next.git.commits.at(-1).label,'同步书架最新 HTML');
  attachWorkspace(synced.next);
  assert.equal(synced.next.messages[0].text,'历史对话必须保留');

  // 非绑定草稿显示「放入书架」
  const draft=fresh();
  updatePublishButton(ink,draft);
  assert.equal(publishBtn.textContent,'放入书架');
});

test('我的 HTML 项目支持 5 种排序模式、中文自然序、localStorage 持久化并与搜索/筛选/展开状态兼容',async t=>{
  // 1) 纯函数排序：覆盖最近修改、最近对话活跃（运行中优先）、名称 A→Z / Z→A（中文 + 数字自然序）、对话数量
  const sample=[
    {key:'a',title:'第10课 动量守恒',modifiedAt:2000,latestChatAt:9000,chatCount:1,hasRunning:false},
    {key:'b',title:'第2课 牛顿定律',modifiedAt:5000,latestChatAt:1000,chatCount:5,hasRunning:false},
    {key:'c',title:'圆锥曲线',modifiedAt:3000,latestChatAt:4000,chatCount:3,hasRunning:true},
    {key:'d',title:'电磁感应',modifiedAt:4000,latestChatAt:6000,chatCount:3,hasRunning:false}
  ];
  assert.deepEqual(sortHtmlFolderNodes(sample,'recentModified').map(n=>n.key),['b','d','c','a']);
  assert.deepEqual(sortHtmlFolderNodes(sample,'recentActive').map(n=>n.key),['c','a','d','b']);
  assert.deepEqual(sortHtmlFolderNodes(sample,'nameAsc').map(n=>n.title),['第2课 牛顿定律','第10课 动量守恒','电磁感应','圆锥曲线']);
  assert.deepEqual(sortHtmlFolderNodes(sample,'nameDesc').map(n=>n.title),['圆锥曲线','电磁感应','第10课 动量守恒','第2课 牛顿定律']);
  assert.deepEqual(sortHtmlFolderNodes(sample,'chatCountDesc').map(n=>n.key),['b','d','c','a']);

  // 2) DOM 交互 + localStorage 持久化 + 搜索/筛选/展开兼容
  function makeEl(tag,id=''){
    const node={
      tag,id,className:'',textContent:'',value:'',title:'',hidden:false,
      dataset:{},children:[],options:[],
      classList:{
        set:new Set(),
        add(...cs){for(const c of cs)this.set.add(c);node.className=[...this.set].join(' ')},
        toggle(c,force){if(force===undefined)force=!this.set.has(c);if(force)this.set.add(c);else this.set.delete(c);node.className=[...this.set].join(' ');return force},
        contains(c){return this.set.has(c)}
      },
      setAttribute(k,v){this[k]=v},
      getAttribute(k){return this[k]},
      append(...items){
        for(const item of items){
          if(item?.tag==='fragment')this.children.push(...item.children);
          else if(typeof item==='string')this.children.push({tag:'#text',className:'',textContent:item,children:[]});
          else if(item)this.children.push(item);
        }
      },
      replaceChildren(...items){this.children=[];this.append(...items)},
      addEventListener(name,fn){this[name]=fn},
      contains(target){
        if(target===this)return true;
        return this.children.some(c=>typeof c.contains==='function'?c.contains(target):c===target);
      },
      querySelector(){return null},
      get childElementCount(){return this.children.length}
    };
    return node;
  }
  const byId={
    app:makeEl('div','app'),
    'chat-filter':makeEl('input','chat-filter'),
    'recent-chats':makeEl('div','recent-chats'),
    'recent-projects':makeEl('div','recent-projects'),
    sidebar:makeEl('aside','sidebar')
  };
  const filterAll=makeEl('button');filterAll.dataset.scope='all';
  const filterRunning=makeEl('button');filterRunning.dataset.scope='running';
  const docListeners={};
  const storage=new Map();
  const savedDoc=globalThis.document;
  const savedStorage=globalThis.localStorage;
  globalThis.localStorage={
    getItem:k=>storage.has(k)?storage.get(k):null,
    setItem:(k,v)=>storage.set(k,String(v)),
    removeItem:k=>storage.delete(k)
  };
  globalThis.document={
    getElementById:id=>byId[id],
    querySelectorAll:sel=>sel==='.chat-filters button'?[filterAll,filterRunning]:[],
    createElement:tag=>makeEl(tag),
    createElementNS:(_,tag)=>makeEl(tag),
    createDocumentFragment:()=>makeEl('fragment'),
    addEventListener:(name,fn)=>{(docListeners[name]??=[]).push(fn)}
  };
  t.after(()=>{
    if(savedDoc)globalThis.document=savedDoc;else delete globalThis.document;
    if(savedStorage)globalThis.localStorage=savedStorage;else delete globalThis.localStorage;
  });

  const walk=(node,pred,out=[])=>{
    if(pred(node))out.push(node);
    for(const c of node.children||[])walk(c,pred,out);
    return out;
  };
  const folderPayload={
    htmlFolders:[
      {
        kind:'shelfHTML',notebookID:'nb-10',projectID:'p-10',materialized:true,
        title:'第10课 力学复习',entryFileName:'第10课 力学复习.html',updatedAt:1000,
        chatCount:1,chats:[{id:'c-10',name:'例题拆解',updatedAt:9000,pinned:false,archived:false,unread:false}]
      },
      {
        kind:'shelfHTML',notebookID:'nb-2',projectID:'p-2',materialized:true,
        title:'第2课 光学入门',entryFileName:'第2课 光学入门.html',updatedAt:5000,
        chatCount:3,chats:[
          {id:'c-2a',name:'折射实验',updatedAt:2000,pinned:false,archived:false,unread:false},
          {id:'c-2b',name:'透镜成像',updatedAt:2500,pinned:false,archived:false,unread:false},
          {id:'c-2c',name:'光路校验',updatedAt:3000,pinned:false,archived:false,unread:false}
        ]
      },
      {
        kind:'shelfHTML',notebookID:'nb-run',projectID:'p-run',materialized:true,
        title:'电路动态实验',entryFileName:'电路动态实验.html',updatedAt:3000,
        chatCount:2,chats:[
          {id:'c-run',name:'欧姆定律交互',updatedAt:1500,pinned:false,archived:false,unread:false},
          {id:'c-run2',name:'滑动变阻器',updatedAt:1200,pinned:false,archived:false,unread:false}
        ]
      }
    ],
    stagingFolders:[]
  };

  const book=fresh();
  const runningJobs=new Map([['c-run',{id:'c-run'}]]);
  const makeDrawer=()=>sessionsDrawer({
    jump(){},manage(){},manageExternal(){},selectConversation(){},selectProject(){},
    hasLibraryFolders:()=>true,
    isLinked:()=>false,
    noteContext:()=>null,
    openShelfFolder(){},
    newChatInFolder(){},
    createDraft(){},
    listWorkspaceFolders:async()=>folderPayload
  });

  const drawer=makeDrawer();
  drawer.update(book,runningJobs);
  await drawer.reload();

  const htmlSection=()=>walk(byId['recent-chats'],n=>n.className.includes('folder-section'))[0];
  const htmlTitles=()=>walk(htmlSection(),n=>n.className.includes('folder-title')).map(n=>n.textContent);
  // 默认：最近修改降序
  assert.deepEqual(htmlTitles(),['第2课 光学入门','电路动态实验','第10课 力学复习']);

  // 手动展开「电路动态实验」后切换排序，展开状态必须保持不丢失
  const runGroupBefore=walk(byId['recent-chats'],n=>n.dataset?.notebook==='nb-run'&&n.className.includes('folder-group'))[0];
  const runToggle=walk(runGroupBefore,n=>n.className.includes('folder-chevron'))[0];
  await runToggle.click();
  assert.ok(walk(byId['recent-chats'],n=>n.dataset?.notebook==='nb-run'&&n.className.includes('folder-group'))[0].className.includes('open'));

  // 点击标题栏右侧排序按钮弹出菜单
  const sortBtn=walk(byId['recent-chats'],n=>n.className.includes('folder-sort-btn'))[0];
  assert.ok(sortBtn,'我的 HTML 项目标题栏必须包含排序按钮');
  assert.equal(sortBtn['aria-expanded'],'false');
  await sortBtn.click();

  const menu=walk(byId['recent-chats'],n=>n.className.includes('folder-sort-menu'))[0];
  assert.ok(menu,'点击排序按钮后必须弹出排序菜单');
  const options=walk(menu,n=>n.tag==='button'&&n.className.includes('folder-sort-option'));
  assert.equal(options.length,5);
  assert.equal(options[0].dataset.sortOption,'recentModified');
  assert.equal(options[0]['aria-checked'],'true');

  // 切换为「最近对话活跃」（运行中优先 -> 最新对话时间）
  await options.find(o=>o.dataset.sortOption==='recentActive').click();
  assert.equal(storage.get(HTML_SORT_STORAGE_KEY),'recentActive');
  assert.deepEqual(htmlTitles(),['电路动态实验','第10课 力学复习','第2课 光学入门']);
  assert.equal(walk(byId['recent-chats'],n=>n.className.includes('folder-sort-menu')).length,0);
  // 展开状态在排序切换后仍保留
  assert.ok(walk(byId['recent-chats'],n=>n.dataset?.notebook==='nb-run'&&n.className.includes('folder-group'))[0].className.includes('open'));

  // 切换为「名称 A → Z」（中文自然序 + 数字 2 < 10）
  await walk(byId['recent-chats'],n=>n.className.includes('folder-sort-btn'))[0].click();
  await walk(byId['recent-chats'],n=>n.dataset?.sortOption==='nameAsc')[0].click();
  assert.equal(storage.get(HTML_SORT_STORAGE_KEY),'nameAsc');
  assert.deepEqual(htmlTitles(),['第2课 光学入门','第10课 力学复习','电路动态实验']);

  // 切换为「对话数量」并验证重建 drawer 后从 localStorage 持久化恢复
  await walk(byId['recent-chats'],n=>n.className.includes('folder-sort-btn'))[0].click();
  await walk(byId['recent-chats'],n=>n.dataset?.sortOption==='chatCountDesc')[0].click();
  assert.equal(storage.get(HTML_SORT_STORAGE_KEY),'chatCountDesc');
  assert.deepEqual(htmlTitles(),['第2课 光学入门','电路动态实验','第10课 力学复习']);

  const reopenedDrawer=makeDrawer();
  reopenedDrawer.update(book,runningJobs);
  await reopenedDrawer.reload();
  assert.equal(reopenedDrawer.getHtmlSortMode(),'chatCountDesc');
  assert.deepEqual(htmlTitles(),['第2课 光学入门','电路动态实验','第10课 力学复习']);

  // 与搜索框兼容
  byId['chat-filter'].value='力学';
  byId['chat-filter'].oninput();
  assert.deepEqual(htmlTitles(),['第10课 力学复习']);
  byId['chat-filter'].value='';
  byId['chat-filter'].oninput();

  // 与顶部「运行中」筛选兼容
  filterRunning.onclick();
  assert.deepEqual(htmlTitles(),['电路动态实验']);
  filterAll.onclick();
  assert.deepEqual(htmlTitles(),['第2课 光学入门','电路动态实验','第10课 力学复习']);

  // Escape 可关闭打开的排序菜单
  await walk(byId['recent-chats'],n=>n.className.includes('folder-sort-btn'))[0].click();
  assert.equal(walk(byId['recent-chats'],n=>n.className.includes('folder-sort-menu')).length,1);
  for(const fn of docListeners.keydown||[])fn({key:'Escape'});
  assert.equal(walk(byId['recent-chats'],n=>n.className.includes('folder-sort-menu')).length,0);
});
