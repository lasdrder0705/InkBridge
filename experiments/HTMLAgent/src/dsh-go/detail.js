/*! DSH Go session_detail_page.dart (SessionHero, GlassSegments, TrajectoryTab,
 * TurnCard, ChangesTab, ProgressTab, ContextTab) and chat/trajectory_sheet.dart
 * (TimelineBar), adapted for the local HTML workspace. AGPL-3.0.
 * https://github.com/ccch1mneyyy/dsh-Go/tree/9a2c6fe1f1323c2e1cf013cd44e453a0ef8190f2/app/lib/ui
 */
import {$,box,el,icon,btn} from '../ui.js';
import {active,base} from '../revisions.js';
import {listAllProjectFiles,sourceFiles} from '../project.js';
import {differences,limit} from '../edits.js';
import {activeAgent,allAgents} from '../harness.js';
import {permissions} from '../development.js';
import {effortNames,estimateTokens} from '../runtime.js';
import {thoughtSummary} from './live-turn.js';
import {highlightCodeLinesToDOM} from '../code-workspace.js';

const labels=['轨迹','改动','文件','进度','上下文'];
const viewStates=new WeakMap(),diffCache=new WeakMap();
let tick;
const clock=ms=>Number.isFinite(ms)?Math.floor(ms/60000)+':'+String(Math.floor(ms/1000)%60).padStart(2,'0'):'—';
const measured=ms=>ms<100?'<0.1 秒':ms<60000?(ms/1000).toFixed(1)+' 秒':clock(ms);
const count=n=>Number(n).toLocaleString('zh-CN');
const small=text=>el('span','sd-meta',text);
const card=(...nodes)=>box('sd-card',...nodes);
const subsection=title=>el('h3','sd-title',title);
function link(title,subtitle,glyph,open,disabled=false){
  const b=btn('',open,'sd-link',glyph);
  b.append(box('sd-link-copy',el('span','',title),subtitle?small(subtitle):null),icon('down'));
  b.disabled=disabled;
  return b;
}
function timelineRow(step,total,fold){
  const note=step.kind==='text'||step.kind==='summary';
  const [glyph,tone]=note?['stars','indigo']:step.status==='error'?['warning','rose']:
    /^(write_|edit_|replace_)/.test(step.name)?['compose','amber']:
    /^(run_|update_)/.test(step.name)?['plan','teal']:['document','blue'];
  const title=note?(step.kind==='summary'?'思考摘要':'思考'):step.title;
  const text=note?step.text:step.detail;
  const busy=step.status==='busy';
  const duration=busy&&Number.isFinite(step.startedMs)?Math.max(total-step.startedMs,0):step.elapsedMs;
  const cost=Number.isFinite(duration)?measured(duration):busy?'进行中':step.status==='error'?'需复核':'';
  const row=el(text?'details':'div','sd-span '+tone);
  const line=el(text?'summary':'div','sd-line');
  line.append(box('sd-badge',icon(glyph)),el('span','sd-action',title),el('span','truncate',limit(text,100)),small(cost));
  row.append(line);
  // The track is scaled to this turn, not to the longest tool call.
  if(total>0&&Number.isFinite(duration)&&Number.isFinite(step.startedMs)){
    const bar=el('i',busy?'sd-live':'');
    bar.style.left='min(calc(100% - 3px), '+Math.max(0,step.startedMs/total*100)+'%)';
    bar.style.width=Math.max(0,duration/total*100)+'%';
    row.append(box('sd-track',bar));
  }
  if(text){
    row.append(el('div','sd-explain',text));
    row.open=fold.get(step)??false;
    row.ontoggle=()=>{if(row.isConnected)fold.set(step,row.open)};
  }
  return row;
}
function turnCard(turn,i,total,api,state){
  const {answer,prompt,index}=turn;
  const running=answer.status==='busy';
  const ms=running?total:answer.elapsedMs;
  const item=el('details','sd-card sd-turn');
  item.open=state.fold.get(answer)??running;
  item.ontoggle=()=>{if(item.isConnected)state.fold.set(answer,item.open)};
  const head=box('sd-turn-title');
  head.append(el('strong','','第 '+(i+1)+' 轮'));
  if(running||answer.status==='error'||answer.status==='warn')head.append(el('span',running?'sd-pulse':'sd-problem',running?'进行中':'需复核'));
  head.append(el('span','spacer'),el('span',running?'sd-running':'',clock(ms)),icon('down'));
  const steps=answer.steps||[];
  const stats=answer.metrics||{};
  const usage=[(stats.tools??steps.length)+' 步'];
  if(stats.input!=null||stats.output!=null){
    const hit=stats.input>0&&stats.cacheRead>0?' · 缓存 '+Math.min(100,Math.round(stats.cacheRead*100/stats.input))+'%':'';
    usage.push(count((stats.input??0)+(stats.output??0))+' tokens'+hit);
  }
  if(answer.agent)usage.push(answer.agent);
  const title=prompt?.text||answer.text;
  // The prompt navigates to the matching message, the chevron opens the trace.
  const reveal=btn(limit(title,220),async()=>{
    if(matchMedia('(max-width:839px),(max-height:479px)').matches)await api.dispatch('detail');
    const t=$('thread'),message=t.children[index];
    if(message)t.scrollTop+=message.getBoundingClientRect().top-t.getBoundingClientRect().top-90;
  },'sd-prompt');
  const intro=box('sd-intro',reveal,small(usage.join(' · ')));
  const toggle=el('summary');toggle.append(head,intro);
  reveal.addEventListener('click',event=>event.preventDefault());
  const spans=box('sd-spans');
  const thoughts=api.options.prefs.harness.showReasoning?answer.reasoning||[]:[];
  let p=0;
  for(let j=0;j<=steps.length;j++){
    while(p<thoughts.length&&((thoughts[p].afterStep??0)<=j||j===steps.length)){
      spans.append(timelineRow(thoughts[p++],ms,state.fold));
    }
    if(j<steps.length)spans.append(timelineRow(steps[j],ms,state.fold));
  }
  for(const peer of answer.peers||[])spans.append(timelineRow({title:peer.name,detail:peer.text||peer.task,status:peer.status},ms,state.fold));
  if(!spans.childElementCount)spans.append(el('div','sd-explain',answer.text));
  item.append(toggle,spans);
  return item;
}
function peerImagesStrip(images,api){
  if(!Array.isArray(images)||!images.length)return null;
  const strip=el('div','sd-peer-images');
  for(const item of images.slice(0,2)){
    if(typeof item?.src!=='string'||!item.src.startsWith('data:image/'))continue;
    const thumb=btn('',()=>api.openImage?.(item),'sd-peer-thumb');
    thumb.title=(item.label||'查看图像')+'（点击看大图）';
    const img=el('img');img.src=item.src;img.alt=item.label||'子代理截图';img.loading='lazy';
    thumb.append(img);
    if(item.label)thumb.append(el('span','truncate',item.label));
    strip.append(thumb);
  }
  return strip.childElementCount?strip:null;
}
function peerDetailCard(peer,turnIndex,api,fold){
  const statusLabel=({busy:'执行中',ok:'已通过',error:'需复核'}[peer.status])||'已返回';
  const tone=peer.status==='error'?'rose':peer.status==='busy'?'blue':'indigo';
  const cardEl=el('details','sd-card sd-peer-card');
  cardEl.open=fold.get(peer)??false;
  cardEl.ontoggle=()=>{if(cardEl.isConnected)fold.set(peer,cardEl.open)};
  const head=box('sd-line');
  const titleText=peer.name+(peer.round?' · 第 '+peer.round+' 轮':'');
  const meta=[(peer.steps?.length||0)+' 步',peer.elapsedMs!=null?measured(peer.elapsedMs):'',statusLabel].filter(Boolean).join(' · ');
  head.append(box('sd-badge '+tone,icon('chat')),el('strong','sd-action',titleText),el('span','truncate','第 '+(turnIndex+1)+' 轮'),small(meta),icon('down'));
  const summary=el('summary');summary.append(head);
  const body=box('sd-peer-body');
  if(peer.task){
    body.append(small('委派指令'),el('div','sd-peer-block',peer.task));
  }
  const showReasoning=api.options.prefs.harness.showReasoning!==false;
  if(showReasoning&&peer.reasoning?.length){
    body.append(small('思考摘要（'+peer.reasoning.length+' 段）'));
    for(const note of peer.reasoning){
      const d=el('details','sd-peer-thought');
      d.open=fold.get(note)??false;
      d.ontoggle=()=>{if(d.isConnected)fold.set(note,d.open)};
      const s=el('summary','',thoughtSummary(note.text)||'思考过程');
      d.append(s,el('div','sd-explain',note.text));
      body.append(d);
    }
  }
  if(peer.steps?.length){
    body.append(small('执行步骤（'+peer.steps.length+' 步）'));
    for(const st of peer.steps){
      const row=timelineRow(st,peer.elapsedMs||0,fold);
      const imgs=peerImagesStrip(st.images,api);
      if(imgs)row.append(imgs);
      body.append(row);
    }
  }
  if(peer.text){
    body.append(small('完整答复'),el('div','sd-peer-block sd-peer-reply',peer.text));
  }
  cardEl.append(summary,body);
  return cardEl;
}
function trajectory({job,...api},state,turns,elapsed){
  const list=box('sd-list');
  if(job?.kind==='test')list.append(card(link('正在检查课件','打开页面检查结果','check',()=>api.showWork('checks'))));
  const allPeers=[];
  for(let i=turns.length-1;i>=0;i--){
    for(const peer of turns[i].answer.peers||[])allPeers.push({peer,turnIndex:i});
  }
  if(allPeers.length){
    list.append(subsection('子代理完整对话（'+allPeers.length+'）'));
    for(const {peer,turnIndex} of allPeers)list.append(peerDetailCard(peer,turnIndex,api,state.fold));
    list.append(subsection('每轮执行轨迹'));
  }
  for(let i=turns.length-1;i>=0;i--)list.append(turnCard(turns[i],i,elapsed,api,state));
  if(!list.childElementCount)list.append(box('sd-empty',icon('history'),el('strong','','还没有对话记录'),small('发送任务后，在这里查看每一轮的步骤与子代理完整对话。')));
  return list;
}
function changes({book,showWork,busy,dispatch}){
  const prev=book.pending?base(book):book.versions.at(-2)?.project,now=active(book);
  const list=box('sd-list');
  if(book.buffer!=null)list.append(card(link('源码编辑中','查看尚未预览的内容','code',()=>showWork('source'))));
  if(prev){
    let cached=diffCache.get(now);
    if(cached?.prev!==prev){
      const {added,removed}=differences(prev.source,now.source);
      cached={prev,added,removed};diffCache.set(now,cached);
    }
    const label=book.pending?'待确认的改动':'最近一次改动';
    list.append(subsection(label),card(link(book.name,'+'+cached.added+' 行  −'+cached.removed+' 行','diff',()=>showWork('changes'))));
  }else list.append(subsection('还没有可比较的版本'));
  list.append(card(link('版本记录',book.versions.length+' 个版本','history',()=>dispatch('history'),!!busy),
    link('Git 分支',book.git.current,'branch',()=>dispatch('branches'),!!busy)));
  return list;
}
function buildSyntaxQuickPreview(fullSource, filePath, startLine = 1, endLine = 260) {
  const wrap = el('div', 'file-preview-code');
  const lines = highlightCodeLinesToDOM(document, fullSource, filePath || 'index.html', startLine, endLine);
  for (const item of lines) {
    const row = el('div', 'file-preview-line');
    const codeSpan = el('span');
    codeSpan.append(item.fragment);
    row.append(el('span', 'file-preview-ln', String(item.lineNumber)), codeSpan);
    wrap.append(row);
  }
  return wrap;
}

function files({book,showWork,openFile}){
  const doc=active(book),source=book.buffer??doc.source;
  const nodes=card();
  if(doc.files&&Object.keys(doc.files).length){
    for(const path of Object.keys(doc.files).sort()){
      const content=doc.files[path];
      const item=el('details','sd-file-row');
      const head=el('summary','sd-line');
      const glyph=/\.(css|js|mjs|ts|tsx|jsx|vue|json|svg)$/i.test(path)?'code':'document';
      const openBtn=btn('打开',e=>{
        e.preventDefault();e.stopPropagation();
        if(typeof openFile==='function'){openFile(path);return;}
        showWork('source');
        const picker=$('source-file-select');
        if(picker&&Array.from(picker.options).some(o=>o.value===path)){
          picker.value=path;picker.dispatchEvent(new Event('change'));
        }
      },'quiet mini');
      head.append(box('sd-badge blue',icon(glyph)),el('span','truncate',path),small(count(content.length)+' 字符'),openBtn);
      item.append(head);
      let loaded=false;
      item.ontoggle=()=>{
        if(item.open&&!loaded){
          loaded=true;
          item.append(buildSyntaxQuickPreview(content,path,1,120));
        }
      };
      nodes.append(item);
    }
  }else{
    for(const f of sourceFiles(source).files){
      const startLine=source.slice(0,f.start).split('\n').length;
      const endLine=Math.min(startLine+120,source.slice(0,f.end).split('\n').length);
      const item=el('details','sd-file-row');
      const head=el('summary','sd-line');
      const openBtn=btn('定位',e=>{
        e.preventDefault();e.stopPropagation();
        if(typeof openFile==='function'){openFile(f.path,{lineStart:startLine,lineEnd:endLine});return;}
        showWork('source');
        const code=$('code');
        if(code.value!==source)return;
        code.focus();code.setSelectionRange(f.start,f.end);
        code.scrollTop=Math.max(0,(startLine-2)*parseFloat(getComputedStyle(code).lineHeight));
      },'quiet mini');
      head.append(box('sd-badge blue',icon(f.tag?'code':'document')),el('span','truncate',f.path),small(`第 ${startLine} 行 · ${count(f.end-f.start)} 字符`),openBtn);
      item.append(head);
      let loaded=false;
      item.ontoggle=()=>{
        if(item.open&&!loaded){
          loaded=true;
          // 传入完整 HTML 源码按行区间高亮，确保 <script>/<style> 内嵌 JS/CSS 完整着色。
          item.append(buildSyntaxQuickPreview(source,'index.html',startLine,endLine));
        }
      };
      nodes.append(item);
    }
  }
  const extraAssets=listAllProjectFiles(doc).filter(f=>f.source==='asset');
  const assetNodes=extraAssets.length?card(...extraAssets.map(a=>link(a.name,`${a.category.toUpperCase()} · ${count(a.byteLength)} B`,a.category==='image'?'image':'document',()=>{
    if(typeof openFile==='function'){openFile(a.id);return;}
    showWork('source');
  }))):null;
  return box('sd-list',subsection(book.name),nodes,assetNodes?subsection('工程资料（'+extraAssets.length+'）'):null,assetNodes,card(link('课件素材',doc.assets.length+' 项','image',()=>showWork('assets')),
    link('预览课件','','eye',()=>showWork('preview'))));
}
function progress({book,reports=[],showWork,busy,dispatch}){
  const goal=book.workspace.goal;
  const list=box('sd-list');
  const n=goal?.items.filter(item=>item.status==='done').length;
  const info=goal?({paused:'已暂停',done:'已完成',active:'进行中'}[goal.status]+' · '+n+'/'+goal.items.length):'设置目标和验收清单';
  const tasks=card(link(goal?.title||'还没有目标',info,'goal',()=>dispatch('goal'),busy==='file'));
  for(const task of goal?.items||[]){
    const status=task.status==='done'?'已完成':task.status==='checked'?'待确认':'待办';
    tasks.append(box('sd-task',icon(task.status==='done'?'check':'dot'),box('',el('div','',task.label),small(status+(task.note?' · '+task.note:'')))));
  }
  list.append(subsection('目标与进度'),tasks);
  const checks=card();
  for(const r of reports)checks.append(link(r.width+' × '+r.height,r.ok?'通过':r.errors?.[0]||'检查未通过',r.ok?'check':'warning',()=>showWork('checks')));
  if(!reports.length)checks.append(link('查看检查面板','还没有检查结果','check',()=>showWork('checks')));
  list.append(subsection('页面检查'),checks);
  return list;
}
function context({options,dispatch,busy,book},turns){
  const prefs=options.prefs,c=options.config();
  const chat=book.workspace.chats.find(item=>item.id===book.workspace.activeChat);
  const total=c?.context||prefs.context||65536;
  const used=options.usage?.()??estimateTokens([prefs.harness.globalPrompt,book.workspace.instructions,chat?.compaction?.summary||'',JSON.stringify(options.recent())].join('\n'));
  const go=(title,hint,glyph,key)=>link(title,hint,glyph,()=>dispatch(key),busy==='file');
  const pct=Math.min(100,Math.ceil(used*100/Math.max(1,total)));
  const thresholdPct=Math.round((prefs.compactThreshold??prefs.harness?.compactThreshold??0.82)*100);
  const autoCompact=(prefs.autoCompact??prefs.harness?.autoCompact)!==false;
  const historyLabel=prefs.turns===-1?'全部历史 · 缓存友好':prefs.turns===0?'不带入历史':'最近 '+Math.max(1,Math.floor(prefs.turns/2))+' 轮';
  const stats=card(go('上下文用量','已选内容约 '+count(used)+' / '+count(total)+' tokens（'+pct+'%）','context','context'));
  const gauge=el('progress');gauge.max=total;gauge.value=used;stats.append(gauge);
  stats.append(small(historyLabel+' · '+(autoCompact?'满 '+thresholdPct+'% 自动压缩':'自动压缩已关')));
  const h=prefs.harness;
  const subRoles=allAgents(h).filter(a=>a.id!==activeAgent(h).id).map(a=>a.name).join(' / ');
  const cacheTotals=turns.reduce((acc,t)=>{
    const m=t.answer?.metrics;
    if(m?.input)acc.input+=m.input;
    if(m?.cacheRead)acc.cacheRead+=m.cacheRead;
    if(m?.cacheWrite)acc.cacheWrite+=m.cacheWrite;
    return acc;
  },{input:0,cacheRead:0,cacheWrite:0});
  const cacheHint=cacheTotals.input>0&&cacheTotals.cacheRead>0
    ? '累计命中 '+count(cacheTotals.cacheRead)+' / '+count(cacheTotals.input)+' tokens（'+Math.min(100,Math.round(cacheTotals.cacheRead*100/cacheTotals.input))+'%）'
    : '保持稳定前缀自动启用服务端 Prompt 缓存';
  const nodes=[stats];
  if(chat?.compaction?.summary){
    const comp=chat.compaction;
    const saved=comp.beforeTokens>0?Math.max(0,Math.round((comp.beforeTokens-comp.afterTokens)*100/comp.beforeTokens)):0;
    const summaryRow=el('details','sd-card sd-compact-card');
    const summaryHead=el('summary','sd-line');
    summaryHead.append(box('sd-badge teal',icon('broom')),el('strong','sd-action','已压缩锚点（第 '+comp.count+' 次）'),
      small(count(comp.beforeTokens)+' → '+count(comp.afterTokens)+' tokens'+(saved?'（省 '+saved+'%）':'')),icon('down'));
    summaryRow.append(summaryHead,el('div','sd-explain',comp.summary));
    nodes.push(summaryRow);
  }
  nodes.push(card(
    go('Prompt 缓存与压缩',cacheHint,'broom','context'),
    go('模型',c?.model||'尚未连接','settings','settings'),
    go('思考强度',effortNames[c?.effort||'auto'],'thinking','thinking'),
    go('开发权限',permissions[options.access().mode],'lock','permissions'),
    go('Agent 与子代理',activeAgent(h).name+(h.team?' · 已启用子代理（'+subRoles+'）':' · 仅单代理'),'stars','agents')
  ));
  const list=box('sd-list',...nodes);
  const usage=card();
  for(let i=turns.length-1;i>=0;i--){
    const a=turns[i].answer;
    if(a.usage){
      const m=a.metrics;
      const cacheNote=m?.input>0&&m?.cacheRead>0?' · 缓存命中 '+Math.min(100,Math.round(m.cacheRead*100/m.input))+'%':'';
      usage.append(box('sd-task',box('',el('div','','第 '+(i+1)+' 轮'),small(a.usage+cacheNote))));
    }
  }
  if(usage.childElementCount)list.append(subsection('各轮用量'),usage);
  return list;
}
const panes=[trajectory,changes,files,progress,context];
export function renderDetail(api){
  const {book,job}=api,root=$('detail-body');
  if(!root||!book?.workspace)return;
  clearInterval(tick);
  const chat=book.workspace.chats.find(c=>c.id===book.workspace.activeChat);
  if(!chat)return;
  if(!viewStates.has(chat))viewStates.set(chat,{selected:0,fold:new WeakMap(),offsets:[]});
  const state=viewStates.get(chat);
  const same=root.dataset.chat===chat.id;
  if(same)state.offsets[Number(root.dataset.page)]=root.scrollTop;
  root.dataset.chat=chat.id;
  root.dataset.page=state.selected;
  const turns=[];
  let prior,changed=false,steps=0,finished=0;
  for(const [i,m] of book.messages.entries()){
    if(m.role==='user')prior={prompt:m,index:i};
    if(m.role!=='assistant')continue;
    turns.push({index:i,...prior,answer:m});prior=null;
    steps+=m.metrics?.tools??m.steps?.length??0;
    changed||=!!m.version||m.steps?.some(s=>s.status==='ok'&&/^(write_|edit_|replace_)/.test(s.name));
    if(m.status!=='busy')finished+=m.elapsedMs||0;
  }
  const live=()=>Number.isFinite(job?.startedAt)?Math.max(0,Date.now()-job.startedAt):0;
  const figure=(value,label)=>box('sd-stat',el('strong','',value),small(label));
  const elapsed=figure(clock(finished+live()),'用时');
  const title=turns.length?'共 '+turns.length+' 轮':'还没有对话记录';
  const hero=box('sd-hero',el('div','',title+(job?' · 进行中':'')),
    box('sd-figures',elapsed,figure(steps,'步骤'),figure(changed?1:0,'改动文件')));
  const tabs=box('sd-tabs');tabs.setAttribute('role','tablist');
  labels.forEach((label,i)=>{
    const b=btn(label,()=>{
      if(state.selected===i)return;
      state.selected=i;
      renderDetail(api);
      root.querySelector('[aria-selected=true]')?.focus({preventScroll:true});
    },'sd-tab');
    b.dataset.section=i;
    b.setAttribute('role','tab');b.setAttribute('aria-selected',String(state.selected===i));tabs.append(b);
  });
  const page=state.selected===0?trajectory(api,state,turns,live()):panes[state.selected](api,turns);
  page.setAttribute('role','tabpanel');
  root.replaceChildren(hero,tabs,page);
  root.scrollTop=state.offsets[state.selected]||0;
  if(job?.startedAt)tick=setInterval(()=>{
    if(!root.clientWidth||!hero.isConnected){clearInterval(tick);return}
    elapsed.firstElementChild.textContent=clock(finished+live());
    for(const value of root.querySelectorAll('.sd-running'))value.textContent=clock(live());
  },1000);
}
