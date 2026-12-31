/*!
 * DSH Go · dsh-go-agent-host · AGPL-3.0-only
 * https://github.com/ccch1mneyyy/dsh-Go/blob/9a2c6fe1f1323c2e1cf013cd44e453a0ef8190f2/runtime/agent-host/lib/agents/gateway-translate.js
 * InkBridge adaptation of createSseParser and the Chat decoder. The native
 * bridge sends a live text preview and a single authoritative response body.
 * Only the latter can supply completed tool calls to the SDK.
 */
import {withTimeoutAndAbort} from '../bridge.js';

export const object=v=>v!==null && typeof v==='object' && !Array.isArray(v);
const failures={
  limit:'模型达到单轮输出上限，回复被截断。',
  interrupted:'回复没有完整的结束标记，可能是连接中断。',
  arguments:'模型返回的工具参数不完整或格式有误。',
  blocked:'模型服务拒绝返回本次内容。',
  service:'模型服务在生成过程中返回了错误。',
  protocol:'模型响应格式异常。'
};
const count=n=>Number.isSafeInteger(n)&&n>=0?n:undefined;
// Keep only known error codes and numeric counters. A partial tool call,
// service error or model response must never reach the transcript.
export class ChatResponseError extends Error {
  constructor(reason,usage) {
    super(failures[reason]+'本次响应未执行工具。');
    this.reason=reason;
    const total=count(usage?.prompt_tokens);
    const cacheRead=count(usage?.prompt_tokens_details?.cached_tokens ?? usage?.prompt_cache_hit_tokens ?? usage?.cached_tokens ?? usage?.cache_read_tokens);
    const cacheWrite=count(usage?.prompt_tokens_details?.cache_write_tokens ?? usage?.prompt_tokens_details?.cache_creation_input_tokens ?? usage?.cache_creation_input_tokens ?? usage?.cache_write_tokens);
    const noCache=total!=null&&cacheRead!=null?Math.max(0,total-cacheRead-(cacheWrite||0)):undefined;
    this.usage={
      inputTokens:{total,...(noCache!=null?{noCache}:{}),...(cacheRead!=null?{cacheRead}:{}),...(cacheWrite!=null?{cacheWrite}:{})},
      outputTokens:{total:count(usage?.completion_tokens)}
    };
  }
}
export function invalid(reason='protocol',usage){throw new ChatResponseError(reason,usage)}
export function parse(raw,reason){
  try{return JSON.parse(raw)}catch{invalid(reason)}
}
export function check(signal){
  if(signal?.aborted)throw new DOMException('操作已停止。','AbortError');
}

// An error status can still carry a generated response. Check this before
// falling back to a different request option or a non-streaming route.
const generatedFields=new Set(['usage','usageMetadata','input_tokens','output_tokens','prompt_tokens',
  'completion_tokens','total_tokens','totalTokenCount','choices','output','content','candidates',
  'promptFeedback','delta','tool_calls','incomplete_details','finish_reason','finishReason','stop_reason']);
export function canRetryBody(body){
  if(typeof body!=='string'||/^\s*(?:data|event):/im.test(body))return false;
  if(!/^\s*(?:\[|\{)/.test(body))return true;
  let data;
  try{data=JSON.parse(body)}catch{return false}
  if(!object(data))return false;
  // Gateways sometimes nest a billed response in error.details or response.
  const pending=[data];
  while(pending.length){
    const node=pending.pop();
    if(['completed','in_progress','incomplete','cancelled'].includes(node.status))return false;
    for(const k of Object.keys(node)){
      const value=node[k];
      if(value==null)continue;
      if(generatedFields.has(k))return false;
      if(typeof value==='object')pending.push(value);
    }
  }
  return true;
}
// Only retry a rejected request parameter. Transport errors, account errors
// and failures after generation starts must never replay a billable request.
export function rejectedParameter({status,body}){
  if(![400,422].includes(status)||typeof body!=='string')return false;
  if(!canRetryBody(body))return false;
  let packet;
  try{packet=JSON.parse(body)}catch{packet=body}
  const error=packet?.error??packet;
  const message=typeof error==='string'?error:error?.message;
  const parameter=/^(stream|stream_options(\.include_usage)?|include_usage)$/i;
  const reason=/unsupported|unknown|not[_ ](?:supported|allowed|permitted|recognized)|unrecognized|unexpected|extra_forbidden|不支持|未识别/i;
  const classify=name=>/^stream$/i.test(name)?'stream':'usage';
  if(parameter.test(error?.param)&&reason.test([error.code,error.type,message].join(' ')))return classify(error.param);
  if(Array.isArray(packet?.detail)&&packet.detail.length){
    if(!packet.detail.every(e=>Array.isArray(e?.loc)&&parameter.test(e.loc.at(-1))&&reason.test(e.type+' '+e.msg)))return false;
    return packet.detail.some(e=>classify(e.loc.at(-1))==='stream')?'stream':'usage';
  }
  if(typeof message!=='string'||/^(?:data|event):/m.test(message))return false;
  const text=message.toLowerCase().replace(/['"`]/g,'').replace(/\s+/g,' ').trim();
  const match=/\b(?:unsupported|unexpected|unknown|unrecognized|does not support|not support)\s*(?:parameter|argument|field|option|keyword argument)?\s*:?\s*\b(stream_options|include_usage|stream(?:ing)?)\b/.exec(text)
    || /\b(stream_options(?:\.include_usage)?|include_usage|stream(?:ing)?)\b (?:parameter |mode )?(?:is )?(?:not (?:supported|allowed|permitted|recognized)|unsupported|unknown|must be false)/.exec(text)
    || /(?:不支持|未识别)\s*(?:参数\s*)?(流式|stream_options|include_usage|stream\b)/.exec(text)
    || /(stream_options|include_usage|stream\b)\s*(?:参数)?不支持/.exec(text);
  return match&&(/^(?:stream_options|include_usage)/.test(match[1])?'usage':'stream');
}

export function frames(body,onData){
  let event='',lines=[];
  const dispatch=(boundary=true)=>{
    const data=lines.join('\n').trim();
    if(event==='error')invalid('service');
    if(data==='[DONE]')onData(data,event);
    else if(data){
      let chunk;
      try{chunk=JSON.parse(data)}catch{
        if(!boundary)return;
        invalid('interrupted');
      }
      onData(chunk,event);
    }
    lines=[];event='';
  };
  // Keep line processing incremental even when the complete body is large.
  for(const [,line] of body.matchAll(/([^\r\n]*)(?:\r\n|[\r\n]|$)/g)){
    if(!line){dispatch();continue}
    const colon=line.indexOf(':');
    if(colon<=0)continue;
    const field=line.slice(0,colon),value=line.slice(colon+1).replace(/^ /,'');
    if(field==='event')event=value;
    if(field==='data'){
      // Some gateways use a single newline between independent JSON events.
      lines.push(value);
      if(value.trim()==='[DONE]'||value.trimEnd().endsWith('}'))dispatch(false);
    }
  }
  dispatch();
}

function indexOf(part,fallback){
  const n=part?.index??fallback;
  if(!object(part)||!Number.isSafeInteger(n)||n<0)invalid();
  return n;
}
function append(to,from,key){
  const fragment=from[key];
  if(fragment==null)return;
  if(typeof fragment!=='string')invalid();
  to[key]=(to[key]??'')+fragment;
}
const sorted=map=>[...map.entries()].sort(([a],[b])=>a-b).map(([,v])=>v);

function deltaInto(state,delta){
  if(!object(delta))invalid();
  const {message,tools,details}=state;
  for(const key of ['content','reasoning_content','reasoning','refusal'])append(message,delta,key);
  if(delta.reasoning_details!=null&&!Array.isArray(delta.reasoning_details))invalid();
  for(const [i,part] of (delta.reasoning_details??[]).entries()){
    const index=indexOf(part,i);
    const item=details.get(index)??{index};
    if(part.type!=null)item.type=part.type;
    append(item,part,'text');append(item,part,'summary');
    details.set(index,item);
  }
  if(delta.tool_calls!=null&&!Array.isArray(delta.tool_calls))invalid();
  for(const [i,part] of (delta.tool_calls??[]).entries()){
    const index=indexOf(part,i);
    if(part.type!=null&&part.type!==''&&part.type!=='function')invalid();
    const call=tools.get(index)??{type:'function',function:{}};
    // Some gateways repeat the same identifiers on every argument fragment.
    // Arguments themselves are always deltas, even when two fragments match.
    const repeatedID=!!call.id&&part.id===call.id;
    if(!repeatedID)append(call,part,'id');
    if(part.function!=null){
      if(!object(part.function))invalid();
      const repeatedName=(!part.id||repeatedID)&&!!call.function.name&&part.function.name===call.function.name;
      if(!repeatedName)append(call.function,part.function,'name');
      append(call.function,part.function,'arguments');
    }
    tools.set(index,call);
  }
}

export function validateChatChoice(choice,usage){
  if(!object(choice))invalid();
  const reason=choice.finish_reason;
  if(typeof reason!=='string'||!reason)invalid('interrupted',usage);
  if(reason==='length'||reason==='max_tokens')invalid('limit',usage);
  if(reason==='content_filter')invalid('blocked',usage);
  if(reason==='error')invalid('service',usage);
  if(!object(choice.message))invalid();
  const calls=choice.message.tool_calls;
  if(calls!=null&&!Array.isArray(calls))invalid('arguments',usage);
  if(!calls?.length){
    if(reason==='tool_calls')invalid('arguments',usage);
    return;
  }
  if(!['tool_calls','stop'].includes(reason))invalid();
  const ids=new Set();
  for(const call of calls){
    const fn=call?.function;
    if(typeof call?.id!=='string'||!call.id.trim()||ids.has(call.id)||call.type!=='function'||
       typeof fn?.name!=='string'||!fn.name.trim()||typeof fn.arguments!=='string')invalid('arguments',usage);
    let args;
    try{args=JSON.parse(fn.arguments)}catch{invalid('arguments',usage)}
    if(!object(args))invalid('arguments',usage);
    ids.add(call.id);
  }
}

function merge(body,model){
  const output={object:'chat.completion',model},choices=new Map();
  let done=false;
  const receive=chunk=>{
    if(done)invalid();
    if(chunk==='[DONE]'){done=true;return}
    if(!object(chunk))invalid();
    if(chunk.error!=null)invalid('service',chunk.usage);
    for(const key of ['id','model','created','system_fingerprint','service_tier']){
      if(chunk[key]!=null)output[key]=chunk[key];
    }
    if(chunk.usage!=null){
      const next=object(chunk.usage)?{...chunk.usage}:chunk.usage;
      if(object(next)){
        const prev=object(output.usage)?output.usage:{};
        const merged={...prev,...next};
        // 防止中转/网关在尾包发送 0 覆盖先前已回报的正数用量或缓存命中计数
        for(const field of ['prompt_tokens','completion_tokens','total_tokens','cached_tokens','prompt_cache_hit_tokens','cache_write_tokens','cache_creation_input_tokens']){
          if(count(prev[field])>0&&!(count(next[field])>0))merged[field]=prev[field];
        }
        if(object(prev.prompt_tokens_details)||object(next.prompt_tokens_details)){
          const prevDet=object(prev.prompt_tokens_details)?prev.prompt_tokens_details:{};
          const nextDet=object(next.prompt_tokens_details)?next.prompt_tokens_details:{};
          const details={...prevDet,...nextDet};
          for(const field of ['cached_tokens','cache_write_tokens','cache_creation_input_tokens']){
            if(count(prevDet[field])>0&&!(count(nextDet[field])>0))details[field]=prevDet[field];
          }
          merged.prompt_tokens_details=details;
        }
        const hit=merged.prompt_tokens_details?.cached_tokens ?? merged.prompt_cache_hit_tokens ?? merged.cached_tokens;
        if(count(hit)!=null&&(merged.prompt_tokens_details?.cached_tokens==null||(merged.prompt_tokens_details.cached_tokens===0&&hit>0))){
          merged.prompt_tokens_details={...(object(merged.prompt_tokens_details)?merged.prompt_tokens_details:{}),cached_tokens:hit};
        }
        output.usage=merged;
      }else{
        output.usage=next;
      }
    }
    if(chunk.choices==null&&chunk.usage!=null)return;
    if(!Array.isArray(chunk.choices))invalid();
    for(const [position,part] of chunk.choices.entries()){
      const index=indexOf(part,position);
      const state=choices.get(index)??{index,message:{role:'assistant',content:null},tools:new Map(),details:new Map()};
      if(state.finish_reason){
        // 兼容中转与 Azure OpenAI 尾包扩展字段（如 content_filter_results、prompt_filter_results、obfuscation 等），
        // 只要不含迟到正文、工具调用或二次 finish_reason 即安全跳过。
        const deltaObj=object(part.delta)?part.delta:{};
        const hasLateOutput=deltaObj.content!=null&&deltaObj.content!==''||
          deltaObj.reasoning_content!=null&&deltaObj.reasoning_content!==''||
          deltaObj.reasoning!=null&&deltaObj.reasoning!==''||
          deltaObj.refusal!=null&&deltaObj.refusal!==''||
          (Array.isArray(deltaObj.tool_calls)&&deltaObj.tool_calls.length>0);
        const hasUsageOrFilter=object(chunk.usage)||part.content_filter_results!=null||chunk.prompt_filter_results!=null;
        const hasNewFinish=part.finish_reason!=null&&part.finish_reason!=='';
        if(hasUsageOrFilter&&!hasNewFinish&&part.message==null&&!hasLateOutput&&part.logprobs==null)continue;
        invalid();
      }
      deltaInto(state,part.delta??part.message??{});
      if(part.finish_reason!=null&&part.finish_reason!=='')state.finish_reason=part.finish_reason;
      choices.set(index,state);
    }
  };
  try{frames(body,receive)}catch(error){
    if(error instanceof ChatResponseError&&output.usage){
      error.usage.inputTokens.total??=count(output.usage.prompt_tokens);
      error.usage.outputTokens.total??=count(output.usage.completion_tokens);
    }
    throw error;
  }
  if(!choices.size)invalid('interrupted',output.usage);
  output.choices=sorted(choices).map(({index,message,tools,details,finish_reason})=>{
    if(details.size)message.reasoning_details=sorted(details);
    if(tools.size)message.tool_calls=sorted(tools);
    const choice={index,message,finish_reason};
    validateChatChoice(choice,output.usage);
    return choice;
  });
  return JSON.stringify(output);
}

export async function chatCompletion(transmit,payload,signal){
  check(signal);
  const input=parse(payload);
  if(!object(input))invalid();
  const streamed={...input,stream:true,stream_options:{...input.stream_options,include_usage:true}};
  let response=await withTimeoutAndAbort(transmit(JSON.stringify(streamed),signal),{signal});
  check(signal);
  const rejected=response&&rejectedParameter(response);
  if(rejected){
    const {stream,stream_options,...original}=input;
    // A number of compatible servers stream text but reject usage reporting.
    // Keep streaming there, with the same single pre-generation retry budget.
    const retry=rejected==='usage'?JSON.stringify({...original,stream:true})
      :stream==null&&stream_options==null?payload:JSON.stringify(original);
    response=await withTimeoutAndAbort(transmit(retry,signal),{signal});
    check(signal);
  }
  if(!response||response.status<200||response.status>=300)return response;
  if(typeof response.body!=='string')invalid();
  const body=response.body.trimStart();
  if(body.startsWith('{')){
    const completion=parse(body,'interrupted');
    if(completion.error)invalid('service',completion.usage);
    if(!Array.isArray(completion.choices)||!completion.choices.length)invalid();
    for(const choice of completion.choices)validateChatChoice(choice,completion.usage);
    return response;
  }
  return {...response,body:merge(body,input.model)};
}
