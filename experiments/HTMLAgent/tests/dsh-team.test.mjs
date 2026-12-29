import test from 'node:test';
import assert from 'node:assert/strict';
import {tool,ToolLoopAgent,stepCountIs} from 'ai';
import {z} from 'zod';
import {createModel} from '../src/models.js';
import {installTeam} from '../src/team-tools.js';
import {allAgents} from '../src/harness.js';
import {askPeer,listPeers} from '../src/dsh-go/team.js';

const agent={id:'layout',name:'排版助手',prompt:'请用中文检查布局。'};
const message='试试能否点击“下一页”\n\n并检查答案出现。';
const goal={title:'修复课件',status:'active',items:[
  {label:'重排',status:'done'},
  {label:'交互',status:'checked'},
  {label:'投影',status:'todo'}
]};
test('可用子代理清单仅返回名称和标识',async()=>{
  const listing=await listPeers([{...agent,key:'hidden'}]);
  assert.deepEqual(listing,{agents:[{id:agent.id,name:agent.name}]});
});

test('DSH Go 发送、等待和目标交接保留原任务、状态和回复，子代理拿不到路由器',async()=>{
  const response='按钮正常，答案出现。';
  let count=0;
  const result=await askPeer({agent,message,goal,run:async(text,signal)=>{
    count++;
    assert.equal(signal.aborted,false);
    assert.ok(text.includes(message));
    assert.ok(text.includes(agent.prompt));
    assert.ok(!text.includes('send(reply_to'));
    const packet=JSON.parse(text.split('\n').at(-1));
    assert.deepEqual(packet,{objective:goal.title,phase:goal.status,
      todo:[{text:'交互',status:'checked'},{text:'投影',status:'pending'}],completed:[{text:'重排',status:'completed'}]});
    return response;
  }});
  assert.equal(count,1);
  assert.deepEqual(result,{text:response});
});
test('超长回复会经 Peers 读回原文，不将截断提示和英文信封回传模型',async()=>{
  const whole='✅ 跳转\n'.repeat(1242);
  const result=await askPeer({agent,message,run:async()=>whole});
  assert.equal(result.text,whole);
});
test('子代理错误、空答案和空任务不会被记为成功',async()=>{
  await assert.rejects(askPeer({agent,message,run:async()=>{throw Error('模拟服务限流')}}),/模拟服务限流/);
  await assert.rejects(askPeer({agent,message,run:()=>''}),/未返回有效/);
  await assert.rejects(askPeer({agent,message:'',run:()=>assert.fail()}),/委派任务/);
});
test('开始前和等待中均能中止，另一个同名子代理仍能返回答案',async()=>{
  const controller=new AbortController();
  const signal=controller.signal;
  const {promise,resolve}=Promise.withResolvers();
  const pending=askPeer({agent,message,signal,run:async(_,childSignal)=>{
    resolve(childSignal);
    await new Promise(resolve=>childSignal.addEventListener('abort',resolve,{once:true}));
    return '已停止的结果不应发给主模型';
  }});
  const childSignal=await promise;
  const other=askPeer({agent,message,run:async()=>'独立结果'});
  controller.abort();
  await assert.rejects(pending,{name:'AbortError'});
  assert.equal(childSignal.aborted,true);
  assert.deepEqual(await other,{text:'独立结果'});
  await assert.rejects(askPeer({agent,message,signal,run:()=>assert.fail()}),{name:'AbortError'});
  await assert.rejects(listPeers([agent],signal),{name:'AbortError'});
});

function install(options={}){
  const tools={},rules=[];
  const define=(_name,description,shape,execute)=>tool({description,inputSchema:z.object(shape),execute});
  installTeam({tools,rules,define,harness:team(),goal,delegate:async()=>'',...options});
  return {tools,rules};
}
function team(){
  const harness={team:true,agents:[]};
  const [lead]=allAgents(harness);
  return {...harness,agent:lead.id};
}
test('关闭团队、缺少执行器或子任务都不向模型开放委派工具',()=>{
  for(const options of [{harness:{...team(),team:false}},{delegate:null},{config:{isSubagent:true}}]){
    assert.deepEqual(install(options),{tools:{},rules:[]});
  }
});
test('候选列表和调用协议都排除当前助手，没有转交权限参数',async()=>{
  const harness=team();
  const {tools}=install({harness,delegate:async()=>assert.fail('不应发起循环委派')});
  const {agents}=await tools.peers.execute({});
  assert.ok(agents.length>0);
  assert.ok(agents.every(a=>a.id!==harness.agent&&typeof a.readOnly==='boolean'&&!('prompt' in a)));
  for(const to of [harness.agent,'non-existent']){
    assert.equal(tools.send.inputSchema.safeParse({to,message}).success,false);
    await assert.rejects(tools.send.execute({to,message}),/其他助手/);
  }
  const input={to:agents[0].id,message};
  assert.deepEqual(tools.send.inputSchema.parse({...input,readOnly:false,permission:'full',tools:['external']}),input);
});
test('自定义角色提示仅供系统指令，长提示不会挤掉任务与清单，保留只读限制',async()=>{
  const role={id:'练习审查',name:'练习审查',readOnly:true,prompt:'检查'.repeat(4000)};
  const harness={...team(),agents:[role]};
  const {tools}=install({harness,delegate:async({agent,requestText})=>{
    assert.deepEqual(agent,role);
    assert.ok(!requestText.includes(role.prompt));
    assert.ok(requestText.length<6000&&requestText.includes(message)&&requestText.includes(goal.title));
    return '完成';
  }});
  assert.deepEqual(await tools.send.execute({to:role.id,message}),{text:'完成'});
});
test('真实 ToolLoopAgent 调用 peers → send → 收到指定子代理的回答，使用离线模型响应',async()=>{
  const harness=team(),target=allAgents(harness).find(a=>a.id!==harness.agent);
  let round=0,executions=0;
  const {tools,rules}=install({harness,delegate:async({agent,requestText,signal})=>{
    executions++;
    assert.equal(agent.id,target.id);
    assert.ok(requestText.includes(message)&&requestText.includes(goal.title));
    assert.equal(signal.aborted,false);
    return '已核实跳转。';
  }});
  const model=createModel({provider:'openai',model:'test'},async raw=>{
    const req=JSON.parse(raw);
    assert.deepEqual(req.tools.map(t=>t.function.name),['peers','send','send_parallel']);
    const last=req.messages.at(-1);
    if(round===1){
      assert.equal(last.role,'tool');
      assert.ok(last.content.includes(target.id));
    }else if(round===2){
      assert.equal(last.role,'tool');
      assert.ok(last.content.includes('已核实跳转'));
    }
    const name=['peers','send'][round++];
    const args=name==='send'?{to:target.id,message}:{};
    const response=name?{role:'assistant',content:null,tool_calls:[{id:'c'+round,type:'function',
      function:{name,arguments:JSON.stringify(args)}}]}:{role:'assistant',content:'完成审查'};
    return {status:200,body:JSON.stringify({id:'r'+round,model:'test',created:1,
      choices:[{index:0,message:response,finish_reason:name?'tool_calls':'stop'}]})};
  },500000);
  const caller=new ToolLoopAgent({model,instructions:rules.join('\n'),tools,maxRetries:0,stopWhen:stepCountIs(3)});
  const result=await caller.generate({prompt:'请委派交互检查。'});
  assert.equal(result.text,'完成审查');
  assert.equal(round,3);
  assert.equal(executions,1);
});
