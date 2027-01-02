import {decodeResponse} from './dsh-go/gateway-translate.js';

const protocols={openai:'openai',deepseek:'openai',ollama:'openai',alibaba:'openai',
  anthropic:'anthropic',responses:'responses',google:'gemini'};

// 数据只沿模型连接 → SDK → 可信编辑器传递。只取服务端为展示提供的文本。
// 签名、密文、计费量及模型输出的 HTML/JSON 都不能作为文字思考送进界面。
export function wantsReasoning(config) {
  return config.showReasoning !== false && typeof config.onReasoning === 'function';
}

// 让 SDK 根据具体模型决定是否带上摘要选项。保留已有的推理强度、请求预算和存储策略。
function displayRequest(options,config) {
  if(config.effort==='none')return options;
  const providers=options.providerOptions||{};
  if(config.provider==='responses'){
    return {...options,providerOptions:{...providers,openai:{...providers.openai,reasoningSummary:'auto'}}};
  }
  if(config.provider==='google'&&(providers.google?.thinkingConfig||
      /^(models\/)?gemini-(?:2\.5|[3-9]|\d{2,})[.-]/i.test(config.model))){
    const google={...providers.google,thinkingConfig:{...providers.google?.thinkingConfig,includeThoughts:true}};
    return {...options,providerOptions:{...providers,google}};
  }
  return options;
}

function displayParts(result,config){
  const summary=config.provider==='responses'||config.provider==='google';
  const protocol=protocols[config.provider];
  const body=result.response?.body;
  // OpenRouter 可能另外提供带标签的文本及摘要，与兼容字段重复时只显示一份。
  const message=body?.choices?.[0]?.message;
  if(protocol==='openai'&&Array.isArray(message?.reasoning_details)){
    const details=[];
    for(const part of message.reasoning_details){
      const isSummary=part?.type==='reasoning.summary';
      const text=isSummary?part.summary:part?.type==='reasoning.text'?part.text:null;
      if(typeof text==='string'&&text.trim())details.push({kind:isSummary?'summary':'text',text});
    }
    if(details.length)return details;
  }
  if(protocol&&body&&typeof body==='object'){
    const {thinking}=decodeResponse(protocol,body);
    if(typeof thinking==='string'&&thinking.trim())return [{kind:summary?'summary':'text',text:thinking}];
    if(protocol==='openai'){
      const extra=message?.reasoning_content||message?.reasoning||message?.thinking;
      if(typeof extra==='string'&&extra.trim())return [{kind:'text',text:extra}];
    }
  }
  // 非 DSH Go 网关协议（Cohere、Bedrock、Mistral 等）保留 SDK 已校验的文本段。
  const parts=Array.isArray(result.content)
    ? result.content.filter(p=>p.type==='reasoning'&&typeof p.text==='string'&&p.text.trim())
    : [];
  if(parts.length)return parts.map(({text})=>({kind:summary?'summary':'text',text}));
  if(typeof result.reasoningText==='string'&&result.reasoningText.trim()){
    return [{kind:summary?'summary':'text',text:result.reasoningText}];
  }
  return [];
}

export function withReasoning(model,config){
  if(!wantsReasoning(config))return model;
  return {
    specificationVersion:model.specificationVersion,provider:model.provider,
    modelId:model.modelId,supportedUrls:model.supportedUrls,
    async doGenerate(options){
      const result=await model.doGenerate(displayRequest(options,config));
      if(!options.abortSignal?.aborted&&result.finishReason.unified!=='error'&&result.finishReason.unified!=='content-filter'){
        for(const part of displayParts(result,config))config.onReasoning(part);
      }
      // 保留原响应中的思考块和签名，交给对应的 SDK 编码下一轮工具结果。
      return result;
    }
  };
}
