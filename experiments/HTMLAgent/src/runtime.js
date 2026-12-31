import {normalizedHarness} from './harness.js';
import {permissions} from './development.js';
import {openaiModelCapabilities} from '@ai-sdk/openai';
import {anthropicModelCapabilities} from '@ai-sdk/anthropic';
import {googleModelCapabilities} from '@ai-sdk/google';
import {deepSeekModelCapabilities} from '@ai-sdk/deepseek';
import {cohereModelCapabilities} from '@ai-sdk/cohere';
import {mistralModelCapabilities} from '@ai-sdk/mistral';
import {alibabaModelCapabilities} from '@ai-sdk/alibaba';

const resolvers={
  openai:[openaiModelCapabilities,'chat'], responses:[openaiModelCapabilities,'responses'],
  anthropic:[anthropicModelCapabilities,'messages'],google:[googleModelCapabilities,'generateContent'],
  deepseek:[deepSeekModelCapabilities,'chat'],mistral:[mistralModelCapabilities,'chat'],
  alibaba:[alibabaModelCapabilities,'chat'],cohere:[cohereModelCapabilities,'chat']
};
export const effortNames={auto:'自动思考',none:'关闭',minimal:'极低',low:'低',medium:'中',high:'高',xhigh:'超高',max:'最高'};
// Kimi Code and the Moonshot API are different services. Do not infer a
// gateway's limits, supported efforts or credentials from a model name alone.
function isKimiCodeModel(c){
  if(!['openai','responses'].includes(c?.provider))return false;
  const id=String(c?.model||'').toLowerCase().replace(/^(?:openai|moonshot|kimi)\//,'');
  if(!/^k3\.\d+(?:-[a-z0-9._-]+)?$/i.test(id))return false;
  try{
    const url=new URL(c.baseURL);
    return ['https://api.kimi.com','https://api.kimi.ai'].includes(url.origin)&&
      /^\/coding(?:\/|$)/.test(url.pathname);
  }catch{return false}
}
export const VALID_OUTPUT_LIMITS=[1024,2048,4096,8192,16384,32768,65536,131072];
// Automatic mode is 0. Older versions saved a number even for the default,
// so honour every existing numeric cap, including a user's explicit 8192.
export function outputTarget(c,effort=c?.effort){
  if(c?.output)return c.output;
  const p=c?.provider;
  if(!p||p==='ollama')return 8192;
  const id=String(c?.model||'').toLowerCase().replace(/^(?:openai|models|anthropic|google|deepseek|alibaba|qwen|moonshot|kimi)\//,'');
  if(!id)return 8192;
  if(isKimiCodeModel(c)){
    const isFlash=id==='k3.2-flash';
    return (['max','xhigh'].includes(effort)||(!isFlash&&effort==='high'))?65536:32768;
  }
  const highEffort=['high','xhigh','max'].includes(effort);
  if(/^gemini-(?:2\.5|[3-9]|1\d)/.test(id))return highEffort?65536:32768;
  if(/claude-(?:sonnet-4|opus-4|haiku-4|3-7|3\.7|4-|5)/.test(id))return highEffort?65536:32768;
  if(/^(?:gpt-5|o[34](?:[-.]|$))/.test(id))return highEffort?65536:32768;
  if(/^deepseek-(?:reasoner|r1|v3\.2|v4)/.test(id))return highEffort?65536:32768;
  if(/^(?:kimi-(?:k2\.5|k2-thinking|k3|for-coding)|k3\.(?!2-flash$)\d)/.test(id))return highEffort?65536:32768;
  if(/^(?:qwen3|qwq)/.test(id))return 32768;
  return 8192;
}
// 仅当服务端 /v1/models 未返回 context_length 且用户选择「自动」窗口时，
// 为已知大窗口主流模型家族提供保守的上下文容量推断，避免一律退回 64K 导致过早压缩或误报错。
export function inferContextWindow(provider, modelId = '') {
  const id = String(modelId || '').toLowerCase().replace(/^(?:openai|models|anthropic|google|deepseek|alibaba|qwen|moonshot|kimi)\//, '');
  if (!id) return null;
  if (provider === 'anthropic' || (provider === 'bedrock' && /claude/.test(id))) {
    if (/claude/.test(id)) return 200000;
    if (provider === 'anthropic' && /^(?:kimi-k3|k3\.(?!2-flash$)\d|kimi-for-coding)/.test(id)) return 262144;
    if (provider === 'anthropic' && /kimi-k2|moonshot-v1-128k/.test(id)) return 131072;
  }
  if (provider === 'google') {
    if (/^gemini-(?:1\.5|[2-9]|1\d)/.test(id)) return 1048576;
  }
  if (provider === 'deepseek') {
    if (/deepseek/.test(id)) return 131072;
  }
  if (provider === 'alibaba') {
    if (/qwen/.test(id)) return 131072;
  }
  if (provider === 'openai' || provider === 'responses') {
    if (/^gpt-5(?:[-.]|$)/.test(id)) return 256000;
    if (/^gpt-4\.1(?:[-.]|$)/.test(id)) return 1048576;
    if (/^gpt-4o(?:[-.]|$)/.test(id)) return 128000;
    if (/^o[134](?:[-.]|$)/.test(id)) return 200000;
    if (/claude/.test(id)) return 200000;
    if (/gemini-(?:1\.5|[2-9]|1\d)/.test(id)) return 1048576;
    if (/deepseek/.test(id)) return 131072;
    if (/qwen/.test(id)) return 131072;
    if (/^(?:kimi-k3|k3\.(?!2-flash$)\d)/.test(id)) return 262144;
    if (/kimi-k2|moonshot-v1-128k/.test(id)) return 131072;
    if (/glm-(?:4\.[5-9]|5)/.test(id)) return 131072;
  }
  return null;
}

export function modelFeatures(config={}) {
  const {provider:p,model='',info={}}=config||{};
  const id=String(model).toLowerCase();
  const [resolve,endpoint]=Object.hasOwn(resolvers,p)?resolvers[p]:[];
  let caps;
  try {caps=resolve?.(id.replace(/^(openai|models)\//,''))?.endpoints?.[endpoint]?.capabilities}catch{}
  const think=caps?.reasoning??{};
  let levels=think.efforts?.filter(e=>Object.hasOwn(effortNames,e))||[];
  let adjustable=think.support!==false||!!info.reasoning;
  const vision=typeof info.vision==='boolean'?info.vision:typeof caps?.inputs?.image==='boolean'?caps.inputs.image:
    p==='deepseek'?false:null;
  const adaptive=think.adaptive??/(?:opus|sonnet|haiku)[-.](?:[5-9]|4[-.][6-9])/.test(id);
  if(p==='google' && !/^gemini-([3-9]|1[0-9])/.test(id))levels=/2\.5-pro/.test(id)?['low','medium','high']:['none','low','medium','high'];
  if(p==='google'&&/^gemini-3-pro/.test(id))levels=['low','high'];
  if(p==='deepseek')levels=['none','low','high','max'];
  if(p==='ollama')levels=['none','low','medium','high'];
  if(p==='bedrock'&&!/claude|nova|gpt-oss/.test(id))adjustable=false;
  if(p==='bedrock'&&/gpt-oss/.test(id))levels=['low','medium','high'];
  if(p==='mistral'&&/mistral-(?:small-2603|medium-3-5)/.test(id)){adjustable=true;levels=['none','high']}
  if(p==='alibaba' && !levels.length)levels=think.portableEfforts||[];
  if(!levels.length && adjustable)levels=['none','low','medium','high'];
  if(p==='anthropic'&&think.canDisable!==false&&!levels.includes('none'))levels.unshift('none');
  if(p==='anthropic'&&/^(?:kimi-k3|k3\.\d|kimi-for-coding)/i.test(id.replace(/^(?:anthropic|moonshot|kimi)\//,''))&&!levels.includes('max'))levels.push('max');
  if(think.canDisable===false)levels=levels.filter(x=>x!=='none');
  if(!p||!adjustable)levels=[];
  if(isKimiCodeModel(config))return {levels:['auto','low','high','max'],vision,adaptive,known:true,context:info.context||1048576};
  const inferred=inferContextWindow(p,id);
  return {levels:['auto',...new Set(levels)],vision,adaptive,known:!!caps||!!info.reasoning,context:info.context||inferred||null};
}
export const defaultPreferences=()=>({
  dockSide:'right',harness:normalizedHarness(),permission:'workspace',online:false,
  autoSyncCanvas:true,autoSyncBoundHTML:true,webDownload:false,chatAccess:[],context:0,turns:-1,
  autoCompact:true,compactThreshold:0.82,
  vision:'auto',suggest:true,efforts:[],presets:[]
});
export function validPreferences(raw) {
  const result=defaultPreferences();
  if(!raw||typeof raw!=='object')return result;
  for(const [k,values] of Object.entries({dockSide:['left','right'],context:[0,8192,16384,32768,65536,131072,262144,524288,1048576],
          turns:[-1,0,2,4,8,16,32],permission:Object.keys(permissions),online:[true,false],autoSyncCanvas:[true,false],autoSyncBoundHTML:[true,false],webDownload:[true,false],vision:['auto','off','on'],suggest:[true,false]})){
    if(values.includes(raw[k]))result[k]=raw[k];
  }
  result.harness=normalizedHarness(raw.harness);
  // 保持顶层 autoCompact / compactThreshold 与 harness 内配置双向同步，兼容原生 preferences 白名单。
  if(typeof raw.autoCompact==='boolean'){
    result.autoCompact=raw.autoCompact;
    result.harness.autoCompact=raw.autoCompact;
  }else{
    result.autoCompact=result.harness.autoCompact!==false;
  }
  if(typeof raw.compactThreshold==='number'&&Number.isFinite(raw.compactThreshold)&&raw.compactThreshold>=0.55&&raw.compactThreshold<=0.95){
    const rounded=Math.round(raw.compactThreshold*100)/100;
    result.compactThreshold=rounded;
    result.harness.compactThreshold=rounded;
  }else{
    result.compactThreshold=result.harness.compactThreshold??0.82;
  }
  if(Array.isArray(raw.chatAccess))result.chatAccess=raw.chatAccess
    .filter(r=>typeof r?.id==='string'&&/^[a-f0-9-]{36}$/i.test(r.id)&&Object.hasOwn(permissions,r.permission))
    .map(({id,permission,online})=>({id,permission,online:online===true}));
  if(Array.isArray(raw.efforts))result.efforts=raw.efforts.filter(r=>typeof r?.key==='string'&&r.key.length<=400&&Object.hasOwn(effortNames,r.value)).slice(-48);
  if(Array.isArray(raw.presets))result.presets=raw.presets.filter(r=>typeof r?.title==='string'&&typeof r.text==='string'&&r.text.trim())
    .slice(0,24).map(r=>({title:r.title.slice(0,42),text:r.text.slice(0,3500)}));
  return result;
}
export function preferenceKey(c){return [c.provider,c.model].join('/')}
export function outputAllowance(target=8192,context=65536){
  const high=Math.min(target,Math.max(1024,Math.min(context-4400,Math.floor(context/2))));
  return [131072,65536,32768,16384,8192,4096,2048].find(n=>n<=high)||1024;
}
export function stepDownThinkingEffort(config={}){
  const levels=modelFeatures(config).levels.filter(l=>l!=='auto');
  if(!levels.length)return config.effort||'auto';
  const order=['none','minimal','low','medium','high','xhigh','max'];
  const supported=order.filter(l=>levels.includes(l));
  if(!supported.length)return config.effort||'auto';
  const current=config.effort||'auto';
  if(current==='auto'){
    return ['low','medium','minimal','none'].find(l=>supported.includes(l))||supported[0];
  }
  const idx=supported.indexOf(current);
  if(idx>0)return supported[idx-1];
  return supported[0];
}
export function nextOutputAllowance(currentOutput=8192,context=65536,config=null){
  const familyCap=config?Math.max(16384,outputTarget({...config,output:0},'max')):65536;
  const safeMax=outputAllowance(Math.min(65536,familyCap),context);
  const next=VALID_OUTPUT_LIMITS.find(n=>n>currentOutput&&n<=safeMax);
  return next||Math.max(currentOutput,outputAllowance(currentOutput,context));
}
export function configured(c,prefs){
  if(!c)return null;
  const features=modelFeatures(c);
  const level=prefs.efforts.find(r=>r.key===preferenceKey(c))?.value;
  const resolvedEffort=features.levels.includes(level)?level:'auto';
  const declaredCap=c.info?.context||1048576;
  const context=prefs.context?Math.min(prefs.context,declaredCap):(features.context||65536);
  const {maxSteps:obsolete,...connection}=c;
  const autoCompact=typeof prefs.autoCompact==='boolean'?prefs.autoCompact:(prefs.harness?.autoCompact!==false);
  const compactThreshold=prefs.compactThreshold??prefs.harness?.compactThreshold??0.82;
  return {...connection,effort:resolvedEffort,
    context,output:outputAllowance(outputTarget(c,resolvedEffort),context),
    autoCompact,compactThreshold,
    vision:prefs.vision==='on'||(prefs.vision==='auto'&&features.vision===true)};
}
export function reasoningOptions(config) {
  const {provider:p,effort:e='auto',model:id='',output=8192}=config;
  const base=p==='responses'?{openai:{store:false,strictJsonSchema:false,parallelToolCalls:false}}:{};
  if(e==='auto')return base;
  const caps=modelFeatures(config);
  if(!caps.levels.includes(e))throw new Error('这个模型不支持当前思考档位，请选自动。');
  const enable=e!=='none';
  // Anthropic 非自适应思考预算不得挤压正文输出，至少保留 50%（或 >=2048）给代码与答复。
  const requestedBudget={minimal:512,low:1024,medium:2048,high:4096,xhigh:6144,max:8192}[e]||0;
  const maxThinkingForOutput=p==='anthropic'&&!caps.adaptive
    ? Math.max(1024, Math.min(output - Math.min(4096, Math.floor(output / 2)), Math.floor(output * 0.5)))
    : Math.max(output - 512, 512);
  const budget=Math.min(requestedBudget, maxThinkingForOutput);
  if(['anthropic','bedrock'].includes(p)&&!caps.adaptive&&enable&&(output<2048||budget<1024))
    throw new Error('启用思考时请将单轮输出上限调至至少 2,048。');
  switch(p){
    case 'responses':base.openai.reasoningEffort=e;break;
    case 'openai':
      if(config.info?.reasoning!=='nested')base.inkbridge={reasoningEffort:e};
      break;
    case 'anthropic':
      base.anthropic= !enable ? {thinking:{type:'disabled'}}:
        caps.adaptive?{thinking:{type:'adaptive'},effort:e}:{thinking:{type:'enabled',budgetTokens:budget}};
      break;
    case 'google':
      base.google={thinkingConfig:/^gemini-([3-9]|1[0-9])/.test(id)?
        {thinkingLevel:e}:{thinkingBudget:budget}};
      break;
    case 'cohere':
      base.cohere={thinking:!enable?{type:'disabled'}:{type:'enabled',tokenBudget:budget}};
      break;
    case 'alibaba':
      base.alibaba={enableThinking:enable,...(enable?{thinkingBudget:budget}:{})};
      break;
    case 'mistral':base.mistral={reasoningEffort:e};break;
    case 'deepseek':base.deepseek={thinking:{type:enable?'enabled':'disabled'},...(enable?{reasoningEffort:e}:{})};break;
    case 'bedrock':
      if(/gpt-oss/.test(id))base.bedrock={additionalModelRequestFields:{reasoning_effort:e}};
      else if(/nova/.test(id))base.bedrock={reasoningConfig:enable?{type:'enabled',maxReasoningEffort:e}:{type:'disabled'}};
      else base.bedrock={additionalModelRequestFields:enable&&caps.adaptive?
        {thinking:{type:'adaptive'},output_config:{effort:e}}:
        {thinking:enable?{type:'enabled',budget_tokens:budget}:{type:'disabled'}}};
      break;
  }
  return base;
}

// A conservative local estimate, not a billing tokenizer. Context is capped
// on every tool-loop request. Inline image bytes are counted separately.
export function estimateTokens(value) {
  if(!value)return 0;
  const text=String(value);
  let total=0;
  for(let i=0;i<text.length;i++)total+=text.charCodeAt(i)<128 ? .305 : 1.12;
  return Math.ceil(total);
}
export function requestEstimate(payload) {
  let images=0;
  let value=payload;
  if(typeof value==='string'&&value.startsWith('{')){try{value=JSON.parse(value)}catch{}}
  const text=JSON.stringify(value,function(key,v){
    if(key==='images'&&Array.isArray(v)&&v.every(x=>typeof x==='string')){
      images+=v.length;
      return [];
    }
    if(typeof v==='string'&&(/^data:image\/[\w+.-]+;base64,/i.test(v)||
      (['data','bytes','file_data'].includes(key)&&/^[A-Za-z0-9+/]{32,}={0,2}$/.test(v)))){
      images++;return '';
    }
    return v;
  });
  return estimateTokens(text)+images*900;
}
export function historyFor(context,config){
  const budget=Math.max(384,Math.floor((config.context||65536)*.28));
  const chosen=[];
  let used=0;
  for(const message of context.slice(-32).reverse()) {
    const text=String(message.text||'').slice(0,2400);
    const n=estimateTokens(text);
    if(used+n>budget)break;
    if(['assistant','user'].includes(message.role)&&text)chosen.unshift({role:message.role,text});
    used+=n;
  }
  return chosen;
}
