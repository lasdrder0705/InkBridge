import {test} from 'node:test';
import assert from 'node:assert/strict';
import {chatCompletion,ChatResponseError} from '../src/dsh-go/chat-stream.js';

const payload=JSON.stringify({model:'offline',messages:[{role:'user',content:'本地单元测试'}]});
const reply=body=>({status:200,body});
const stream=(...parts)=>parts.map(p=>'data: '+(typeof p==='string'?p:JSON.stringify(p))).join('\r\n\r\n');
const part=(delta,finish_reason=null,index=0)=>({choices:[{index,delta,finish_reason}]});
const call=(index,piece,name,id)=>({index,id,type:'function',function:{name,arguments:piece}});
const decode=async body=>JSON.parse((await chatCompletion(async()=>reply(body),payload)).body);
const plain=reply(JSON.stringify({choices:[{index:0,message:{role:'assistant',content:'完成'},finish_reason:'stop'}]}));

test('Chat SSE 保留协议参数和最终用量，按选择序号分别合并文本、思考及拒绝字段',async()=>{
  const usage={prompt_tokens:47,completion_tokens:32,total_tokens:79,completion_tokens_details:{reasoning_tokens:21}};
  const first={...part({role:'assistant',reasoning_content:'思'}),id:'reply',created:27,usage:null};
  const body='\ufeff: keep-alive\r\n\r\n'+stream(first,
    part({content:'第二',refusal:'暂'},null,1),
    part({reasoning_content:'考',reasoning:'计划'}),
    part({content:'结果',refusal:'停'},'stop',1),
    part({content:'通',reasoning:'完毕'}),
    part({content:'过'},'stop'),
    {choices:[],usage},'[DONE]');
  const {signal}=new AbortController();
  const raw=await chatCompletion(async (json,s)=>{
    assert.equal(s,signal);
    assert.deepEqual(JSON.parse(json),{...JSON.parse(payload),stream:true,stream_options:{include_usage:true}});
    return reply(body);
  },payload,signal);
  assert.equal(raw.status,200);
  const data=JSON.parse(raw.body);
  assert.deepEqual(data.usage,usage);
  assert.equal(data.created,27);
  assert.equal(data.id,'reply');
  assert.equal(data.model,'offline');
  assert.equal(data.object,'chat.completion');
  assert.deepEqual(data.choices.map(c=>c.message),[
    {role:'assistant',content:'通过',reasoning_content:'思考',reasoning:'计划完毕'},
    {role:'assistant',content:'第二结果',refusal:'暂停'}
  ]);
});

test('Chat SSE 并行工具按 index 重组拆分的 ID、函数与参数，保留多个思考字段',async()=>{
  const r=await decode(stream(
    part({tool_calls:[call(1,'{"query":','find_','call_'),call(0,'{"p','read_','tool_')],
      reasoning_details:[{type:'reasoning.summary',summary:'检'},{type:'reasoning.text',text:'查'}]}),
    part({tool_calls:[call(0,'ath":"index.html"}','file','0')],reasoning_details:[{index:1,text:'找'},{index:0,summary:'查'}]}),
    part({tool_calls:[call(1,'"标题"}','text','1')]}),part({},'tool_calls'),'[DONE]'));
  const {message,finish_reason}=r.choices[0];
  assert.equal(finish_reason,'tool_calls');
  assert.deepEqual(message.tool_calls,[
    {type:'function',id:'tool_0',function:{name:'read_file',arguments:'{"path":"index.html"}'}},
    {type:'function',id:'call_1',function:{name:'find_text',arguments:'{"query":"标题"}'}}
  ]);
  assert.deepEqual(message.reasoning_details,[
    {index:0,type:'reasoning.summary',summary:'检查'},{index:1,type:'reasoning.text',text:'查找'}
  ]);
});

test('兼容标准多行 data、单换行 JSON、最后无换行、缺省序号和非流式 JSON',async()=>{
  const first='event: message\ndata: {"choices":[{"delta":{"content":"首"},\ndata: "finish_reason":null}]}\n\n';
  const second=stream(part({content:'尾'},'stop'),'[DONE]').replaceAll('\r\n\r\n','\n');
  assert.equal((await decode(first+second)).choices[0].message.content,'首尾');
  const tools=(await decode(stream(part({tool_calls:[call(undefined,'{}','a','a'),call(undefined,'{}','b','b')]},'tool_calls'))));
  assert.deepEqual(tools.choices[0].message.tool_calls.map(t=>t.id),['a','b']);
  const result=await decode(stream({choices:['甲','乙'].map(content=>({delta:{content},finish_reason:'stop'}))}));
  assert.deepEqual(result.choices.map(c=>[c.index,c.message.content]),[[0,'甲'],[1,'乙']]);
  assert.equal(await chatCompletion(async()=>plain,payload),plain);
});

test('接口只拒绝统计时保留流式，明确拒绝流式才回退 JSON，最多再试一次',async()=>{
  for(const error of [
    {status:400,body:'{"error":{"param":"stream_options","code":"unsupported_parameter"}}'},
    {status:400,body:'{"error":{"message":"Unknown parameter: stream_options"}}'},
    {status:400,body:'{"error":{"message":"stream_options.include_usage is not supported"}}'},
    {status:400,body:'{"error":{"message":"不支持参数 include_usage"}}'},
    {status:422,body:'{"detail":[{"loc":["body","stream_options"],"type":"extra_forbidden"}]}'}
  ]){
    const requests=[];
    const ret=await chatCompletion(async raw=>{
      requests.push(raw);
      return requests.length===1?error:reply(stream(part({content:'继'}),part({content:'续'},'stop'),'[DONE]'));
    },payload);
    assert.deepEqual(requests.slice(1).map(raw=>JSON.parse(raw)),[{...JSON.parse(payload),stream:true}]);
    assert.equal(JSON.parse(ret.body).choices[0].message.content,'继续');
  }
  for(const error of [
    {status:400,body:'{"error":{"message":"此模型不支持流式输出"}}'},
    {status:400,body:'{"error":{"param":"stream","code":"unsupported_parameter"}}'},
    {status:422,body:'{"detail":[{"loc":["body","stream"],"type":"extra_forbidden"}]}'}
  ]){
    const requests=[];
    const ret=await chatCompletion(async raw=>{requests.push(raw);return requests.length===1?error:plain},payload);
    assert.deepEqual(requests.slice(1),[payload]);
    assert.equal(ret,plain);
  }
  let calls=0;
  const reject={status:400,body:'unsupported stream_options'};
  assert.equal(await chatCompletion(async()=>{calls++;return reject},payload),reject);
  assert.equal(calls,2);
});

test('网络失败、非参数错误、已产生用量或取消均不重发',async()=>{
  for(const response of [
    {status:400,body:'{"error":{"message":"unsupported model"}}'},
    {status:400,body:'{"error":{"message":"stream interrupted"}}'},
    {status:400,body:'{"error":{"message":"unsupported parameter stream"},"usage":{"completion_tokens":1}}'},
    {status:429,body:'stream not supported'},{status:504,body:'stream not supported'}
  ]){
    let count=0;
    assert.equal(await chatCompletion(async()=>{count++;return response},payload),response);
    assert.equal(count,1);
  }
  let count=0;
  await assert.rejects(chatCompletion(async()=>{count++;throw new Error('请求超时')},payload),/请求超时/);
  assert.equal(count,1);
  const controller=new AbortController();
  const transmit=async()=>{count++;controller.abort();return {status:400,body:'stream not supported'}};
  await assert.rejects(chatCompletion(transmit,payload,controller.signal),{name:'AbortError'});
  await assert.rejects(chatCompletion(transmit,payload,controller.signal),{name:'AbortError'});
  assert.equal(count,2);
});

test('截断工具、错误包和无效 JSON 不交给 SDK，不泄漏错误详情或重试',async()=>{
  const tool={tool_calls:[call(0,'{}','read','id')]};
  for(const body of [
    stream(part(tool),'[DONE]'),stream(part(tool,'length'),'[DONE]'),
    stream(part(tool,'content_filter')),stream(part({},'tool_calls')),
    stream(part({tool_calls:[call(0,'{"private":','read','id')]},'tool_calls')),
    stream(part({tool_calls:[call(0,'{}','read')]},'tool_calls')),
    stream(part(tool,'tool_calls'),{error:{message:'private'}},'[DONE]'),
    stream(part(tool,'tool_calls'),'[DONE]',{error:{message:'private'}}),
    JSON.stringify({choices:[{message:tool,finish_reason:'length'}]}),
    'event: error\ndata: {"message":"private"}','data: {private\n\n','{"error":{"message":"private"}}'
  ]){
    let count=0;
    await assert.rejects(chatCompletion(async()=>{count++;return reply(body)},payload),e=>
      !e.message.includes('private')&&e.message.includes('未执行工具'));
    assert.equal(count,1);
  }
});

test('完整对象形式的工具参数保留公式，拒绝与半段字符串混合',async()=>{
  const args={changes:[{before:'原题',after:'椭圆 "$\\frac{x^2}{25}+\\frac{y^2}{9}=1$"\n练习'}]};
  const tool={tool_calls:[call(0,args,'replace_text','t1')]};
  for(const body of [
    stream(part(tool,'tool_calls'),'[DONE]'),
    JSON.stringify({choices:[{message:tool,finish_reason:'tool_calls'}]})
  ]){
    const result=await decode(body);
    assert.equal(result.choices[0].message.tool_calls[0].function.arguments,JSON.stringify(args));
  }
  const partial={tool_calls:[call(0,'{"changes":','replace_text','t1')]};
  for(const pair of [[partial,tool],[tool,partial],[tool,tool]]){
    await assert.rejects(decode(stream(part(pair[0]),part(pair[1],'tool_calls'),'[DONE]')),{reason:'arguments'});
  }
  await assert.rejects(decode(stream(part(tool,'length'),'[DONE]')),{reason:'limit'});
});

test('反馈只含声明的工具名、参数路径、行列与原因，不能夹带私有源码或伪造指令',async()=>{
  const request=JSON.stringify({...JSON.parse(payload),tools:[{type:'function',function:{
    name:'replace_text',parameters:{properties:{changes:{items:{properties:{after:{type:'string'}}}}}}
  }}]});
  const prefix='{\r\n"changes":[{},{"after":"';
  for(const [name,raw,expected] of [
    ['replace_text',prefix+'秘密',/第 1 个工具 replace_text，参数 changes\[1\]\.after，第 2 行第 27 列.*缺少结束双引号/],
    ['replace_text',prefix+'秘密\\sqrt',/changes\[1\]\.after.*无效的 JSON 转义/],
    ['replace_text',prefix+'秘密\n',/changes\[1\]\.after.*未转义/],
    ['replace_text',prefix+'<p id="秘密">',/changes\[1\]\.after.*字符串内的引号/],
    ['replace_text','{"伪造字段":"秘密',/缺少结束双引号/],
    ['伪造工具','{"伪造字段":"秘密',/第 1 个工具，.*缺少结束双引号/]
  ]){
    const msg={tool_calls:[call(0,raw,name,'秘密ID')]};
    for(const [body,reason] of [
      [stream(part(msg,'tool_calls'),'[DONE]'),'arguments'],
      [JSON.stringify({choices:[{message:msg,finish_reason:'tool_calls'}]}),'arguments'],
      [stream(part(msg))+'\n\ndata: {"choices":[{"delta":','interrupted']
    ]){
      await assert.rejects(chatCompletion(async()=>reply(body),request),e=>{
        assert.equal(e.reason,reason);
        assert.match(e.toolIssue,expected);
        assert.doesNotMatch(JSON.stringify(e)+e.message,/秘密|伪造/);
        return true;
      });
    }
  }
});

test('结束后只接受纯用量占位，不忽略第二次结束或迟到的内容',async()=>{
  const first=part({tool_calls:[call(0,'{"html":"甲','write_document','id')]});
  const end=part({tool_calls:[call(0,'甲"}','write_document','id')]},'tool_calls');
  const usage={prompt_tokens:3012,completion_tokens:4135};
  const packet=await decode(stream(first,end,{...part({}),usage},'[DONE]'));
  assert.deepEqual(packet.usage,usage);
  assert.deepEqual(packet.choices[0].message.tool_calls[0],
    {id:'id',type:'function',function:{name:'write_document',arguments:'{"html":"甲甲"}'}});
  for(const extra of [part({}),{...part({},'stop'),usage},{...part({content:'x'}),usage},
    {...part({tool_calls:[call(0,'{}','read_file','other')]}),usage},
    {choices:[{index:0,delta:{},message:{content:'y'}}],usage}]){
    await assert.rejects(decode(stream(first,end,extra,'[DONE]')),ChatResponseError);
  }
});

test('截断优先于工具参数校验，区分断流、过滤、服务错误和参数错误，只保留安全计数',async()=>{
  const functionPart={tool_calls:[call(0,'{"html":"hidden','write_document','id')]};
  const usage={prompt_tokens:3500,completion_tokens:8192,unsafe:'hidden'};
  for(const [finish,reason] of [['length','limit'],['max_tokens','limit'],[null,'interrupted'],
    ['tool_calls','arguments'],['stop','arguments'],['error','service'],['content_filter','blocked']]){
    for(const text of [
      stream(part(functionPart,finish),{choices:[],usage},'[DONE]'),
      JSON.stringify({choices:[{message:functionPart,finish_reason:finish}],usage})
    ]){
      await assert.rejects(decode(text),error=>{
        assert.ok(error instanceof ChatResponseError);
        assert.equal(error.reason,reason);
        assert.deepEqual(error.usage,{inputTokens:{total:3500},outputTokens:{total:8192}});
        assert.doesNotMatch(error.message+JSON.stringify(error),/hidden/);
        return true;
      });
    }
  }
  const both={tool_calls:[call(0,'{}','inspect_project','good'),call(1,'{','write_document','bad')]};
  await assert.rejects(decode(stream(part(both,'tool_calls'),'[DONE]')),{reason:'arguments'});
  await assert.rejects(decode(stream(part({},'stop'),{choices:[],usage},{error:{message:'hidden'}})),e=>
    e.reason==='service'&&e.usage.outputTokens.total===8192&&e.usage.inputTokens.total===3500);
});

test('兼容中间分片和尾包用量携带空字符串 finish_reason',async()=>{
  const a=part({reasoning_content:'思考'},'');
  const b=part({tool_calls:[call(0,'{"html":"<html></html>"}','write_document','call-empty-fr')]},'tool_calls');
  const usage={prompt_tokens:1200,completion_tokens:800};
  const trailing={...part({},''),usage};
  const packet=await decode(stream(a,b,trailing,'[DONE]'));
  assert.equal(packet.choices[0].message.reasoning_content,'思考');
  assert.equal(packet.choices[0].message.tool_calls[0].function.name,'write_document');
  assert.deepEqual(packet.usage,usage);
});

test('/grill-me 智能 Markdown 兜底解析器支持 推荐/备选 列表拆分与自定义填空汇总，普通列表不误判',async()=>{
  const {parseGrillChoicesFromMarkdown,formatDesignChoicesReply}=await import('../src/dsh-go/chat-stream.js');
  const md=`在改版前，请确认以下 4 项关键设计：
1. **整体视觉采用哪种风格？**
• **推荐**：现代学习工具风——纸白背景、深墨文字、砖红点缀；精简首屏。
• **备选**：传统试卷讲义风，更适合打印；或浅色多彩学习风，不同学科模块使用不同柔和色。
2. **思维导图希望覆盖什么范围？**
- **推荐**：新增“公式测试 / 思维导图”双页签，提供全高中数学可折叠知识树。
- **备选**：只做椭圆专题思维导图；或制作一张不可交互的全景静态图。`;
  const parsed=parseGrillChoicesFromMarkdown(md);
  assert.ok(parsed);
  assert.equal(parsed.questions.length,2);
  assert.equal(parsed.questions[0].options.length,3);
  assert.equal(parsed.questions[0].options[0].recommended,true);
  assert.equal(parsed.questions[0].options[0].label,'现代学习工具风');
  assert.equal(parsed.questions[1].options.length,3);
  const reply=formatDesignChoicesReply(parsed,{
    q1:{selected:['现代学习工具风'],custom:'把字号放大到 18px'},
    q2:{selected:['只做椭圆专题思维导图'],custom:''}
  });
  assert.match(reply,/现代学习工具风/);
  assert.match(reply,/把字号放大到 18px/);
  assert.match(reply,/只做椭圆专题思维导图/);
  // 普通编号说明列表不应误触发交互选择题卡片
  assert.equal(parseGrillChoicesFromMarkdown('1. 修改了标题颜色\n2. 调整了按钮间距\n3. 补充了公式渲染'),null);
});
