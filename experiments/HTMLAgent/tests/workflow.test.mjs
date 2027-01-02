import {test} from 'node:test';
import assert from 'node:assert/strict';
import {runAgent} from '../src/agent.js';
import {configured,defaultPreferences,historyFor,modelFeatures,requestEstimate,validPreferences} from '../src/runtime.js';
import {fromHTML} from '../src/project.js';
import {newBook,decodeBook,encodeBook} from '../src/revisions.js';
import {switchBranch,createBranch} from '../src/localgit.js';
import {normalizeGoal,attachWorkspace,syncWorkspace,currentChat,newChat,selectChat,
  recordGoal,recommendations,invalidateGoal} from '../src/workspaces.js';
import {publicLink,makeSources} from '../src/sources.js';

const project=fromHTML('演示','<html><body><h1>三角形</h1></body></html>');
const pic='data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/w8AAgMBgwVjHEoAAAAASUVORK5CYII=';
const cases=[
  ['openai','gpt-5-mini',b=>b.reasoning_effort],
  ['responses','gpt-5-mini',b=>b.reasoning.effort],
  ['anthropic','claude-sonnet-4-5',b=>b.max_tokens===8192&&b.thinking.budget_tokens===4096?'high':null],
  ['anthropic','claude-opus-4-6',b=>b.thinking.type==='adaptive'&&b.output_config.effort],
  ['google','gemini-3-flash-preview',b=>b.generationConfig.thinkingConfig.thinkingLevel],
  ['google','gemini-2.5-pro',b=>b.generationConfig.thinkingConfig.thinkingBudget===4096?'high':null],
  ['cohere','command-a-reasoning-08-2025',b=>b.thinking.token_budget===4096?'high':null],
  ['ollama','custom',b=>b.think===true?'high':null],
  ['deepseek','deepseek-v4-pro',b=>b.thinking.type==='enabled'&&b.reasoning_effort],
  ['bedrock','us.anthropic.claude-opus-4-6-v1',b=>b.additionalModelRequestFields.output_config.effort],
  ['mistral','mistral-small-2603',b=>b.reasoning_effort],
  ['alibaba','qwen3.5-plus',b=>b.enable_thinking&&b.thinking_budget===4096?'high':null]
];
for(const [provider,model,get] of cases)test(provider+' · '+model+' 思考档位与图片载荷',async()=>{
  const images=['cohere','deepseek'].includes(provider)?[]:[pic];
  let request;
  await assert.rejects(runAgent({project,config:{provider,model,effort:'high',context:65536},images,prompt:'校对',
    transmit:async raw=>{request=JSON.parse(raw);throw new Error('本地捕获')}}),/本地捕获/);
  assert.equal(get(request),'high');
  assert.equal(JSON.stringify(request).includes('iVBORw'),!!images.length);
  if(provider==='ollama')assert.deepEqual(request.messages.at(-1).images,[pic.split(',')[1]]);
});
test('能力识别与预算，对未知图片模型和未启用的服务不发送图片',async()=>{
  assert.deepEqual(modelFeatures({provider:'openai',model:'gpt-4o'}).levels,['auto']);
  const prefs=defaultPreferences();
  assert.equal(configured({provider:'openai',model:'custom'},prefs).vision,false);
  assert.equal(configured({provider:'openai',model:'custom',info:{vision:true}},prefs).vision,true);
  assert.equal(configured({provider:'openai',model:'gpt-4o',info:{vision:false}},prefs).vision,false);
  assert.equal(configured({provider:'openai',model:'custom',info:{context:16000}},prefs).context,16000);
  assert.deepEqual(validPreferences({steps:999,context:1,turns:67,vision:'all'}),defaultPreferences());
  assert.ok(requestEstimate('data:image/png;base64,'+'A'.repeat(20000))<=1000);
  assert.ok(historyFor(Array(20).fill({role:'user',text:'图'.repeat(300)}),{context:4096}).length<5);
  let requests=0;
  await assert.rejects(runAgent({project,config:{provider:'openai',model:'fake',context:4096},prompt:'123',transmit:()=>{requests++}}),/上下文/);
  assert.equal(requests,0);
  await assert.rejects(runAgent({project,config:{provider:'openai',model:'fake'},prompt:'123',images:['https://example.org/raw'],transmit:()=>{requests++}}),/缩略图/);
  assert.equal(requests,0);
});
test('旧任务时限和轮数不再生效，保留历史、提示词、权限与完整目标清单',()=>{
  const prefs=validPreferences({steps:12,context:32768,turns:8,permission:'read',
    harness:{team:false,peerSteps:4,globalPrompt:'保留我的全局提示词'}});
  assert.ok(!('steps' in prefs)&&!('peerSteps' in prefs.harness));
  assert.equal(prefs.harness.team,false);
  assert.equal(prefs.harness.globalPrompt,'保留我的全局提示词');
  assert.equal(prefs.turns,8);
  assert.equal(prefs.permission,'read');
  const model=configured({provider:'openai',model:'local',maxSteps:4},prefs);
  assert.equal(model.context,32768);
  assert.ok(!('maxSteps' in model));
  const book=newBook(project);attachWorkspace(book);
  book.workspace.goal=normalizeGoal({title:'课程',items:Array.from({length:36},(_,n)=>({label:'页'+n}))});
  recordGoal(book.workspace.goal,36,'已检查');
  syncWorkspace(book);
  const restored=decodeBook(encodeBook(book),book.id);
  attachWorkspace(restored);
  assert.equal(restored.workspace.goal.items.length,36);
  assert.equal(restored.workspace.goal.items[35].status,'checked');
});
test('对话可从任意消息分叉，Git 分支切换及重启后恢复各自目标和对话',()=>{
  let book=newBook(project,'原始');attachWorkspace(book);
  const first=currentChat(book).id;
  book.messages.push({role:'user',text:'把页标题换成练习'},{role:'assistant',text:'完成'});
  book.workspace.goal=normalizeGoal({title:'上课',items:[{label:'改标题'},{label:'改排版'}]});
  const next=newChat(book,0);
  assert.equal(next.items.length,1);
  next.items[0].text='改颜色';selectChat(book,first);assert.equal(book.messages[0].text,'把页标题换成练习');
  syncWorkspace(book);
  createBranch(book,'演示分支');attachWorkspace(book);
  recordGoal(book.workspace.goal,1,'已检查');assert.equal(book.workspace.goal.items[0].status,'checked');
  book.messages.push({role:'assistant',text:'生成中',status:'busy'});syncWorkspace(book);
  book=decodeBook(encodeBook(book),book.id);attachWorkspace(book);
  assert.equal(book.messages.at(-1).status,'error');assert.equal(book.workspace.goal.items[0].status,'checked');
  invalidateGoal(book);assert.equal(book.workspace.goal.items[0].status,'todo');
  const confirmed=normalizeGoal({title:'演示',items:[{label:'交互',status:'done'}],status:'done'});
  invalidateGoal({workspace:{goal:confirmed}},true);
  assert.equal(confirmed.status,'active');assert.equal(confirmed.items[0].status,'todo');
  assert.equal(normalizeGoal({title:'演示',items:[],status:'done'}).status,'active');
  switchBranch(book,'main');attachWorkspace(book);
  assert.equal(book.messages.length,2);assert.equal(book.workspace.goal.items[0].status,'todo');
  assert.equal(book.workspace.chats.length,2);
});
test('预测会根据圈选的图、竖屏失败和最新助手返回内容变化',()=>{
  const image=recommendations({attachments:[{type:'lasso',elements:[{tag:'canvas'}]}]});
  assert.equal(image[0].action,'attachImage');
  const portrait=recommendations({issues:[{width:768,height:1024,ok:false,errors:['页面横向溢出']}]});
  assert.equal(portrait[0].title,'修复竖屏排版');assert.match(portrait[0].prompt,/页面横向溢出/);
  assert.equal(recommendations({messages:[{role:'assistant',status:'ok',suggestions:['添加证明过程']} ]})[0].prompt,'添加证明过程');
});
test('联网只许用户批准的关键词以及现有公开来源，不能随意输入模型网址',async()=>{
  for(const url of ['https://localhost/','https://[::1]/','file:///tmp/example','https://example.com/?access_token=fake','https://secret@example.org','https://127.1','https://example.local'])assert.throws(()=>publicLink(url));
  let n=0;
  const s=makeSources([{url:'https://example.org/'}],async(action,value)=>{
    n++;
    return action==='search'?{results:[{url:'https://www.example.org/good'},{url:'file:///secret'},{url:'https://example.org/'}]}:{body:value};
  },async q=>q==='批准',r=>({excerpt:r.body}));
  await assert.rejects(s.read(3),/来源编号/);await assert.rejects(s.search('未授权'),/未同意/);assert.equal(n,0);
  const result=await s.search('批准');
  assert.equal(result.results.length,2);assert.equal(result.results[1].id,1);
  assert.equal((await s.read(2)).excerpt,'https://www.example.org/good');
  await s.read(2);await s.read(2);await assert.rejects(s.read(2),/6 次/);
});

function loop(calls,validate=()=>{}){
  let n=0;
  return async raw=>{
    const req=JSON.parse(raw);
    validate(req,n);
    const call=calls[n++];
    const message={role:'assistant',content:call?null:'本地完成'};
    if(call)message.tool_calls=[{id:'item'+n,type:'function',function:{name:call[0],arguments:JSON.stringify(call[1])}}];
    return {status:200,body:JSON.stringify({id:'test',object:'chat.completion',model:'test-agent',created:0,
      choices:[{index:0,message,finish_reason:call?'tool_calls':'stop'}]})};
  };
}
const request={project,config:{provider:'openai',model:'test-agent'},prompt:'按要求完成'};
test('只读模式完全移除写工具，/plan 规划模式解除只读锁死并可写入 PLAN.md',async()=>{
  const roResult=await runAgent({...request,readOnly:true,canWrite:true,transmit:loop([],body=>{
    assert.deepEqual(body.tools.map(t=>t.function.name),['inspect_project','list_scaffolds','find_text','read_source','run_browser','list_files','read_file','view_diff']);
    assert.match(body.messages[0].content,/不可修改文件/);
  })});
  assert.equal(roResult.changed,false);

  const planResult=await runAgent({...request,plan:true,canWrite:true,transmit:loop([
    ['write_file',{path:'PLAN.md',revision:0,content:'# 架构计划\n- 核心模块\n- 验收标准\n'}]
  ],(body,idx)=>{
    if(idx===0){
      const names=body.tools.map(t=>t.function.name);
      assert.ok(names.includes('write_file'));
      assert.ok(names.includes('edit_file'));
      assert.match(body.messages[0].content,/PLAN\.md/);
      assert.doesNotMatch(body.messages[0].content,/没有修改权限/);
    }
  })});
  assert.equal(planResult.changed,true);
  assert.match(planResult.project.files['PLAN.md'],/# 架构计划/);
});
test('工具调用只对已通过检查的目标项登记进度，返回可选下一步',async()=>{
  const events=[],goal=normalizeGoal({title:'调整布局'});
  const calls=[
    ['update_goal',{item:1,note:'未验证'}],
    ['run_browser',{actions:[]}],
    ['update_goal',{item:1,note:'布局检查通过'}],
    ['suggest_next',{items:['优化图形对齐','https://example.org','再加一道题']}]
  ];
  const progress=[];
  const result=await runAgent({...request,goal,suggest:true,onStep:s=>events.push(s),onGoal:(n,note)=>progress.push([n,note]),
    runTests:async()=>({ok:true,width:1194,height:834,errors:[],warnings:[],checks:[]}),transmit:loop(calls)});
  assert.equal(events.filter(s=>s.status==='error').length,1);
  assert.deepEqual(progress,[[1,'布局检查通过']]);
  assert.deepEqual(result.suggestions,['优化图形对齐','再加一道题']);
});
test('搜索、读取、注入来源、附图编号与选区由同一轮代理串联',async()=>{
  const query='平行线性质',url='https://example.org/lines';
  const captured=[];
  const research=makeSources([],async(action,value)=>{
    captured.push([action,value]);return action==='search'?{results:[{url,title:'练习'}]}:{body:'课件资料'};
  },async q=>q===query,data=>({title:'节选',excerpt:data.body}));
  const result=await runAgent({...request,attachments:[{type:'point',elements:[{selector:'#angle'}]},{type:'image',token:'inkasset://a2',thumbnailNumber:1}],images:[pic],
    research,transmit:loop([['search_web',{query}],['read_web',{id:1}]],(body,index)=>{
      if(!index){assert.match(body.messages[1].content[0].text,/#angle/);assert.match(body.messages[1].content[0].text,/inkasset/)}
      if(index===2)assert.match(body.messages.at(-1).content,/课件资料/);
    })});
  assert.deepEqual(captured,[['search',query],['read',url]]);
  assert.equal(result.toolsUsed,2);
});
test('已保存的旧轮数设置不再中断工具循环',async()=>{
  const result=await runAgent({...request,config:{...request.config,maxSteps:4},transmit:loop(Array(10).fill(['find_text',{query:'三角形'}]))});
  assert.equal(result.stopped,false);assert.equal(result.steps,11);
});
test('子代理可继续超过旧的独立和共享步数，主代理仍能收尾',async()=>{
  const {normalizedHarness}=await import('../src/harness.js');
  const calls=[['send',{to:'architect',message:'检查文件'}],...Array(30).fill(['inspect_project',{}]),null,['inspect_project',{}],null];
  const ids=[];
  const result=await runAgent({...request,config:{...request.config,maxSteps:4},
    harness:{...normalizedHarness(),peerSteps:2},transmit:loop(calls),
    onStep:e=>{if(e.status==='busy')ids.push(e.id)}});
  assert.equal(result.stopped,false);
  assert.equal(result.steps,calls.length);
  assert.deepEqual(ids,Array.from({length:32},(_,i)=>i+1));
});


test('重试时复用候选版本中同一张图，同编号换图不能偷换选中的缩略图',async()=>{
  const {createAttachments}=await import('../src/attachments.js');
  const a=createAttachments({});
  const bytes=new Uint8Array(Buffer.from(pic.split(',')[1],'base64'));
  a.items.push({type:'image',label:'a.png',bytes,thumbnail:pic});
  const first=a.prepare(project,true);
  assert.equal(first.data[0].token,'inkasset://a1');
  assert.deepEqual(first.images,[pic]);
  const after=a.prepare(first.doc,true);
  assert.equal(after.doc.assets.length,1);
  assert.equal(after.data[0].token,'inkasset://a1');
  assert.ok(!JSON.stringify(after.data).includes('iVBOR'));
  delete a.items[0].bytes;
  const different={...first.doc,assets:[{...first.doc.assets[0],url:'data:image/png;base64,x'}]};
  assert.throws(()=>a.prepare(different,true),/素材已改变/);
});
test('链接、片段、嵌套或多层编码的密钥参数不能附加到模型任务',()=>{
  for(const tail of ['?accessToken=sample','?Authorization=sample','#token=sample','?X-Goog-Signature=sample',
      '?next=https%3A%2F%2Fexample.org%2F%3Fapi%255Fkey%3Dfoo','#a=1&auth%6Frization=foo','?X-Amz-Credential=xyz',
      '#/page?access_token=abc','?password=abc','?token%3Dtest']){
    assert.throws(()=>publicLink('https://example.org/'+tail),/凭据/);
  }
  assert.equal(publicLink('https://example.org/abc?id=42#heading'),'https://example.org/abc?id=42#heading');
});


test('服务声明 8K 窗口时，预留工具上下文后仍可直接调用',async()=>{
  const config=configured({provider:'openai',model:'test-agent',output:8192,info:{context:8192}},defaultPreferences());
  assert.equal(config.output,2048);
  let actual=0;
  await runAgent({...request,config,transmit:loop([],body=>{actual=body.max_tokens})});
  assert.equal(actual,2048);
});
test('Ollama 多张缩略图各计一次，原始图像编码仍受独立字节限制',async()=>{
  const image='data:image/jpeg;base64,'+'A'.repeat(143000);
  const estimates=[];
  for(const count of [1,2,3]){
    await assert.rejects(runAgent({project,config:{provider:'ollama',model:'local',context:65536,onUsage:n=>estimates.push(n)},
      images:Array(count).fill(image),prompt:'看图',transmit:async raw=>{
        assert.equal(JSON.parse(raw).messages.at(-1).images.length,count);throw new Error('本地拦截')
      }}),/本地拦截/);
  }
  assert.ok(estimates[2]<6500);assert.equal(estimates[2]-estimates[1],900);
});
test('目标有经验证的进度才自动继续，跨轮保留工具编号并忽略历史轮数限制',async()=>{
  const {runGoalLoop}=await import('../src/agent.js');
  const checks=['run_browser',{actions:[]}],done=item=>['update_goal',{item,note:'已验证'}];
  const run=async(maxSteps,calls)=>{
    const goal=normalizeGoal({title:'完善页面',items:[{label:'第一项'},{label:'第二项'}]});
    const ids=[];
    const result=await runGoalLoop({...request,config:{...request.config,maxSteps},goal,onGoal:(n,note)=>recordGoal(goal,n,note),
      onStep:evt=>{if(evt.status==='ok')ids.push(evt.id)},
      runTests:async()=>({ok:true,width:1194,height:834,checks:[],errors:[],warnings:[]}),transmit:loop(calls)});
    return {goal,result,ids};
  };
  const calls=[checks,done(1),null,checks,done(2),null];
  const all=await run(8,calls);
  assert.equal(all.result.steps,6);assert.deepEqual(all.ids,[1,2,3,4]);
  assert.ok(all.goal.items.every(i=>i.status==='checked'));
  const part=await run(4,calls);
  assert.equal(part.result.steps,6);assert.equal(part.result.stopped,false);assert.equal(part.goal.items[1].status,'checked');
  assert.equal((await run(12,[null,...calls])).result.steps,1);
});

