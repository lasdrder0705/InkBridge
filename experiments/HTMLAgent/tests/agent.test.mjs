import test from 'node:test';
import assert from 'node:assert/strict';
import { runAgent, limits } from '../src/agent.js';
import { applyEdits, searchSource, differences } from '../src/edits.js';
import { fromHTML, materialize, normalizeSource } from '../src/project.js';
import { newBook, active, accept, reject, stage, restore, decodeBook, encodeBook, isNewDocument } from '../src/revisions.js';
import { exampleHTML, blankHTML } from '../src/example.js';

const project = fromHTML('demo.html',exampleHTML);
const image='data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/pFYAAAAASUVORK5CYII=';
const lesson = fromHTML('img.html',exampleHTML.replace('<section>',`<section><img src="${image}">`));
const wire = (provider,tool,content='已执行')=>{
  const id='test-tool';
  const [name,args] = tool||[];
  if(provider==='google')return {
    candidates:[{content:{parts:[tool?{functionCall:{name,args}}:{text:content}],role:'model'},finishReason:'STOP',index:0}],
    usageMetadata:{promptTokenCount:12,candidatesTokenCount:6}};
  if(provider==='anthropic')return {
    type:'message',role:'assistant',model:'mock',id:'response',content:[tool?{type:'tool_use',id,name,input:args}:{type:'text',text:content}],
    stop_reason:tool?'tool_use':'end_turn',usage:{input_tokens:12,output_tokens:6}};
  return {id:'r1',model:'mock',created:1,choices:[{index:0,finish_reason:tool?'tool_calls':'stop',
    message:tool?{role:'assistant',content:null,tool_calls:[{id,type:'function',function:{name,arguments:JSON.stringify(args)}}]}
      :{role:'assistant',content}}]};
};
function script(provider, calls, options={}){
  const requests=[], checks=[], steps=[];
  const invoke=()=>runAgent({
    project:lesson,prompt:'按要求修改',config:{provider,model:'mock'},onStep:i=>steps.push(i),
    transmit:async raw=>{
      const req=JSON.parse(raw);
      assert.equal(raw.includes('iVBORw0'),false);
      assert.equal(req.max_tokens??req.generationConfig?.maxOutputTokens,limits.maxOutputTokens);
      const call=calls[requests.length]; requests.push(req);
      return {body:JSON.stringify(wire(provider,call)),status:200};
    },
    runTests:async (html,o)=>{
      checks.push({html,o});
      return {ok:true,title:'测试页',text:'可见',errors:[],warnings:[],checks:[{ok:true,detail:'已载入'}],...o};
    },...options
  });
  return {invoke,requests,checks,steps};
}

test('按原文原子修改，有歧义或部分不匹配时全部拒绝',()=>{
  const text='左1 右1';
  assert.equal(searchSource(text,'1').results.length,2);
  assert.throws(()=>applyEdits(text,[{before:'1',after:'2'}]),/多次/);
  assert.throws(()=>applyEdits(text,[{before:'左',after:'下'},{before:'不在这里',after:'x'}]),/不匹配/);
  assert.throws(()=>applyEdits(text,[{before:'左1',after:'x'},{before:'1',index:1,after:'y'}]),/重叠/);
  assert.equal(applyEdits(text,[{before:'1',index:1,after:'2'},{before:'右1',after:'右3'}]),'左2 右3');
  assert.equal(differences('a\nb\n','a\nc\n').removed,1);
});
for(const provider of ['openai','anthropic','google']) {
  test(provider+' 实际 SDK 协议可返回查找、修改与交互验证，图片不进入请求',async()=>{
    const harness=script(provider,[
      ['inspect_project',{}],['find_text',{query:'寻找相等的角'}],['read_source',{start:0,length:6000}],
      ['replace_text',{changes:[{before:'寻找相等的角',after:'修改完成'}]}],
      ['run_browser',{actions:[{op:'click',selector:'#reveal'},{op:'visible',selector:'#answer'}]}]
    ]);
    const result=await harness.invoke();
    assert.equal(result.changed,true);
    assert.equal(result.stopped,false);
    assert.equal(harness.requests.length,6);
    assert.equal(harness.checks.length,1);
    assert.equal(harness.checks[0].o.actions[1].selector,'#answer');
    assert.ok(harness.checks[0].html.includes(image));
    assert.ok(harness.checks[0].html.includes('修改完成'));
    assert.ok(lesson.source.includes('寻找相等的角'));
    assert.equal(harness.steps.filter(s=>s.status==='ok').length,5);
  });
  test(provider+' 限流时不会重试',async()=>{
    let count=0;
    const h=script(provider,[],{transmit:async()=>{
      count++;return {status:429,body:JSON.stringify({error:{message:'rate limited'}})}
    }});
    await assert.rejects(h.invoke);
    assert.equal(count,1);
  });
}
test('引用页面为默认检查目标，明确页码时按指定页面测试',async()=>{
  const h=script('openai',[['run_browser',{actions:[]}],['run_browser',{page:25}]],{
    reference:{page:12,title:'指定复习页',anchor:'data-slide-index="11"',selected:'用一条平行线'}
  });
  await h.invoke();
  assert.deepEqual(h.checks.map(c=>c.o.page),[12,25]);
  const request=JSON.stringify(h.requests[0]);
  assert.match(request,/指定复习页/);
  assert.match(request,/用一条平行线/);
  assert.match(request,/data-slide-index/);
});
test('仅新建项目有整页写入工具，写入后自动检查',async()=>{
  const h=script('openai',[['write_document',{html:exampleHTML}]],{project:fromHTML('empty.html',blankHTML),canWrite:true});
  const r=await h.invoke();
  assert.equal(materialize(r.project),exampleHTML);
  assert.equal(h.checks.length,1);
  const old=script('openai',[]);
  await old.invoke();
  assert.equal(old.requests[0].tools.some(t=>t.function.name==='write_document'),false);
});
test('横竖屏和交互报告互不覆盖，超时不会被后一次检查改为通过',async()=>{
  const h=script('openai',[['run_browser',{width:768,height:1024}],['run_browser',{}],['run_browser',{}]],{
    runTests:async (html,o)=>{
      if(o.width===768)throw new Error('竖屏超时');
      return {...o,ok:true,checks:[]};
    }
  });
  const r=await h.invoke();
  assert.equal(r.report.ok,false);
  assert.deepEqual(r.reports.map(x=>x.width),[768,1194]);
  assert.equal(r.report.errors[0],'竖屏超时');
});
test('加入图片后仍能整页新建，重开仍标识本地演示和用量',()=>{
  const b=newBook(fromHTML('new.html',blankHTML),'空白',{blank:true});
  stage(b,{...active(b),assets:lesson.assets},'添加图片');
  assert.ok(isNewDocument(b));
  accept(b);
  assert.ok(isNewDocument(b));
  stage(b,project,'改完');
  assert.equal(isNewDocument(b),false);
  b.messages.push({role:'assistant',demo:true,usage:'本地测试',text:'完成'});
  const m=decodeBook(encodeBook(b),b.id).messages[0];
  assert.equal(m.demo,true);
  assert.equal(m.usage,'本地测试');
});
test('改动后总会验证最后版本，失败自动检查明确提示',async()=>{
  const v=script('openai',[['run_browser',{}],['replace_text',{changes:[{before:'寻找相等的角',after:'新标题'}]}]]);
  await v.invoke();
  assert.equal(v.checks.length,2);
  assert.ok(v.checks.at(-1).html.includes('新标题'));
  const broken=script('openai',[['replace_text',{changes:[{before:'寻找相等的角',after:'新标题'}]}]],{runTests:async()=>{throw Error('网页超时')}});
  const r=await broken.invoke();
  assert.equal(r.report.ok,false);
  assert.ok(r.report.errors[0].includes('超时'));
});
test('模型中途失联也验证最后一次写入，不重试失败的请求',async()=>{
  let n=0,report=null;
  const h=script('openai',[],{transmit:async()=>++n===1?
     {status:200,body:JSON.stringify(wire('openai',['replace_text',{changes:[{before:'寻找相等的角',after:'已改版'}]}]))}:
     {status:503,body:'{"error":{"message":"timeout"}}'},onReport:r=>{report=r}});
  await assert.rejects(h.invoke);
  assert.equal(h.checks.length,1);
  assert.ok(h.checks[0].html.includes('已改版'));
  assert.ok(report.ok);
  assert.equal(n,2);
});
test('长任务持续执行到模型结束，旧步数和工具次数不截断，修改后仍检查',async()=>{
  const calls=Array.from({length:130},(_,start)=>['read_source',{start,length:100}]);
  calls.push(['replace_text',{changes:[{before:'寻找相等的角',after:'完整课件'}]}]);
  const h=script('openai',calls,{config:{provider:'openai',model:'mock',context:16384,maxSteps:12}});
  const result=await h.invoke();
  assert.equal(h.requests.length,132);
  assert.equal(result.steps,132);
  assert.equal(result.toolsUsed,132);
  assert.equal(result.stopped,false);
  assert.ok(h.checks[0].html.includes('完整课件'));
  assert.match(JSON.stringify(h.requests.at(-1)),/较早的工具记录已收起/);
});
test('不同工具错误不累积为停止条件，完全相同的错误循环会终止',async()=>{
  const errors=Array.from({length:6},(_,i)=>['replace_text',{changes:[{before:'匹配不到-'+i,after:'标题'}]}]);
  const retry=script('openai',[...errors,['replace_text',{changes:[{before:'寻找相等的角',after:'恢复'}]}]]);
  assert.equal((await retry.invoke()).stopped,false);
  assert.ok(retry.checks[0].html.includes('恢复'));
  const stuck=script('openai',[errors[0],errors[0],errors[0]]);
  const halted=await stuck.invoke();
  assert.match(halted.stopReason,/重复/);
  assert.ok(halted.stopped);
  assert.equal(stuck.requests.length,3);
  assert.match(JSON.stringify(stuck.requests[2]),/系统防重复纠偏提醒/);
});
test('小窗口中的超长工具结果按原调用编号节选，同轮多个结果保持配对',async()=>{
  const requests=[];
  const h=script('openai',[],{
    project:fromHTML('long.html','<html><body>'+'练习题'.repeat(4000)+'</body></html>'),
    config:{provider:'openai',model:'mock',context:8192,output:2048},
    transmit:async raw=>{
      requests.push(JSON.parse(raw));
      const msg=wire('openai',requests.length===1?['read_source',{start:0,length:6000}]:null);
      if(requests.length===1)msg.choices[0].message.tool_calls.push({
        id:'second',type:'function',function:{name:'read_source',arguments:'{"start":6000,"length":6000}'}
      });
      return {status:200,body:JSON.stringify(msg)};
    }
  });
  const result=await h.invoke();
  assert.equal(result.steps,2);
  const tail=requests.at(-1).messages.slice(-3);
  assert.deepEqual(tail[0].tool_calls.map(c=>c.id),['test-tool','second']);
  assert.deepEqual(tail.slice(1).map(m=>m.tool_call_id),['test-tool','second']);
  assert.ok(tail.slice(1).every(m=>m.content.includes('工具结果节选')&&m.content.includes('练习题')));
});
test('模型拒绝或空白返回不伪装成成功',async()=>{
  const h=script('openai',[],{transmit:async()=>({status:200,body:JSON.stringify(wire('openai',null,''))})});
  await assert.rejects(h.invoke,/有效内容/);
  const filtered=wire('openai',null,'');
  filtered.choices[0].finish_reason='content_filter';
  const f=script('openai',[],{transmit:async()=>({status:200,body:JSON.stringify(filtered)})});
  await assert.rejects(f.invoke,/未接受|有效内容/);
});
test('用户取消后不接受迟到的源码修改',async()=>{
  const controller=new AbortController();
  let staged=false;
  const h=script('openai',[],{signal:controller.signal,onChange:()=>{staged=true},
    transmit:async()=>{
      controller.abort();
      return {status:200,body:JSON.stringify(wire('openai',['replace_text',{changes:[{before:'寻找相等的角',after:'取消'}]}]))};
    }});
  await assert.rejects(h.invoke);
  assert.equal(staged,false);
});
test('版本复用同一素材，可回退并保留初始版本和未接受代码',()=>{
  const b=newBook(lesson,'原始文档');
  for(let i=0;i<15;i++){
    stage(b,normalizeSource(active(b),active(b).source+'\n<!--'+i+'-->'),'编辑 '+i);
    accept(b);
  }
  assert.equal(b.versions.length,12);
  assert.equal(b.versions[0].n,1);
  restore(b,1);
  assert.equal(materialize(active(b)),materialize(lesson));
  reject(b);
  assert.ok(active(b).source.includes('<!--14-->'));
  stage(b,normalizeSource(active(b),active(b).source+'\n<!--draft-->'),'修改');
  b.buffer='尚未提交的源码';
  const payload=encodeBook(b);
  assert.equal(payload.split('iVBORw0').length,2);
  const next=decodeBook(payload,b.id);
  assert.equal(next.buffer,b.buffer);
  assert.ok(active(next).source.includes('<!--draft-->'));
  assert.throws(()=>decodeBook(payload,'another'));
  assert.equal(active(newBook(project,'原稿')).source,exampleHTML);
});
test('/grill-me 模式注册 ask_design_choices 结构化选择题工具并返回 designChoices 供卡片渲染',async()=>{
  const calls=[['ask_design_choices',{
    title:'改版设计确认',
    intro:'请先确认以下两项关键决策：',
    questions:[
      {
        id:'style',
        question:'视觉风格倾向？',
        options:[
          {label:'纸墨学术风',description:'高对比、低噪声',recommended:true},
          {label:'柔和分色风',description:'按学科分色'}
        ]
      },
      {
        id:'scope',
        question:'需要哪些互动能力？',
        multi:true,
        options:[
          {label:'可折叠思维导图',recommended:true},
          {label:'数学符号输入键盘',recommended:true},
          {label:'仅静态展示'}
        ]
      }
    ]
  }]];
  const h=script('openai',calls,{activeModes:['grill-me']});
  const res=await h.invoke();
  const toolNames=h.requests[0].tools.map(t=>t.function.name);
  assert.ok(toolNames.includes('ask_design_choices'));
  assert.equal(toolNames.includes('write_document'),false,'/grill-me 不直接修改源码');
  assert.equal(res.designChoices?.questions?.length,2);
  assert.equal(res.designChoices.questions[0].options[0].recommended,true);
  assert.equal(res.designChoices.questions[1].multi,true);
});
