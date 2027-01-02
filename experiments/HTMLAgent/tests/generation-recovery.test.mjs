import {test} from 'node:test';
import assert from 'node:assert/strict';
import {runTask} from '../src/agent.js';
import {native} from '../src/bridge.js';
import {ModelRequestTimeout} from '../src/model-timeout.js';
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
    const data=cut===true||cut===index?full.slice(0,-4):full;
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

test('完整开发任务在复查修复时超时，同一工具循环接回原始报错与读文件结果，不重放写入',async()=>{
  const writes=[],seen=[],steps=[],outputs=[],usage=[];
  const batches=[
    {tools:[['write_document',{html:firstPage}]]},
    {text:'完成初稿'},
    {tools:[['list_files',{}],['read_file',{path:'index.html'}]]},
    {timeout:'stall'},
    {text:'已修复完成'},
    {tools:[['replace_text',{changes:[{before:'焦点和准线',after:'练习题'}]}]]},
    {text:'修复完成'}
  ];
  const result=await runTask({
    project:active(blank()),canWrite:true,automatic:true,autoRecoverArguments:true,autoRecoverTimeout:true,
    prompt,config:{...configured({...connection,model:'k3.1-pro'},prefs),onModelOutput:o=>outputs.push(o),
      onModelUsage:u=>usage.push(u)},harness:prefs.harness,
    transmit:(raw,signal)=>chatCompletion(async body=>{
      const req=JSON.parse(body);
      seen.push(req.messages);
      const batch=batches[seen.length-1];
      assert.ok(batch,'不能从头重复模型请求');
      if(batch.timeout)throw new ModelRequestTimeout(batch.timeout);
      return sse(batch,seen.length);
    },raw,signal),
    onChange:doc=>writes.push(doc.source),onStep:s=>steps.push({...s}),
    runTests:async(html,options)=>{
      const ok=html.includes('练习题');
      return {...options,ok,visualOk:true,checks:[],errors:ok?[]:['首屏缺少练习题']};
    }
  });
  assert.equal(result.stopped,false);
  assert.equal(result.incomplete,false);
  assert.ok(result.reports.length>0&&result.reports.every(r=>r.ok));
  assert.deepEqual(writes,[firstPage,firstPage.replace('焦点和准线','练习题')]);
  assert.equal(seen.length,7);
  assert.deepEqual(seen[4].slice(0,-1),seen[3]);
  assert.match(JSON.stringify(seen[4]),/首屏缺少练习题/);
  assert.match(JSON.stringify(seen[4].at(-1)),/中途停止输出.*保留已成功/);
  assert.doesNotMatch(JSON.stringify(seen[5]),/中途停止输出/);
  assert.match(JSON.stringify(seen[5].at(-1)),/复查仍未通过/);
  assert.equal(outputs.length,5);
  assert.equal(usage.length,7);
  assert.deepEqual(steps.filter(s=>s.name==='recover_timeout').map(s=>s.status),['busy','ok']);
});

const damagedQuiz = firstPage.replace('</body>',()=>"\n<script>\nconst items=[\n['$\\underbrace{x}$','$\\frac{1}{3}$'],\nconst ready=true;\n</script></body>");
const fixedQuiz = damagedQuiz.replace('\\underbrace','\\\\underbrace').replace('\\frac','\\\\frac').replace('const ready','];\nconst ready');
function quizProbe(html,options) {
  const i=html.indexOf("'$\\underbrace");
  const error='脚本错误（第 '+html.slice(0,i).split('\n').length+' 行）：SyntaxError: \\u can only be followed by a Unicode character sequence';
  return {...options,ok:i<0,visualOk:true,errors:i<0?[]:[error],checks:[]};
}

test('完整权限下自动复测同一组操作，只有已通过的候选才更新稿件并告知模型新修订号', async()=>{
  for (const resume of [false,true]) {
    const requests=[],probes=[],writes=[];
    const batches=resume ? [{text:'已检查'}] : [
      {tools:[['write_document',{html:damagedQuiz}]]},
      {tools:[['run_browser',{actions:[{op:'evaluate',code:'document.title'}]}]]},
      {text:'已检查'}
    ];
    const result=await runTask({
      project:resume?fromHTML('填空',damagedQuiz):active(blank()),canWrite:!resume,automatic:true,prompt,
      config:{...configured(connection,prefs),resumeGeneration:resume,resumeSavedDraft:resume},harness:prefs.harness,
      transmit:(raw,signal)=>chatCompletion(async body=>{
        requests.push(JSON.parse(body).messages);
        return sse(batches[requests.length-1],requests.length);
      },raw,signal),
      onChange:doc=>writes.push(doc.source),
      runTests:async(html,options)=>{probes.push(options);return quizProbe(html,options)}
    });
    assert.equal(result.changed,true);
    assert.equal(result.project.source,fixedQuiz);
    assert.deepEqual(writes,resume?[fixedQuiz]:[damagedQuiz,fixedQuiz]);
    assert.ok(result.reports.every(r=>r.ok));
    assert.deepEqual(probes[0],probes[1]);
    assert.match(JSON.stringify(requests.at(-1)),/已自动修正 2 处公式字符串转义并补齐数据数组结尾/);
    assert.match(JSON.stringify(requests.at(-1)),/revision\\?":(1|2)/);
    assert.equal(requests.length,batches.length);
  }
});

test('不在浏览普通文档、计划、只读、手动审批、复测失败和取消时自动写入', async()=>{
  for (const kind of ['ordinary','plan','readOnly','manual','visual','check','exception','abort']) {
    const writes=[],requests=[],controller=new AbortController();
    let probes=0;
    const task=runTask({
      project:fromHTML('填空',damagedQuiz),canWrite:false,automatic:kind!=='manual',prompt,
      readOnly:kind==='readOnly',plan:kind==='plan',signal:controller.signal,
      config:{...configured(connection,prefs),resumeGeneration:true,resumeSavedDraft:kind!=='ordinary'},harness:prefs.harness,
      transmit:(raw,signal)=>chatCompletion(async body=>{
        requests.push(JSON.parse(body).messages);
        return sse({text:'已查看'},requests.length);
      },raw,signal),
      onChange:doc=>writes.push(doc.source),
      runTests:async(html,options)=>{
        probes++;
        const report=quizProbe(html,options);
        if(!report.ok)return report;
        if(kind==='exception')throw new Error('复测失败');
        if(kind==='abort')controller.abort();
        if(kind==='visual')report.visualOk=false;
        if(kind==='check')report.checks=[{ok:false,detail:'断言未通过'}];
        return report;
      }
    });
    if(kind==='abort')await assert.rejects(task,{name:'AbortError'});
    else assert.equal((await task).project.source,damagedQuiz);
    assert.deepEqual(writes,[]);
    if(['visual','check','exception','abort'].includes(kind)) {
      assert.equal(probes,2);
      if(kind!=='abort')assert.match(JSON.stringify(requests[0]),/inline\/script-1.js 第 3 行/);
    } else assert.equal(probes,0);
  }
});

test('两次无效浏览器指令后独立检查现稿，把复测结果连同具体错误反馈给模型，再执行修正的交互测试',async()=>{
  const batches=[
    {tools:[['write_document',{html:damagedQuiz}]]},
    {tools:[['run_browser',{actions:[{op:'evaluate'}]}]]},
    {tools:[['run_browser',{actions:[{op:'evaluate',caption:'无效脚本字段'}]}]]},
    {tools:[['run_browser',{actions:[{op:'assert',code:'document.title.length>0'}]}]]},
    {text:'已验证'}
  ];
  const requests=[],probes=[],writes=[];
  const result=await runTask({
    project:active(blank()),canWrite:true,automatic:true,prompt,autoRecoverArguments:true,
    config:configured(connection,prefs),harness:prefs.harness,
    transmit:(raw,signal)=>chatCompletion(async body=>{
      requests.push(JSON.parse(body).messages);
      return sse(batches[requests.length-1],requests.length);
    },raw,signal),
    onChange:doc=>writes.push(doc.source),
    runTests:async(html,options)=>{probes.push(options.actions);return quizProbe(html,options)}
  });
  assert.deepEqual(writes,[damagedQuiz,fixedQuiz]);
  assert.deepEqual(probes,[[],[],[{op:'assert',code:'document.title.length>0'}]]);
  const last=JSON.stringify(requests[3].at(-1));
  assert.match(last,/actions\[0\]\.code/);
  assert.match(last,/已自动修正 2 处公式字符串/);
  assert.doesNotMatch(last,/无效脚本字段/);
  assert.equal(result.incomplete,false);
});

test('原生超时标记仅对模型接口生效，主动取消、非全权限和普通错误不补发',async()=>{
  const original=globalThis.window;
  const message={modelError:'timeout',phase:'first'};
  globalThis.window={webkit:{messageHandlers:{lab:{postMessage:async()=>message}}}};
  try{
    for(const phase of ['first','stall','duration','transport']){
      message.phase=phase;
      await assert.rejects(native('model'),e=>e instanceof ModelRequestTimeout&&e.phase===phase);
      assert.deepEqual(await native('check'),message);
    }
  }finally{
    if(original===undefined)delete globalThis.window;
    else globalThis.window=original;
  }
  for(const options of [{automatic:false},{plan:true},{readOnly:true},{autoRecoverTimeout:false},{stop:true},{http:true}]){
    let count=0;
    const c=new AbortController();
    await assert.rejects(runTask({
      project:active(blank()),canWrite:true,automatic:true,autoRecoverTimeout:true,autoRecoverArguments:true,prompt,
      config:configured(connection,prefs),harness:prefs.harness,signal:c.signal,...options,
      transmit:async()=>{
        count++;
        if(options.http)throw new Error('模拟非网关超时');
        throw new ModelRequestTimeout('first');
      },
      onStep:s=>{if(options.stop&&s.name==='recover_timeout')c.abort()},
      onChange:()=>assert.fail('不应写入')
    }),e=>options.stop?e.name==='AbortError':options.http?e.message==='模拟非网关超时':e instanceof ModelRequestTimeout);
    assert.equal(count,1);
  }
});

test('evaluate 缺少 code 后遇到超时，补发仍保留具体参数说明，同批写入不提前生效',async()=>{
  const seen=[],writes=[],checks=[];
  const batches=[
    {tools:[['write_document',{html:firstPage}],['run_browser',{actions:[{op:'read'},{op:'evaluate',caption:'非法字段内容'}]}]]},
    {timeout:'duration'},
    {tools:[['write_document',{html:firstPage}]]},
    {tools:[['run_browser',{actions:[{op:'evaluate',code:'document.title'}]}]]},
    {text:'写入完成'}
  ];
  const result=await runTask({
    project:active(blank()),canWrite:true,automatic:true,autoRecoverTimeout:true,autoRecoverArguments:true,prompt,
    config:configured(connection,prefs),harness:prefs.harness,
    transmit:(raw,signal)=>chatCompletion(async body=>{
      seen.push(JSON.parse(body).messages);
      const batch=batches[seen.length-1];
      if(batch.timeout)throw new ModelRequestTimeout(batch.timeout);
      return sse(batch,seen.length);
    },raw,signal),
    onChange:doc=>writes.push([seen.length,doc.source]),
    runTests:async(html,options)=>{checks.push(options.actions);return {...options,ok:true,visualOk:true,checks:[]}}
  });
  assert.deepEqual(writes,[[3,firstPage]]);
  assert.equal(result.incomplete,false);
  for(const ix of [1,2]){
    assert.match(JSON.stringify(seen[ix].at(-1)),/第 2 个工具 run_browser，参数 actions\[1\]\.code.*document.title/);
    assert.doesNotMatch(JSON.stringify(seen[ix]),/非法字段内容/);
  }
  assert.ok(checks.some(list=>list?.[0]?.code==='document.title'));
});

test('写入后耗尽单步重试，换一步接管，再无进展则暂停，最后一份工作副本只写一次',async()=>{
  let count=0;
  const writes=[];
  await assert.rejects(runTask({
    project:active(blank()),canWrite:true,automatic:true,autoRecoverTimeout:true,autoRecoverArguments:true,prompt,
    config:configured(connection,prefs),harness:prefs.harness,
    transmit:(raw,signal)=>chatCompletion(async()=>{
      count++;
      if(count===1)return sse({tools:[['write_document',{html:firstPage}]]},1);
      throw new ModelRequestTimeout('transport');
    },raw,signal),
    onChange:doc=>writes.push(doc.source),
    runTests:async(html,options)=>({...options,ok:true,visualOk:true,checks:[]})
  }),e=>e instanceof ModelRequestTimeout&&e.recoveries===2&&e.budgetReached);
  assert.equal(count,7);
  assert.deepEqual(writes,[firstPage]);
});

test('全权限下工具参数损坏只重请当前一步，保留已写的公式和工具结果，最终检查完整工作副本',async()=>{
  const book=blank(),task=editingTask(book),seen=[],writes=[],checks=[],steps=[];
  const page=firstPage.replace('焦点和准线','公式填空');
  const formula=String.raw`<p>椭圆 $\frac{x^2}{a^2}+\frac{y^2}{b^2}=1$</p>`;
  const patch=after=>['replace_text',{changes:[{before:'</main>',after:after+'</main>'}]}];
  const batches=[
    {tools:[['write_document',{html:page}]]},
    {tools:[patch('<p>三角函数</p>')]},
    {tools:[patch('<p>不得执行的半批</p>'),patch('禁止回传的残片')],cut:1,used:1400},
    {tools:[patch(formula)]},
    {text:'完成'}
  ];
  const result=await runTask({
    project:active(book),canWrite:true,automatic:true,autoRecoverArguments:true,prompt:'制作高中公式填空，包括椭圆',
    config:configured({...connection,model:'k3.1-pro',effort:'high'},prefs),harness:prefs.harness,
    transmit:(raw,signal)=>chatCompletion(async body=>{
      const req=JSON.parse(body),index=seen.length;
      seen.push(req);
      assert.ok(batches[index],'不可重复执行已完成的工具');
      return sse(batches[index],index);
    },raw,signal),
    onStep:s=>steps.push(s),
    onChange:doc=>{writes.push(doc.source);task.write(doc,'本机填空测试')},
    runTests:async(html,options)=>{checks.push(html);return {...options,ok:true,visualOk:true,checks:[]}}
  });
  const expected=page.replace('</main>','<p>三角函数</p>'+formula+'</main>');
  assert.equal(seen.length,5);
  assert.equal(writes.length,3);
  assert.equal(result.project.source,expected);
  assert.equal(result.changed,true);
  assert.equal(result.incomplete,false);
  assert.equal(result.stopped,false);
  assert.equal(result.inputTokens,5*3500);
  assert.equal(result.outputTokens,4*128+1400);
  assert.deepEqual(seen[3].messages.slice(0,-1),seen[2].messages);
  const correction=JSON.stringify(seen[3].messages.at(-1));
  assert.match(correction,/参数.*JSON/);
  assert.match(correction,/第 2 个工具 replace_text，参数 changes\[0\]\.after，第 1 行第 \d+ 列.*缺少结束双引号/);
  assert.match(correction,/重新提交修正后的完整工具调用/);
  assert.doesNotMatch(JSON.stringify([steps,seen,result.sessionState,writes]),/不得执行的半批|禁止回传的残片/);
  assert.equal(steps.filter(s=>s.name==='recover_arguments'&&s.status==='ok').length,1);
  assert.ok(checks.length>0&&checks.every(html=>html.includes('三角函数')&&html.includes('椭圆')));
  task.complete(true);
  assert.equal(active(reopen(book)).source,expected);
});

test('同一步连续纠正两次，写入成功后另一步残缺还能纠正，错误提示不累积',async()=>{
  const seen=[],writes=[],steps=[],usage=[];
  const patch=['replace_text',{changes:[{before:'抛物线',after:'椭圆'}]}];
  const create=['write_document',{html:firstPage}];
  const batches=[
    {tools:[create],cut:true,end:null},
    {tools:[create],cut:true},
    {tools:[create]},
    {tools:[patch],cut:true},
    {tools:[patch]},
    {text:'完成'}
  ];
  const res=await runTask({
    project:active(blank()),canWrite:true,automatic:false,autoRecoverArguments:true,prompt,
    config:{...configured(connection,prefs),onModelUsage:u=>usage.push(u)},harness:prefs.harness,
    transmit:(raw,signal)=>chatCompletion(async body=>{
      seen.push(JSON.parse(body).messages);
      return sse(batches[seen.length-1],seen.length);
    },raw,signal),
    onChange:doc=>writes.push(doc.source),onStep:s=>steps.push({...s}),
    runTests:async(html,options)=>({...options,ok:true,visualOk:true,checks:[]})
  });
  assert.deepEqual(writes,[firstPage,firstPage.replace('抛物线','椭圆')]);
  assert.equal(res.steps,6);
  assert.equal(res.inputTokens,6*3500);
  assert.equal(res.outputTokens,6*128);
  assert.equal(usage.length,6);
  assert.equal(steps.filter(s=>s.name==='recover_arguments'&&s.status==='ok').length,2);
  assert.deepEqual(seen[1].slice(0,-1),seen[0]);
  assert.deepEqual(seen[2].slice(0,-1),seen[0]);
  assert.match(JSON.stringify(seen[1].at(-1)),/第 1 次错误.*write_document，参数 html/);
  assert.match(JSON.stringify(seen[2].at(-1)),/第 2 次错误.*进一步缩小/);
  assert.doesNotMatch(JSON.stringify(seen[3]),/本步骤第/);
  assert.match(JSON.stringify(seen[4].at(-1)),/第 1 次错误.*replace_text/);
  assert.doesNotMatch(JSON.stringify(seen[5]),/本步骤第/);
});

test('参数是合法 JSON 但缺少必填字段时，整批退回，模型修正后才执行',async()=>{
  const seen=[],writes=[];
  const batches=[
    {tools:[['write_document',{html:firstPage}],['replace_text',{changes:[
      {before:'不应回传的词',after:'无效批次'},{before:'抛物线'}
    ]}]]},
    {tools:[['write_document',{html:firstPage.replace('抛物线','椭圆')}]]},
    {text:'完成'}
  ];
  const result=await runTask({
    project:active(blank()),canWrite:true,automatic:true,autoRecoverArguments:true,prompt,
    config:configured(connection,prefs),harness:prefs.harness,
    transmit:(raw,signal)=>chatCompletion(async body=>{
      seen.push(JSON.parse(body).messages);
      return sse(batches[seen.length-1],seen.length);
    },raw,signal),
    onChange:doc=>writes.push(doc.source),
    runTests:async(html,options)=>({...options,ok:true,visualOk:true,checks:[]})
  });
  assert.equal(writes.length,1);
  assert.equal(writes[0],firstPage.replace('抛物线','椭圆'));
  assert.match(JSON.stringify(seen[1].at(-1)),/第 2 个工具 replace_text，参数 changes\[1\]\.after.*缺少必填字段.*字符串/);
  assert.doesNotMatch(JSON.stringify(seen),/不应回传的词|无效批次/);
  assert.equal(result.incomplete,false);
  assert.equal(result.outputTokens,3*128);
});

test('纠正时仅口头宣告完成不能替代实际调用，未通过校验的答复不会写入对话',async()=>{
  const seen=[],outputs=[],writes=[];
  const batches=[
    {tools:[['write_document',{}]],text:'错误调用的说明'},
    {text:'还未调用就声称完成'},
    {tools:[['write_document',{html:firstPage}]]},
    {text:'已写入'}
  ];
  const res=await runTask({
    project:active(blank()),canWrite:true,automatic:true,autoRecoverArguments:true,prompt,
    config:{...configured(connection,prefs),onModelOutput:o=>outputs.push(o)},harness:prefs.harness,
    transmit:(raw,signal)=>chatCompletion(async body=>{
      seen.push(JSON.parse(body).messages);
      return sse(batches[seen.length-1],seen.length);
    },raw,signal),
    onChange:doc=>writes.push(doc.source),
    runTests:async(html,options)=>({...options,ok:true,visualOk:true,checks:[]})
  });
  assert.deepEqual(writes,[firstPage]);
  assert.match(JSON.stringify(seen[2].at(-1)),/未收到修正后的工具调用.*write_document，参数 html/);
  assert.doesNotMatch(JSON.stringify([outputs,seen,res.sessionState]),/还未调用就声称完成|错误调用的说明/);
  assert.deepEqual(outputs.map(o=>o.hasTools),[true,false]);
});

test('文本兼容模式只对可识别的损坏指令要求完整重发，保持文本协议',async()=>{
  const seen=[],usage=[],writes=[];
  const batches=[
    {text:'{"tool":"write_document","args":{"html":"私有残片'},
    {text:JSON.stringify({tool:'write_document',args:{html:firstPage}})},
    {text:JSON.stringify({answer:'完成'})}
  ];
  const res=await runTask({
    project:active(blank()),canWrite:true,automatic:false,autoRecoverArguments:true,prompt,
    config:{...configured(connection,prefs),mode:'text',onModelUsage:u=>usage.push(u)},harness:prefs.harness,
    transmit:(raw,signal)=>chatCompletion(async body=>{
      const r=JSON.parse(body);
      assert.equal(r.tools,undefined);
      seen.push(r.messages);
      return sse(batches[seen.length-1],seen.length);
    },raw,signal),
    onChange:doc=>writes.push(doc.source),
    runTests:async(html,options)=>({...options,ok:true,visualOk:true,checks:[]})
  });
  assert.deepEqual(writes,[firstPage]);
  assert.equal(usage.length,3);
  assert.equal(res.inputTokens,3*3500);
  assert.match(JSON.stringify(seen[1].at(-1)),/write_document，参数 args\.html.*双引号.*文本兼容模式/);
  assert.doesNotMatch(JSON.stringify(seen),/私有残片/);
});

test('只限制同一步连续纠正，关闭自动恢复、只读和取消时都不补发，计划模式支持工具参数恢复',async()=>{
  for(const [options,expected] of [
    [{},3],[{autoRecoverArguments:false},1],[{automatic:false},3],[{readOnly:true},1],[{plan:true},3],[{cancel:true},1]
  ]){
    const controller=new AbortController();
    let attempts=0;
    await assert.rejects(runTask({
      project:active(blank()),canWrite:true,automatic:true,autoRecoverArguments:true,prompt,
      config:configured(connection,prefs),harness:prefs.harness,signal:controller.signal,...options,
      transmit:(raw,signal)=>chatCompletion(async()=>{
        attempts++;
        if(options.cancel)controller.abort();
        return sse({tools:[['write_document',{html:firstPage}]],cut:true},attempts);
      },raw,signal),
      onChange:()=>assert.fail('无效参数不能写入')
    }),e=>options.cancel?e.name==='AbortError':e instanceof ChatResponseError&&e.reason==='arguments'&&
      (expected===1||e.argumentRepairs===2&&e.toolIssue.includes('参数 html')));
    assert.equal(attempts,expected);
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
    assert.match(seen[2].lastUser,/第 1 个工具 replace_text，参数 changes\[0\]\.after/);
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
