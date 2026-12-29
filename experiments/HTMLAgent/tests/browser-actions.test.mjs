import assert from 'node:assert/strict';
import test from 'node:test';
import {createHash} from 'node:crypto';
import {readFileSync} from 'node:fs';
import {actions,checkActions} from '../src/browser-actions.js';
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
