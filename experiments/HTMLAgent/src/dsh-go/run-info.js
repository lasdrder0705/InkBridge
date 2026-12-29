/* DSH Go 9a2c6fe1, ui/chat/run_info.dart and widgets/activity_strip.dart.
 * Decode time starts at first output. The dock labels provisional counts
 * separately from provider usage and from non-streaming request averages. */
export function speedFigure(speed) {
  return speed==null ? '—' : speed<9.95 ? speed.toFixed(1) : String(Math.round(speed));
}
const amount=n=>n==null?'—':n>=1024?(n/1024).toFixed(n>=10240?0:1).replace(/\.0$/,'')+'K':String(n);
const count=n=>Number.isSafeInteger(n)&&n>=0?n:null;
export function runUsage(capacity,now=()=>performance.now()){
  let current, context, mainContext, lastBeginEstimate, input, output, cacheRead, cacheWrite, seconds=0, decoded=0, streamed=true, approximate=false;
  let pending=0;
  const snapshot=()=>{
    const active=current?.bytes>0;
    const live=active?Math.ceil(current.bytes/3):0;
    const elapsed=active?(now()-current.start-current.firstMS)/1000:0;
    const rate=active?(elapsed>=.2?live/elapsed:null):seconds>=.2?decoded/seconds:null;
    const cacheHitRate=input>0&&cacheRead!=null?Math.min(100,Math.round(cacheRead*100/input)):null;
    const displayContext=current?.subagent?(mainContext??context):(active?(context||0)+live:context);
    return {capacity,context:displayContext,input,
      output:active?(output||0)+live:output,
      ...(cacheRead!=null?{cacheRead}:{}),
      ...(cacheWrite!=null?{cacheWrite}:{}),
      ...(cacheHitRate!=null?{cacheHitRate}:{}),
      approximate:active||approximate,
      speed:rate==null?null:Math.round(rate*10)/10,average:!active&&!streamed,
      waiting:(!!current||pending>0)&&!active,streaming:active};
  };
  return {
    begin(id,estimate,options){
      const subagent=!!options?.subagent;
      pending++;
      current={id,start:now(),bytes:0,subagent};
      if(!subagent){
        // 若 estimate 与上次主请求完全一致（常见于主任务未发新 onUsage 而由子代理复用 transmit 触发 begin），
        // 保留已由服务端用量校准的 mainContext，防止并行验收期间上下文条出现哪怕轻微的回跳抖动。
        const keepCalibrated=estimate===lastBeginEstimate&&mainContext!=null&&mainContext>estimate;
        lastBeginEstimate=estimate;
        if(!keepCalibrated){
          context=estimate;
          mainContext=estimate;
        }else{
          context=mainContext;
        }
      }
    },
    progress(id,bytes,firstMS){
      if(!current||current.id!==id||!count(bytes)||bytes<=current.bytes||count(firstMS)==null)return false;
      current.bytes=bytes;
      current.firstMS=firstMS;
      return true;
    },
    finish(usage){
      const subagent=!!usage?.subagent||!!current?.subagent;
      if(!current&&!usage?.subagent)return;
      const sent=count(usage?.inputTokens?.total),received=count(usage?.outputTokens?.total);
      const cached=count(usage?.inputTokens?.cacheRead),created=count(usage?.inputTokens?.cacheWrite);
      const tokens=received??(current?.bytes?Math.ceil(current.bytes/3):null);
      if(sent!=null)input=(input||0)+sent;
      if(cached!=null)cacheRead=(cacheRead||0)+cached;
      if(created!=null)cacheWrite=(cacheWrite||0)+created;
      if(!subagent){
        context=(sent??context??0)+(tokens||0);
        mainContext=context;
      }else if(mainContext!=null){
        context=mainContext;
      }
      if(tokens!=null){
        output=(output||0)+tokens;
        if(received==null)approximate=true;
        if(current){
          const duration=now()-current.start-(current.firstMS??0);
          if(duration>0 && tokens>0){
            seconds+=duration/1000;
            decoded+=tokens;
            if(current.firstMS==null)streamed=false;
          }
        }
      }
      if(!usage||!subagent){
        pending=0;
        current=null;
      }else{
        pending=Math.max(0,pending-1);
        current=null;
      }
    },
    snapshot
  };
}

export function displayUsage(data){
  const value=data.context||0;
  const pct=Math.min(100,Math.ceil(100*value/data.capacity));
  const rate=data.waiting?'等待响应':data.speed==null?(data.streaming?'生成中':'— tok/s'):
    (data.average?'均速 ':data.approximate?'≈':'')+speedFigure(data.speed)+' tok/s';
  const hitPct=data.input>0&&data.cacheRead>0?Math.min(100,Math.round(data.cacheRead*100/data.input)):null;
  const cacheTag=hitPct!=null?' (缓存 '+hitPct+'%)':'';
  return {pct,window:'上下文 '+pct+'% · '+amount(value)+' / '+amount(data.capacity),
    io:'↑ '+amount(data.input)+cacheTag+'   ↓ '+(data.approximate?'≈':'')+amount(data.output),
    cache:hitPct!=null?'缓存命中 '+amount(data.cacheRead)+' ('+hitPct+'%)':'',
    hitPct,
    rate};
}
