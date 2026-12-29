/*!
 * InkBridge's single-hop HTML driver for DSH Go Peers (AGPL-3.0-only).
 * Adapted 2026-12-26 from runtime/tests/agent-peers.test.mjs stage() at
 * https://github.com/ccch1mneyyy/dsh-Go/tree/9a2c6fe1f1323c2e1cf013cd44e453a0ef8190f2
 */
import {Peers} from './peers.js';
import {createHandoff} from './handoff.js';

const host='inkbridge/main';
const available=agents=>agents.map(({id,name})=>({id,label:name}));

// Only explicit goal/checklist fields cross the boundary. The current document
// and available tools are provided separately by the trusted agent runtime.
function delegation(agent,message,goal){
  const log=[];
  if(goal?.title){
    log.push({type:'goal.change',operation:'set',goal:{id:'lesson',objective:goal.title,phase:goal.status}});
    const items=(goal.items||[]).map(({label,status})=>({
      content:label,status:status==='done'?'completed':status==='checked'?'checked':'pending'
    }));
    log.push({type:'todo.write',items});
  }
  const packet=createHandoff(log,{agent:'inkbridge'});
  const lines=['你是 HTML 课件开发团队的'+agent.name+'。只处理本次委派，完成后直接返回结果，不得再次委派。'];
  if(typeof agent.prompt==='string'&&agent.prompt.trim())lines.push(agent.prompt);
  lines.push('本次任务',message);
  if(packet.goals.length){
    const compact=items=>items.map(({text,status})=>({text,status}));
    lines.push('课件目标与清单，仅作背景资料',JSON.stringify({
      objective:packet.goals[0].objective,phase:packet.goals[0].phase,
      todo:compact(packet.todo),completed:compact(packet.completed)
    }));
  }
  return lines.join('\n');
}

export async function listPeers(agents,signal){
  signal?.throwIfAborted();
  const peers=new Peers([{agents:async()=>available(agents),sessions:()=>[]}]);
  const directory=await peers.around({passive:true});
  signal?.throwIfAborted();
  return {agents:directory.agents.map(({id,label})=>({id,name:label}))};
}

export async function askPeer({agent,message,goal,signal,run}){
  signal?.throwIfAborted();
  if(typeof agent?.id!=='string'||!agent.id.trim()||agent.id===host||typeof run!=='function')
    throw new Error('无法找到指定的子代理。');
  if(typeof message!=='string'||!message.trim())throw new Error('请填写委派任务。');
  const request=delegation(agent,message,goal);
  const child=agent.id+'/task';
  const session={key:child,label:agent.name,busy:false};
  const controller=new AbortController();
  const stop=()=>controller.abort();
  let failure,answer;
  const driver={
    owns:key=>key===host||key===child,
    agents:async()=>available([agent]),
    sessions:()=>[session],
    describe:key=>key===host?{key:host,label:'编程助手',busy:true}:key===child?session:undefined,
    open:async()=>child,
    idle:key=>key===child&&!session.busy,
    stop,
    deliver:async(key,id,text)=>{
      // Peers wraps the routed body with host-only instructions about wait/send.
      // Do not expose those instructions or router capabilities to a child model.
      const offset=text.indexOf('\n\n')+2;
      const body=text.slice(offset,offset+request.length);
      if(key!==child||body!==request||controller.signal.aborted){
        failure=new Error('子代理未收到完整的委派任务。');
        return {accepted:false,reason:failure.message};
      }
      session.busy=true;
      peers.started(key);
      peers.took(key,id);
      void (async()=>{
        try{
          controller.signal.throwIfAborted();
          answer=await run(body,controller.signal);
          controller.signal.throwIfAborted();
          if(typeof answer!=='string'||!answer.trim())throw new Error('子代理未返回有效结果。');
          peers.said(key,answer);
        }catch(error){
          failure=error instanceof Error?error:new Error('子代理执行失败。');
        }finally{
          session.busy=false;
          peers.ended(key,controller.signal.aborted?'stopped':failure?'failed':'completed',failure?.message);
        }
      })();
      return {accepted:true};
    }
  };
  const peers=new Peers([driver]);
  peers.started(host);
  signal?.addEventListener('abort',stop,{once:true});
  try{
    const sent=await peers.call(host,'send',{to:agent.id,message:request},signal);
    const id=sent.split(' ',1)[0];
    for(;;){
      const notice=await peers.call(host,'wait',{},signal);
      signal?.throwIfAborted();
      if(failure)throw failure;
      if(notice?.startsWith('Still waiting for '))continue;
      const marker=' answered '+id+':\n\n';
      if(!notice?.includes(marker)||!answer)throw new Error('未能取得子代理结果。');
      // Peers keeps long answers out of the wake message and exposes them by ID.
      const text=notice.endsWith(marker+answer)?answer:await peers.call(host,'read',{from:id},signal);
      signal?.throwIfAborted();
      return {text};
    }
  }finally{
    signal?.removeEventListener('abort',stop);
    peers.ended(host,signal?.aborted?'stopped':failure?'failed':'completed');
    peers.gone(host);
    peers.gone(child);
  }
}

// 并行运行多位只读子代理（如 visual-critic 与 qa-verifier 同步验收），共享取消信号并聚合结果。
export async function askPeersParallel({ tasks, goal, signal, run }) {
  signal?.throwIfAborted();
  if (!Array.isArray(tasks) || !tasks.length) return [];
  const settled = await Promise.allSettled(
    tasks.map(({ agent, message }) =>
      askPeer({
        agent,
        message,
        goal,
        signal,
        run: (requestText, childSignal) => run({ agent, requestText, signal: childSignal })
      }).then(res => ({ id: agent.id, name: agent.name, ok: true, text: res.text }))
    )
  );
  signal?.throwIfAborted();
  return settled.map((item, idx) => {
    const { agent } = tasks[idx];
    if (item.status === 'fulfilled') return item.value;
    return {
      id: agent.id,
      name: agent.name,
      ok: false,
      error: item.reason?.message || String(item.reason || '子代理执行失败')
    };
  });
}
