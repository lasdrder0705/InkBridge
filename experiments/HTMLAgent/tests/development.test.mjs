import {test} from 'node:test';
import assert from 'node:assert/strict';
import {accessFor,accessChanges,canFinalize,finishGoal} from '../src/development.js';
import {defaultPreferences,validPreferences} from '../src/runtime.js';
import {fromHTML,sourceFiles,materialize} from '../src/project.js';
import {newBook,active,stage,encodeBook,decodeBook} from '../src/revisions.js';
import {attachWorkspace,syncWorkspace,newChat,normalizeGoal,recordGoal} from '../src/workspaces.js';
import {createBranch,switchBranch} from '../src/localgit.js';
import {runTask} from '../src/agent.js';
import {createWebPanel} from '../src/webpanel.js';

const project=fromHTML('课件.html','<html><head><style>h1{color:red}</style></head><body><h1>示例</h1><script>let a=2</script></body></html>');
const args={project,prompt:'调整标题后验证',config:{provider:'openai',model:'offline'},automatic:true};
const replace=(before,after)=>['replace_text',{changes:[{before,after}]}];
const ok=(html,o)=>({ok:true,checks:[],errors:[],warnings:[],width:o.width,height:o.height});
function model(...calls){
  const sent=[];
  return Object.assign(async raw=>{
    sent.push(JSON.parse(raw));
    const call=calls.shift();
    const message={role:'assistant',content:call?null:'本地处理完毕'};
    if(call)message.tool_calls=[{id:'step'+sent.length,type:'function',function:{name:call[0],arguments:JSON.stringify(call[1])}}];
    return {status:200,body:JSON.stringify({id:'test',object:'chat.completion',model:'offline',created:0,
      choices:[{index:0,message,finish_reason:call?'tool_calls':'stop'}]})};
  },{sent});
}
test('权限按当前对话和默认值分别存储，重启有效，复制 Git 分支不复制单独授权',()=>{
  let book=newBook(project);attachWorkspace(book);
  let prefs=defaultPreferences();
  assert.deepEqual(accessFor(book,prefs),{mode:'workspace',automatic:false,readOnly:false,local:false,online:false});
  assert.equal(validPreferences({permission:'other'}).permission,'workspace');
  const update=(value,scope)=>{prefs=validPreferences(JSON.parse(JSON.stringify({...prefs,
    ...accessChanges(prefs,book.workspace.activeChat,value,true,scope)})))};
  update('full','chat');syncWorkspace(book);
  book=decodeBook(encodeBook(book),book.id);attachWorkspace(book);
  assert.equal(accessFor(book,prefs).online,true);
  createBranch(book,'副本');attachWorkspace(book);
  assert.equal(accessFor(book,prefs).mode,'workspace');
  update('read','chat');syncWorkspace(book);
  switchBranch(book,'main');attachWorkspace(book);
  assert.equal(accessFor(book,prefs).mode,'full');
  update('full','default');book.messages.push({role:'user',text:'a'});newChat(book);
  assert.equal(accessFor(book,prefs).automatic,true);
  update('workspace','all');assert.equal(prefs.chatAccess.length,0);
  assert.equal(accessFor(book,prefs).online,false);
});
test('只读权限剔除所有改稿及目标写入工具，规划模式开放文件写入以输出 PLAN.md 且不暴露 update_goal',async()=>{
  const roTx=model();
  await runTask({...args,readOnly:true,transmit:roTx,goalRun:true,goal:normalizeGoal({title:'分析'}),onGoal(){assert.fail()},canWrite:true});
  const roNames=roTx.sent[0].tools.map(t=>t.function.name);
  assert.ok(roNames.includes('run_browser'));
  assert.equal(roNames.some(n=>/^(write|edit|replace|update|search_web|read_web)/.test(n)),false);

  const planTx=model();
  await runTask({...args,plan:true,transmit:planTx,goalRun:true,goal:normalizeGoal({title:'架构规划'}),onGoal(){assert.fail()},canWrite:true});
  const planNames=planTx.sent[0].tools.map(t=>t.function.name);
  assert.ok(planNames.includes('write_file'));
  assert.ok(planNames.includes('edit_file'));
  assert.equal(planNames.includes('update_goal'),false);
});
test('新建脚本和样式、定位已有内联文件、按版本修改、比较、跨尺寸检查和重新打开',async()=>{
  const transmit=model(['list_files',{}],['read_file',{path:'inline/style-1.css',query:'red'}],
    ['edit_file',{path:'inline/style-1.css',revision:0,changes:[{before:'red',after:'blue'}]}],
    ['write_file',{path:'deck.js',revision:1,content:'document.title="中文"'}],
    ['write_file',{path:'new.css',revision:2,content:'h1{padding:8px}'}],['view_diff',{}],
    ['run_browser',{actions:[{op:'inspect',selector:'h1'},{op:'fill',selector:'#range',value:'7'}]}]);
  const result=await runTask({...args,transmit,runTests:(html,o)=>({...ok(html,o),
    checks:o.actions?.length?[{op:'inspect',ok:true,element:{style:{color:'blue'},clientWidth:801}}]:[]})});
  assert.match(JSON.stringify(transmit.sent.at(-1)),/clientWidth/);
  assert.deepEqual(result.reports.map(r=>r.width),[1194]);
  assert.equal(result.changed,true);
  assert.ok(result.reports.every(r=>r.ok));
  const doc=newBook(result.project);
  const source=materialize(active(decodeBook(encodeBook(doc),doc.id)));
  assert.match(source,/h1\{color:blue\}/);
  assert.ok(source.includes('document.title="中文"'));
  assert.deepEqual(sourceFiles(source).files.map(f=>f.path),['index.html','inline/style-1.css','inline/script-1.js','deck.js','new.css']);
});
test('注释、textarea 和 JSON 均不建立脚本，拒绝非法路径、过期版本及结束标签',async()=>{
  const s='<!--<style>X</style>--><textarea><script>1</script></textarea><script type="application/json">{}</script>';
  assert.deepEqual(sourceFiles(s).files.map(f=>f.path),['index.html']);
  const errors=[];
  const transmit=model(['write_file',{path:'../tmp.js',revision:0,content:'alert(1)'}],
    ['write_file',{path:'file.js',revision:2,content:'const n=2'}],
    ['write_file',{path:'file.js',revision:0,content:'</ScRiPt><p>'}]);
  const r=await runTask({...args,transmit,onStep:s=>{if(s.status==='error')errors.push(s)}});
  assert.equal(errors.length,3);assert.equal(r.changed,false);
});
test('覆盖原来有改动的草稿时先保存父版本，改回基线、中途中断、撤回皆可找回',()=>{
  const book=newBook(project);
  const manual=fromHTML(project.name,project.source.replace('示例','未提交稿'));
  stage(book,manual,'手改');
  const edit=editingTask(book);
  edit.write(project,'回到基线');
  const recover=decodeBook(encodeBook(book),book.id);
  assert.equal(recover.versions.at(-1).project.source,manual.source);
  assert.equal(active(recover).source,project.source);
  const saved=edit.complete(false);
  assert.equal(saved.parents[0],2);
  assert.equal(book.versions.at(-2).project.source,manual.source);
  assert.equal(book.pending,null);
  assert.equal(saved.needsCheck,true);
});
test('自动复查失败将失败信息带入一次修复并重新播放交互，检查结果与工作副本保存分开',async()=>{
  const events=[],views=[];
  const transmit=model(replace('示例','新标题'),['run_browser',{actions:[{op:'visible',selector:'h1'}]}],
    null,replace('新标题','已修复'),null);
  const result=await runTask({...args,prompt:'调整标题并验证竖屏排版',transmit,onStep:s=>{if(s.status==='busy')events.push(s.id)},runTests:(html,o)=>{
    views.push([html,o]);
    return html.includes('新标题')&&o.width===768?{...ok(html,o),ok:false,errors:['文字被挤出']}:ok(html,o);
  }});
  assert.match(JSON.stringify(transmit.sent[3]),/文字被挤出/);
  assert.equal(views.filter(([html,o])=>o.actions.length&&html.includes('已修复')).length,1);
  assert.ok(events.every((id,i)=>id===i+1));
  assert.equal(result.steps,5);
  const check={access:{automatic:true},reports:result.reports};
  assert.ok(canFinalize(check));
  for(const override of [{stopped:true},{reports:[]},{reports:[{ok:false}]},{plan:true},{signal:{aborted:true}}])
    assert.equal(canFinalize({...check,...override}),false);
});
test('无效页面操作不会进入复查集合，取消时不发起修复',async()=>{
  let count=0;
  const r=await runTask({...args,transmit:model(['run_browser',{actions:[{op:'fill'}]}],replace('示例','标题')),
    runTests:(html,o)=>{assert.ok(!o.actions.length);count++;return ok(html,o)}});
  assert.equal(count,1);assert.ok(r.reports.every(r=>r.ok));
  const token=new AbortController(),transmit=model(replace('示例','标题'));
  await assert.rejects(runTask({...args,transmit,signal:token.signal,runTests:(html,o)=>{
    if(o.width===1194)token.abort();return ok(html,o);
  }}),/停止/);
  assert.equal(transmit.sent.length,2);
});
test('完全权限下跨轮目标已检查才完成',async()=>{
  const goal=normalizeGoal({title:'练习',items:[{label:'甲'},{label:'乙'}]});
  const step=n=>['update_goal',{item:n,note:'已检查'}];
  const transmit=model(['run_browser',{}],step(1),null,['run_browser',{}],step(2),null);
  assert.equal(finishGoal(goal),false);
  const r=await runTask({...args,transmit,goal,goalRun:true,onGoal:(n,m)=>recordGoal(goal,n,m),runTests:ok});
  assert.equal(r.steps,6);assert.equal(r.stopped,false);
  assert.ok(finishGoal(goal));assert.equal(goal.status,'done');
});
test('完全权限可连续搜索，手动关闭下一轮联网后清除浏览不会重开，明显的代码和凭据不会发出',async()=>{
  const calls=[];
  const stub={value:'',setAttribute(){}};
  global.document={getElementById:()=>stub,querySelector:()=>null,querySelectorAll:()=>[]};
  global.window={webkit:{messageHandlers:{lab:{postMessage:({method,args})=>{
    if(method==='research')calls.push(args.value);
    return {results:[{url:'https://example.org/'}]};
  }}}}};
  try{
    const panel=createWebPanel({busy:()=>false,layout:()=>{},access:()=>({online:true,automatic:true}),modal:()=>assert.fail()});
    const signal=new AbortController().signal;
    const session=panel.research([],signal);
    await session.search('三角形');await session.search('三角函数');
    await assert.rejects(session.search('<h1>题目</h1>'),/通用/);
    await assert.rejects(session.search('API_KEY=abc'),/通用/);
    assert.deepEqual(calls,['三角形','三角函数']);
    panel.toggle();await panel.clear();
    assert.equal(panel.research([],signal),null);
    assert.ok(panel.research([],signal));
  }finally{
    const {toast}=await import('../src/ui.js');clearTimeout(toast.timer);
    delete global.document;delete global.window;
  }
});
test('连续编辑中后一次修改失败，成功加载页面也不能当作整项完成',async()=>{
  const r=await runTask({...args,transmit:model(replace('示例','修改成功'),replace('缺失的原文','未执行')),
    runTests:ok});
  assert.equal(r.incomplete,true);assert.equal(r.changed,true);
  assert.ok(r.reports.every(c=>c.ok));
});
test('上下文不足时收起较早的工具记录，保留原任务和调用结果配对',async()=>{
  const long=fromHTML('长课件','<html><body>'+('几何题内容'.repeat(3000))+'</body></html>');
  const transmit=model(...[0,2500,5000,7500,10000].map(start=>['read_source',{start,length:2500}]));
  const result=await runTask({...args,project:long,prompt:'只读，分析调整标题后验证的流程',config:{...args.config,context:16384,output:2048},transmit});
  assert.equal(result.steps,6);
  const tail=transmit.sent.at(-1).messages;
  assert.match(JSON.stringify(tail),/较早的工具记录已收起/);
  assert.match(JSON.stringify(tail),/调整标题后验证/);
  assert.equal(tail.at(-2).tool_calls[0].id,tail.at(-1).tool_call_id);
});

import {editingTask,transcript} from '../src/jobs.js';
import {normalizedHarness} from '../src/harness.js';
import {resolveLayout} from '../src/dsh-go/adaptive-layout.js';
import {reject} from '../src/revisions.js';
test('DSH Go 侧栏、操作栏、紧凑尺寸和右侧面板宽度跟随窗口',()=>{
  const at=(width,height=800,panelOpen=false)=>resolveLayout({width,height,panelOpen});
  assert.equal(at(1194).left,'sidebar');
  assert.equal(at(1194,834,true).left,'rail');
  assert.equal(at(1280,800,true).panelWidth,384);
  assert.equal(at(1366,1024,true).left,'sidebar');
  assert.equal(at(768).detail,'sheet');
  assert.equal(at(1194,412).detail,'page');
  assert.equal(validPreferences({dockSide:'left'}).dockSide,'left');
  assert.equal(validPreferences({dockSide:'bad'}).dockSide,'right');
});
test('两个会话从相同课件并行写入，冲突结果入独立分支，原候选稿和对话仍可重启读取',()=>{
  const book=newBook(project);attachWorkspace(book);
  const first=editingTask(book,false),second=editingTask(book,true);
  const changed=s=>({...project,source:project.source.replace('示例',s)});
  assert.equal(first.write(changed('第一份'),'会话一'),true);
  assert.equal(second.write(changed('第二份'),'会话二'),false);
  const name=second.protect(true);
  assert.match(name,/^并行修改-/);
  assert.equal(first.owns(),true);
  syncWorkspace(book);
  const loaded=decodeBook(encodeBook(book),book.id);
  assert.match(active(loaded).source,/第一份/);
  reject(loaded);switchBranch(loaded,name);
  assert.match(active(loaded).source,/第二份/);
  assert.equal(loaded.versions.at(-1).needsCheck,false);
});
test('并发改动遇到用户未预览的手写源码，不覆盖编辑区或候选稿',()=>{
  const book=newBook(project);
  stage(book,{...project,source:project.source.replace('示例','候选稿')},'修改');
  const task=editingTask(book,true);
  book.buffer='手动修改';
  assert.equal(task.write({...project,source:project.source.replace('示例','模型改稿')},'修订'),false);
  const name=task.protect(false);
  const loaded=decodeBook(encodeBook(book),book.id);
  assert.equal(loaded.buffer,'手动修改');
  assert.ok(loaded.pending.project.source.includes('候选稿'));
  reject(loaded);switchBranch(loaded,name);
  assert.ok(active(loaded).source.includes('模型改稿'));
  assert.equal(loaded.versions.at(-1).needsCheck,true);
});
test('HTML Agent 真实工具循环交给只读测试助手，返回脚本结果及主对话，保留引用与全局、课件、技能提示词',async()=>{
  const transmit=model(['send',{to:'qa-verifier',message:'检查标题'}],['run_browser',{actions:[{op:'evaluate',code:'document.title'}]}],null,null);
  const harness=normalizedHarness({globalPrompt:'测试全局约束',skills:[{id:'portrait',description:'检查竖屏',body:'验证标题在竖屏不换行'}]});
  const peers=[];
  const result=await runTask({...args,automatic:false,prompt:'/portrait 确认课件标题',reference:{page:17},projectPrompt:'本课件专用说明',
    harness,transmit,onPeer:p=>peers.push({...p}),runTests:(html,o)=>({...ok(html,o),checks:[{op:'evaluate',ok:true,output:'标题检查结果'}]})});
  assert.equal(result.steps,4);
  assert.equal(peers.at(-1).status,'ok');
  assert.match(peers.at(-1).text,/本地处理完毕/);
  assert.match(JSON.stringify(transmit.sent[0]),/验证标题在竖屏不换行/);
  const child=transmit.sent[1],names=child.tools.map(t=>t.function.name);
  assert.ok(names.includes('run_browser')&&!names.some(k=>['send','edit_file','write_document','replace_text'].includes(k)));
  for(const content of ['课件专用说明','全局约束','检查标题','17'])assert.ok(JSON.stringify(child).includes(content));
  assert.match(JSON.stringify(transmit.sent[2]),/标题检查结果/);
  assert.match(JSON.stringify(transmit.sent[3]),/本地处理完毕/);
});
test('服务返回的多段内容与调用顺序可恢复，超出历史上限时给出提示',()=>{
  const book=newBook(project);attachWorkspace(book);
  const rows=[{text:'首段',kind:'text',afterStep:0},{text:'次段',kind:'summary',afterStep:1,agent:'测试'}];
  book.messages.push({role:'assistant',text:'结果',reasoning:rows});
  syncWorkspace(book);
  const loaded=decodeBook(encodeBook(book),book.id);attachWorkspace(loaded);
  assert.deepEqual(loaded.messages[0].reasoning,transcript(rows));
  assert.match(transcript(rows,3)[1].text,/未存入历史/);
});

test('从笔记发起时自动带入当前 HTML 文件、页码和锚点附近的源码，与只在编辑器查看的其他课件隔离',async()=>{
  const anchor='data-slide="3"';
  const doc={...project,name:'正弦函数.html',source:'<html><body>'+('旧页'.repeat(5100))+'<section '+anchor+'>第 3 页图像</section></body></html>'};
  const transmit=model(null);
  await runTask({...args,project:doc,reference:{anchor,page:3},config:{...args.config,fromNotebook:true},automatic:false,transmit});
  const body=JSON.stringify(transmit.sent[0]);
  assert.ok(body.includes('正弦函数.html')&&body.includes('第 3 页图像')&&!body.includes('旧页'.repeat(4000)));
  const fresh=model(null);
  await runTask({...args,automatic:false,transmit:fresh});
  assert.ok(!JSON.stringify(fresh.sent[0]).includes('第 3 页图像'));
});
test('手动测试空白对话时仍可以开第二个对话',()=>{
  const book=newBook(project);attachWorkspace(book);
  const old=book.workspace.activeChat;
  newChat(book,null,true);
  assert.notEqual(old,book.workspace.activeChat);
  assert.equal(book.workspace.chats.length,2);
});

test('工作流模式(/grill-me、/make-skill、/learn-me)、browser_use 与文件步骤元数据完整贯通',async()=>{
  // 1) /grill-me 强制只读追问，不提供写工具
  const grillTx=model(null);
  const grillRes=await runTask({...args,prompt:'做一个立体几何课件',harness:normalizedHarness(),activeModes:['grill-me'],transmit:grillTx});
  const grillTools=grillTx.sent[0].tools.map(t=>t.function.name);
  assert.equal(grillTools.some(n=>/^(write|edit|replace|delete|rename)/.test(n)),false);
  assert.match(JSON.stringify(grillTx.sent[0].messages),/深度追问模式/);
  assert.equal(grillRes.changed,false);

  // 2) /make-skill 与 /learn-me 持久化，已学经验自动注入下一轮 rules
  const persisted=[];
  const h=normalizedHarness();
  const learnTx=model(
    ['save_learned_memory',{title:'纸墨配色',rule:'优先采用纸白底色配深墨文字',category:'排版'}],
    ['save_skill',{id:'quiz-style',description:'试卷排版规范',body:'统一使用上下分式与纸墨配色'}],
    null
  );
  await runTask({
    ...args,automatic:false,harness:h,activeModes:['learn-me','make-skill'],
    onPersistHarness:async patch=>{persisted.push(patch);Object.assign(h,patch)},
    transmit:learnTx
  });
  assert.equal(h.learnedRules.length,1);
  assert.equal(h.learnedRules[0].title,'纸墨配色');
  assert.ok(h.skills.some(s=>s.id==='quiz-style'));
  const nextTx=model(null);
  await runTask({...args,automatic:false,harness:h,transmit:nextTx});
  assert.match(nextTx.sent[0].messages[0].content,/纸墨配色/);

  // 3) browser_use 操作内置浏览器并携带 filePath 步骤定位元数据
  const stepEvents=[];
  const seenBrowserCalls=[];
  const browserTx=model(
    ['read_file',{path:'index.html',startLine:1,endLine:3}],
    ['browser_use',{action:'open',url:'https://example.org/docs'}],
    ['browser_use',{action:'click',index:2}],
    null
  );
  await runTask({
    ...args,automatic:false,harness:normalizedHarness(),
    onStep:evt=>{if(evt.status==='ok')stepEvents.push({...evt})},
    browserUse:{
      open:async url=>{seenBrowserCalls.push(['open',url]);return {url,title:'文档页'}},
      snapshot:async()=>{seenBrowserCalls.push(['snapshot']);return {url:'https://example.org/docs',title:'文档页',elements:[{index:2,tag:'a',text:'开始'}]}},
      interact:async steps=>{seenBrowserCalls.push(['interact',steps]);return {ok:true,url:'https://example.org/docs',title:'文档页',results:[{ok:true}]}}
    },
    transmit:browserTx
  });
  assert.equal(seenBrowserCalls[0][0],'open');
  assert.equal(seenBrowserCalls[2][0],'interact');
  const readEvt=stepEvents.find(e=>e.name==='read_file');
  assert.equal(readEvt?.filePath,'index.html');
  assert.equal(readEvt?.lineStart,1);
  assert.equal(readEvt?.lineEnd,3);
  const browserEvt=stepEvents.find(e=>e.name==='browser_use');
  assert.equal(browserEvt?.browserUrl,'https://example.org/docs');
});
