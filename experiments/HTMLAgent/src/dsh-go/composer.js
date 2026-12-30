/*!
 * WebKit port of DSH Go app/lib/ui/chat/composer.dart (9a2c6fe1)
 * and the activity strip. PiPilot portions © 2026 CikeSeven, MIT.
 * See COMPOSER_LICENSE and LICENSE. Adapted for InkBridge 2026-12-26.
 */
import {$,el} from '../ui.js';

// Measure the draft at the *closed* width, even when the text occupies its
// own row. Otherwise a draft on the wrap boundary toggles on every redraw.
function fitComposer(){
  const field=$('prompt'), rows=field.parentElement;
  const measure=el('div','dock-measure');
  measure.setAttribute('aria-hidden','true');
  rows.append(measure);
  let priorWidth,priorHeight,priorDraft,priorFocus,priorLine;
  function fit(){
    const width=rows.clientWidth, height=$('app').clientHeight, draft=field.value;
    const focus=rows.contains(document.activeElement);
    const line=parseFloat(getComputedStyle(field).lineHeight);
    if(!width || (width===priorWidth && height===priorHeight && draft===priorDraft && focus===priorFocus&&line===priorLine))return;
    priorWidth=width;priorHeight=height;priorDraft=draft;priorFocus=focus;priorLine=line;
    const pad=Math.max(4,(36-line)/2);
    const lines=Math.max(2,Math.min(6,Math.floor(height*.4/line)));
    const endWidth=rows.querySelector('.composer-end')?.offsetWidth||36;
    const closed=Math.max(80,width-(36+8)-(endWidth+8));
    measure.textContent=draft+'\u200b';
    measure.style.width=closed+'px';
    const open=height>=150 && (measure.offsetHeight>1.5*line || (focus&&width<570&&height>=320));
    rows.classList.toggle('opened',open);
    if(open)measure.style.width=(width-16)+'px';
    const needed=Math.ceil(Math.min(lines*line,measure.offsetHeight)+2*pad);
    field.style.height=Math.max(36,needed)+'px';
    field.style.paddingBlock=pad+'px';
  }
  const observer=new ResizeObserver(fit);
  observer.observe(rows);
  observer.observe($('app'));
  window.addEventListener('resize',fit);
  rows.addEventListener('focusin',fit);
  // WebKit does not focus a tapped button. Keep the row alive through its
  // click instead of hiding the controls between pointerdown and pointerup.
  rows.addEventListener('pointerdown',e=>{
    if(e.target.closest('.dock-tools button'))e.preventDefault();
  });
  rows.addEventListener('focusout',()=>queueMicrotask(fit));
  return fit;
}

let resize,clock,clockJob;
function elapsed(job){
  if(job===clockJob)return;
  clearInterval(clock);
  clockJob=job;
  if(!job)return;
  const start=job.startedAt??Date.now();
  const tick=()=>{
    const s=Math.max(0,Math.floor((Date.now()-start)/1000));
    $('run-elapsed').textContent=Math.floor(s/60)+':'+String(s%60).padStart(2,'0');
  };
  tick();
  clock=setInterval(tick,1000);
}

export function renderDock({job,book,busy,plan,busySendMode='steer'}){
  const field=$('prompt');
  field.placeholder=job?.kind==='agent'
    ?(busySendMode==='queue'?'运行中 · 发送后自动排队接力':'运行中 · 发送可立即插入纠偏')
    :job?'运行中 · 可先写下一条消息'
    :plan?'先制定计划…'
    :$('access').dataset.mode==='read'?'查看或测试课件…':'给助手发消息…';
  const typed=field.value.trim();
  $('chat-suggestions').classList.toggle('dock-visible',
    typed.startsWith('/')||typed==='@'||!$('attachments').hidden||!$('reference').hidden);
  if(!resize)resize=fitComposer();
  resize();
  elapsed(job);
  const strip=$('run-strip');
  strip.hidden=!job;
  if(!job)return;
  const answer=job.kind==='agent'?book.messages.at(-1):null;
  const current=answer?.steps?.at(-1);
  const draft=job.live?.draft;
  const snap=job.usage?.snapshot?.();
  const liveCaption=draft?.text?'输出回复中'
    :draft?.writing?'编写代码中'
    :(draft?.toolArgsBytes>0||draft?.toolName)?'准备工具中'
    :(draft?.thinkingBytes>0||draft?.thought?.text)?'深度思考中'
    :snap?.waiting?'等待响应'
    :'生成中';
  const caption=job.kind==='test'?'检查课件':current?.status==='busy'?current.title:
    busy==='agent'?liveCaption:'准备任务';
  $('run-caption').textContent=caption;
  const progress=$('run-progress'),items=book.workspace.goal?.items;
  const count=answer?.steps?.length||job.checks?.length||0;
  progress.hidden=!items?.length&&!count;
  progress.textContent=items?.length?'进度 '+items.filter(i=>i.status!=='todo').length+'/'+items.length:count+' 步';
}
