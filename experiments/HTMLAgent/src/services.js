// Presets prefill a visible URL only. The directory is fetched from the selected
// service at runtime and there is no built-in list of supposedly available models.
export const protocols={
  openai:'OpenAI 兼容 · Chat Completions',
  responses:'OpenAI · Responses',
  anthropic:'Claude · Messages',
  google:'Gemini · GenerateContent',
  ollama:'Ollama · 原生 Chat',
  deepseek:'DeepSeek · Chat',
  alibaba:'通义千问 · DashScope 兼容',
  mistral:'Mistral · Chat',
  cohere:'Cohere · Chat v2',
  bedrock:'Amazon Bedrock · Converse'
};
export const presets=[
  ['常用服务',[
    ['OpenAI','openai','https://api.openai.com/v1'],
    ['OpenAI · Responses','responses','https://api.openai.com/v1'],
    ['Anthropic · Claude','anthropic','https://api.anthropic.com/v1'],
    ['Google · Gemini','google','https://generativelanguage.googleapis.com/v1beta'],
    ['OpenRouter','openai','https://openrouter.ai/api/v1',{modelsPath:'/api/v1/models/user'}],
    ['Azure OpenAI','openai','',{auth:'azure',hint:'https://资源名.openai.azure.com/openai/v1'}],
    ['Azure · Responses','responses','',{auth:'azure',hint:'https://资源名.openai.azure.com/openai/v1'}],
    ['Google Vertex AI · Gemini','google','',{auth:'bearer',hint:'填入项目地址，末尾为 /publishers/google'}],
    ['Amazon Bedrock · Converse','bedrock','https://bedrock-runtime.us-east-1.amazonaws.com'],
    ['Amazon Bedrock Mantle · Chat','openai','https://bedrock-mantle.us-east-1.api.aws/v1',{modelsPath:'/v1/models'}],
    ['Amazon Bedrock Mantle · Responses','responses','https://bedrock-mantle.us-east-1.api.aws/openai/v1',{modelsPath:'/v1/models'}]
  ]],
  ['国内服务',[
    ['DeepSeek','deepseek','https://api.deepseek.com'],
    ['DeepSeek · Claude 兼容','anthropic','https://api.deepseek.com/anthropic/v1'],
    ['通义千问 · 阿里云百炼','alibaba','https://dashscope.aliyuncs.com/compatible-mode/v1'],
    ['Kimi Code','openai','https://api.kimi.com/coding/v1'],
    ['Kimi · Moonshot','openai','https://api.moonshot.cn/v1'],
    ['智谱 GLM','openai','https://open.bigmodel.cn/api/paas/v4'],
    ['火山方舟 · 豆包','openai','https://ark.cn-beijing.volces.com/api/v3'],
    ['硅基流动','openai','https://api.siliconflow.cn/v1'],
    ['MiniMax','openai','https://api.minimax.cn/v1'],
    ['腾讯混元','openai','https://api.hunyuan.cloud.tencent.com/v1'],
    ['百度千帆','openai','https://qianfan.baidubce.com/v2']
  ]],
  ['更多服务',[
    ['xAI · Grok','responses','https://api.x.ai/v1'],
    ['Groq','openai','https://api.groq.com/openai/v1'],
    ['Mistral','mistral','https://api.mistral.ai/v1'],
    ['Cohere','cohere','https://api.cohere.com/v2'],
    ['Together AI','openai','https://api.together.ai/v1'],
    ['Fireworks AI','openai','https://api.fireworks.ai/inference/v1'],
    ['Hugging Face Router','openai','https://router.huggingface.co/v1'],
    ['NVIDIA NIM','openai','https://integrate.api.nvidia.com/v1'],
    ['Cerebras','openai','https://api.cerebras.ai/v1'],
    ['Kimi Code · 国际','openai','https://api.kimi.ai/coding/v1'],
    ['Kimi · 国际','openai','https://api.moonshot.ai/v1'],
    ['Z.AI · 国际','openai','https://api.z.ai/api/paas/v4'],
    ['MiniMax · 国际','openai','https://api.minimax.io/v1'],
    ['Qwen · 国际','alibaba','https://dashscope-intl.aliyuncs.com/compatible-mode/v1']
  ]],
  ['本机与自建服务',[
    ['Ollama 本机','ollama','http://127.0.0.1:11434/api',{auth:'none'}],
    ['LM Studio 本机','openai','http://127.0.0.1:1234/v1',{auth:'none'}],
    ['Ollama · 局域网','ollama','',{auth:'none',hint:'http://局域网地址:11434/api'}],
    ['LM Studio · 局域网','openai','',{auth:'none',hint:'http://局域网地址:1234/v1'}],
    ['vLLM / llama.cpp','openai','',{hint:'https://你的地址/v1'}],
    ['New API / One API / LiteLLM','openai','',{hint:'https://你的地址/v1'}],
  ]]
];
export const entries=presets.flatMap(([,items])=>items);
export function identify(raw,current='openai'){
  let url;
  try {url=new URL(raw)} catch {return null}
  if(!['https:','http:'].includes(url.protocol)||url.username||url.password)return null;
  const path=url.pathname.replace(/\/+$/,'');
  const host=url.hostname;
  const fixed=path.match(/\/deployments\/([^/]+)/)?.[1];
  const google=path.match(/\/models\/([a-z0-9._-]+):generateContent$/i);
  const id=google?.[1]||fixed||path.match(/\/model\/([a-z0-9._:-]+)\/converse$/i)?.[1];
  let detected;
  if(google || /\/v1beta\/models$/.test(path))detected='google';
  else if(/\/responses$/.test(path))detected='responses';
  else if(/\/messages$/.test(path))detected='anthropic';
  else if(/\/api\/(chat|tags)$/.test(path) || /\/api$/.test(path) && url.port==='11434')detected='ollama';
  else if(/\/converse$/.test(path))detected='bedrock';
  else if(/\/v2\/chat$/.test(path))detected='cohere';
  else if(/\/chat\/completions$/.test(path))detected='openai';
  const known=entries.filter(([,p,b])=>{
    if(!b)return false;
    const base=new URL(b);
    const root=base.pathname.replace(/\/+$/,'');
    return base.origin===url.origin && (!path || path===root || path.startsWith(root+'/'));
  }).sort((a,b)=>Number(b[1]===current)-Number(a[1]===current)||(path?b[2].length-a[2].length:a[2].length-b[2].length));
  const matched=known.find(t=>t[1]===detected) || known[0];
  let provider=detected||matched?.[1]||current;
  if(detected==='openai' && ['deepseek','mistral','alibaba'].includes(matched?.[1]))provider=matched[1];
  const vertex=/(?:^|[.-])aiplatform\.googleapis\.com$/.test(host);
  if(!detected && vertex)provider='google';
  if(!detected && host.startsWith('bedrock-runtime.')&&host.endsWith('.amazonaws.com')&&!path.startsWith('/openai/'))provider='bedrock';
  if(host.endsWith('.openai.azure.com')||host.endsWith('.services.ai.azure.com'))provider=detected==='responses'||(!detected&&current==='responses')?'responses':'openai';
  if(!path && url.port==='11434')provider='ollama';
  if(host==='generativelanguage.googleapis.com'&&path.includes('/openai'))provider='openai';
  const localHTTP=url.protocol==='http:' && (/^(?:10\.|127\.|192\.168\.|172\.(?:1[6-9]|2\d|3[01])\.)/.test(host)||host.endsWith('.local')||['localhost','[::1]'].includes(host));
  const auth=localHTTP?'none':vertex?'bearer':matched?.[3]?.auth||'auto';
  const preset=matched?.[1]===provider?matched:null;
  const mantle=host.startsWith('bedrock-mantle.')&&host.endsWith('.api.aws');
  return {origin:url.origin,provider,id,auth,preset:preset?.[0]||'',modelsPath:mantle?'/v1/models':preset?.[3]?.modelsPath||'',
          canonical:!path&&!url.search&&!url.hash ? preset?.[2] : undefined};
}

export function stripEndpoint(raw){
  try {
    const url=new URL(raw);
    const path=url.pathname.replace(/\/+$/,'');
    const base=path.replace(/\/(?:chat\/completions|responses|messages|models\/[^/]+:generateContent|model\/[^/]+\/converse|models)$|(?<=\/api)\/(?:chat|tags)$|(?<=\/v2)\/chat$/i,'');
    if(path===base)return raw;
    url.pathname=base||'/';
    return url.href;
  }catch{return raw}
}
