// One transient display per request. Only the validated SDK result is
// committed to the chat. Draft text, sequence numbers and DOM bindings never
// enter the workspace, the next model request or the executable tool path.
export const displayLimit=80000;

export function thoughtSummary(text,max=88){
  const raw=String(text||'');
  const first=raw.split(/\r?\n/).map(line=>line.trim()).find(Boolean)||'';
  const clean=first
    .replace(/^#+\s*/,'')
    .replace(/\*\*/g,'')
    .replace(/__/g,'')
    .replace(/`([^`]+)`/g,'$1')
    .replace(/\s+/g,' ')
    .trim();
  return clean.length>max?clean.slice(0,max-1)+'…':clean;
}

const TRAILING_WARNING_LINES = [
  '页面检查或视觉审计未通过，请先查看「检查」。',
  '有编辑或页面操作未成功执行，请查看工具记录。',
  '模型未完成响应。'
];
const PURE_FATAL_PREFIX = /^(?:任务已停止|上次任务已中断|上次操作已中断|模型服务|找不到模型|模型未接受|模型响应|没有收到有效的模型输出|无法连接模型服务|模型请求超时|保存未完成)/;

// 区分“真正的失败报错（红色提示）”与“正常 AI 答复附带的非致命检查/状态提醒（正文正常墨色 + 底部轻量提示条）”。
// 同时兼容旧版已保存的 .inklab 对话，避免将整段正常回答染成红色。
export function classifyAssistantMessage(message){
  let text = String(message?.text || '');
  let notice = typeof message?.notice === 'string' ? message.notice.trim() : '';
  const status = message?.status;

  if (status !== 'error') {
    return { text, notice, isFatalError: false };
  }

  // 若是旧版保存在磁盘上的正常回答末尾拼接了提示行，拆出到独立的底部提示条，正文恢复正常墨色。
  if (!notice && text) {
    const lines = text.split('\n');
    const extracted = [];
    while (lines.length > 1) {
      const tail = lines[lines.length - 1].trim();
      if (TRAILING_WARNING_LINES.includes(tail)) {
        extracted.unshift(tail);
        lines.pop();
      } else {
        break;
      }
    }
    if (extracted.length && lines.join('\n').trim()) {
      text = lines.join('\n').trimEnd();
      notice = extracted.join('\n');
      return { text, notice, isFatalError: false };
    }
  }

  if (notice) {
    return { text, notice, isFatalError: !text.trim() };
  }

  const trimmed = text.trim();
  if (!trimmed) return { text: '', notice: '', isFatalError: true };
  if (PURE_FATAL_PREFIX.test(trimmed)) return { text, notice: '', isFatalError: true };
  if (message?.failure && trimmed.length <= 420 && !/\n#{1,3}\s|\n[-*]\s|\n\d+\.\s/.test(trimmed)) {
    return { text, notice: '', isFatalError: true };
  }
  const hasRealProcess = (message?.steps?.length > 0) || (message?.peers?.length > 0);
  if (hasRealProcess && !message?.failure) {
    return { text, notice: '', isFatalError: false };
  }
  return { text, notice: '', isFatalError: true };
}

// Multiple goal turns can finish at the same tool position. Keep the order
// seen on screen when moving the previous turn into the process history.
export function turnParts(message,showReasoning){
  const count=message.steps?.length||0;
  const before=Array.from({length:count+1},()=>[]);
  const add=part=>{
    const i=Number.isSafeInteger(part.afterStep)?Math.max(0,Math.min(count,part.afterStep)):0;
    before[i].push(part);
  };
  if(showReasoning)for(const note of message.reasoning||[])add(note);
  for(const part of message.preambles||[])add({...part,preamble:true});
  for(const group of before)if(group.length>1)group.sort((a,b)=>(a.order??0)-(b.order??0));
  return before;
}

export function liveTurn({showReasoning=true,showAnswer=true}={}){
  let draft,renderedAnswer=false,order=0;
  const reasoningEnabled=()=>typeof showReasoning==='function'?showReasoning()!==false:showReasoning!==false;
  const append=(a,b)=>typeof b==='string'&&a.length<displayLimit?a+b.slice(0,displayLimit-a.length):a;
  function preamble(answer,text,agent,afterStep){
    if(!text?.trim())return;
    (answer.preambles??=[]).push({text:text.slice(0,displayLimit),agent,afterStep,order:++order});
  }
  return {
    get draft(){return draft},
    get hasAnswer(){return renderedAnswer},
    begin(id,agent,answer){
      // A failed peer can leave a partial draft. The next request must not
      // append to its DOM nodes, even if its first chunk is shorter.
      const redraw=!!draft||renderedAnswer;
      if(renderedAnswer){
        preamble(answer,answer.text,'',answer.steps.length);
        answer.text='正在继续处理…';
        renderedAnswer=false;
      }
      draft={id,seq:0,agent,thought:{text:'',kind:'text',agent},text:'',writing:false,thinkingBytes:0,toolName:'',toolArgsBytes:0,notes:[]};
      return redraw;
    },
    receive(id,sequence,delta){
      if(!draft||draft.id!==id||!delta||!Number.isSafeInteger(sequence)||sequence!==draft.seq+1)return false;
      draft.seq=sequence;
      if(reasoningEnabled()&&typeof delta.thought==='string'&&delta.thought){
        draft.thought.kind=delta.summary?'summary':'text';
        draft.thought.text=append(draft.thought.text,delta.thought);
      }
      if(showAnswer)draft.text=append(draft.text,delta.text);
      draft.writing ||= delta.writing===true;
      if(Number.isSafeInteger(delta.thinkingBytes)&&delta.thinkingBytes>0){
        draft.thinkingBytes+=delta.thinkingBytes;
      }
      if(typeof delta.toolName==='string'&&delta.toolName){
        draft.toolName=delta.toolName;
      }
      if(Number.isSafeInteger(delta.toolArgsBytes)&&delta.toolArgsBytes>0){
        draft.toolArgsBytes+=delta.toolArgsBytes;
      }
      return !!(draft.thought.text||draft.text||draft.writing||draft.thinkingBytes>0||draft.toolArgsBytes>0||draft.toolName);
    },
    note(part){
      if(draft&&reasoningEnabled())draft.notes.push(part);
    },
    commit(answer,{text,hasTools}){
      if(!draft)return;
      const {agent,notes,thought,thinkingBytes}=draft;
      draft=null;
      const afterStep=answer.steps.length;
      if(notes.length){
        for(const part of notes){
          // Preserve the row's identity (including the user's open/closed choice).
          const row=part===notes[0]?thought:{};
          const merged=Object.assign(row,part,{afterStep,order:++order});
          if(!merged.text&&thought.text)merged.text=thought.text;
          answer.reasoning.push(merged);
        }
      }else if(reasoningEnabled()&&thought.text?.trim()){
        answer.reasoning.push(Object.assign(thought,{afterStep,order:++order}));
      }else if(reasoningEnabled()&&thinkingBytes>0){
        const kb=thinkingBytes>=10240?Math.round(thinkingBytes/1024)+' KB':(thinkingBytes/1024).toFixed(1).replace(/\.0$/,'')+' KB';
        answer.reasoning.push({
          kind:'summary',
          opaque:true,
          thinkingBytes,
          agent,
          text:`模型已执行深度思考（约 ${kb}），当前模型接口未返回明文推理内容。`,
          afterStep,
          order:++order
        });
      }
      if(hasTools)preamble(answer,text,agent,afterStep);
      else if(!agent&&text?.trim()){
        answer.text=text.slice(0,displayLimit);
        renderedAnswer=true;
      }
    },
    discard(){draft=null}
  };
}
