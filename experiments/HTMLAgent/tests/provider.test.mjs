import {test} from 'node:test';
import assert from 'node:assert/strict';
import {runAgent} from '../src/agent.js';
import {fromHTML} from '../src/project.js';
import {entries,identify,stripEndpoint} from '../src/services.js';

const name='find_text', args={query:'互动'}, id='AB3dE5g7H', answer='已检查课件';
const call={id,type:'function',function:{name,arguments:JSON.stringify(args)}};
const project=fromHTML('例题','<html><body>互动</body></html>');
function wire(provider,n,text,model){
  const ask=n===0;
  const message={role:'assistant',content:ask?null:text,tool_calls:ask?[call]:undefined};
  switch(provider) {
    case 'responses':return {id:'resp_'+n,object:'response',status:'completed',model,created_at:3,
      output:[ask?{type:'function_call',name,arguments:JSON.stringify(args),id:'fc_1',call_id:id}:
        {type:'message',id:'msg_1',status:'completed',role:'assistant',content:[{type:'output_text',text,annotations:[]}]}],
      usage:{input_tokens:20,output_tokens:3,total_tokens:23}};
    case 'bedrock':return {stopReason:ask?'tool_use':'end_turn',output:{message:{role:'assistant',
      content:[ask?{toolUse:{name,toolUseId:id,input:args}}:{text}]}},usage:{inputTokens:20,outputTokens:3,totalTokens:23}};
    case 'cohere':return {id:'co_id',finish_reason:ask?'TOOL_CALL':'COMPLETE',message:{...message,content:ask?[]:[{type:'text',text}]}};
    case 'ollama':return {done:true,done_reason:'stop',message:{role:'assistant',content:ask?'':text,
      tool_calls:ask?[{function:{name,arguments:args}}]:undefined}};
    default:return {id:'reply1',object:'chat.completion',created:0,model,choices:[{index:0,message,finish_reason:ask?'tool_calls':'stop'}],
      usage:{prompt_tokens:20,completion_tokens:3,total_tokens:23}};
  }
}
for(const [provider,model] of Object.entries({openai:'gpt-5-mini',responses:'gpt-5-mini',ollama:'custom/model:14b',
    deepseek:'deepseek-chat',alibaba:'qwen-plus',mistral:'mistral-large-latest',cohere:'command-a',bedrock:'amazon.nova-pro-v1:0'})) {
  test(provider+' 查询并把真实 SDK 工具结果交还下一轮',async()=>{
    let n=0;
    const r=await runAgent({project,config:{provider,model},prompt:'查找互动',transmit:async raw=>{
      const data=JSON.parse(raw);
      if(provider!=='bedrock')assert.equal(data.model,model);
      if(provider==='responses'){assert.equal(data.store,false);assert.ok(data.input);assert.ok(data.tools.every(t=>t.type==='function'))}
      if(provider==='ollama'){
        assert.equal(data.stream,false);
        if(n) {
          assert.equal(data.messages.at(-1).tool_name,name);
          assert.deepEqual(data.messages.at(-2).tool_calls[0].function.arguments,args);
        }
      }
      if(provider==='openai'){assert.equal(data.max_completion_tokens,8192);assert.equal(data.max_tokens,undefined)}
      if(n)assert.ok(raw.includes('context') && raw.includes('互动'));
      return {status:200,body:JSON.stringify(wire(provider,n++,answer,model))};
    }});
    assert.equal(r.text,answer);assert.equal(r.toolsUsed,1);assert.equal(n,2);
  });
}
test('不支持原生工具的服务可用文本 JSON 模式，未知操作被拒绝',async()=>{
  const config={provider:'openai',mode:'text',model:'chat',output:2048};
  let n=0;
  const r=await runAgent({project,config,prompt:'找词',transmit:async raw=>{
    const data=JSON.parse(raw);
    assert.equal(data.tools,undefined);assert.equal(data.tool_choice,undefined);
    assert.equal(data.max_tokens,2048);assert.match(data.messages[0].content,/文本兼容/);
    if(n)assert.equal(data.messages.at(-1).role,'user');
    return {status:200,body:JSON.stringify(wire('openai',1,JSON.stringify(n++?{answer}:{tool:name,args}),config.model))};
  }});
  assert.equal(r.text,answer);assert.equal(r.toolsUsed,1);
  await assert.rejects(runAgent({project,config,prompt:'找词',transmit:async()=>({status:200,
    body:JSON.stringify(wire('openai',1,'{"tool":"unknown","args":{}}',config.model))})}),/无效的工具/);
  await assert.rejects(runAgent({project,config,prompt:'找词',transmit:async()=>({status:200,
    body:JSON.stringify(wire('openai',0,'',config.model))})}),/原生工具/);
});
test('按地址匹配协议和访问方式，切换前解析既有完整接口 URL',()=>{
  assert.equal(identify('http://192.168.1.9:11434/api').auth,'none');
  assert.equal(identify('http://192.168.1.9:11434/api').provider,'ollama');
  assert.equal(identify('http://192.168.1.9:1234/v1').auth,'none');
  assert.equal(identify('https://example.invalid/v1/responses').provider,'responses');
  assert.equal(identify('https://example.invalid/v1/messages').provider,'anthropic');
  assert.equal(identify('https://example.invalid/v1beta/models/abc:generateContent').id,'abc');
  assert.equal(identify('https://example.invalid/v1beta/models/abc:generateContent').provider,'google');
  assert.equal(identify('https://openrouter.ai').canonical,'https://openrouter.ai/api/v1');
  assert.equal(identify('https://api.deepseek.com').provider,'deepseek');
  assert.equal(identify('https://bedrock-mantle.us-west-2.api.aws/openai/v1').modelsPath,'/v1/models');
  assert.equal(identify('http://localhost:11434/api').auth,'none');
  assert.equal(identify('https://api.openai.com.evil.invalid/v1').preset,'');
  assert.equal(stripEndpoint('https://one.invalid/v1/chat/completions'),'https://one.invalid/v1');
  assert.equal(stripEndpoint('https://one.invalid/v1/responses/'),'https://one.invalid/v1');
  assert.equal(stripEndpoint('https://one.invalid/v1/messages'),'https://one.invalid/v1');
  assert.equal(stripEndpoint('https://one.invalid/v1beta/models/model:generateContent'),'https://one.invalid/v1beta');
  assert.equal(stripEndpoint('https://one.invalid/openai/deployments/test/chat/completions?api-version=2024-10-21'),'https://one.invalid/openai/deployments/test?api-version=2024-10-21');
  for(const [,protocol,url] of entries)if(url)assert.equal(identify(url,protocol).provider,protocol,url);
});
