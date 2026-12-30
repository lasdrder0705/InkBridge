import {test} from 'node:test';
import assert from 'node:assert/strict';
import {runTask} from '../src/agent.js';
import {blankHTML} from '../src/example.js';
import {fromHTML} from '../src/project.js';
import {chatCompletion,ChatResponseError} from '../src/dsh-go/chat-stream.js';
import {runUsage} from '../src/dsh-go/run-info.js';
import {configured,defaultPreferences,modelFeatures,preferenceKey,stepDownThinkingEffort,nextOutputAllowance} from '../src/runtime.js';
import {editingTask} from '../src/jobs.js';
import {newBook,active,isNewDocument,encodeBook,decodeBook} from '../src/revisions.js';
import {attachWorkspace,syncWorkspace,generationRecovery} from '../src/workspaces.js';

const model='k3.2-flash',baseURL='https://api.kimi.com/coding/v1';
const connection={model,baseURL,provider:'openai',mode:'native',tokenField:'auto'};
const prefs={...defaultPreferences(),efforts:[{key:preferenceKey(connection),value:'high'}]};
const prompt='制作一个高二抛物线部分内容的教学html';
const calls=[
  ['inspect_project',{}],['read_source',{start:0,length:6000}],['list_files',{}]
];
const firstPage='<!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><title>抛物线</title></head><body><main><h1>焦点和准线</h1></main></body></html>';
const oldFailure='模型响应异常或未传输完整，本轮未执行工具。';
function blank(){
  const book=newBook(fromHTML('新课件.html',blankHTML),'空白课件',{blank:true});
  attachWorkspace(book);
  return book;
}
function reopen(book){
  syncWorkspace(book);
  const restored=decodeBook(encodeBook(book),book.id);
  attachWorkspace(restored);
  return restored;
}

test('Kimi Code 的自动预算、旧连接、协议和手动额度分开处理',()=>{
  const current=configured(connection,prefs);
  assert.equal(current.effort,'high');
  assert.deepEqual(modelFeatures(current).levels,['auto','low','high','max']);
  assert.equal(current.output,32768);
  assert.equal(current.context,1048576);
  assert.equal(configured({...connection,output:0},prefs).output,32768);
  for(const value of [1024,2048,4096,8192,16384,32768,65536,131072])
    assert.equal(configured({...connection,output:value},prefs).output,value);
  const maxPrefs={...defaultPreferences(),efforts:[{key:preferenceKey(connection),value:'max'}]};
  assert.equal(configured(connection,maxPrefs).output,65536);
  assert.equal(configured({provider:'google',model:'gemini-2.5-pro',baseURL:'https://generativelanguage.googleapis.com/v1beta'},{...defaultPreferences(),efforts:[{key:'google/gemini-2.5-pro',value:'high'}]}).output,65536);
  assert.equal(configured({provider:'anthropic',model:'claude-sonnet-4-6',baseURL:'https://api.anthropic.com/v1'},defaultPreferences()).output,32768);
  assert.equal(configured({provider:'openai',model:'gpt-5',baseURL:'https://api.openai.com/v1'},{...defaultPreferences(),efforts:[{key:'openai/gpt-5',value:'high'}]}).output,65536);
  assert.equal(configured({provider:'deepseek',model:'deepseek-reasoner',baseURL:'https://api.deepseek.com/v1'},defaultPreferences()).output,32768);
  assert.equal(stepDownThinkingEffort({...connection,effort:'max'}),'high');
  assert.equal(stepDownThinkingEffort({...connection,effort:'high'}),'low');
  assert.equal(nextOutputAllowance(32768,1048576,connection),65536);
  assert.equal(nextOutputAllowance(65536,1048576,connection),65536);
  assert.equal(configured({...connection,info:{context:8192}},prefs).output,2048);
  assert.equal(configured({...connection,baseURL:'https://api.kimi.ai/coding/v1'},prefs).output,32768);
  for(const url of ['https://api.kimi.com.example.org/coding/v1','https://api.kimi.com/v1','https://api.moonshot.cn/v1'])
    assert.equal(configured({...connection,baseURL:url},prefs).output,8192);
  assert.equal(configured({...connection,model:'other'},prefs).output,8192);
  assert.equal(configured({...connection,provider:'ollama'},prefs).output,8192);
});

test('重开旧版失败会话恢复原句，附件标签不能变成指令，后续消息和取消不隐式重放',()=>{
  for(const prefix of ['','【第 3 页 · 引用内容】\n']){
    const b=blank();
    b.messages.push({role:'user',text:prefix+prompt},{role:'assistant',text:oldFailure,status:'error'});
    const messages=reopen(b).messages;
    const result=generationRecovery(messages);
    assert.equal(result.prompt,prompt);
    assert.equal(result.reason,'legacy');
    assert.equal(result.hasReferences,!!prefix);
    assert.equal(generationRecovery([...messages,{role:'user',text:'新的要求'}]),undefined);
    const stopped=[messages[0],{...messages[1],text:'任务已停止。'}];
    const before=JSON.stringify(stopped);
    assert.deepEqual(generationRecovery(stopped),{...result,reason:'stopped'});
    assert.equal(JSON.stringify(stopped),before);
    assert.equal(generationRecovery([messages[0],{...messages[1],text:'任务已停止。',status:'ok'}]),undefined);
  }
  for(const state of [{status:'busy'},{status:'error',failure:'limit'},{status:'error',failure:'transport'},{status:'error',failure:'stopped'}]){
    const b=blank(),prefix='【第 4 页 · 图片】\n';
    b.messages.push({role:'user',text:prefix+prompt,promptOffset:prefix.length},
      {role:'assistant',text:'处理中',goalRun:true,...state});
    const retry=generationRecovery(reopen(b).messages);
    assert.equal(retry.prompt,prompt);
    assert.equal(retry.hasReferences,true);
    assert.equal(retry.goalRun,true);
  }
  const old=blank(),lines='不要改原来的【练习题】\n只改标题';
  old.messages.push({role:'user',text:'【第 3 页 · 引用内容】\n'+lines},
    {role:'assistant',text:oldFailure,status:'error'});
  assert.equal(generationRecovery(reopen(old).messages).prompt,lines);
});

function event(delta,finish_reason=null){
  return {model,object:'chat.completion.chunk',id:'offline',created:1,choices:[{index:0,delta,finish_reason}]};
}
function sse(batch,number){
  const {tools=[],end=tools.length?'tool_calls':'stop',cut=false,text,used=128}=batch;
  const frames=[event({role:'assistant',reasoning_content:'本机协议样本'})];
  for(const [index,[name,args]] of tools.entries()){
    const full=JSON.stringify(args);
    const data=cut?full.slice(0,-4):full;
    for(let i=0;i<data.length;i+=67){
      frames.push(event({tool_calls:[{index,type:'function',
        id:!i?'test_'+number+'_'+index:i%2?'':undefined,function:{name,arguments:data.slice(i,i+67)}}]}));
    }
  }
  if(text)frames.push(event({content:text}));
  frames.push(event({},end));
  frames.push({...event({}),usage:{prompt_tokens:3500,completion_tokens:used}});
  return {status:200,body:frames.map(chunk=>'data: '+JSON.stringify(chunk)+'\n\n').join('')+'data: [DONE]\n\n'};
}

async function exercise(book,batches,config,trace){
  const task=editingTask(book),usage=runUsage(config.context);
  const requests=trace.requests=[],writes=trace.writes=[],checks=trace.checks=[];
  trace.tools=[];
  let verified=false;
  try{
    const result=await runTask({
      project:active(book),canWrite:isNewDocument(book),automatic:true,prompt,
      config:{...config,onModelUsage:u=>usage.finish(u)},harness:prefs.harness,
      transmit:(raw,signal)=>chatCompletion(async body=>{
        const input=JSON.parse(body),i=requests.length;
        requests.push(input);
        assert.ok(batches[i],'发生未预期的模型请求');
        assert.equal(input.stream,true);
        assert.equal(input.reasoning_effort,'high');
        assert.equal(input.max_tokens,config.output);
        usage.begin(i,3300);
        usage.progress(i,27000,100);
        return sse(batches[i],i);
      },raw,signal),
      onChange:doc=>{writes.push(doc.source);task.write(doc,'本机回归')},
      onStep:s=>{if(s.status==='ok')trace.tools.push(s.name)},
      runTests:async(html,options)=>{
        checks.push([options.width,options.height,html]);
        return {...options,ok:true,checks:[]};
      }
    });
    verified=!result.incomplete&&!result.stopped&&result.reports.every(r=>r.ok);
  }finally{
    trace.metrics=usage.snapshot();
    trace.entry=task.complete(verified);
  }
}

test('515 字空白稿读三次，再发长工具参数。截断时不修改，完整时按实际用量落盘并检查',async()=>{
  const html=firstPage.replace('</main>','<p>'+'本地课件'.repeat(6400)+'</p></main>');
  const config=configured({...connection,output:8192},prefs);
  for(const [end,cut,reason] of [['length',true,'limit'],['length',false,'limit'],
        ['tool_calls',true,'arguments'],[null,false,'interrupted'],['tool_calls',false,null]]){
    const b=blank(),trace={};
    assert.equal(active(b).source.length,blankHTML.length);
    assert.ok(active(b).source.includes(':root'));
    const job=exercise(b,[{tools:calls},{tools:[['write_document',{html}]],cut,end,used:8192},{text:'写入完成'}],config,trace);
    if(reason){
      await assert.rejects(job,e=>e instanceof ChatResponseError&&e.reason===reason);
      assert.equal(trace.requests.length,2);
      assert.deepEqual(trace.tools,calls.map(([name])=>name));
      assert.equal(trace.metrics.output,8320);
      assert.equal(trace.metrics.input,7000);
      assert.equal(trace.metrics.approximate,false);
      assert.equal(trace.writes.length,0);
      assert.equal(trace.checks.length,0);
      assert.equal(active(reopen(b)).source,blankHTML);
    }else{
      await job;
      assert.equal(trace.writes.length,1);
      assert.equal(active(reopen(b)).source,html);
      assert.equal(trace.checks.length,1);
      assert.deepEqual(trace.checks[0].slice(0,2),[1194,834]);
    }
    const history=trace.requests[1].messages.slice(-4);
    assert.equal(history[0].reasoning_content,'本机协议样本');
    assert.deepEqual(history.slice(1).map(m=>m.tool_call_id),history[0].tool_calls.map(t=>t.id));
  }
});

test('分轮写完整页面后遇到截断，重开保留已完成部分，只局部续写并复查三个尺寸',async()=>{
  const config={...configured(connection,prefs),resumeGeneration:true};
  const section=i=>'<section id="p'+i+'"><h2>练习 '+i+'</h2><p>'+'点到焦点的距离等于它到准线的距离。'.repeat(63)+'</p></section>';
  const changes=Array.from({length:25},(_,i)=>({tools:[['replace_text',{changes:[{before:'</main>',after:section(i)+'</main>'}]}]]}));
  const first=blank(),a={};
  await assert.rejects(exercise(first,[{tools:[['write_document',{html:firstPage}]]},...changes,
    {tools:[['write_file',{revision:26,path:'theme.css',content:'/*未完成内容*/'}]],end:'length',cut:true}],config,a),{reason:'limit'});
  assert.equal(a.writes.length,26);
  assert.ok(a.entry.needsCheck);
  // 续写提示放入本轮 user 消息而非污染 system prompt；同轮工具表保持稳定以命中 Prompt Cache
  assert.doesNotMatch(a.requests[0].messages[0].content,/上次生成中断/);
  assert.match(a.requests[0].messages[1].content,/上次生成中断/);
  assert.match(a.requests[0].messages[0].content,/分轮写入/);
  assert.ok(a.requests[0].tools.some(t=>t.function.name==='write_document'));
  assert.deepEqual(a.requests[1].tools.map(t=>t.function.name),a.requests[0].tools.map(t=>t.function.name));
  const b=reopen(first),prev=active(b).source;
  assert.ok(prev.length>26000);
  assert.ok(prev.includes(section(24)));
  assert.doesNotMatch(prev,/未完成内容/);
  const next={};
  await exercise(b,[{tools:[['write_file',{revision:0,path:'theme.css',content:'h1{color:navy}'}]]},
    {tools:[['write_file',{revision:1,path:'app.js',content:'document.title="抛物线练习";'}]]},{text:'已完成'}],config,next);
  const final=active(reopen(b)).source;
  assert.ok(next.requests.every(r=>r.tools.every(t=>t.function.name!=='write_document')));
  assert.match(next.requests[0].messages[1].content,/保留已写入/);
  assert.match(final,/theme\.css/);
  assert.match(final,/app\.js/);
  assert.equal(final.match(/<section /g).length,25);
  assert.equal(next.checks.length,1);
  assert.deepEqual(next.checks[0].slice(0,2),[1194,834]);
  assert.ok(next.checks.every(([, ,html])=>html===final));
  assert.equal(next.entry.needsCheck,false);
});

test('Ollama 结束异常、参数缺失或混合损坏工具时整批不执行',async()=>{
  const valid={function:{name:'write_document',arguments:{html:firstPage}}};
  for(const [done,done_reason,bad,reason] of [
    [true,'length',null,'limit'],[false,'stop',null,'interrupted'],
    [true,'stop',{function:{name:'run_browser'}},'arguments'],
    [true,'stop',{function:{name:'replace_text',arguments:'{'}},'arguments'],
    [true,'stop',{function:{name:'',arguments:{}}},'arguments']
  ]){
    let requested=0,changed=0;
    await assert.rejects(runTask({project:active(blank()),canWrite:true,automatic:true,prompt,
      config:{provider:'ollama',model:'test'},
      transmit:async()=>{
        requested++;
        return {status:200,body:JSON.stringify({done,done_reason,message:{role:'assistant',tool_calls:bad?[valid,bad]:[valid]}})};
      },
      onChange:()=>{changed++},runTests:async()=>{throw new Error('错误地触发了检查')}
    }),{reason});
    assert.equal(changed,0);
    assert.equal(requested,1);
  }
});

test('autoRecoverLimit 遇到 length 截断时自动降档思考强度与升档额度，保留已写进度并严格限制最多重试 2 次',async()=>{
  const maxPrefs={...defaultPreferences(),efforts:[{key:preferenceKey(connection),value:'max'}]};
  const maxConfig=configured({...connection,output:32768},maxPrefs);
  assert.equal(maxConfig.effort,'max');
  assert.equal(maxConfig.output,32768);

  // 场景 1：首轮 max + 32768 触发 length 截断 -> 自动降档至 high + 65536，二次仍截断 -> 降档至 low + 65536 后成功落盘
  {
    const b=blank();
    const seen=[];
    const steps=[];
    const htmlWithPart=firstPage.replace('</main>','<section id="s1"><h2>焦点</h2></section></main>');
    const batches=[
      {tools:[['write_document',{html:firstPage}]]},
      {tools:[['replace_text',{changes:[{before:'</main>',after:'<section id="s1"><h2>焦点</h2></section></main>'}]}]],end:'length',cut:true,used:32768},
      {tools:[['replace_text',{changes:[{before:'</main>',after:'<section id="s1"><h2>焦点</h2></section></main>'}]}]],end:'length',cut:true,used:65536},
      {tools:[['replace_text',{changes:[{before:'</main>',after:'<section id="s1"><h2>焦点</h2></section></main>'}]}]]},
      {text:'已分步完成抛物线课件。'}
    ];
    let idx=0;
    const res=await runTask({
      project:active(b),canWrite:true,automatic:true,autoRecoverLimit:true,prompt,
      config:maxConfig,harness:maxPrefs.harness,
      transmit:(raw,signal)=>chatCompletion(async body=>{
        const req=JSON.parse(body);
        seen.push({effort:req.reasoning_effort,maxTokens:req.max_tokens,lastUser:req.messages.findLast(m=>m.role==='user')?.content||''});
        return sse(batches[idx++],idx);
      },raw,signal),
      onChange:doc=>{b.current=doc},
      onStep:s=>steps.push(s),
      runTests:async(html,options)=>({...options,ok:true,checks:[]})
    });
    assert.equal(res.changed,true);
    assert.equal(res.outputLimited,false);
    assert.equal(res.limitRecoveries,2);
    assert.equal(res.project.source,htmlWithPart);
    assert.deepEqual(seen.map(s=>[s.effort,s.maxTokens]),[
      ['max',32768],
      ['max',32768],
      ['high',65536],
      ['low',65536],
      ['low',65536]
    ]);
    assert.match(seen[2].lastUser,/第 1 次降档/);
    assert.match(seen[2].lastUser,/保留已有成果/);
    assert.match(seen[3].lastUser,/第 2 次降档/);
    const recoverySteps=steps.filter(s=>s.name==='recover_limit');
    assert.equal(recoverySteps.length,2);
    assert.match(recoverySteps[0].detail,/最高 → 高/);
    assert.match(recoverySteps[1].detail,/高 → 低/);
  }

  // 场景 2：连续 3 次 length 截断必须在第 2 次自动恢复失败后停止（严防无限循环），并携带恢复元信息
  {
    const b=blank();
    let callsCount=0;
    await assert.rejects(
      runTask({
        project:active(b),canWrite:true,automatic:true,autoRecoverLimit:true,prompt,
        config:maxConfig,harness:maxPrefs.harness,
        transmit:(raw,signal)=>chatCompletion(async()=>{
          callsCount++;
          return sse({tools:[['write_document',{html:firstPage}]],end:'length',cut:true,used:32768},callsCount);
        },raw,signal),
        runTests:async(html,options)=>({...options,ok:true,checks:[]})
      }),
      err=>{
        assert.ok(err instanceof ChatResponseError);
        assert.equal(err.reason,'limit');
        assert.equal(err.limitRecoveries,2);
        assert.equal(err.effectiveEffort,'low');
        assert.equal(err.effectiveOutput,65536);
        return true;
      }
    );
    assert.equal(callsCount,3);
  }
});
