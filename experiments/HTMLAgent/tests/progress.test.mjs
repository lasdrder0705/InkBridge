import { test } from 'node:test';
import assert from 'node:assert/strict';
import { runTask, projectFingerprint, createCriticReviewRegistry, rememberCheck, findAuthoritativeQAFailure } from '../src/agent.js';
import { finalAnswerText } from '../src/development.js';
import { normalizedHarness } from '../src/harness.js';
import { fromHTML, fromFiles } from '../src/project.js';
import { blankHTML } from '../src/example.js';
import { ChatResponseError } from '../src/dsh-go/chat-stream.js';
import { developmentProgress, requestsDevelopment } from '../src/development-progress.js';

const doc = fromHTML('palette.html', '<!DOCTYPE html><html><body><h1>色卡0</h1></body></html>');
const pixel = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/w8AAgMBgwVjHEoAAAAASUVORK5CYII=';
const config = { provider: 'openai', model: 'offline', context: 65536, output:4096 };
const team = normalizedHarness({ agent:'builder', team:true, strictReview:true });
const ok = (_, o) => ({ width:o.width, height:o.height, ok:true, visualOk:true, checks:[], errors:[], warnings:[] });
const edit = (before, after) => ['replace_text', { changes:[{ before, after }] }];
const change = n => edit('色卡' + (n-1), '色卡' + n);
const browser = (...actions) => ['run_browser', { actions }];
const check = { op:'assert', code:"document.querySelector('h1').textContent === '色卡2'" };
const malformed = browser({op:'click',selector:'#never'}, {op:'evaluate'});
const opts = {
  automatic:true, project:doc, prompt:'实现新的配色工具', config, runTests:ok,
  autoRecoverArguments:true, autoRecoverLimit:true, autoRecoverTimeout:true
};
function offline(handler) {
  let calls = 0;
  return async (raw, signal, agent) => {
    signal?.throwIfAborted();
    assert.ok(++calls < 80, '测试不应陷入无进展循环');
    const reply = await handler(JSON.parse(raw), agent, calls);
    assert.notEqual(reply, undefined, '意外请求 ' + agent + ' 第 ' + calls + ' 次');
    const message = {role:'assistant', content:typeof reply === 'string' ? reply : null};
    if (Array.isArray(reply)) {
      const batch = Array.isArray(reply[0]) ? reply : [reply];
      message.tool_calls = batch.map(([name,args],index)=>({id:'tc'+calls+'_'+index,type:'function',
        function:{name,arguments:JSON.stringify(args)}}));
    }
    return {status:200, body: JSON.stringify({id:'r'+calls,object:'chat.completion',model:'offline',created:1,
      choices:[{index:0,message,finish_reason:message.tool_calls ? 'tool_calls':'stop'}]})};
  };
}

test('架构子任务连续缺 actions[1].code，主助手保留诊断并接手新建项目，错误批次的点击从未运行',async()=>{
  const draft = '<!doctype html><html><body><button>开始计时</button></body></html>';
  const primary = [['send',{to:'architect',message:'检查现有实现'}], malformed, malformed, malformed,
    ['write_document',{html:draft}], browser({op:'visible',selector:'button'}), '已完成'];
  let child=0, checkedOriginal=0, checkedButton=0;
  const changes=[];
  const result = await runTask({...opts, project:fromHTML('计时器',blankHTML), canWrite:true,
    prompt:'制作一个倒计时器', harness:team,
    transmit:offline((req,agent)=>{
      if(agent==='架构与视觉总监'){
        child++;
        assert.equal(req.tools.some(t=>t.function.name==='write_document'),false);
        if(child>1)assert.match(JSON.stringify(req.messages),/actions\[1\]\.code/);
        return malformed;
      }
      if(primary.length===6) assert.match(JSON.stringify(req.messages),/直接接手/);
      if(primary.length===3) assert.match(JSON.stringify(req.messages),/更换操作方式/);
      return primary.shift();
    }),
    onChange:p=>changes.push(p.source),
    runTests:(html,o)=>{
      assert.ok(!o.actions.some(a=>a.selector==='#never'));
      if(!html.includes('开始计时')) checkedOriginal++;
      if(o.actions.some(a=>a.op==='visible'))checkedButton++;
      return ok(html,o);
    }});
  assert.equal(child,3);
  assert.ok(checkedOriginal>=1);
  assert.equal(checkedButton,1);
  assert.deepEqual(changes,[draft]);
  assert.equal(result.incomplete,false);
  assert.equal(result.report.ok,true);
});

test('相同错误持续出现时，源码连续更新五次仍然复测，最后才允许交付', async()=>{
  const actions=Array.from({length:6},(_,i)=>[change(i+1),'这一版已完成']).flat();
  const versions=[];
  const r=await runTask({...opts, transmit:offline(()=>actions.shift()), runTests:(html,o)=>{
    const n=Number(html.match(/色卡(\d+)/)[1]);
    versions.push(n);
    return {...ok(html,o), ok:n===6, errors:n===6?[]:['同一个布局错误']};
  }});
  assert.deepEqual(versions,[1,2,3,4,5,6]);
  assert.equal(r.report.ok,true);
  assert.equal(r.incomplete,false);
  assert.match(r.project.source,/色卡6/);
});

test('失败断言在普通加载通过和多次探索后仍保留，修改后重放真实断言',async()=>{
  const stages=[change(1),browser(check),browser(),...Array.from({length:10},(_,i)=>browser({op:'exists',selector:'#p'+i})),
    '检查完成',change(2),'修改完毕'];
  let assertions=0;
  const r=await runTask({...opts,transmit:offline(()=>stages.shift()),runTests:(html,o)=>{
    if(!o.actions.some(a=>a.op==='assert'))return ok(html,o);
    assertions++;
    return {...ok(html,o), checks:[{ok:html.includes('色卡2'),op:'assert',detail:'实际文字不一致'}]};
  }});
  assert.equal(assertions,2);
  assert.equal(r.report.ok,true);
  assert.ok(r.reports.some(r=>r.checks[0]?.ok));
  assert.match(r.project.source,/色卡2/);
});

test('自动开发只给计划或口头完成时继续执行，咨询、只读及规划不引发写入',async()=>{
  const replies=['我会开发这个页面',change(1),'接下来我会继续实现按钮',change(2),'改完了'];
  const r=await runTask({...opts,transmit:offline(()=>replies.shift())});
  assert.match(r.project.source,/色卡2/);
  for (const options of [{prompt:'只检查这个页面，不要修改'},{readOnly:true},{plan:true},{automatic:false}]) {
    let n=0;
    const no=await runTask({...opts,...options,transmit:offline(()=>{n++;return '计划';})});
    assert.equal(n,1);assert.equal(no.changed,false);
  }
  assert.equal(requestsDevelopment('如何实现这样的页面？'),false);
});

test('真正无进展或在旧稿间反复切换时保留工作副本并明确未通过',async()=>{
  for(const oscillate of [true,false]){
    let n=0;
    const r=await runTask({...opts,transmit:offline(()=>{
      n++;
      if(n===1)return change(1);
      if(n%2===0||!oscillate)return '已完成';
      return n%4===3 ? edit('色卡1','色卡0') : change(1);
    }),runTests:(h,o)=>({...ok(h,o),ok:false,errors:['尚未完成']} )});
    assert.ok(n<=9);
    assert.ok(r.incomplete && r.stopped);
    assert.equal(r.report.ok,false);
  }
});

test('多文件工程只改脚本也算进展，不能用反复读文件或重复检查冲掉停滞',()=>{
  const goal={items:[{status:'todo'}]};
  const proj=x=>fromFiles('样例',{'index.html':'<script src="a.js"></script>','a.js':'window.value='+x});
  const p=developmentProgress(proj(0),projectFingerprint,goal);
  const c=p.checkpoint(proj(0));
  assert.equal(c(proj(0)),1);
  assert.equal(c(proj(1)),0);
  assert.equal(c(proj(0)),1);
  p.test('a',false);p.test('a',true);
  assert.equal(c(proj(0)),0);
  p.test('a',false);p.test('a',true);
  assert.equal(c(proj(0)),1);
  goal.items[0].status='checked';
  assert.equal(c(proj(0)),0);
});

test('每次截断前有新改动时，第四次仍从最新版本恢复，重复写入次数为零',async()=>{
  const writes=[];
  const r=await runTask({...opts,onChange:p=>writes.push(p.source),
    transmit:offline((_,__,n)=>{
      if(n===9)return '完成';
      if(n%2===0)throw new ChatResponseError('limit');
      return change((n+1)/2);
    })});
  assert.equal(writes.length,4);
  assert.equal(new Set(writes).size,4);
  assert.match(r.project.source,/色卡4/);
  assert.equal(r.limitRecoveries,4);
  assert.equal(r.incomplete,false);
});

test('同一版本缓存的一票不通过不能被另一票新的通过覆盖，返工第三版继续独立验收',async()=>{
  const registry=createCriticReviewRegistry();
  const hash=projectFingerprint(fromHTML(doc.name,doc.source.replace('色卡0','色卡1')));
  registry.byAgentAndHash.set('qa-verifier:'+hash,{passed:false,degraded:false,summary:'图例无法展开'});
  let visual=0,qa=0;
  const builds=[change(1),'完成',change(2),'完成',change(3),'完成'];
  const r=await runTask({...opts,harness:team,criticGate:true,config:{...config,vision:true},criticRegistry:registry,
    transmit:offline((req,agent)=>{
      if(agent==='视觉与排版验收官') {
        visual++;
        return visual===2?'{"score":6,"passed":false,"blockingIssues":["色块重叠"],"fixes":["调整行间距"]}':
          '{"score":9,"passed":true,"blockingIssues":[],"fixes":[]}';
      }
      if(agent==='交互验收官') return ++qa%2 ? browser({op:'visible',selector:'h1'}):'passed: true';
      if (builds.length===4) assert.match(JSON.stringify(req.messages),/图例无法展开/);
      return builds.shift();
    }),runTests:(html,o)=>({...ok(html,o),screenshot:pixel})});
  assert.equal(visual,3);assert.equal(qa,4);
  assert.equal(r.criticPassed,true);
  assert.equal(r.incomplete,false);
  assert.match(r.project.source,/色卡3/);
});

test('开工前四次浏览器脚本缺参，换一步接手并补交真实交互证据，空载入不算补验',async()=>{
  const batches = [malformed,malformed,malformed,malformed,change(1),browser(),'已完成',
    browser({op:'visible',selector:'h1'}),'已完成'];
  const actions=[],writes=[];
  const r=await runTask({...opts,transmit:offline((req,_,n)=>{
    if(n===5)assert.match(JSON.stringify(req.messages),/actions\[1\]\.code/);
    if(n===8)assert.match(JSON.stringify(req.messages),/补全缺失的交互验证/);
    return batches.shift();
  }),onChange:p=>writes.push(p.source),runTests:(html,o)=>{
    actions.push(...o.actions);
    return ok(html,o);
  }});
  assert.equal(batches.length,0);
  assert.deepEqual(actions.map(a=>a.op),['visible']);
  assert.equal(writes.length,1);
  assert.equal(r.incomplete,false);
});

test('已写入后连续残缺的替换指令不撤销成果，重新提交时只执行有效改动',async()=>{
  const bad=['replace_text',{changes:[{before:'色卡1'}]}];
  const batches=[change(1),bad,bad,bad,change(2),'已验证'];
  const writes=[];
  const r=await runTask({...opts,onChange:p=>writes.push(p.source),transmit:offline((req,_,n)=>{
    if(n===5)assert.match(JSON.stringify(req.messages),/replace_text/);
    return batches.shift();
  })});
  assert.equal(batches.length,0);
  assert.equal(writes.length,2);
  assert.match(writes[1],/色卡2/);
  assert.equal(r.incomplete,false);
});

test('只补验缺失证据的角色，保留同版本有截图依据的视觉结论',async()=>{
  for (const missing of ['evidence','protocol']) {
    let qa=0,visual=0;
    const builds=[change(1),'完成'];
    const r=await runTask({...opts,harness:team,criticGate:true,config:{...config,vision:true},
      transmit:offline((req,agent)=>{
        if(agent==='视觉与排版验收官'){
          visual++;
          return '{"score":9,"passed":true,"blockingIssues":[],"fixes":[]}';
        }
        if(agent==='交互验收官'){
          if(++qa===1) {
            if(missing==='protocol')throw new ChatResponseError('protocol');
            return '通过';
          }
          if(qa===2) {
            assert.match(JSON.stringify(req.messages),/补齐缺失证据/);
            return browser({op:'visible',selector:'h1'});
          }
          return 'passed: true';
        }
        return builds.shift();
      }),runTests:(html,o)=>({...ok(html,o),screenshot:pixel})});
    assert.equal(visual,1);
    assert.equal(qa,3);
    assert.equal(r.criticPassed,true);
    assert.equal(r.incomplete,false);
  }
});

test('首轮没有旧历史可压缩时，两次超限均从新源码接手，保留用户纠偏和先前的失败断言',async()=>{
  const operations=[change(1),browser(check),'overflow',change(2),'overflow','已完成'];
  const seen=[],writes=[];
  const r=await runTask({...opts,recentSteers:()=>['仍要保留标题'],onChange:p=>writes.push(p.source),
    transmit:offline((req,_,n)=>{
      const op=operations.shift();
      if(op==='overflow')throw Object.assign(new Error('context_length_exceeded'),{statusCode:400});
      if(n===4||n===6) assert.match(JSON.stringify(req.messages),/仍要保留标题/);
      return op;
    }),runTests:(html,o)=>{
      if (!o.actions.length) return ok(html,o);
      seen.push(html.includes('色卡2'));
      return {...ok(html,o),ok:seen.at(-1),checks:[{op:'assert',ok:seen.at(-1)}]};
    }});
  assert.deepEqual(seen,[false,true]);
  assert.equal(operations.length,0);
  assert.equal(writes.length,2);
  assert.match(r.project.source,/色卡2/);
  assert.ok(r.changed&&!r.incomplete&&r.report.ok);
});

test('限流错误含有 token limit 也不自动重试，连续相同版本溢出可停止',async()=>{
  for(const status of [401,402,403,429,413]){
    let calls=0;
    const failure=Object.assign(new Error('token limit exceeded'),{statusCode:status});
    await assert.rejects(runTask({...opts,transmit:offline(()=>{
      if(++calls===1)return change(1);
      throw failure;
    })}),/token limit/);
    assert.equal(calls,status===413?3:2);
  }
});

test('同批第二个工具漏脚本，整批不执行，三次重发失败后仍能切换方法',async()=>{
  const invalidBatch = [edit('色卡0','误写'),malformed];
  const queue = [invalidBatch,invalidBatch,invalidBatch,change(1),browser({op:'visible',selector:'h1'}),'已验证'];
  const writes=[];
  const r=await runTask({...opts,onChange:p=>writes.push(p.source),transmit:offline((req,_,n)=>{
    if(n===4) {
      assert.match(JSON.stringify(req.messages),/更换操作方式/);
      assert.match(JSON.stringify(req.messages),/第 2 个工具 run_browser/);
    }
    return queue.shift();
  })});
  assert.equal(writes.length,1);
  assert.match(r.project.source,/色卡1/);
  assert.equal(r.incomplete,false);
});

test('用户上传的参考图和改稿前的截图均不能成为新版视觉验收依据',async()=>{
  const queue=[browser({op:'screenshot'}),change(1),['send',{to:'visual-critic',message:'审阅当前页面'}],'完成'];
  let captures=0,qa=0,visual=0;
  const r=await runTask({...opts,harness:team,criticGate:true,config:{...config,vision:true},images:[pixel],
    transmit:offline((req,agent)=>{
      if(agent==='视觉与排版验收官'){
        visual++;
        return '{"score":9,"passed":true,"blockingIssues":[],"fixes":[]}';
      }
      if(agent==='交互验收官') return ++qa===1?browser({op:'visible',selector:'h1'}):'passed: true';
      return queue.shift();
    }),runTests:(html,o)=>{
      const report=ok(html,o);
      if(o.actions.some(a=>a.op==='screenshot') && ++captures===1) report.screenshot=pixel;
      return report;
    }});
  assert.equal(captures,3);
  assert.equal(visual,2);
  assert.equal(qa,2);
  assert.equal(r.criticPassed,false);
  assert.equal(r.incomplete,true);
});

const verifyHeading={op:'assert',code:'document.querySelector("h1").textContent.startsWith("色卡")'};
const badProbe={op:'evaluate',code:'document.querySelectorAll("img"))'};
const goodProbe={op:'evaluate',code:'Array.from(document.images).length'};
const checkBatch=(...extra)=>browser(...extra,verifyHeading);
function browserResult(html,o){
  const checks=o.actions.map(a=>a.code===badProbe.code
    ? {ok:false,op:a.op,detail:'脚本执行失败',output:'Unexpected token )'}
    : {ok:true,op:a.op,detail:'通过'});
  return {...ok(html,o),ok:checks.every(c=>c.ok),checks};
}

test('同页同交互同断言重跑成功可以替换旧探针笔误，改稿后仅复测修正版本',async()=>{
  const plan=[change(1),checkBatch(badProbe),'检查已全部通过',checkBatch(goodProbe),change(2),'已验证'];
  const history=[];
  const r=await runTask({...opts,transmit:offline((req,_,n)=>{
    if(n===4) {
      const tail=JSON.stringify(req.messages.slice(-1));
      assert.match(tail,/检查脚本/);
      assert.match(tail,/Unexpected token/);
    }
    return plan.shift();
  }),runTests:(html,o)=>{
    if(o.actions.length)history.push(o.actions.map(a=>a.code));
    return browserResult(html,o);
  }});
  assert.deepEqual(history,[[badProbe.code,verifyHeading.code],[goodProbe.code,verifyHeading.code],[goodProbe.code,verifyHeading.code]]);
  assert.equal(r.incomplete,false);
  assert.equal(r.stopped,false);
  assert.equal(r.reports.every(rep=>rep.ok),true);
  assert.match(r.project.source,/色卡2/);
});

test('检查脚本修正不能覆盖不同行为、不同页、不同视口、不同断言或只有截图的记录',async()=>{
  for(const replacement of [
    checkBatch({op:'click',selector:'#other'},goodProbe),
    ['run_browser',{page:3,actions:[goodProbe,verifyHeading]}],
    ['run_browser',{width:768,height:1024,actions:[goodProbe,verifyHeading]}],
    browser(goodProbe,{op:'assert',code:'true'}),browser({op:'screenshot'}),browser(verifyHeading)
  ]){
    const plan=[change(1),checkBatch(badProbe),replacement];
    const r=await runTask({...opts,runTests:browserResult,transmit:offline(()=>plan.shift()??'整个项目已经全部通过')});
    assert.equal(r.incomplete,true);
    assert.equal(r.report.ok,false);
    assert.doesNotMatch(r.text,/整个项目已经全部通过/);
    assert.ok(r.steps<=6);
  }
});

test('脚本修正后仍有真实失败断言、页面异常或视觉问题时不能放行',async()=>{
  for(const defect of ['assert','page','visual']){
    const plan=[change(1),checkBatch(badProbe),checkBatch(goodProbe)];
    const r=await runTask({...opts,transmit:offline(()=>plan.shift()??'全部通过，ok: true'),runTests:(html,o)=>{
      const report=browserResult(html,o);
      if(o.actions[0]?.code!==badProbe.code)return report;
      if(defect==='assert')report.checks[1]={op:'assert',ok:false,detail:'断言未返回 true'};
      if(defect==='page')report.errors=['脚本错误：Script error.'];
      if(defect==='visual')report.visualIssues=['未渲染公式'];
      return report;
    }});
    assert.ok(r.incomplete&&r.stopped);
    assert.doesNotMatch(r.text,/ok: true/);
    assert.equal(r.report.ok,false);
  }
});

test('交互后截图通过仍独立检查首次加载，发现公式未渲染后继续修复并验证',async()=>{
  const plan=[change(1),checkBatch(goodProbe),'全部通过',change(2),'已完成'];
  const loads=[];
  const r=await runTask({...opts,transmit:offline((req,_,n)=>{
    if(n===4)assert.match(JSON.stringify(req.messages.at(-1)),/首屏未渲染/);
    return plan.shift();
  }),runTests:(html,o)=>{
    const report=browserResult(html,o);
    if(!o.actions.length){
      loads.push(html.includes('色卡2'));
      if(!loads.at(-1))report.visualIssues=['首屏未渲染'];
    }
    return report;
  }});
  assert.deepEqual(loads,[false,true]);
  assert.equal(r.incomplete,false);
  assert.equal(plan.length,0);
});

test('同一页面不断更换截图标签会结束空转，保留工作副本并给一次换方法修复的机会',async()=>{
  let shots=0;
  const r=await runTask({...opts,transmit:offline((req,_,n)=>{
    if(n===1)return change(1);
    if(JSON.stringify(req.messages.at(-1)).includes('切换方法'))return change(2);
    if(req.messages.some(m=>JSON.stringify(m).includes('切换方法')))return '已完成';
    return browser({op:'screenshot',label:'复查'+(++shots)});
  })});
  assert.ok(shots<=4);
  assert.equal(r.incomplete,false);
  assert.match(r.project.source,/色卡2/);
});

test('孤立脚本报错后自动首屏检查不能代替模型重交有效检查',async()=>{
  const plan=[change(1),browser(badProbe),'全部通过',browser(goodProbe),'已补验'];
  const r=await runTask({...opts,runTests:browserResult,transmit:offline((req,_,n)=>{
    if(n===4)assert.match(JSON.stringify(req.messages.at(-1)),/Unexpected token/);
    return plan.shift();
  })});
  assert.equal(plan.length,0);
  assert.equal(r.incomplete,false);
});

test('切换章节暴露的页面异常即使没有 assert，修改后也要复测相同操作',async()=>{
  const plan=[change(1),browser({op:'click',selector:'#next'}),'通过',change(2),'已修复'];
  const versions=[];
  const r=await runTask({...opts,transmit:offline(()=>plan.shift()),runTests:(html,o)=>{
    const report=browserResult(html,o);
    if(o.actions.some(a=>a.selector==='#next')){
      versions.push(html.includes('色卡2'));
      if(!versions.at(-1))report.errors=['脚本错误：章节初始化失败'];
    }
    return report;
  }});
  assert.deepEqual(versions,[false,true]);
  assert.equal(r.incomplete,false);
});

test('独立验收截图首次发现公式错误，宿主提供原文并自动修复，不接受模型口头放行',async()=>{
  const plan=[change(1),'一版全部通过',change(2),'已修复'];
  let qa=0,visual=0,shots=0;
  const r=await runTask({...opts,harness:team,criticGate:true,config:{...config,vision:true},
    transmit:offline((req,role)=>{
      if(role==='视觉与排版验收官'){
        visual++;
        return '{"score":9,"passed":true,"blockingIssues":[],"fixes":[]}';
      }
      if(role==='交互验收官')return ++qa===1?browser({op:'visible',selector:'h1'}):'passed: true';
      if(plan.length===2)assert.match(JSON.stringify(req.messages.at(-1)),/未渲染公式.*集合/);
      return plan.shift();
    }),runTests:(html,o)=>{
      const report={...browserResult(html,o),screenshot:pixel};
      if(o.actions.some(a=>a.op==='screenshot')&&++shots===1){
        report.visualOk=false;
        report.visualIssues=['未渲染公式 $n$（集合）'];
      }
      return report;
    }});
  assert.equal(shots,2);
  assert.equal(visual,1);
  assert.equal(plan.length,0);
  assert.equal(r.criticPassed,true);
  assert.equal(r.incomplete,false);
});

test('续做既有草稿未修改(result.changed===false)但未通过或停滞时，终审正文绝不保留乐观声称全部通过的文案', async () => {
  // 1) 续做需求但模型始终不改文件只口头声称「全部通过，无需重复修改」-> 停滞暂停，正文必须改写
  const unchanged = await runTask({
    ...opts,
    prompt: '继续修复既有版本 4 草稿中的排版问题',
    transmit: offline(() => '当前版本 4 已经全部通过，无需重复修改。')
  });
  assert.equal(unchanged.changed, false);
  assert.equal(unchanged.incomplete, true);
  assert.equal(unchanged.stopped, true);
  assert.doesNotMatch(unchanged.text, /全部通过|无需重复修改/);
  assert.match(unchanged.text, /尚未通过全部验收/);

  // 2) 未触发 requiresEdit 且未修改，但本轮权威检查失败且模型口头声称全部通过
  const failedUnchanged = await runTask({
    ...opts,
    prompt: '核对版本 4 是否可交付',
    transmit: offline((_req, _agent, n) => n === 1
      ? browser({ op: 'assert', code: 'document.title === "ok"' })
      : '检查已全部通过，无需重复修改。'),
    runTests: (html, o) => ({
      ...ok(html, o),
      ok: false,
      checks: [{ op: 'assert', ok: false, detail: '断言未返回 true' }]
    })
  });
  assert.equal(failedUnchanged.changed, false);
  assert.equal(failedUnchanged.incomplete, true);
  assert.doesNotMatch(failedUnchanged.text, /全部通过|无需重复修改/);
  assert.match(failedUnchanged.text, /尚未通过全部验收/);

  // 3) 已修改但最后一次编辑失败(result.incomplete===true 且 reports 通过)，同样不得保留乐观文案
  const partialEdit = await runTask({
    ...opts,
    transmit: offline((_req, _agent, n) => {
      if (n === 1) return [change(1), edit('不存在的片段', '不会生效')];
      return '全部通过，已完成。';
    })
  });
  assert.equal(partialEdit.changed, true);
  assert.equal(partialEdit.incomplete, true);
  assert.doesNotMatch(partialEdit.text, /全部通过|已完成/);
  assert.match(partialEdit.text, /已修改工作副本，当前版本尚未通过全部验收/);

  // 4) finalAnswerText 在 main.js 侧对 changed true/false、incomplete、criticPassed、blocking 与 plan/readOnly 的统一判定
  assert.equal(finalAnswerText({ text: '全部通过', changed: false, incomplete: true, criticPassed: undefined, blocking: null, plan: false, readOnly: false }), '当前版本尚未通过全部验收，未确认完成。');
  assert.equal(finalAnswerText({ text: '全部通过', changed: false, incomplete: false, criticPassed: false, blocking: null, plan: false, readOnly: false }), '当前版本尚未通过全部验收，未确认完成。');
  assert.equal(finalAnswerText({ text: '全部通过', changed: false, incomplete: false, criticPassed: true, blocking: { ok: false }, plan: false, readOnly: false }), '当前版本尚未通过全部验收，未确认完成。');
  assert.equal(finalAnswerText({ text: '全部通过', changed: true, incomplete: true, criticPassed: true, blocking: null, plan: false, readOnly: false }), '已修改工作副本，当前版本尚未通过全部验收。');
  assert.equal(finalAnswerText({ text: '排查发现 2 处问题', changed: false, incomplete: false, criticPassed: undefined, blocking: { ok: false }, plan: false, readOnly: true }), '排查发现 2 处问题');
  assert.equal(finalAnswerText({ text: '改造方案如下', changed: false, incomplete: true, criticPassed: undefined, blocking: null, plan: true, readOnly: false }), '改造方案如下');
});

test('空动作首屏检查不能掩盖失败探针、断言失败或页面报错；同 probeContract 重跑成功则清除旧坏探针', () => {
  const baseOpt = { width: 1194, height: 834, actions: [] };
  const probeOpt = { width: 1194, height: 834, actions: [badProbe, verifyHeading] };
  const fixedProbeOpt = { width: 1194, height: 834, actions: [goodProbe, verifyHeading] };
  const isolatedProbeOpt = { width: 1194, height: 834, actions: [badProbe] };
  const clickErrorOpt = { width: 1194, height: 834, actions: [{ op: 'click', selector: '#boom' }] };

  // 1) 孤立脚本探针失败后跟空动作首屏通过 -> 仍被 findAuthoritativeQAFailure 拦截
  const h1 = [];
  rememberCheck(h1, { width: 1194, height: 834, ok: false, visualOk: true, errors: [], warnings: [], checks: [{ op: 'evaluate', ok: false, detail: 'SyntaxError' }] }, isolatedProbeOpt);
  rememberCheck(h1, { width: 1194, height: 834, ok: true, visualOk: true, errors: [], warnings: [], checks: [], independent: true }, baseOpt);
  assert.ok(findAuthoritativeQAFailure(h1), '空动作首屏检查不得掩盖孤立坏探针');

  // 2) 同 probeContract 重跑成功 -> 旧坏探针被彻底清除，权威检查通过
  const h2 = [];
  rememberCheck(h2, { width: 1194, height: 834, ok: false, visualOk: true, errors: [], warnings: [], checks: [{ op: 'evaluate', ok: false, detail: 'SyntaxError' }, { op: 'assert', ok: true, detail: 'ok' }] }, probeOpt);
  assert.ok(findAuthoritativeQAFailure(h2));
  rememberCheck(h2, { width: 1194, height: 834, ok: true, visualOk: true, errors: [], warnings: [], checks: [{ op: 'evaluate', ok: true, detail: 'ok' }, { op: 'assert', ok: true, detail: 'ok' }] }, fixedProbeOpt);
  assert.equal(h2.length, 1);
  assert.equal(findAuthoritativeQAFailure(h2), null);

  // 3) 点击暴露页面报错后跟空动作首屏通过 -> 仍被 findAuthoritativeQAFailure 拦截
  const h3 = [];
  rememberCheck(h3, { width: 1194, height: 834, ok: false, visualOk: true, errors: ['TypeError: cannot read'], warnings: [], checks: [{ op: 'click', ok: true, detail: 'ok' }] }, clickErrorOpt);
  rememberCheck(h3, { width: 1194, height: 834, ok: true, visualOk: true, errors: [], warnings: [], checks: [] }, baseOpt);
  assert.ok(findAuthoritativeQAFailure(h3), '空动作首屏检查不得掩盖点击暴露的真实页面错误');
});
