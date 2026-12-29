import {test} from 'node:test';
import assert from 'node:assert/strict';
import {runAgent} from '../src/agent.js';
import {fromHTML} from '../src/project.js';

const project=fromHTML('演示','<html><body>互动</body></html>');
const name='find_text', args={query:'互动'},id='AB3dE5g7H', answer='操作完成';
const call={id,type:'function',function:{name,arguments:JSON.stringify(args)}};
const models={openai:'custom-model',deepseek:'deepseek-v4-pro',responses:'gpt-5-mini',anthropic:'claude-sonnet-4-5',
  google:'gemini-2.5-pro',ollama:'custom:15b'};
const first='定位页面元素',last='确认交互',signature='metadata-must-not-be-displayed';
function reply(provider,ask){
  const model=models[provider],text=ask?first:last;
  switch(provider){
    case 'responses':return {id:'resp_1',object:'response',status:'completed',model,created_at:3,
      output:[{type:'reasoning',id:'rs_1',encrypted_content:signature,summary:[{type:'summary_text',text}]},
        ask?{type:'function_call',name,arguments:JSON.stringify(args),id:'fc_1',call_id:id}:
        {type:'message',id:'msg_1',status:'completed',role:'assistant',content:[{type:'output_text',text:answer,annotations:[]}]}],
      usage:{input_tokens:20,output_tokens:3,total_tokens:23}};
    case 'anthropic':return {id:'res_0',type:'message',role:'assistant',model,
      content:[{type:'redacted_thinking',data:'opaque'},{type:'thinking',thinking:text,signature},
        ask?{type:'tool_use',id,name,input:args}:{type:'text',text:answer}],
      stop_reason:ask?'tool_use':'end_turn',usage:{input_tokens:12,output_tokens:6}};
    case 'google':return {candidates:[{content:{parts:[{thought:true,text},ask?
      {functionCall:{name,args},thoughtSignature:signature}:{text:answer}],role:'model'},finishReason:'STOP',index:0}],
      usageMetadata:{promptTokenCount:12,candidatesTokenCount:6}};
    case 'ollama':return {done:true,done_reason:'stop',message:{role:'assistant',thinking:text,content:ask?'':answer,
      tool_calls:ask?[{function:{name,arguments:args}}]:undefined}};
    default:return {id:'reply_1',model,created:1,choices:[{index:0,finish_reason:ask?'tool_calls':'stop',
      message:{role:'assistant',reasoning_content:text,content:ask?null:answer,tool_calls:ask?[call]:undefined}}]};
  }
}

async function run(provider,fn,config={}){
  const seen=[],sent=[];
  const result=await runAgent({project,prompt:'检查页面',
    config:{provider,model:models[provider],onReasoning:part=>seen.push(part),...config},
    transmit:async raw=>{
      sent.push(JSON.parse(raw));
      assert.ok(sent.length<=2);
      return {status:200,body:JSON.stringify(fn(sent.length===1))};
    }});
  return {seen,sent,result};
}
for(const provider of Object.keys(models)){
  test(provider+' 工具轮和最终轮分别提供可见思考，不显示签名、不覆盖回答',async()=>{
    const {seen,sent,result}=await run(provider,ask=>reply(provider,ask));
    const kind=['responses','google'].includes(provider)?'summary':'text';
    assert.deepEqual(seen,[{kind,text:first},{kind,text:last}]);
    assert.equal(result.text,answer);
    assert.equal(result.toolsUsed,1);
    assert.equal(sent.length,2);
    if(provider==='responses'){
      assert.equal(sent[0].reasoning.summary,'auto');
      assert.equal(sent[0].store,false);
      assert.equal(sent[1].input.find(item=>item.type==='reasoning').encrypted_content,signature);
    }else if(provider==='google'){
      assert.equal(sent[0].generationConfig.thinkingConfig.includeThoughts,true);
      assert.ok(JSON.stringify(sent[1].contents).includes(signature));
      const tool=sent[0].tools[0].functionDeclarations.find(t=>t.name===name);
      assert.equal(tool.parameters.properties.query.type,'string');
      assert.deepEqual(tool.parameters.required,['query']);
      assert.equal(tool.parameters.additionalProperties,undefined);
      assert.equal(tool.parameters.$schema,undefined);
    }else if(provider==='anthropic'){
      const msg=sent[1].messages.find(m=>m.role==='assistant');
      assert.equal(msg.content.find(c=>c.type==='thinking').signature,signature);
    }else{
      const msg=sent[1].messages.find(m=>m.role==='assistant');
      assert.equal(provider==='ollama'?msg.thinking:msg.reasoning_content,first);
    }
  });
}
test('不请求展示时，屏蔽原文、摘要和额外请求，不影响思考强度及工具回传',async()=>{
  for(const p of ['responses','google','deepseek']){
    const {seen,sent}=await run(p,ask=>reply(p,ask),{effort:'high',showReasoning:false});
    assert.deepEqual(seen,[]);
    assert.equal(sent[0].reasoning?.summary,undefined);
    assert.equal(sent[0].generationConfig?.thinkingConfig?.includeThoughts,undefined);
    if(p==='deepseek')assert.equal(sent[1].messages.find(m=>m.role==='assistant').reasoning_content,first);
  }
});
test('仅密文、正文或用量不生成思考',async()=>{
  const raw=reply('responses',false);
  raw.output[0].summary=[];
  raw.usage.output_tokens_details={reasoning_tokens:20};
  assert.deepEqual((await run('responses',()=>raw)).seen,[]);
});
test('文本兼容模式仍区分 JSON 答复与思考',async()=>{
  const raw=reply('openai',false);
  raw.choices[0].message.content=JSON.stringify({answer});
  const {seen,result}=await run('openai',()=>raw,{mode:'text'});
  assert.deepEqual(seen,[{kind:'text',text:last}]);
  assert.equal(result.text,answer);
});
test('OpenRouter 同时提供概述、思考和密文时按类型分开，不重复显示兼容字段',async()=>{
  const raw=reply('openai',false);
  raw.choices[0].message.reasoning_details=[
    {type:'reasoning.summary',summary:'检查结果'},
    {type:'reasoning.encrypted',data:signature},
    {type:'reasoning.text',text:last,signature}
  ];
  assert.deepEqual((await run('openai',()=>raw)).seen,[{kind:'summary',text:'检查结果'},{kind:'text',text:last}]);
});
test('DSH Go 协议适配层保留服务端多个摘要块，过滤密文',async()=>{
  const raw=reply('responses',false);
  raw.output[0].summary.push({type:'summary_text',text:'。'});
  assert.deepEqual((await run('responses',()=>raw)).seen,[{kind:'summary',text:last+'。'}]);
});
