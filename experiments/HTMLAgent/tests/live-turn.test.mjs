import {test} from 'node:test';
import assert from 'node:assert/strict';
import {runAgent} from '../src/agent.js';
import {blankHTML} from '../src/example.js';
import {fromHTML} from '../src/project.js';
import {newBook,encodeBook,decodeBook} from '../src/revisions.js';
import {attachWorkspace,syncWorkspace} from '../src/workspaces.js';
import {chatCompletion} from '../src/dsh-go/chat-stream.js';
import {liveTurn,displayLimit,turnParts} from '../src/dsh-go/live-turn.js';

const response=()=>({role:'assistant',steps:[],reasoning:[],text:'正在分析任务…',status:'busy'});
const project=fromHTML('新课件.html',blankHTML);
const setting={provider:'openai',model:'k3.2-flash',mode:'native',effort:'high',context:1048576,output:8192};
const frame=(delta,finish_reason=null)=>'data: '+JSON.stringify({choices:[{index:0,delta,finish_reason}]})+'\r\n\r\n';
function observer(live,answer,mode='native'){
  return {...setting,mode,onReasoning:part=>live.note(part),onModelOutput:full=>live.commit(answer,full)};
}

test('独立请求仅接受当前序列，重复事件忽略，重复文字保留，关闭思考后无草稿或历史',()=>{
  const a=liveTurn(),b=liveTurn({showReasoning:false}),main=response(),other=response();
  assert.equal(a.begin('a','',main),false);
  b.begin('b','',other);
  assert.ok(!a.receive('b',1,{text:'串入'}));
  assert.ok(a.receive('a',1,{thought:'一'}));
  assert.ok(!a.receive('a',1,{thought:'重复'}));
  assert.ok(!a.receive('a',3,{text:'错序'}));
  assert.ok(a.receive('a',2,{thought:'一'}));
  assert.ok(b.receive('b',1,{thought:'不可见',text:'其他对话'}));
  b.note({text:'不可见'});
  assert.equal(b.draft.thought.text,'');
  assert.equal(b.draft.text,'其他对话');
  b.commit(other,{text:'其他对话'});
  assert.deepEqual(other.reasoning,[]);
  assert.equal(a.draft.thought.text,'一一');
  a.discard();
  assert.ok(!a.receive('a',3,{text:'取消后迟到'}));
  a.note({text:'无效'});
  a.commit(main,{text:'无效'});
  assert.deepEqual(main,response());
});

test('工具前的说明独立保留，最终回复和思考只采用 SDK 校准结果，工作副本不保存生成中的片段',async()=>{
  const answer=response(),live=liveTurn(),book=newBook(project,'空白课件',{blank:true});
  attachWorkspace(book);
  book.messages.push({role:'user',text:'检查页面'},answer);
  const tool={index:0,type:'function',id:'call-1',function:{name:'inspect_project',arguments:'{}'}};
  const final='经过复查。'.repeat(1400);
  let attempt=0,row;
  const result=await runAgent({project,prompt:'检查页面',config:observer(live,answer),
    onStep:s=>{
      assert.equal(live.draft,null);
      assert.equal(answer.preambles[0].text,'先检查页面。');
      if(s.status==='busy')answer.steps.push(s);
    },
    transmit:async(payload,signal)=>{
      const id='request-'+(++attempt);
      live.begin(id,'',answer);
      return chatCompletion(async raw=>{
        assert.equal(JSON.parse(raw).stream,true);
        if(attempt===1){
          live.receive(id,1,{thought:'思考预览'});
          row=live.draft.thought;
          live.receive(id,2,{text:'正文预览'});
          syncWorkspace(book);
          assert.doesNotMatch(encodeBook(book),/思考预览|正文预览|request-1/);
          assert.deepEqual(answer.reasoning,[]);
          return {status:200,body:frame({reasoning_content:'定位页面'})+frame({content:'先检查页面。'})+
            frame({tool_calls:[tool]},'tool_calls')+'data: [DONE]\n\n'};
        }
        assert.equal(attempt,2);
        assert.equal(answer.reasoning[0],row);
        assert.equal(row.text,'定位页面');
        assert.equal(answer.steps.length,1);
        live.receive(id,1,{thought:'核对',text:'经过'});
        live.receive(id,2,{text:'复查。'});
        assert.equal(live.draft.text,'经过复查。');
        return {status:200,body:frame({reasoning_content:'核对'})+frame({content:final},'stop')+'data: [DONE]\n\n'};
      },payload,signal);
    }});
  assert.equal(attempt,2);
  assert.equal(result.text,final);
  assert.equal(answer.text,final);
  assert.equal(live.draft,null);
  assert.ok(!live.receive('request-2',3,{text:'重复'}));
  assert.deepEqual(answer.reasoning.map(r=>[r.afterStep,r.text]),[[0,'定位页面'],[1,'核对']]);
  answer.status='ok';
  syncWorkspace(book);
  const restored=decodeBook(encodeBook(book),book.id);
  attachWorkspace(restored);
  const last=restored.messages.at(-1);
  assert.deepEqual(last.preambles.map(r=>[r.afterStep,r.text]),[[0,'先检查页面。']]);
  assert.equal(last.text,final);
  assert.deepEqual(last.reasoning.map(r=>r.text),['定位页面','核对']);
});

test('失败子任务与下一目标在请求边界重新绑定，旧文字不会占用新正文',()=>{
  const live=liveTurn(),answer=response();
  live.begin('peer','审查助手',answer);
  live.receive('peer',1,{text:'这是一个未完整返回的子任务'});
  assert.equal(live.begin('parent','',answer),true);
  assert.ok(!live.receive('peer',2,{text:'未完'}));
  live.receive('parent',1,{text:'主回复'});
  assert.equal(live.draft.text,'主回复');
  live.commit(answer,{text:'第一项目标已完成'});
  assert.ok(live.hasAnswer);
  assert.equal(live.begin('next','',answer),true);
  assert.equal(answer.preambles[0].text,'第一项目标已完成');
  assert.equal(live.hasAnswer,false);
  live.receive('next',1,{text:'第二项'});
  live.note({text:'第二项说明',kind:'summary'});
  live.commit(answer,{text:'第二项已完成'});
  assert.deepEqual(answer.preambles.map(p=>p.text),['第一项目标已完成']);
  assert.equal(answer.text,'第二项已完成');
  const book=newBook(project,'空白课件',{blank:true});
  attachWorkspace(book);
  answer.status='ok';
  book.messages.push(answer);
  syncWorkspace(book);
  const restored=decodeBook(encodeBook(book),book.id);
  attachWorkspace(restored);
  for(const item of [answer,restored.messages.at(-1)]){
    assert.deepEqual(turnParts(item,true)[0].map(p=>p.text),['第一项目标已完成','第二项说明']);
    assert.deepEqual(turnParts(item,false)[0].map(p=>p.text),['第一项目标已完成']);
  }
});

test('文本兼容模式只展示服务提供的独立思考和校验后的正文，不显示 JSON 指令',async()=>{
  const live=liveTurn({showAnswer:false}),answer=response();
  let requests=0;
  const result=await runAgent({project,prompt:'检查课件',config:observer(live,answer,'text'),
    transmit:async(payload,signal)=>{
      const id=String(++requests);
      live.begin(id,'',answer);
      const content=JSON.stringify(requests===1?{tool:'inspect_project',args:{}}:{answer:'检查完成'});
      live.receive(id,1,{thought:'正在检查',text:content});
      assert.equal(live.draft.text,'');
      assert.equal(live.draft.thought.text,'正在检查');
      return chatCompletion(async()=>({status:200,body:frame({reasoning_content:'正在检查',content},'stop')}),payload,signal);
    }});
  assert.equal(result.toolsUsed,1);
  assert.equal(answer.text,'检查完成');
  assert.equal(requests,2);
  assert.doesNotMatch(JSON.stringify(answer),/inspect_project|args/);
});

test('超长显示有界，过期片段和中断工具都不会进入正式记录',async()=>{
  const live=liveTurn(),answer=response();
  live.begin('one','',answer);
  const long='示'.repeat(displayLimit+99);
  live.receive('one',1,{text:long,thought:long});
  assert.equal(live.draft.thought.text.length,displayLimit);
  assert.equal(live.draft.text.length,displayLimit);
  live.discard();
  let actions=0;
  await assert.rejects(runAgent({project,prompt:'制作课件',canWrite:true,config:observer(live,answer),
    onStep:()=>{actions++},onChange:()=>{actions++},transmit:async(payload,signal)=>{
      live.begin('cut','',answer);
      live.receive('cut',1,{writing:true});
      return chatCompletion(async()=>({status:200,body:frame({tool_calls:[{
        index:0,id:'id',type:'function',function:{name:'write_document',arguments:'{"html":'}
      }]},'length')}),payload,signal);
    }}),{reason:'limit'});
  live.discard();
  assert.equal(actions,0);
  assert.deepEqual(answer,response());
});

test('关闭思考展示时仍透传安全阶段计数与代码写入字节数，不泄漏思考原文且不进入落盘存档',()=>{
  const live=liveTurn({showReasoning:false}),answer=response();
  const book=newBook(project,'空白课件',{blank:true});
  attachWorkspace(book);
  book.messages.push({role:'user',text:'做一个演示'},answer);
  live.begin('req-hidden','',answer);
  assert.ok(live.receive('req-hidden',1,{thinkingBytes:1200}));
  assert.equal(live.draft.thought.text,'');
  assert.equal(live.draft.thinkingBytes,1200);
  assert.ok(live.receive('req-hidden',2,{thinkingBytes:2400,writing:true,toolName:'write_document',toolArgsBytes:4096}));
  assert.equal(live.draft.thought.text,'');
  assert.equal(live.draft.thinkingBytes,3600);
  assert.equal(live.draft.writing,true);
  assert.equal(live.draft.toolName,'write_document');
  assert.equal(live.draft.toolArgsBytes,4096);
  syncWorkspace(book);
  assert.doesNotMatch(encodeBook(book),/req-hidden|thinkingBytes|toolArgsBytes/);
  live.commit(answer,{text:'已完成',hasTools:false});
  assert.deepEqual(answer.reasoning,[]);
  assert.equal(answer.text,'已完成');
});

test('流式 delta.thought 未触发最终 onReasoning 时仍落入 answer.reasoning，仅返回 thinkingBytes 时给出明确说明',()=>{
  const live=liveTurn({showReasoning:true}),answer=response();
  live.begin('stream-only','',answer);
  live.receive('stream-only',1,{thought:'第一步分析结构\n第二步校对样式'});
  live.commit(answer,{text:'已完成分析',hasTools:false});
  assert.equal(answer.reasoning.length,1);
  assert.match(answer.reasoning[0].text,/第一步分析结构/);

  const answerOpaque=response();
  live.begin('opaque-only','',answerOpaque);
  live.receive('opaque-only',1,{thinkingBytes:8192});
  live.commit(answerOpaque,{text:'已完成回答',hasTools:false});
  assert.equal(answerOpaque.reasoning.length,1);
  assert.equal(answerOpaque.reasoning[0].opaque,true);
  assert.match(answerOpaque.reasoning[0].text,/未返回明文/);
});

test('StreamPacer.reveal 支持点击展开思考时逐帧丝滑流式呈现并在结束时回调 onDone',async()=>{
  const {StreamPacer}=await import('../src/dsh-go/stream-pacer.js');
  let nowSec=0;
  let queued=null;
  const snapshots=[];
  let doneText=null;
  const pacer=new StreamPacer((shown)=>{snapshots.push(shown)},{
    maxLag:0.3,
    minRate:60,
    now:()=>nowSec,
    scheduleFrame:cb=>{queued=cb;return 1},
    cancelFrame:()=>{queued=null},
    onDone:text=>{doneText=text}
  });
  const full='先分析当前页面布局层级，再核对数学公式在横竖屏下的溢出与对齐情况。';
  pacer.reveal(full);
  assert.ok(queued,'应调度第一帧 requestAnimationFrame');
  for(let i=0;i<30&&queued;i++){
    nowSec+=0.016;
    const cb=queued;queued=null;
    cb(nowSec*1000);
  }
  assert.ok(snapshots.length>=2,'应分多帧渐进呈现而非一次性整块弹出');
  assert.equal(snapshots.at(-1),full);
  assert.equal(doneText,full);
  pacer.dispose();
});
