import assert from 'node:assert/strict';
import test from 'node:test';
import {createHash} from 'node:crypto';
import {readFileSync} from 'node:fs';
import {z} from 'zod';
import {actions,checkActions,expandBrowserActions} from '../src/browser-actions.js';
import {firstToolInputIssue} from '../src/tool-argument-diagnostics.js';
import {runAgent} from '../src/agent.js';
import {fromHTML} from '../src/project.js';

test('DSH Go iOS DOM adapter is identical to upstream 9a2c6fe1 runtime/ios/browser/agent.js',()=>{
  const swift=readFileSync(new URL('../native/Preview.swift',import.meta.url),'utf8');
  const raw=swift.split('static let dshBrowser = #"""\n')[1].split('    """#')[0].replace(/^    /gm,'');
  assert.equal(createHash('sha256').update(raw).digest('hex'),'7bf16fe92f1720bb2cb93d935556525df5ddbce359d81508ac8047fd972b2a25');
});
test('DSH semantic steps and canvas/async probes survive model tool serialization',()=>{
  const steps=[
    {op:'read'},
    {op:'click',role:'button',name:'下一页'},
    {op:'select',role:'combobox',name:'单位',value:'弧度'},
    {op:'press',role:'textbox',name:'答案',key:'Enter'},
    {op:'scroll',role:'document',name:'Page',direction:'down'},
    {op:'drag',selector:'canvas',x:0,y:0.25,toX:1,toY:0.5},
    {op:'waitFor',code:'document.readyState==="complete"',ms:1200},
    {op:'assert',code:'window.step===2'},
    {op:'evaluate',code:'window.step'},
    {op:'script',code:'return await Promise.resolve(42)'}
  ];
  const parsed=actions.parse(JSON.parse(JSON.stringify(steps)));
  checkActions(parsed);
  assert.deepEqual(parsed,steps);
});

test('模型脚本同义字段在 Zod 丢弃额外字段之前统一，非脚本操作和普通文本不提升为可执行内容',()=>{
  const source=[
    {op:'read',expression:'不应运行'},
    {op:'evaluate',expression:'document.title',label:'标题'},
    {op:'evaluate',expr:'document.readyState'},
    {op:'script',script:'return await Promise.resolve(42)'},
    {op:'script',js:'return 42',javascript:'return 42'},
    {op:'assert',condition:'1===1'},
    {op:'waitFor',expression:'!!window.page',ms:1300},
    {op:'assert',code:'true',expression:'true'}
  ];
  const result=actions.parse(source);
  checkActions(result);
  assert.deepEqual(result,[
    {op:'read'},
    {op:'evaluate',code:'document.title',label:'标题'},
    {op:'evaluate',code:'document.readyState'},
    {op:'script',code:'return await Promise.resolve(42)'},
    {op:'script',code:'return 42'},
    {op:'assert',code:'1===1'},
    {op:'waitFor',code:'!!window.page',ms:1300},
    {op:'assert',code:'true'}
  ]);
  assert.equal(source[1].code,undefined);
  for(const extra of [{value:'1'},{text:'1'},{selector:'1'},{label:'1'},{expression:'  '}]){
    assert.throws(()=>checkActions(actions.parse([{op:'evaluate',...extra}])),/actions\[0\]\.code.*document.title/);
  }
});

test('整批预检拒绝歧义脚本和越限值，只反馈字段路径和可操作的原因',()=>{
  const tools={
    write_document:{inputSchema:z.object({html:z.string()})},
    run_browser:{inputSchema:z.strictObject({actions:actions.optional()})}
  };
  const diagnose=params=>firstToolInputIssue([
    {type:'tool-call',toolName:'write_document',input:'{"html":"ok"}'},
    {type:'tool-call',toolName:'run_browser',input:JSON.stringify(params)}
  ],tools);
  assert.equal(diagnose({actions:[{op:'evaluate',expression:'document.title'}]}),undefined);
  for (const [args,pattern] of [
    [{code:'secret-a',expression:'secret-b'}, /code.*冲突/],
    [{js:'secret-a',javascript:'secret-b'}, /code.*冲突/],
    [{code:'',expression:'secret-a'}, /code.*冲突/],
    [{expression: { text:'secret-a' }}, /code.*字段类型不符.*字符串/],
    [{expression:'secret-a\0'}, /code.*空字符/],
    [{expression:'secret-a'.repeat(1050)}, /code.*上限为 8000/],
    [{expression:'字'.repeat(5500)}, /code.*16000/],
    [{expression:'secret-a',ms:4000}, /ms.*2000/],
    [{value:'secret-a'}, /code.*document.title.*screenshot/],
  ]) {
    const message=diagnose({actions:[{op:'read'},{op:'evaluate', ...args}]});
    assert.match(message,/第 2 个工具 run_browser，参数 actions\[1\]\./);
    assert.match(message,pattern);
    assert.doesNotMatch(message,/secret/);
  }
  for (const params of [{steps:[{op:'evaluate',code:'secret'}]},{op:'evaluate',code:'secret'}]) {
    const message=diagnose(params);
    assert.match(message,/顶层.*actions.*document.title/);
    assert.doesNotMatch(message,/secret/);
  }
  for (const [item,key] of [
    [{op:'drag',selector:'canvas',x:0,y:0,toX:1},'toY'],
    [{op:'click',role:'button'},'name'],
    [{op:'fill',selector:'#input'},'value'],
    [{op:'check',selector:'#check'},'checked'],
    [{op:'visible'},'selector']
  ]) {
    assert.ok(diagnose({actions:[{op:'read'},item]}).includes('actions[1].'+key));
  }
});

test('主助手与只读子代理实际传入 WebKit 的字段一致，模型侧仍只声明 code',async()=>{
  for (const child of [false,true]) {
    const requests=[],runs=[];
    const items=[{op:'read'},{op:'evaluate',expression:'document.title'},{op:'script',js:'return window.page'}];
    await runAgent({
      project:fromHTML('示例','<html><body><main>example</main></body></html>'),
      config:{provider:'openai',model:'test-agent',isSubagent:child},readOnly:child,
      automatic:true,autoRecoverArguments:true,prompt:'检查页面标题与页码',
      runTests:async(html,options)=>{
        runs.push(options.actions);
        return {...options,ok:true,checks:options.actions.map(({op})=>({op,ok:true,detail:'已检查'}))};
      },
      transmit:async raw=>{
        requests.push(JSON.parse(raw));
        const call=requests.length===1;
        const message={role:'assistant',content:call?null:'已检查'};
        if(call)message.tool_calls=[{id:'one',type:'function',function:{name:'run_browser',arguments:JSON.stringify({actions:items})}}];
        return {status:200,body:JSON.stringify({id:'test',object:'chat.completion',model:'test-agent',created:0,
          choices:[{index:0,message,finish_reason:call?'tool_calls':'stop'}]})};
      }
    });
    const schema=requests[0].tools.find(t=>t.function.name==='run_browser').function.parameters.properties.actions;
    assert.equal(schema.items.properties.code.maxLength,8000);
    assert.equal(schema.items.properties.expression,undefined);
    assert.deepEqual(runs,[[{op:'read'},{op:'evaluate',code:'document.title'},{op:'script',code:'return window.page'}]]);
    assert.equal(requests.length,2);
  }
});

test('宏展开超过 WebKit 操作上限时拒绝整批，不能悄悄丢掉最后断言',()=>{
  const items=[{op:'script',code:'/*inkbridge-visual-audit*/return {}'},
    ...Array.from({length:38},()=>({op:'read'})),{op:'assert',code:'false'}];
  assert.throws(()=>checkActions(items),/拆分/);
  assert.throws(()=>expandBrowserActions(items),/拆分/);
  items.splice(1,1);
  checkActions(items);
  const expanded=expandBrowserActions(items);
  assert.equal(expanded.length,40);
  assert.deepEqual(expanded.at(-1),{op:'assert',code:'false'});
});
test('run_browser sends long sequences to WebKit and returns late failures to the model',async()=>{
  const steps=Array.from({length:18},(_,i)=>({op:'wait',ms:i===0?3100:500}));
  steps.push({op:'assert',code:'false'});
  const requests=[];
  let received;
  await runAgent({
    project:fromHTML('测试','<html><body><h1>测试</h1></body></html>'),
    config:{provider:'openai',model:'test-agent'},prompt:'检查页面',
    runTests:async(html,options)=>{
      received=options.actions;
      return {ok:false,width:options.width,height:options.height,errors:[],warnings:[],
        checks:received.map(({op})=>({op,ok:op!=='assert',detail:op==='assert'?'最后断言失败':'已等待'}))};
    },
    transmit:async raw=>{
      requests.push(JSON.parse(raw));
      const call=requests.length===1;
      const message={role:'assistant',content:call?null:'本地检查完成'};
      if(call)message.tool_calls=[{id:'one',type:'function',function:{name:'run_browser',arguments:JSON.stringify({actions:steps})}}];
      return {status:200,body:JSON.stringify({id:'test',object:'chat.completion',model:'test-agent',created:0,
        choices:[{index:0,message,finish_reason:call?'tool_calls':'stop'}]})};
    }
  });
  const tool=requests[0].tools.find(t=>t.function.name==='run_browser');
  assert.equal(tool.function.parameters.properties.actions.maxItems,40);
  assert.deepEqual(received,steps);
  assert.match(requests[1].messages.at(-1).content,/最后断言失败/);
});
test('invalid automation directives fail before loading a WebKit document',()=>{
  for(const item of [
    {op:'drag',selector:'canvas',x:0,y:0,toX:1},
    {op:'drag',selector:'canvas',x:-1,y:0,toX:1,toY:0},
    {op:'click',role:'button'},
    {op:'select',role:'combobox',name:'单位'},
    {op:'scroll',role:'document',name:'Page'},
    {op:'click',role:'button',name:'下一页',selector:'#next'},
    {op:'evaluate',code:' '},
    {op:'assert',code:'1\0'},
    {op:'script',code:'a'.repeat(8001)},
    {op:'waitFor',code:'false',ms:15},
    {op:'script',code:'return 0',ms:2001},
    {op:'wait',ms:-1},
    {op:'wait',ms:2**31},
    {op:'script',code:'图'.repeat(6000)}
  ]) assert.throws(()=>checkActions(actions.parse([item])));
});
