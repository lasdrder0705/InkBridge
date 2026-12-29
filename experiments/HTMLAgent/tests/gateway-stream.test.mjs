import {test} from 'node:test';
import assert from 'node:assert/strict';
import {runAgent} from '../src/agent.js';
import {fromHTML} from '../src/project.js';
import {gatewayCompletion} from '../src/dsh-go/gateway-stream.js';
import {ChatResponseError} from '../src/dsh-go/chat-stream.js';

const models={responses:'gpt-5-mini',anthropic:'claude-sonnet-4-5',google:'gemini-2.5-pro'};
const project=fromHTML('课堂.html','<html><body>旧标题</body></html>');
const name='replace_text',args={changes:[{before:'旧标题',after:'新标题'}]},id='AB3dE5g7H';
const answer='标题已更新。',notes=['定位标题','确认修改'],signature='opaque-metadata',secret='private-argument';
const sse=events=>events.map(e=>(e.type?'event: '+e.type+'\r\n':'')+'data: '+JSON.stringify(e)+'\r\n\r\n').join('');
const ok=body=>({status:200,body});

// No tool may run from a preview delta. In particular, Responses sends
// the authoritative output in response.completed, not in output_item.done.
function responses(edit){
  const tool={type:'function_call',name,arguments:JSON.stringify(args),id:'fc_1',call_id:id,status:'completed'};
  const item=edit?tool:{type:'message',id:'msg_1',status:'completed',role:'assistant',
    content:[{type:'output_text',text:answer,annotations:[]}]};
  const thought={type:'reasoning',id:'rs_1',encrypted_content:signature,
    summary:[{type:'summary_text',text:notes[edit?0:1]}]};
  const plain={id:'resp_1',object:'response',model:models.responses,created_at:1,status:'completed',
    output:[thought,item],usage:{input_tokens:32,output_tokens:9,total_tokens:41}};
  const early={type:'response.output_text.delta',delta:'临时片段',output_index:1,content_index:0,item_id:'msg_1'};
  const frames=[{type:'response.created',response:{...plain,output:[],status:'in_progress',usage:null}},
    {type:'response.reasoning_summary_text.delta',delta:'定位',output_index:0,summary_index:0,item_id:'rs_1'},
    edit?{type:'response.output_item.done',output_index:1,item:tool}:early];
  const finish=response=>({type:'response.completed',response});
  const bad={...tool,id:'fc_2',call_id:'broken',arguments:'{"value":"'+secret};
  return {plain,events:[...frames,finish(plain)],late:early,
    limit:[...frames,{type:'response.incomplete',response:{...plain,status:'incomplete',incomplete_details:{reason:'max_output_tokens'}}}],
    bad:[...frames,finish({...plain,output:[...plain.output,bad]})]};
}

function anthropic(edit){
  const thinking=notes[edit?0:1], stop_reason=edit?'tool_use':'end_turn';
  const tool={type:'tool_use',id,name,input:args};
  const head={id:'msg_1',type:'message',role:'assistant',model:models.anthropic};
  const usage={input_tokens:24,cache_creation_input_tokens:3,cache_read_input_tokens:5,output_tokens:9};
  const thought={type:'thinking',thinking,signature},redacted={type:'redacted_thinking',data:secret};
  const plain={...head,content:[redacted,thought,edit?tool:{type:'text',text:answer}],stop_reason,usage};
  const start=(index,content_block)=>({type:'content_block_start',index,content_block});
  const delta=(index,delta)=>({type:'content_block_delta',index,delta});
  const end=index=>({type:'content_block_stop',index});
  const finish=stop_reason=>[{type:'message_delta',delta:{stop_reason,stop_sequence:null},usage:{output_tokens:9}},{type:'message_stop'}];
  const raw=JSON.stringify(args);
  const frames=[{type:'message_start',message:{...head,content:[],usage:{...usage,output_tokens:1},stop_reason:null}},
    {type:'ping'},start(0,redacted),end(0),start(1,{type:'thinking',thinking:''}),
    ...[thinking.slice(0,2),thinking.slice(2)].map(t=>delta(1,{type:'thinking_delta',thinking:t})),
    delta(1,{type:'signature_delta',signature}),end(1),
    start(2,edit?{...tool,input:{}}:{type:'text',text:''}),
    ...(edit?[raw.slice(0,8),raw.slice(8)].map(partial_json=>delta(2,{type:'input_json_delta',partial_json})):
      [answer.slice(0,2),answer.slice(2)].map(text=>delta(2,{type:'text_delta',text}))),end(2)];
  return {plain,events:[...frames,...finish(stop_reason)],late:delta(2,{type:'text_delta',text:secret}),
    limit:[...frames,...finish('max_tokens')],
    bad:[...frames,start(3,{...tool,id:'broken',input:{}}),delta(3,{type:'input_json_delta',partial_json:'{"value":"'+secret}),
      end(3),...finish('tool_use')]};
}

function google(edit){
  const thought=notes[edit?0:1];
  const fn={functionCall:{name,args},thoughtSignature:signature};
  const usageMetadata={promptTokenCount:32,candidatesTokenCount:7,thoughtsTokenCount:2,totalTokenCount:41};
  const contents=parts=>({index:0,content:{role:'model',parts}});
  const packet=(...parts)=>({candidates:[contents(parts)]});
  const finish=finishReason=>({candidates:[{index:0,finishReason}],usageMetadata});
  const plain={candidates:[{...contents([{thought:true,text:thought},edit?fn:{text:answer}]),finishReason:'STOP'}],usageMetadata};
  const frames=[packet({thought:true,text:thought.slice(0,2)}),packet({thought:true,text:thought.slice(2)}),
    ...(edit?[packet(fn)]:[packet({text:answer.slice(0,2)}),packet({text:answer.slice(2)})])];
  return {plain,events:[...frames,finish('STOP')],late:packet({text:secret}),limit:[...frames,finish('MAX_TOKENS')],
    bad:[...frames,packet({functionCall:{name,args:[secret]}}),finish('STOP')]};
}

function run(provider,bodies,trace) {
  const requests=trace.requests=[],writes=trace.writes=[],steps=trace.steps=[],thoughts=trace.thoughts=[];
  const usage=trace.usage=[],output=trace.output=[];
  return runAgent({project,prompt:'把旧标题换成新标题',
    config:{provider,model:models[provider],onReasoning:p=>thoughts.push(p),onModelOutput:p=>output.push(p),
      onModelUsage:u=>usage.push([u.inputTokens.total,u.outputTokens.total])},
    transmit:(payload,signal)=>gatewayCompletion(provider,async(raw,token)=>{
      const request=JSON.parse(raw),i=requests.length;
      requests.push(request);
      assert.equal(token,signal);
      assert.deepEqual(request,{...JSON.parse(payload),stream:true});
      assert.ok(i<bodies.length,'意外重发');
      assert.equal(writes.length,i,'只有上一轮已完整返回的工具才能执行');
      return ok(bodies[i]);
    },payload,signal),
    onStep:s=>steps.push(s),onChange:doc=>writes.push(doc.source),
    runTests:async(html,options)=>({...options,ok:html.includes('新标题'),checks:[]})
  });
}

for(const [provider,sample] of Object.entries({responses,anthropic,google})){
  test(provider+' 流式工具轮和答复轮使用真实 SDK，保留签名和最终用量',async()=>{
    const trace={};
    const result=await run(provider,[sse(sample(true).events),sse(sample(false).events)],trace);
    const kind=provider==='anthropic'?'text':'summary';
    assert.deepEqual(trace.thoughts,notes.map(text=>({kind,text})));
    assert.deepEqual(trace.output,[{hasTools:true,text:''},{hasTools:false,text:answer}]);
    assert.deepEqual(trace.usage,[[32,9],[32,9]]);
    assert.deepEqual([result.inputTokens,result.outputTokens],[64,18]);
    assert.equal(result.text,answer);
    assert.equal(result.report.ok,true);
    assert.deepEqual(trace.writes,[project.source.replace('旧标题','新标题')]);
    assert.equal(trace.requests.length,2);
    const next=trace.requests[1];
    assert.ok(JSON.stringify(next).includes('savedToWorkspace'));
    if(provider==='responses'){
      assert.equal(next.input.find(x=>x.type==='reasoning').encrypted_content,signature);
      assert.equal(next.input.find(x=>x.type==='function_call_output').call_id,id);
    }else if(provider==='anthropic'){
      const blocks=next.messages.find(x=>x.role==='assistant').content;
      assert.equal(blocks.find(x=>x.type==='thinking').signature,signature);
      assert.equal(blocks.find(x=>x.type==='redacted_thinking').data,secret);
    }else{
      const parts=next.contents.find(x=>x.role==='model').parts;
      assert.equal(parts.find(p=>p.functionCall).thoughtSignature,signature);
    }
  });

  test(provider+' 请求流式但服务直接返回完整 JSON 仍只执行一次',async()=>{
    const trace={};
    const result=await run(provider,[true,false].map(edit=>JSON.stringify(sample(edit).plain)),trace);
    assert.equal(result.text,answer);
    assert.equal(trace.writes.length,1);
    assert.equal(trace.requests.length,2);
  });

  test(provider+' 缺少终态、超限、混入坏参数或结束后追加内容都不执行整批工具',async()=>{
    const {events,late,limit,bad}=sample(true);
    const prefix=events.slice(0,-1);
    const poison={type:'error',error:{type:'api_error',message:secret}};
    for(const [packets,reason] of [[prefix,'interrupted'],[limit,'limit'],[bad,'arguments'],
      [[...prefix,poison],'service'],[[...events,late],null]]){
      const trace={};
      await assert.rejects(run(provider,[sse(packets)],trace),e=>{
        assert.ok(e instanceof ChatResponseError);
        if(reason)assert.equal(e.reason,reason);
        assert.ok(!(e.message+JSON.stringify(e)).includes(secret));
        return true;
      });
      assert.equal(trace.requests.length,1);
      assert.deepEqual([trace.steps,trace.writes,trace.output,trace.thoughts],[[],[],[],[]]);
    }
  });

  test(provider+' 取消前后都忽略迟到结果，网络中断和限流不重发',async()=>{
    const payload=JSON.stringify({model:models[provider]});
    const controller=new AbortController();
    let calls=0;
    const cancel=()=>{calls++;controller.abort();return ok(sse(sample(true).events))};
    await assert.rejects(gatewayCompletion(provider,cancel,payload,controller.signal),{name:'AbortError'});
    await assert.rejects(gatewayCompletion(provider,cancel,payload,controller.signal),{name:'AbortError'});
    assert.equal(calls,1);
    await assert.rejects(gatewayCompletion(provider,()=>{calls++;throw Error('断流')},payload),/断流/);
    assert.equal(calls,2);
    const limited={status:429,body:'stream unsupported'};
    assert.deepEqual(await gatewayCompletion(provider,()=>{calls++;return limited},payload),limited);
    assert.equal(calls,3);
  });
}
