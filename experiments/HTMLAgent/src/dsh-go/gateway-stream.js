/*!
 * InkBridge adaptation of DSH Go • dsh-go-agent-host • AGPL-3.0-only
 * https://github.com/ccch1mneyyy/dsh-Go/blob/9a2c6fe1f1323c2e1cf013cd44e453a0ef8190f2/runtime/agent-host/lib/agents/gateway-translate.js
 * Keep each provider's native response shape for the SDK. Previews never
 * supply tool inputs. Validate the whole response before releasing any call.
 */
import {ChatResponseError,canRetryBody,check,frames,invalid,object,parse,rejectedParameter} from './chat-stream.js';
import {withTimeoutAndAbort} from '../bridge.js';

const text=s=>typeof s==='string'&&s.trim().length>0;
const index=n=>Number.isSafeInteger(n)&&n>=0;
function verifyCall(ids,id,name,args){
  if(!text(name)||!object(args)||(id!==undefined&&(!text(id)||ids.has(id))))invalid('arguments');
  if(id!==undefined)ids.add(id);
}
function sum(...terms){
  if(!terms.some(index))return;
  return terms.reduce((total,n)=>index(n)?total+n:total,0);
}
function counts(provider,usage){
  if(provider==='google'){
    const input=sum(usage.promptTokenCount,usage.toolUsePromptTokenCount);
    const output=sum(usage.candidatesTokenCount,usage.thoughtsTokenCount);
    const remaining=index(input)&&index(usage.totalTokenCount)?usage.totalTokenCount-input:undefined;
    return {prompt_tokens:input,completion_tokens:output??remaining,cache_read_tokens:usage.cachedContentTokenCount};
  }
  if(provider==='anthropic'){
    return {
      prompt_tokens:sum(usage.input_tokens,usage.cache_read_input_tokens,usage.cache_creation_input_tokens),
      completion_tokens:usage.output_tokens,
      cache_read_tokens:usage.cache_read_input_tokens,
      cache_write_tokens:usage.cache_creation_input_tokens
    };
  }
  return {
    prompt_tokens:usage.input_tokens,
    completion_tokens:usage.output_tokens,
    cache_read_tokens:usage.input_tokens_details?.cached_tokens,
    cache_write_tokens:usage.input_tokens_details?.cache_write_tokens
  };
}
function eventType(packet,event){
  if(!object(packet))invalid();
  if(packet.error!=null||packet.type==='error')invalid('service');
  if(event&&event!=='message'&&packet.type&&event!==packet.type)invalid();
  return packet.type||event;
}

// Responses supplies an authoritative snapshot at response.completed. Never
// concatenate deltas or replay output_item.done alongside this snapshot.
function responseStatus(response){
  if(response.error!=null||response.status==='failed')invalid('service');
  if(response.incomplete_details!=null||response.status==='incomplete'){
    const reason=response.incomplete_details?.reason;
    if(reason==='content_filter')invalid('blocked');
    invalid(['max_output_tokens','max_tokens','length'].includes(reason)?'limit':'interrupted');
  }
}
function verifyResponse(response,completed=false){
  responseStatus(response);
  if(response.status!=='completed'&&!(completed&&response.status==null))invalid('interrupted');
  if(!Array.isArray(response.output))invalid('interrupted');
  const ids=new Set();
  for(const item of response.output){
    if(!object(item))invalid();
    if(item.status!=null&&item.status!=='completed')invalid('interrupted');
    if(item.type==='function_call'){
      if(!text(item.call_id)||typeof item.arguments!=='string')invalid('arguments');
      verifyCall(ids,item.call_id,item.name,parse(item.arguments,'arguments'));
    }
  }
}
function responses(consume){
  let final;
  consume((packet,event)=>{
    const type=eventType(packet,event);
    if(final)invalid();
    if(type==='response.failed')invalid('service');
    if(type==='response.cancelled')invalid('interrupted');
    if(type==='response.incomplete'){
      responseStatus({...packet.response,status:'incomplete'});
    }
    if(type==='response.completed'){
      if(!object(packet.response))invalid('interrupted');
      final=packet.response;
    }else if(type!=='ping'&&!(typeof type==='string'&&type.startsWith('response.')))invalid();
  });
  if(!final)invalid('interrupted');
  verifyResponse(final,true);
  return final;
}

function checkAnthropicStop(reason){
  if(!reason)invalid('interrupted');
  if(reason==='max_tokens'||reason==='model_context_window_exceeded')invalid('limit');
  if(reason==='refusal'||reason==='content_filter')invalid('blocked');
  if(!['end_turn','stop_sequence','tool_use','pause_turn','compaction'].includes(reason))invalid('service');
}
function verifyAnthropic(message){
  checkAnthropicStop(message.stop_reason);
  if(!Array.isArray(message.content))invalid('interrupted');
  const ids=new Set();
  for(const block of message.content){
    if(!object(block))invalid();
    if(block.type==='tool_use'){
      if(!text(block.id))invalid('arguments');
      verifyCall(ids,block.id,block.name,block.input);
    }
  }
  if(message.stop_reason==='tool_use'&&!ids.size)invalid('arguments');
}
function appendBlock(state,delta){
  const block=state.block;
  function add(key,value){
    if(typeof value!=='string'||(block[key]!=null&&typeof block[key]!=='string'))invalid();
    block[key]=(block[key]??'')+value;
  }
  switch(delta.type){
    case 'text_delta':
      if(block.type!=='text')invalid();
      return add('text',delta.text);
    case 'thinking_delta':
      if(block.type!=='thinking')invalid();
      return add('thinking',delta.thinking);
    case 'signature_delta':
      if(!['thinking','compaction'].includes(block.type))invalid();
      return add('signature',delta.signature);
    case 'compaction_delta':
      if(block.type!=='compaction')invalid();
      return add('content',delta.content??'');
    case 'citations_delta':
      if(block.type!=='text'||!object(delta.citation)||(block.citations!=null&&!Array.isArray(block.citations)))invalid();
      (block.citations??=[]).push(delta.citation);
      return;
    case 'input_json_delta':
      if(!['tool_use','server_tool_use','mcp_tool_use'].includes(block.type)||typeof delta.partial_json!=='string')invalid('arguments');
      state.json+=delta.partial_json;
      return;
    default:invalid();
  }
}
function anthropic(consume,usage){
  let message,stopped=false;
  const blocks=new Map();
  consume((packet,event)=>{
    const type=eventType(packet,event);
    if(type==='ping')return;
    if(stopped)invalid();
    if(type==='message_start'){
      if(message||!object(packet.message)||packet.message.content?.length)invalid();
      message=packet.message;
      return;
    }
    if(!message)invalid('interrupted');
    if(type==='message_stop'){stopped=true;return}
    if(type==='message_delta'){
      if(!object(packet.delta)||message.stop_reason!=null)invalid();
      for(const key of ['stop_reason','stop_sequence','stop_details','container','safeguard_results']){
        if(packet.delta[key]!==undefined)message[key]=packet.delta[key];
      }
      return;
    }
    const n=packet.index,state=blocks.get(n);
    if(!index(n)||message.stop_reason!=null)invalid();
    if(type==='content_block_start'){
      if(state||!object(packet.content_block))invalid();
      blocks.set(n,{block:packet.content_block,json:'',closed:false});
    }else if(!state||state.closed)invalid();
    else if(type==='content_block_stop')state.closed=true;
    else if(type==='content_block_delta'&&object(packet.delta))appendBlock(state,packet.delta);
    else invalid();
  });
  if(!message||!stopped)invalid('interrupted');
  // Test the stop reason before parsing partial JSON so a truncated call
  // reports the actual generation limit instead of a JSON syntax error.
  checkAnthropicStop(message.stop_reason);
  message.content=[];
  for(let i=0;i<blocks.size;i++){
    const state=blocks.get(i);
    if(!state?.closed)invalid('interrupted');
    const {block,json}=state;
    if(json){
      if(block.input!=null&&(!object(block.input)||Object.keys(block.input).length))invalid('arguments');
      block.input=parse(json,'arguments');
      if(!object(block.input))invalid('arguments');
    }
    message.content.push(block);
  }
  message.usage=usage;
  verifyAnthropic(message);
  return message;
}

// Gemini may omit the optional Struct for a no-argument call. Only treat
// it as empty when the actual request declared that tool without required
// inputs. The provider SDK itself uses {} for an absent Struct.
function noRequiredArgs(input,name){
  return Array.isArray(input.tools)&&input.tools.some(group=>
    Array.isArray(group?.functionDeclarations)&&group.functionDeclarations.some(fn=>{
      if(fn?.name!==name)return false;
      const schema=fn.parameters??fn.parametersJsonSchema;
      return !schema?.required?.length;
    }));
}
function verifyGoogle(response,input){
  if(response.promptFeedback?.blockReason&&response.promptFeedback.blockReason!=='BLOCK_REASON_UNSPECIFIED')invalid('blocked');
  if(!Array.isArray(response.candidates)||!response.candidates.length)invalid('interrupted');
  for(const candidate of response.candidates){
    const reason=candidate?.finishReason;
    if(!reason)invalid('interrupted');
    if(['MAX_TOKENS','CONTINUATION'].includes(reason))invalid('limit');
    if(['SAFETY','IMAGE_SAFETY','RECITATION','BLOCKLIST','PROHIBITED_CONTENT','SPII'].includes(reason))invalid('blocked');
    if(['MALFORMED_FUNCTION_CALL','UNEXPECTED_TOOL_CALL'].includes(reason))invalid('arguments');
    if(reason!=='STOP')invalid('service');
    const parts=candidate.content?.parts;
    if(!Array.isArray(parts)||!parts.length)invalid('interrupted');
    const ids=new Set();
    for(const part of parts){
      if(!object(part))invalid();
      if('functionCall' in part){
        const call=part.functionCall;
        if(!object(call)||call.partialArgs!=null||call.willContinue===true)invalid('arguments');
        const args=call.args===undefined&&noRequiredArgs(input,call.name)?{}:call.args;
        verifyCall(ids,call.id??undefined,call.name,args);
      }
    }
  }
}
function addGooglePart(parts,part){
  if(!object(part))invalid();
  if(part.thoughtSignature==null&&typeof part.thought_signature==='string')part.thoughtSignature=part.thought_signature;
  // Only coalesce simple text deltas. Keep signatures and calls attached
  // to their own parts so the next request can echo them correctly.
  const plain=p=>typeof p?.text==='string'&&Object.keys(p).every(k=>k==='text'||k==='thought');
  const last=parts.at(-1);
  if(plain(part)&&plain(last)&&!!part.thought===!!last.thought)last.text+=part.text;
  else parts.push(part);
}
function google(consume,usage,input){
  const candidates=new Map();
  const result={};
  consume((packet,event)=>{
    eventType(packet,event);
    if(packet.promptFeedback?.blockReason&&packet.promptFeedback.blockReason!=='BLOCK_REASON_UNSPECIFIED')invalid('blocked');
    for(const k of ['responseId','modelVersion','createTime','promptFeedback']){
      if(packet[k]!=null)result[k]=packet[k];
    }
    if(!packet.candidates&&packet.usageMetadata)return;
    if(!Array.isArray(packet.candidates))invalid();
    for(const [pos,c] of packet.candidates.entries()){
      if(!object(c))invalid();
      const i=c.index??pos,prior=candidates.get(i);
      if(!index(i)||prior?.finishReason)invalid();
      const parts=prior?.content.parts??[];
      if(c.content!=null){
        if(!object(c.content)||(c.content.parts!=null&&!Array.isArray(c.content.parts)))invalid();
        for(const part of c.content.parts??[])addGooglePart(parts,part);
      }
      const content={...prior?.content,...c.content,parts};
      candidates.set(i,{...prior,...c,content});
    }
  });
  result.candidates=[...candidates].sort(([a],[b])=>a-b).map(([,c])=>c);
  if(Object.keys(usage).length)result.usageMetadata=usage;
  verifyGoogle(result,input);
  return result;
}

const decoders={responses,anthropic,google};
const validators={responses:packet=>verifyResponse(packet),anthropic:verifyAnthropic,google:verifyGoogle};
function decode(provider,response,signal,input){
  if(typeof response.body!=='string')invalid();
  const raw=response.body.trimStart(),usage={};
  function remember(packet){
    const fields=provider==='google'?packet?.usageMetadata:packet?.response?.usage??packet?.message?.usage??packet?.usage;
    if(object(fields)){
      for(const [key,value] of Object.entries(fields)){
        if(value==null||key==='__proto__')continue;
        if(value===0&&typeof usage[key]==='number'&&usage[key]>0&&
           ['input_tokens','cache_read_input_tokens','cache_creation_input_tokens','cached_tokens','prompt_cache_hit_tokens'].includes(key)){
          continue;
        }
        usage[key]=value;
      }
    }
  }
  try{
    // A compatible endpoint can return a normal JSON response despite
    // stream:true. Keep its exact payload, subject to the same terminal checks.
    if(raw.startsWith('{')){
      const packet=parse(raw,'interrupted');
      remember(packet);
      if(packet.error!=null||packet.type==='error')invalid('service');
      validators[provider](packet,input);
      return response;
    }
    let done=false;
    const consume=receive=>frames(raw,(packet,event)=>{
      check(signal);
      if(done)invalid();
      if(packet==='[DONE]'){done=true;return}
      remember(packet);
      receive(packet,event);
    });
    return {...response,body:JSON.stringify(decoders[provider](consume,usage,input))};
  }catch(error){
    if(error instanceof ChatResponseError)invalid(error.reason,counts(provider,usage),error.toolIssue);
    throw error;
  }
}

export async function gatewayCompletion(provider,transmit,payload,signal){
  check(signal);
  const input=parse(payload);
  if(!Object.hasOwn(decoders,provider)||!object(input))invalid();
  let response=await withTimeoutAndAbort(transmit(JSON.stringify({...input,stream:true}),signal),{signal});
  check(signal);
  if(response&&(rejectedParameter(response)==='stream'||
      (provider==='google'&&[404,405].includes(response.status)&&canRetryBody(response.body)))){
    const {stream,...original}=input;
    response=await withTimeoutAndAbort(transmit(stream===undefined?payload:JSON.stringify(original),signal),{signal});
    check(signal);
  }
  if(!response||response.status<200||response.status>=300)return response;
  return decode(provider,response,signal,input);
}
