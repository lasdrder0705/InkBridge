import {permissions,accessFor,accessChanges} from './development.js';
import {$,el,btn,field,select,input,box,toast,icon} from './ui.js';
import {native} from './bridge.js';
import {estimateTokens,modelFeatures,effortNames,preferenceKey,validPreferences,configured,outputAllowance,outputTarget} from './runtime.js';
import {normalizeGoal,currentChat} from './workspaces.js';
import {estimateChatContextTokens,normalizeChatHistory,DEFAULT_COMPACT_THRESHOLD} from './compact.js';
import {AUTO_COMPACT_PLUGIN_ID,isAutoCompactPluginEnabled,togglePlugin} from './dsh-plugins/index.js';
import {limit} from './edits.js';
import {session} from './session.js';

const amount=n=>n>=1024?(n/1024).toLocaleString('zh-CN',{maximumFractionDigits:1})+'K':String(n);
function textArea(value,count,placeholder,rows=4){
  const t=el('textarea','control multiline');t.value=value;t.maxLength=count;t.placeholder=placeholder;t.rows=rows;return t;
}
const option=(label,fn,name)=>btn(label,fn,'menu-item option-item',name);
export function createOptions(api){
  let prefs=validPreferences({}),lastUsed=0;
  const {modal,close,confirmChoice,focus,notify,saveSoon,noBusy}=api;
  const noFileBusy=()=>{if(api.busy()==='file')noBusy()};
  const runningNotice=()=>['agent','test'].includes(api.busy())
    ? el('p','next-turn-notice','当前任务继续运行，修改将在下一次发送消息时生效')
    : null;
  async function load(){
    try{prefs=validPreferences(JSON.parse(await native('preferences')))}
    catch{toast('偏好设置读取失败，本次使用默认设置。',true)}
  }
  async function persist(changes){
    const value=validPreferences({...prefs,...changes});
    const patch=Object.fromEntries(Object.keys(changes).map(k=>[k,value[k]]));
    const merged=await native('preferences',{value:JSON.stringify(patch)});
    prefs=typeof merged==='string'?validPreferences(JSON.parse(merged)):value;
    notify();
  }
  const config=()=>configured(session.config,prefs);
  const recent=()=>{
    const b=api.book();
    if(!b?.workspace)return [];
    const chat=currentChat(b);
    return normalizeChatHistory(chat?.items||[],{compaction:chat?.compaction||null,turns:prefs.turns}).messages;
  };
  const usage=()=>{
    const b=api.book();
    const chat=b?.workspace?currentChat(b):null;
    return estimateChatContextTokens({
      chat,
      prefs,
      instructions:b?.workspace?.instructions||'',
      goal:b?.workspace?.goal||null,
      draftText:$('prompt').value,
      draftExtraTokens:api.estimate()
    });
  };
  function meter(){
    const selected=config();
    const size=usage(),total=selected?.context||prefs.context||65536;
    const used=api.busy()==='agent'&&lastUsed?lastUsed:size;
    const b=$('context-meter');
    b.textContent=used>5?'约 '+Math.ceil(used*100/total)+'%':amount(total);
    b.parentElement.title='上下文 · 当前对话约 '+amount(used)+' / '+amount(total)+' tokens';
  }
  const access=()=>accessFor(api.book(),prefs);
  function permissionPanel(){
    noFileBusy();
    const current=access(),id=api.book().workspace.activeChat;
    let mode=current.mode;
    const copy={
      read:'分析源代码、排查页面并运行检查。禁止助手改稿和更新目标。',
      workspace:'助手可以编写和测试代码。改动直接保存到工作副本，可撤回。搜索前询问。',
      full:'改动直接保存到工作副本，可撤回。助手会自动执行多尺寸检查，尝试修复问题，并标记通过验证的目标。'
    };
    const list=el('div','command-list');
    const scope=select({chat:'仅此对话',default:'此对话和默认设置',all:'全部对话，重设单独权限'},current.local?'chat':'default');
    scope.id='permission-scope';
    const net=select({on:'允许公开搜索、浏览文档与下载依赖/开源项目（免确认）',off:'默认关闭，需要时点联网'},current.mode==='full'&&!current.online?'off':'on');
    net.id='permission-network';
    const network=field('联网搜索与依赖/开源项目下载',net,'开启后，助手可联网查文档、从受信任 CDN 下载离线依赖包至 vendor/ 或导入公开 GitHub 开源前端项目；所有下载仅走公开 HTTPS，绝不携带 API Key。');
    const webDl=select({on:'允许（工作区模式下免弹窗直接下载公开依赖与开源项目）',off:'每次下载前弹窗确认'},prefs.webDownload?'on':'off');
    webDl.id='permission-download';
    const downloadField=field('依赖与开源项目下载策略',webDl,'控制 install_package 与 download_project 在工作区模式下是否自动放行。');
    function draw(){
      network.hidden=mode!=='full';
      downloadField.hidden=mode==='read';
      for(const b of list.children){
        const selected=b.dataset.access===mode;
        b.setAttribute('aria-pressed',String(selected));
        b.firstElementChild.replaceWith(icon(selected?'tick':'dot'));
      }
    }
    for(const [key,title] of Object.entries(permissions)){
      const button=btn('',()=>{mode=key;draw()},'option-item access-option','dot');
      button.dataset.access=key;
      button.append(box('',el('strong','',title),el('p','subtle',copy[key])));
      list.append(button);
    }
    draw();
    const save=async()=>{
      await persist({...accessChanges(prefs,id,mode,net.value==='on',scope.value),webDownload:webDl.value==='on'});
      if(scope.value==='chat')saveSoon(0);
      api.resetWeb();close();toast('已切换为'+permissions[mode]+'。');
    };
    modal('HTML 开发权限',[
      runningNotice(),
      el('p','subtle','助手只能修改当前工作副本。已绑定 HTML 可自动或一键原位更新原笔记，且每次修改保留 Git 撤回版本。助手不能操作 iPad 或读取密钥。'),
      list,network,downloadField,field('适用范围',scope,'默认设置适用于新对话和未单独指定权限的对话。可随时改回。')
    ].filter(Boolean),[btn('取消',close),btn('保存权限',save,'primary')]);
  }
  function render(){
    const policy=access();
    $('access-name').textContent=permissions[policy.mode];
    $('access').dataset.mode=policy.mode;
    $('access').title='开发权限 · '+permissions[policy.mode]+(policy.local?' · 仅此对话':' · 默认设置');
    $('access').setAttribute('aria-label',$('access').title);

    const option=config(),level=option?.effort||'auto';
    $('thinking-name').textContent=level==='auto'?'自动':effortNames[level];
    meter();
    const goal=api.book()?.workspace?.goal;
    const strip=$('goal-strip');
    strip.hidden=!goal||goal.status==='done';
    strip.replaceChildren();
    if(!strip.hidden) {
      const n=goal.items.filter(s=>s.status!=='todo').length;
      const title=(goal.status==='paused'?'已暂停 · ':'')+goal.title;
      strip.title=title;
      const bar=el('progress');bar.max=goal.items.length;bar.value=n;
      bar.setAttribute('aria-label','已核对的目标');
      strip.append(icon('goal'),el('span','goal-summary truncate',title),bar,el('span','tiny',n+'/'+goal.items.length));
    }
  }
  function thinking(){
    noFileBusy();
    const c=config();
    const showInput=el('input');
    showInput.type='checkbox';
    showInput.id='thinking-show-reasoning';
    showInput.checked=prefs.harness.showReasoning!==false;
    const showRow=el('label','h-check thinking-show-toggle');
    showRow.append(showInput,el('span','','显示思考过程'));
    showInput.onchange=async()=>{
      const showReasoning=!!showInput.checked;
      await persist({harness:{...prefs.harness,showReasoning}});
      toast(showReasoning?'已开启显示思考过程':'已隐藏思考过程，对话中仅看步骤、图片与回复');
    };
    if(!c){
      modal('思考与显示',[
        runningNotice(),
        showRow,
        el('p','subtle','尚未连接编程模型。可先开关是否显示历史与后续思考过程，或前往连接模型以调节思考强度档位。')
      ].filter(Boolean),[btn('关闭',close),btn('连接编程模型',()=>{close();api.openSettings()},'primary','settings')]);
      return;
    }
    const caps=modelFeatures(c);
    const buttons=caps.levels.map(key=>{
      const button=option(effortNames[key],async()=>{
        const name=preferenceKey(c);
        await persist({efforts:[...prefs.efforts.filter(e=>e.key!==name),{key:name,value:key}]});
        close();toast('思考强度已设为'+effortNames[key]);
      },key===c.effort?'tick':'dot');
      button.dataset.effort=key;
      button.setAttribute('aria-pressed',String(key===c.effort));return button;
    });
    modal('思考强度',[
      runningNotice(),
      showRow,
      el('strong','',c.model),
      el('p','subtle',caps.levels.length===1?'此型号没有可确认的思考调节参数，将按服务默认值运行。':
        caps.known?'所选档位会转换为接口支持的思考参数或预算。自动时保留服务默认行为。':'此型号没有公开的完整能力信息。可试用协议通用档位，如服务拒绝该字段，请改回自动。'),
      box('command-list effort-options',...buttons),
      el('p','tiny','为这个协议和模型单独记忆。提高强度可能增加响应时间和用量。关闭「显示思考过程」后立即可见生效。')
    ].filter(Boolean),[btn('关闭',close)]);
  }
  function context(){
    noFileBusy();
    const c=config(),n=usage(),b=api.book(),chat=b?.workspace?currentChat(b):null;
    const all=[0,8192,16384,32768,65536,131072,262144,524288,1048576];
    const available=modelFeatures(c).context;
    const selectContext=select(Object.fromEntries(all.map(v=>[v,v?amount(v):'自动 · '+amount(available||65536)])),String(prefs.context));
    selectContext.id='context-size';
    const turns=select({'-1':'全部历史（推荐 · 缓存友好）',0:'不带入历史',2:'最近 1 轮',4:'最近 2 轮',8:'最近 4 轮',16:'最近 8 轮',32:'最近 16 轮'},String(prefs.turns));
    turns.id='context-turns';
    const vision=select({auto:'自动 · 已知支持时发送',off:'只发标记与文字',on:'发送所选缩略图'},prefs.vision);
    vision.id='send-images';
    const suggest=select({on:'显示下一步建议',off:'关闭建议'},prefs.suggest?'on':'off');
    suggest.id='suggest-mode';
    const autoCompactOn=prefs.autoCompact!==false&&prefs.harness.autoCompact!==false&&isAutoCompactPluginEnabled(prefs.harness.plugins);
    const autoCompactInput=el('input');
    autoCompactInput.type='checkbox';
    autoCompactInput.id='context-auto-compact';
    autoCompactInput.checked=autoCompactOn;
    const autoCompactRow=el('label','h-check thinking-show-toggle');
    autoCompactRow.append(autoCompactInput,el('span','','满窗自动压缩（Auto Compact）'));
    const currentThreshold=String(Number((prefs.compactThreshold??prefs.harness.compactThreshold??DEFAULT_COMPACT_THRESHOLD).toFixed(2)));
    const thresholdOptions={'0.75':'75%（提前压缩）','0.82':'82%（推荐）','0.9':'90%（极限利用）'};
    if(!Object.hasOwn(thresholdOptions,currentThreshold))thresholdOptions[currentThreshold]=Math.round(Number(currentThreshold)*100)+'%';
    const thresholdSelect=select(thresholdOptions,currentThreshold);
    thresholdSelect.id='context-compact-threshold';
    let autoSyncInput=null,autoSyncRow=null;
    if(window.inkNotebook){
      autoSyncInput=el('input');
      autoSyncInput.type='checkbox';
      autoSyncInput.id='context-auto-sync-html';
      autoSyncInput.checked=prefs.autoSyncBoundHTML!==false;
      autoSyncRow=el('label','h-check thinking-show-toggle');
      autoSyncRow.append(autoSyncInput,el('span','','修改已绑定 HTML 后自动原位同步到原笔记'));
    }
    const hint=el('p','tiny');
    function updateLimit(){
      const value=Number(selectContext.value),cap=Math.min(value||available||65536,available||1048576);
      const output=outputAllowance(outputTarget(session.config),cap);
      hint.textContent='实际窗口 '+amount(cap)+'，为输入、工具与历史留出空间，单轮输出上限 '+amount(output)+' tokens。'+
        (cap<=4096?'此窗口可能容不下完整的工具说明，请选择大窗口模型。':'');
    }
    selectContext.onchange=updateLimit;updateLimit();
    const save=async()=>{
      const value=Number(selectContext.value);
      const enableCompact=!!autoCompactInput.checked;
      const thr=Number(thresholdSelect.value)||DEFAULT_COMPACT_THRESHOLD;
      const nextPlugins=togglePlugin(prefs.harness.plugins,AUTO_COMPACT_PLUGIN_ID,enableCompact);
      await persist({
        context:value,
        turns:Number(turns.value),
        vision:vision.value,
        suggest:suggest.value==='on',
        autoCompact:enableCompact,
        compactThreshold:thr,
        ...(autoSyncInput?{autoSyncBoundHTML:!!autoSyncInput.checked}:{}),
        harness:{...prefs.harness,autoCompact:enableCompact,compactThreshold:thr,plugins:nextPlugins}
      });
      close();toast('已保存上下文与压缩设置。');
    };
    const compactBtn=btn('立即压缩上下文 (/compact)',async()=>{
      close();
      await api.compactChat?.('');
    },'secondary mini','broom');
    compactBtn.id='context-compact-now';
    const resetAnchorBtn=chat?.compaction?btn('重置压缩锚点',()=>confirmChoice(
      '重置本对话的压缩锚点？',
      '将移除压缩摘要并重新带入本对话完整历史，本机聊天记录不受影响。',
      '重置锚点',
      ()=>{
        delete chat.compaction;
        delete chat.sessionState;
        delete chat.contextTokens;
        lastUsed=0;
        saveSoon(0);
        notify();
        toast('已重置压缩锚点，下一次发送将携带完整对话历史。');
      }
    ),'secondary mini','undo'):null;
    const compInfo=chat?.compaction?.summary
      ? `（已压缩 ${chat.compaction.count} 次 · 最近 ${amount(chat.compaction.beforeTokens)} → ${amount(chat.compaction.afterTokens)} tokens）`
      : '';
    const state=el('p','subtle','当前对话上下文约 '+amount(n)+' tokens。'+(api.busy()==='agent'&&lastUsed&&lastUsed!==n?'当前请求约 '+amount(lastUsed)+' tokens。':'')+
      (c?.info?.context?'服务声明上限 '+amount(c.info.context)+'。':'')+compInfo+' 保持全量追加历史可最大化命中服务端 Prompt Cache。');
    const row=(...fields)=>box('service-columns',...fields);
    modal('上下文与用量',[
      runningNotice(),
      state,row(field('上下文窗口',selectContext),field('携带对话历史',turns)),hint,
      autoCompactRow,
      row(field('自动压缩触发阈值',thresholdSelect),field('所选图片与局部截图',vision)),
      field('输入预测',suggest),
      autoSyncRow,
      el('p','tiny','默认保留完整对话历史并仅在满窗时执行一次结构化压缩，最大化服务端 Prompt 缓存命中率；也可在输入框发送 /compact 手动压缩。'),
      box('option-actions',compactBtn,resetAnchorBtn)
    ].filter(Boolean),[btn('取消',close),btn('保存设置',save,'primary')],true);
  }
  function presets(){
    noFileBusy();
    const builtins=[
      ['校对课件','检查所有文字、数学符号和推导步骤，先列出可能有误的原文和建议，再等我决定是否修改。'],
      ['平板适配','把课件适配 iPad 横竖屏，不改变教学内容，修复换行、遮挡和超出视口的内容，最后验证两个尺寸。'],
      ['分步揭示','把选中的解题过程改为逐步揭示，增加上一步、下一步和重置按钮，再实际操作验证。'],
      ['生成练习','按当前知识点增加一道同类练习，附提示、答案和易错点，保持版式一致。']
    ].map(([title,text])=>({title,text}));
    const edit=(r,i=-1)=>{
      const title=input(r?.title||'','名称，例如 几何证明');title.maxLength=42;
      const value=textArea(r?.text||$('prompt').value,3500,'常用的任务要求…',6);
      const save=async()=>{
        if(!title.value.trim()||!value.value.trim()||value.value.length>3500)throw new Error('请填写名称及不超过 3,500 字的内容。');
        const all=prefs.presets.slice(),entry={title:title.value.trim(),text:value.value.trim()};
        if(i<0){if(all.length>=24)throw new Error('最多添加 24 条预设。');all.unshift(entry)}
        else all[i]=entry;
        await persist({presets:all});presets();
      };
      const actions=[btn('返回',presets),btn('保存预设',save,'primary')];
      if(i>=0)actions.unshift(btn('删除',()=>confirmChoice('删除这个预设？',r.title,'删除',async()=>{
        await persist({presets:prefs.presets.filter((_,k)=>k!==i)});presets();
      },true),'danger-link'));
      modal('常用提示词',[field('预设名称',title),field('内容',value,'只保存在本机，请勿填写密钥。')],actions,true);
    };
    const rows=[...prefs.presets,...builtins].map((r,i)=>{
      const choose=btn(r.title,()=>{close();api.insert(r.text)},'name-link','document');
      return box('record',box('two-lines',choose,el('span','tiny',limit(r.text,80))),
        i<prefs.presets.length?btn('编辑',()=>edit(r,i),'secondary mini'):null);
    });
    modal('提示词预设',[runningNotice(),el('p','subtle','点名称即可插入输入框，修改后再发送。'),...rows].filter(Boolean),
      [btn('关闭',close),btn('新建预设',()=>edit(null),'primary','plus')],true);
  }
  function goal(initial=''){
    noFileBusy();
    const ws=api.book().workspace,old=ws.goal;
    const title=textArea(initial||old?.title||'',600,'例如 让这份几何课件能在平板上逐步互动演示',3);
    title.id='goal-title';
    const lines=textArea(old?.items?.map(t=>t.label).join('\n')||'',2500,'每行一项，可留空。',4);
    lines.id='goal-items';
    const progress=el('div','command-list');
    const draft=old?.items?.map(t=>({...t}))||[];
    for(const item of draft){
      const b=btn('',()=>{
        item.status=item.status==='done'?'todo':'done';item.note='';
        mark();
      },'quiet goal-step');
      const mark=()=>{b.replaceChildren(icon(item.status==='done'?'tick':item.status==='checked'?'check':'dot'),
        el('span','',item.label),el('span','tiny',item.status==='done'?'已确认':item.status==='checked'?'待确认':'待办'));
        b.setAttribute('aria-pressed',String(item.status==='done'))};
      mark();progress.append(b);if(item.note)progress.append(el('p','tiny',item.note));
    }
    const persistGoal=status=>{
      const labels=lines.value.split(/\n/).map(v=>v.trim()).filter(Boolean);
      if(labels.some(v=>v.length>200))throw new Error('清单每项最多 200 字。');
      if(new Set(labels).size!==labels.length)throw new Error('清单里有相同的任务，请区分每一步。');
      const changed=title.value.trim()!==old?.title;
      const items=labels.map(label=>!changed&&draft.find(t=>t.label===label)||{label});
      const next=normalizeGoal({title:title.value,status,items});
      if(status==='done'&&next.items.some(i=>i.status!=='done'))throw new Error('请逐项核对并勾选确认。');
      ws.goal=next;saveSoon(0);notify();close();
      return next;
    };
    const actions=[btn('保存目标',()=>persistGoal('active')),btn('按目标执行',()=>{
      if(api.busy())throw new Error('当前任务正在运行，请先点「保存目标」，待本轮结束后再执行。');
      if(access().readOnly)throw new Error('仅可查看课件，请先切换开发权限。');
      const next=persistGoal('active');
      api.start(next);
    },'primary','play')];
    const nodes=[runningNotice(),field('当前分支的目标',title),field('验收清单',lines,'未填清单时，以目标本身作为验收项。')].filter(Boolean);
    if(old){
      nodes.push(el('strong','','点击每项确认完成，保存后生效'),progress);
      nodes.push(box('option-actions',btn(old.status==='paused'?'恢复目标':'暂停目标',()=>persistGoal(old.status==='paused'?'active':'paused'),'secondary mini'),
        btn('完成目标',()=>persistGoal('done'),'secondary mini','tick'),
        btn('移除',()=>confirmChoice('移除这个目标？','只删除目标和清单，保留对话及所有提交。','移除',()=>{ws.goal=null;notify();saveSoon(0)},true),'danger-link mini')));
    }
    nodes.push(el('p','tiny','保存后，本分支的任务会带入该目标。点「按目标执行」后，助手会根据进度继续下一项。运行期间会产生模型用量，可随时停止。'));
    modal('目标与进度',nodes,actions,true);
    if(!old)title.focus();
  }
  return {load,persist,usage,config,access,permissionPanel,get prefs(){return prefs},recent,render,meter,thinking,context,presets,goal,
    count(n){lastUsed=n;if(api.book())meter()}};
}
