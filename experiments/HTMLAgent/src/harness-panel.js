/*!
 * Adapted for InkBridge from DSH Go's SettingsScreen, SettingsTile, SettingsSection,
 * OverviewCard and AppPage (AGPL-3.0, see dsh-go/LICENSE), 2026-12-26.
 * SettingsTile and SettingsSection © 2026 CikeSeven (MIT, see dsh-go/COMPOSER_LICENSE).
 * https://github.com/ccch1mneyyy/dsh-Go/tree/9a2c6fe1f1323c2e1cf013cd44e453a0ef8190f2/app/lib/ui
 * Keep imported names, prompts and manifest fields as text, never markup.
 */
import {$,el,box,btn,field,input,select,icon} from './ui.js';
import {newID} from './revisions.js';
import {allAgents,allSkills,enabledSkills,activeAgent,parseSkill,validateSkill,upsertLearnedRule,removeLearnedRule} from './harness.js';
import {
  pluginCatalog,installPlugin,removePlugin,togglePlugin,pluginActions,invokePlugin,
  AUTO_COMPACT_PLUGIN_ID,BROWSER_USE_PLUGIN_ID,
  communityPluginCatalog,searchPluginCommunity,createCustomPlugin,installPluginFromManifest
} from './dsh-plugins/index.js';
import {publicLink} from './sources.js';

import {accents,themes,textSize,usageStats} from './dsh-go/preferences.js';
import {permissions} from './development.js';
import {effortNames} from './runtime.js';
import {protocols} from './services.js';

const sections={general:'设置',personal:'个性化',agent:'Agent',skills:'技能',plugins:'插件',
  appearance:'主题',font:'对话字号',layout:'界面',privacy:'隐私与分享',usage:'使用统计'};
// AppPage._headerOpacity / _barTitle in shell/page_frame.dart. This is the same
// shared keyboard-aware scroller that holds the model and permission forms.
function trackTitle({target}){
  const header=target.querySelector('.h-page-title');
  if(!header)return;
  const height=header.offsetHeight||56,offset=target.scrollTop;
  const bar=Math.max(0,Math.min(1,(offset-height*0.4)/20));
  header.style.opacity=Math.max(0,1-offset/(height*0.6));
  const title=target.querySelector('.h-bar-title');
  title.style.opacity=bar;
  title.style.transform='translateY('+(6*(1-bar))+'px)';
}
const tagged=(node,id)=>{node.id=id;return node};
const button=(id,label,action,cls='secondary',glyph)=>tagged(btn(label,action,cls,glyph),id);
const caption=text=>el('p','subtle',text);
const tools=(...nodes)=>box('h-tools',...nodes);
const nameField=(id,text,placeholder,max)=>Object.assign(input(text,placeholder),{id,maxLength:max});
const area=(id,value,maxLength,rows,placeholder='')=>Object.assign(el('textarea','control multiline'),{
  id,value,maxLength,rows,placeholder,spellcheck:false,autocapitalize:'off',autocomplete:'off'
});
const checkBox=(id,label,checked)=>{
  const control=Object.assign(el('input'),{type:'checkbox',checked,id});
  const wrapper=el('label','h-check');wrapper.append(control,el('span','',label));return wrapper;
};
const title=(label,...actions)=>box('h-title',el('h3','',label),actions.length?tools(...actions):null);
const excerpt=s=>s.trim().replace(/\s+/g,' ').slice(0,130);
const tags=(label,tag)=>box('h-tags',el('strong','',label),tag?el('span','h-badge',tag):null);
const row=(label,badge,text,...actions)=>box('h-item',box('two-lines',tags(label,badge),caption(text)),tools(...actions));

export function harnessPanel(api,section='general'){
  const {options,close,modal}=api;
  const book=typeof api.book==='function'?api.book():api.book;
  const workspace=book.workspace;
  const prefs=()=>options.prefs.harness;
  let busy=false,editing=false,query='',pluginTab='installed',pluginQuery='',pluginCategory='全部';
  const persist=async(changes,extra={})=>{
    if(busy)throw new Error('正在保存设置。');
    busy=true;
    try{await options.persist({...extra,harness:{...prefs(),...changes}})}
    finally{busy=false}
  };
  const scroll=$('modal-body'), offsets=new Map();
  scroll.addEventListener('scroll',trackTitle,{passive:true});
  const pages={general,personal,agent,skills,plugins,appearance,font,layout,privacy,usage};
  // All destinations replace the contents of this single page. The back key
  // returns to the same search and scroll position, including after an edit.
  const address=()=>section+(editing?'-edit':'');
  const savePosition=()=>{if($('harness-panel'))offsets.set(address(),scroll.scrollTop)};
  const restorePosition=()=>{
    scroll.scrollTop=offsets.get(address())||0;
    trackTitle({target:scroll});
  };
  function frame(name,items,goBack,extra=''){
    const arrow=button('harness-back','',goBack,'h-glass','back');
    arrow.setAttribute('aria-label','返回');arrow.title='返回';
    const barTitle=el('span','h-bar-title',name);
    barTitle.setAttribute('aria-hidden','true');
    const bar=box('h-bar',arrow,barTitle);
    const headline=el('h2','h-page-title',name);
    const notice=['agent','test'].includes(api.busy?.())
      ? el('p','next-turn-notice','当前任务继续运行，修改将在下一次发送消息时生效')
      : null;
    const body=box('h-content '+extra,headline,notice,...items.filter(Boolean));
    return tagged(box('harness-panel',bar,body),'harness-panel');
  }
  function page(items,actions=[],name=sections[section]){
    const previous=editing?back:section==='general'?close:()=>show('general');
    modal(name,[frame(name,items,previous,editing?'h-edit':'h-'+section)],actions,true);
    restorePosition();
  }
  function show(key){
    if(busy)return;
    savePosition();section=key;editing=false;
    pages[key]();
  }
  function edit([title,...items],actions){
    savePosition();editing=true;offsets.delete(address());
    page([title.querySelector('.h-tools'),...items],actions,title.querySelector('h3').textContent);
  }
  function back(){if(!busy)show(section)}
  // Existing API, permission and Git controls share the same page frame when
  // reached from settings. Preserve their original validation and save handlers.
  async function openForm(open){
    savePosition();
    const hub=$('harness-panel');
    await open();
    if(hub.isConnected||!$('modal').open)return;
    const name=$('modal-title').textContent;
    const body=box('h-form',...scroll.childNodes);
    scroll.replaceChildren(frame(name,[body],()=>{if(!busy)general()},'h-external'));
    scroll.scrollTop=0;
    trackTitle({target:scroll});
  }
  const cancel=()=>btn('取消',back,'secondary');
  const remove=(label,handler)=>{
    // Confirm destructive actions in place so a second dialog never replaces the form.
    const b=btn(label,async()=>{
      if(b.dataset.armed==='yes'){await handler();return}
      b.dataset.armed='yes';b.textContent='确认'+label;
      setTimeout(()=>{b.dataset.armed='';b.textContent=label},4500);
    },'danger-link mini');
    return b;
  };
  const readFile=async max=>{
    const page=$('harness-panel');
    const [file]=await api.pickFiles('extension');
    if(!file||!page?.isConnected)return null;
    if(file.bytes.byteLength>max)throw new Error('文件过大，最多可导入 '+max/1024+' KB。');
    try{return new TextDecoder('utf-8',{fatal:true}).decode(file.bytes)}
    catch{throw new Error('请使用 UTF-8 编码的文本文件。')}
  };
  const insert=text=>{
    const prompt=$('prompt');
    if(prompt.value.trimEnd().length+text.length+(prompt.value.trimEnd()?1:0)>prompt.maxLength)
      throw new Error('输入内容过长，请先精简。');
    close();api.insert(text);
  };
  const saveControls=(changes,id='harness-save')=>[
    btn('取消',()=>show('general')),
    button(id,'保存设置',async()=>{
      if(busy)return;
      const {harness,...extra}=changes();
      await persist(harness,extra);
      show('general');
    },'primary')
  ];
  function general(){
    const h=prefs(),conf=options.config(),policy=options.access();
    const search=tagged(input(query,'搜索设置','search'),'harness-search');
    search.setAttribute('aria-label','搜索设置');
    const searchBox=box('h-search',icon('search'),search);
    const groups=[];
    function tile(id,name,glyph,open,value='',keys=''){
      const row=button('harness-tab-'+id,'',open,'h-tile');
      row.append(box('h-disc',icon(glyph)),el('span','h-label',name));
      if(value)row.append(el('span','h-value',value));
      row.append(icon('down'));
      row.dataset.keys=keys;
      return row;
    }
    function group(hue,name,...rows){
      const node=box('h-section h-hue-'+hue,name?el('h3','',name):null,box('h-group',...rows));
      groups.push({node,rows,name});
      return node;
    }
    const connection=tile('connection','API 与模型','lock',()=>openForm(api.openSettings),'','服务 地址 API Key 密钥');
    connection.classList.add('h-overview');
    const summary=connection.querySelector('.h-label');
    summary.textContent=conf?(protocols[conf.provider]||'自定义接口'):'API 与模型';
    summary.append(el('span','h-overview-sub',conf?.model||'配置服务地址和 API Key'));
    const engine=tile('engine','本机引擎 · 上下文与用量','dot',()=>openForm(options.context),'','引擎 上下文');
    engine.classList.add('h-engine');
    const profile=group(0,'',connection,engine);
    const ai=group(0,'AI',
      tile('model','模型','stars',()=>openForm(api.openSettings),conf?.model,'服务 API 模型列表'),
      tile('agent','Agent 与子代理','code',()=>show('agent'),activeAgent(h).name+(h.team?(h.strictReview?' · 自动验收':' · 子代理开'):' · 单代理'),'角色 代理 智能体 子代理 严格审查 视觉验收'),
      tile('permissions','权限','lock',()=>openForm(options.permissionPanel),permissions[policy.mode],'开发权限 自动授权 联网'),
      tile('general','个性化','compose',()=>show('personal'),(h.learnedRules?.length?h.learnedRules.length+' 条已学经验':'提示词与协作'),'回复偏好 全局提示词 当前课件提示词 项目 思考内容 子代理 严格视觉审查 验收 已学经验 learn-me 记忆'));
    const abilities=group(4,'能力',
      tile('skills','技能','presets',()=>show('skills'),enabledSkills(h).length+' 个已启用','Skills SKILL.md 导入 新建 make-skill'),
      tile('plugins','插件社区','plug',()=>show('plugins'),h.plugins.filter(p=>p.enabled).length+' 个已启用','插件目录 插件社区 browser-use 浏览器操控 清单 安装 导入 制作 plugins'),
      tile('thinking','思考强度','thinking',()=>openForm(options.thinking),effortNames[conf?.effort||'auto'],'推理 模型'),
      tile('context','上下文与用量','chat',()=>openForm(options.context),'','历史 预算 轮数 tokens 图片 视觉输入'));
    const palette=tile('theme','主题','circle',()=>show('appearance'),accents[h.accent].name+' · '+themes[h.theme],'外观 配色 浅色 深色 跟随系统');
    palette.querySelector('.h-value').classList.add('h-tint');
    const look=group(1,'外观',palette,
      tile('font','对话字号','quote',()=>show('font'),String(h.textSize),'字体 大小 文本'),
      tile('reasoning','思考内容','thinking',()=>show('personal'),h.showReasoning?(h.expandReasoning?'默认展开':'默认折叠'):'不显示','推理 展开 收起'));
    const others=group(5,'通用',
      tile('interface','界面','settings',()=>show('layout'),h.busySendMode==='queue'?'排队发送':'立即插入纠偏','对话建议 启动页 发送 键盘 回车 左侧 右侧 对话栏 停靠 运行中 纠偏 排队'),
      tile('privacy','隐私与分享','lock',()=>show('privacy'),'','对话历史 图片 视觉 权限'),
      tile('usage','使用统计','history',()=>show('usage'),'','用量 tokens 轮数'),
      tile('presets','常用提示词','presets',()=>openForm(options.presets),'','预设'),
      tile('goal','目标与进度','goal',()=>openForm(options.goal),workspace.goal?.title,'验收清单'),
      tile('git','Git 分支','branch',()=>openForm(api.branches),book.git.current,'版本记录 比较 合并'));
    const none=caption('没有匹配的设置。');
    none.setAttribute('role','status');
    function filter(){
      query=search.value;
      const q=query.trim().toLowerCase();
      for(const {node,rows,name} of groups){
        for(const row of rows)row.hidden=!(name+' '+row.textContent+' '+row.dataset.keys).toLowerCase().includes(q);
        node.hidden=rows.every(row=>row.hidden);
      }
      none.hidden=groups.some(g=>!g.node.hidden);
    }
    filter();search.oninput=filter;
    search.onkeydown=e=>{
      if(e.key==='Enter'&&!e.isComposing){
        const results=groups.flatMap(g=>g.rows).filter(row=>!row.hidden);
        if(results.length===1)results[0].click();
      }
    };
    page([searchBox,profile,ai,abilities,look,others,none]);
  }
  function appearance(){
    const h=prefs();
    const mode=box('h-themes'),palette=box('h-palette');
    function choose(grid,key,label,name,value,selected){
      const b=button('harness-'+key+'-'+value,label,async()=>{
        if(busy||b.getAttribute('aria-pressed')==='true')return;
        await persist({[key]:value});
        for(const other of grid.children)other.setAttribute('aria-pressed',String(b===other));
      },'h-choice');
      b.setAttribute('aria-pressed',String(selected));
      const sample=el('span',name);
      b.prepend(sample);
      grid.append(b);
      return sample;
    }
    for(const [value,label] of Object.entries(themes)){
      const preview=choose(mode,'theme',label,'h-mode-sample',value,h.theme===value);
      preview.dataset.mode=value;
    }
    for(const [value,pair] of Object.entries(accents)){
      const sample=choose(palette,'accent',pair.name,'h-color-sample',value,h.accent===value);
      sample.style.backgroundColor=pair.light.accent;
    }
    page([title('浅色与深色'),box('h-form',mode),title('配色'),box('h-form',palette)]);
  }
  function font(){
    const size=tagged(input(String(prefs().textSize),'16','number'),'harness-text-size');
    Object.assign(size,{min:textSize.min,max:textSize.max,step:'any',inputMode:'decimal'});
    const sample=el('p','h-sample','你好，有什么可以帮你？');
    const update=()=>{if(size.value&&size.validity.valid)sample.style.fontSize=size.value+'px'};
    size.oninput=update;update();
    page([box('h-form',field('对话字号',size,'支持 8 到 32，默认 16。'),sample)],saveControls(()=>{
      if(!size.value||!size.validity.valid)throw new Error('请输入 8 到 32 之间的字号。');
      return {harness:{textSize:Number(size.value)}};
    }));
  }
  function layout(){
    const h=prefs();
    const busySendMode=tagged(select({
      steer:'立即发送（插入当前循环纠偏）',
      queue:'排队发送（结束后自动依次发送）'
    },h.busySendMode==='queue'?'queue':'steer'),'harness-busy-send-mode');
    const density=tagged(select({normal:'标准',compact:'紧凑'},h.density),'harness-density');
    const dock=tagged(select({right:'右侧',left:'左侧'},options.prefs.dockSide),'harness-dock');
    const starters=checkBox('harness-starters','新对话建议',h.starters);
    const suggest=checkBox('harness-suggest','下一步建议',options.prefs.suggest);
    const enter=checkBox('harness-enter','回车发送',h.enterSends);
    const autoSyncHtml=checkBox('harness-auto-sync-html','已绑定 HTML 自动原位同步到原笔记',options.prefs.autoSyncBoundHTML!==false);
    page([title('运行中发送'),box('h-form',field('AI 运行期间发送消息',busySendMode,'立即发送会在下一步直接插入用户纠偏，保留已写代码；排队发送会等本轮结束后自动依次续发。')),
      title('HTML 项目同步'),box('h-form',autoSyncHtml,caption('开启后，修改已绑定书架 HTML 完成或撤回版本时会自动原位更新原 HTML，并保留笔迹与 Git 备份；关闭时需手动点顶栏「更新原 HTML」。')),
      title('起始页'),box('h-form',starters),
      title('对话'),box('h-form',field('消息间距',density),field('笔记里的对话栏位置',dock),suggest,enter),
      caption('关闭回车发送时，用 ⌘ + 回车或 Ctrl + 回车发送。Shift + 回车始终换行。')],
      saveControls(()=>({dockSide:dock.value,suggest:suggest.querySelector('input').checked,
        autoSyncBoundHTML:autoSyncHtml.querySelector('input').checked,
        harness:{busySendMode:busySendMode.value,starters:starters.querySelector('input').checked,enterSends:enter.querySelector('input').checked,density:density.value}})));
  }
  function privacy(){
    const count=tagged(select({'-1':'全部历史（推荐 · 缓存友好）',0:'不带入历史',2:'最近 1 轮',4:'最近 2 轮',8:'最近 4 轮',16:'最近 8 轮',32:'最近 16 轮'},
      String(options.prefs.turns)),'harness-turns');
    const vision=tagged(select({off:'关闭',auto:'自动识别模型能力',on:'开启'},options.prefs.vision),'harness-vision');
    const conf=options.config();
    page([
      title('与模型分享'),box('h-form',field('对话历史',count,'默认全量追加以最大化服务端 Prompt 缓存命中率，仅在满窗时自动压缩。本机记录始终保留。'),
        field('图片输入',vision,'关闭后不向模型提供视觉输入，仍可使用文字和源码。')),
      title('服务连接'),box('h-form',caption(conf?'当前编程模型为 '+conf.model+'。连接'+(conf.remember?'已在本机保存。':'仅供本次使用。'):'未配置编程模型。'),
        caption('已保存的课件、对话与修改记录保留在本机。导出的 HTML 不包含聊天记录。'))],
      saveControls(()=>({turns:Number(count.value),vision:vision.value})));
  }
  function usage(){
    const stats=usageStats(workspace.chats);
    const pair=(name,value)=>box('h-stat',el('span','',name),el('span','',typeof value==='number'?value.toLocaleString('zh-CN'):String(value)));
    const showUsage=checkBox('harness-usage-visible','显示输入框下的实时用量和回复统计',prefs().showUsage);
    page([title('当前分支'),box('h-form',pair('对话',workspace.chats.length),pair('任务',stats.turns),
      pair('模型请求',stats.steps),pair('工具调用',stats.tools)),
      title('模型报告的用量'),box('h-form',pair('输入 tokens',stats.reported?stats.input:'—'),
        pair('输出 tokens',stats.reported?stats.output:'—'),
        pair('缓存命中 tokens',stats.cacheRead>0?stats.cacheRead:'—'),
        pair('平均缓存命中率',stats.cacheHitRate!=null?stats.cacheHitRate+'%':'—'),
        showUsage),
      caption('仅统计当前分支保留的任务记录，含复制的消息。'+stats.reported+' 条记录有完整用量，实际计费以服务商账单为准。')],
      saveControls(()=>({harness:{showUsage:showUsage.querySelector('input').checked}})));
  }
  function personal(){
    const h=prefs();
    const reply=area('harness-reply-prefs',h.replyPrefs,4000,3,'例如，使用中文，先说明结果，再给出验证步骤。');
    const global=area('harness-global',h.globalPrompt,8000,4,'例如，使用简体中文，优先制作可离线运行的单文件 HTML。');
    const project=area('harness-project',workspace.instructions||'',8000,4,'例如，这份课件按 16∶9 设计，保留原题编号和分步动画。');
    const reasoning=tagged(select({expand:'默认展开',collapse:'默认折叠',hide:'不显示'},
      h.showReasoning?(h.expandReasoning?'expand':'collapse'):'hide'),'harness-reasoning');
    const team=checkBox('harness-team','允许使用子代理',h.team);
    const enabled=team.querySelector('input');
    const strictReview=checkBox('harness-strict-review','完成后自动多角色严格视觉审查',h.strictReview!==false);
    const strictInput=strictReview.querySelector('input');
    const syncStrict=()=>{strictInput.disabled=!enabled.checked};
    enabled.onchange=syncStrict;
    syncStrict();
    const save=async()=>{
      const updates={replyPrefs:reply.value.trim(),globalPrompt:global.value.trim(),showReasoning:reasoning.value!=='hide',
        expandReasoning:reasoning.value==='expand',team:enabled.checked,strictReview:strictInput.checked};
      if(Object.entries(updates).some(([key,value])=>h[key]!==value))await persist(updates);
      if((workspace.instructions||'')!==project.value.trim()){
        workspace.instructions=project.value.trim();api.saveSoon(0);
      }
      show('general');
    };
    const learnedList=box('h-list');
    const learned=Array.isArray(h.learnedRules)?h.learnedRules:[];
    if(learned.length){
      for(const item of learned){
        const r=row(item.title,item.category||'通用',excerpt(item.rule),
          btn('编辑',()=>editLearnedRule(item),'quiet mini'),
          remove('删除',async()=>{
            await persist({learnedRules:removeLearnedRule(prefs().learnedRules,item.id)});
            personal();
          }));
        r.dataset.learnedRule=item.id;
        learnedList.append(r);
      }
    }else{
      learnedList.append(el('p','h-memory-empty','还没有已学经验。在对话框输入 /learn-me 可让助手从对话自动总结并记住你的长期偏好，也可点右上角手动添加。'));
    }
    page([
      title('关于你'),box('h-form',field('回复偏好',reply,'写下希望助理采用的表达方式或格式。')),
      title('已学经验（Learn Me · '+learned.length+'）',
        button('learned-ai','/learn-me 自动学习',()=>insert('/learn-me 请总结本轮偏好并记住：'),'quiet mini','brain'),
        button('learned-new','新增经验',()=>editLearnedRule(),'secondary mini','plus')),
      learnedList,
      title('提示词'),
      box('h-form',field('全局提示词',global,'所有课件共用'),field('当前课件提示词',project,'仅当前课件的这个分支')),
      caption('这些内容会随下一次任务发送给模型，请勿填写密钥或隐私信息。'),
      title('思考与协作'),
      box('h-form',field('思考内容',reasoning,'仅显示服务返回的思考内容或摘要。'),team,strictReview),
      caption('默认开启子代理协作与完成后自动多角色视觉/交互验收；可随时在此或 Agent 面板中开关，修改将在下一次发送消息时生效。')
    ],[btn('取消',()=>show('general')),button('harness-save','保存设置',save,'primary')]);
  }
  function editLearnedRule(item=null){
    const titleInput=nameField('learned-title',item?.title||'','例如：几何图统一使用纸墨风格',80);
    const catInput=nameField('learned-category',item?.category||'通用','例如：排版、教学、交互',24);
    const ruleInput=area('learned-rule',item?.rule||'',1200,6,'写下希望助手在后续任务中持续遵循的具体规则。');
    const save=async()=>{
      const {rules:nextRules}=upsertLearnedRule(prefs().learnedRules,{
        id:item?.id,
        title:titleInput.value.trim(),
        category:catInput.value.trim()||'通用',
        rule:ruleInput.value.trim()
      });
      await persist({learnedRules:nextRules});
      back();
    };
    const footer=[cancel(),button('learned-save','保存经验',save,'primary')];
    if(item)footer.unshift(remove('删除',async()=>{
      await persist({learnedRules:removeLearnedRule(prefs().learnedRules,item.id)});
      back();
    }));
    edit([title(item?'编辑已学经验':'新增已学经验'),
      field('经验标题',titleInput),
      field('分类',catInput),
      field('规则内容',ruleInput,'保存后将自动注入后续对话规则中（上限 48 条）。')
    ],footer);
  }
  function agent(){
    const h=prefs(),all=allAgents(h);
    const teamToggle=checkBox('agent-team-toggle','启用多角色子代理协作',h.team!==false);
    const teamInput=teamToggle.querySelector('input');
    const strictToggle=checkBox('agent-strict-review-toggle','完成后自动多角色严格视觉审查',h.strictReview!==false);
    const strictInput=strictToggle.querySelector('input');
    strictInput.disabled=!teamInput.checked;
    teamInput.onchange=async()=>{
      await persist({team:!!teamInput.checked});
      agent();
    };
    strictInput.onchange=async()=>{
      await persist({strictReview:!!strictInput.checked});
      agent();
    };
    const activeRoles=all.filter(a=>a.id!==h.agent);
    const enabledSummary=h.team===false
      ? '当前已关闭子代理（仅使用默认主角色）'
      : '当前已启用 '+all.length+' 个角色（'+all.map(a=>a.name).join(' / ')+'）'+(h.strictReview!==false?' · 完成后自动视觉与交互验收':' · 仅按需委派');
    const list=box('h-list');
    for(const item of all){
      const selected=h.agent===item.id;
      const isCriticRole=item.id==='visual-critic'||item.id==='qa-verifier';
      const roleTag=selected
        ? '默认主角色'
        : h.team===false
          ? (item.readOnly?'只读 · 未启用':'未启用')
          : isCriticRole&&h.strictReview!==false
            ? '自动验收参与'
            : item.readOnly?'可委派 · 只读':'可委派';
      const choose=btn(selected?'默认':'设为默认',async()=>{
        await persist({agent:item.id});agent();
      },'secondary mini',selected?'tick':'');
      choose.setAttribute('aria-pressed',String(selected));choose.disabled=selected;
      const record=row(item.name,roleTag,excerpt(item.prompt),
        choose,btn(item.builtin?'查看':'编辑',()=>editAgent(item),'quiet mini'));
      record.dataset.agent=item.id;
      list.append(record);
    }
    page([
      title('子代理与自动验收'),
      box('h-form',teamToggle,strictToggle,caption(enabledSummary)),
      title('角色列表（'+activeRoles.length+' 个子代理）',button('agent-new','新建 Agent',()=>editAgent(),'secondary mini','plus')),
      caption('选择下一次发送消息时使用的默认主角色；子代理的完整委派指令、工具步骤、截图与答复全文均可在主对话与「对话详情」中逐个展开查看。'),
      list
    ]);
  }
  function editAgent(item,template=item){
    const builtin=!!item?.builtin;
    const name=nameField('agent-name',template?.name||'','例如，交互课件开发',42);
    const prompt=area('agent-prompt',template?.prompt||'',8000,10,'描述这个 Agent 负责的任务、工作方式与验收要求。');
    const lock=checkBox('agent-readonly','只读，禁止修改课件',!!template?.readOnly);
    const readonly=lock.querySelector('input');
    if(builtin){name.readOnly=true;prompt.readOnly=true;readonly.disabled=true}
    const save=async()=>{
      if(!name.value.trim()||!prompt.value.trim())throw new Error('请填写名称和角色提示词。');
      const h=prefs(),id=item?.id||newID();
      if(!item&&h.agents.length>=24)throw new Error('最多新建 24 个 Agent。');
      if(allAgents(h).some(a=>a.id!==id&&a.name===name.value.trim()))throw new Error('已有同名 Agent，请换一个名称。');
      const entry={id,name:name.value.trim(),prompt:prompt.value.trim(),readOnly:readonly.checked};
      const agents=item?h.agents.map(a=>a.id===id?entry:a):[entry,...h.agents];
      await persist({agents,...(!item?{agent:id}:{})});
      back();
    };
    const footer=[cancel(),builtin?btn('复制为自定义',()=>editAgent(null,{...item,name:item.name.slice(0,38)+' 副本'}),'primary'):
      button('agent-save',item?'保存 Agent':'保存并设为默认',save,'primary')];
    if(item&&!builtin)footer.unshift(remove('删除',async()=>{
      const h=prefs();
      await persist({agents:h.agents.filter(a=>a.id!==item.id),
        ...(h.agent===item.id?{agent:allAgents(h).find(a=>a.builtin).id}:{})});
      back();
    }));
    edit([title(builtin?'内置 Agent':item?'编辑 Agent':'新建 Agent'),field('名称',name),
      field('角色提示词',prompt),lock],footer);
  }
  function skills(){
    const h=prefs(),list=box('h-list');
    const load=async()=>{
      const text=await readFile(128*1024);
      if(text!=null)editSkill(null,parseSkill(text));
    };
    for(const skill of allSkills(h)){
      const enabled=!h.disabledSkills.includes(skill.id);
      const use=btn('插入',()=>insert('/'+skill.id+' '),'secondary mini');
      use.disabled=!enabled;
      const toggle=btn(enabled?'停用':'启用',async()=>{
        const disabled=new Set(prefs().disabledSkills);
        if(enabled)disabled.add(skill.id);else disabled.delete(skill.id);
        await persist({disabledSkills:[...disabled]});skills();
      },'quiet mini');
      const record=row('/'+skill.id,enabled?(skill.builtin?'内置':'自定义'):'已停用',skill.description,
        use,btn(skill.builtin?'查看':'编辑',()=>editSkill(skill),'quiet mini'),toggle);
      record.dataset.skill=skill.id;
      list.append(record);
    }
    page([
      title('技能',button('skill-import','导入 SKILL.md',load,'secondary mini','folder'),
        button('skill-new','新建技能',()=>editSkill(),'secondary mini','plus')),
      caption('模型可按需加载已启用的技能。在输入框另起一行写 /技能名，可指定本次使用的技能。'),list
    ]);
  }
  function editSkill(original,template=original){
    const builtin=!!original?.builtin;
    const id=nameField('skill-id',template?.id||'','例如，geometry-check',64);
    const description=area('skill-description',template?.description||'',500,2,'说明何时使用这个技能。');
    const body=area('skill-body',template?.body||'',32000,10,'填写 Markdown 正文，列出关键步骤和验收条件。');
    if(builtin){id.readOnly=true;description.readOnly=true;body.readOnly=true}
    const save=async()=>{
      const h=prefs();
      const record=validateSkill({id:id.value.trim(),description:description.value.trim(),body:body.value.trim()});
      if(!original&&h.skills.length>=48)throw new Error('最多添加 48 个自定义技能。');
      if(allSkills(h).some(s=>s.id===record.id&&s.id!==original?.id))throw new Error('已有同名技能，请更换名称。');
      const skills=original?h.skills.map(s=>s.id===original.id?record:s):[record,...h.skills];
      const disabledSkills=h.disabledSkills.map(key=>key===original?.id?record.id:key);
      await persist({skills,disabledSkills});back();
    };
    const footer=[cancel(),builtin?btn('复制为自定义',()=>editSkill(null,{...original,id:original.id.slice(0,59)+'-copy'}),'primary'):
      button('skill-save','保存技能',save,'primary')];
    if(original&&!builtin)footer.unshift(remove('删除',async()=>{
      const h=prefs();
      await persist({skills:h.skills.filter(s=>s.id!==original.id),disabledSkills:h.disabledSkills.filter(k=>k!==original.id)});
      back();
    }));
    edit([title(builtin?'内置技能':original?'编辑技能':'新建技能'),field('技能名',id,'可使用中文、英文、数字、短横线和下划线。'),
      field('说明',description),field('技能指令',body,'使用时正文会发送给模型。仅导入 Markdown 文本，不运行附带的安装脚本。')],footer);
  }
  function pluginCapTags(p){
    const caps=[];
    if(p.id===BROWSER_USE_PLUGIN_ID||p.browserUse)caps.push('浏览器操控');
    if(p.checks?.length)caps.push('预览检查 '+p.checks.length);
    if(p.skills?.length)caps.push('技能 '+p.skills.length);
    if(p.slashCommands?.length)caps.push('斜杠命令 '+p.slashCommands.length);
    if(p.actions?.length)caps.push('快捷动作 '+p.actions.length);
    if(p.packages?.length)caps.push('依赖提示');
    if(Array.isArray(p.capabilities)){
      for(const c of p.capabilities)if(typeof c==='string'&&!caps.includes(c))caps.push(c);
    }
    if(!caps.length)return null;
    return box('h-cap-row',...caps.slice(0,6).map(c=>el('span','h-cap',c)));
  }
  function plugins(){
    const h=prefs();
    const actions=pluginActions(h.plugins);
    const tabBar=box('h-tabs');
    tabBar.setAttribute('role','tablist');
    const tabDefs=[
      ['installed','已安装 ('+h.plugins.length+')'],
      ['community','插件社区'],
      ['url','从链接导入'],
      ['create','新建插件']
    ];
    for(const [id,label] of tabDefs){
      const b=btn(label,()=>{pluginTab=id;plugins()},'quiet');
      b.setAttribute('role','tab');
      b.setAttribute('aria-selected',String(pluginTab===id));
      b.dataset.pluginTab=id;
      tabBar.append(b);
    }
    const headerRow=title('插件社区',
      button('plugin-ai-make','让 AI 制作插件',()=>insert('请帮我制作并安装一个自定义插件：'),'secondary mini','wand'),
      button('plugin-import','导入 JSON',importPlugin,'quiet mini','plus')
    );

    const bodyNodes=[headerRow,tabBar];

    if(pluginTab==='installed'){
      const list=box('h-list');
      for(const p of h.plugins){
        const flip=async()=>{
          const nextEnabled=!p.enabled;
          const nextPlugins=togglePlugin(prefs().plugins,p.id,nextEnabled);
          if(p.id===AUTO_COMPACT_PLUGIN_ID){
            await persist({plugins:nextPlugins,autoCompact:nextEnabled},{autoCompact:nextEnabled});
          }else{
            await persist({plugins:nextPlugins});
          }
          plugins();
        };
        const exportBtn=btn('导出 JSON',async()=>{
          await api.copyText?.(JSON.stringify(p,null,2));
        },'quiet mini');
        const record=row(p.title,p.enabled?'已启用':'已停用',p.description,
          btn(p.enabled?'停用':'启用',flip,'secondary mini'),
          exportBtn,
          remove('卸载',async()=>{
            const nextPlugins=removePlugin(prefs().plugins,p.id);
            if(p.id===AUTO_COMPACT_PLUGIN_ID){
              await persist({plugins:nextPlugins,autoCompact:false},{autoCompact:false});
            }else{
              await persist({plugins:nextPlugins});
            }
            plugins();
          }));
        record.dataset.plugin=p.id;
        record.firstElementChild.append(el('span','tiny',p.id+' · v'+(p.version||'1.0.0')+(p.category?' · '+p.category:'')));
        const caps=pluginCapTags(p);
        if(caps)record.firstElementChild.append(caps);
        const commands=tools();
        const feedback=el('span','tiny');
        feedback.setAttribute('role','status');
        for(const action of actions.filter(a=>a.plugin===p.id)){
          const b=btn(action.label,async()=>{
            const effect=invokePlugin(prefs().plugins,p.id,action.id,{draft:$('prompt').value,sessionId:workspace.activeChat});
            if(effect.type==='insert')insert(effect.text);
            else if(effect.type==='compact'){
              close();
              await api.compactChat?.(effect.focus||'');
            }else feedback.textContent=effect.text;
          },'quiet mini h-command','play');
          b.dataset.pluginAction=action.id;
          commands.append(b);
        }
        if(commands.children.length)record.firstElementChild.append(commands,feedback);
        list.append(record);
      }
      bodyNodes.push(
        caption('支持浏览器操控（Browser-Use 默认开启）、斜杠命令、预览审计与技能注入；已启用插件可在输入框输入 / 调用。'),
        h.plugins.length?list:box('h-form',caption('尚未安装任何插件，切换到「插件社区」浏览并一键安装。'))
      );
    }else if(pluginTab==='community'){
      const catalogSource=Array.isArray(communityPluginCatalog)&&communityPluginCatalog.length?communityPluginCatalog:pluginCatalog;
      const categories=['全部',...new Set(catalogSource.map(p=>p.category||'效率工具').filter(Boolean))];
      const searchInput=tagged(input(pluginQuery,'搜索社区插件（如 浏览器 / Mermaid / 几何 / 图表）','search'),'plugin-community-search');
      const searchWrap=box('h-search',icon('search'),searchInput);
      const pills=box('h-pills');
      const list=box('h-list');
      const renderCatalog=()=>{
        const results=typeof searchPluginCommunity==='function'
          ? searchPluginCommunity(pluginQuery,prefs().plugins)
          : catalogSource.map(p=>({...p,installed:prefs().plugins.some(x=>x.id===p.id)}));
        const filtered=results.filter(p=>pluginCategory==='全部'||(p.category||'效率工具')===pluginCategory);
        list.replaceChildren();
        if(!filtered.length){
          list.append(el('p','h-memory-empty','没有匹配的社区插件，可尝试其他关键词或切到「新建插件」定制。'));
          return;
        }
        for(const p of filtered){
          const isInstalled=!!p.installed||prefs().plugins.some(x=>x.id===p.id);
          const actionBtn=isInstalled
            ? btn('已安装',()=>{pluginTab='installed';plugins()},'quiet mini','tick')
            : btn('安装',async()=>{
                const nextPlugins=typeof installPluginFromManifest==='function'
                  ? installPluginFromManifest(prefs().plugins,p.id)
                  : installPlugin(prefs().plugins,p.id);
                if(p.id===AUTO_COMPACT_PLUGIN_ID){
                  await persist({plugins:nextPlugins,autoCompact:true},{autoCompact:true});
                }else{
                  await persist({plugins:nextPlugins});
                }
                renderCatalog();
              },'secondary mini','plus');
          const record=row(p.title,p.category||'社区',p.description,actionBtn);
          record.dataset.available=p.id;
          record.firstElementChild.append(el('span','tiny',p.id+(p.version?' · v'+p.version:'')+(p.author?' · '+p.author:'')));
          const caps=pluginCapTags(p);
          if(caps)record.firstElementChild.append(caps);
          list.append(record);
        }
      };
      for(const cat of categories){
        const b=btn(cat,()=>{
          pluginCategory=cat;
          for(const child of pills.children)child.setAttribute('aria-pressed',String(child.textContent===cat));
          renderCatalog();
        },'quiet');
        b.setAttribute('aria-pressed',String(pluginCategory===cat));
        pills.append(b);
      }
      searchInput.oninput=()=>{pluginQuery=searchInput.value;renderCatalog()};
      renderCatalog();
      bodyNodes.push(searchWrap,pills,list);
    }else if(pluginTab==='url'){
      const urlInput=nameField('plugin-url','','https://raw.githubusercontent.com/.../plugin.json',512);
      const rawJson=area('plugin-url-json','',65536,8,'也可直接粘贴 v1/v2 插件清单 JSON 或点「选择本地文件」');
      rawJson.classList.add('h-code');
      const fetchBtn=btn('下载清单并安装',async()=>{
        const target=urlInput.value.trim();
        let raw=rawJson.value.trim();
        if(target){
          const safe=publicLink(target);
          if(typeof api.fetchPluginManifest!=='function')throw new Error('当前环境不支持直接拉取远程清单，请复制 JSON 粘贴到下方安装。');
          raw=await api.fetchPluginManifest(safe);
          rawJson.value=typeof raw==='string'?raw:JSON.stringify(raw,null,2);
        }
        if(!raw)throw new Error('请填写公开 HTTPS 清单链接或粘贴 JSON 清单。');
        const next=installPluginFromManifest(prefs().plugins,raw,target?{sourceUrl:target}:{});
        await persist({plugins:next});
        pluginTab='installed';
        plugins();
      },'primary','plus');
      const pickBtn=btn('选择本地 JSON',async()=>{
        const text=await readFile(64*1024);
        if(text!=null)rawJson.value=text;
      },'secondary mini','folder');
      bodyNodes.push(
        box('h-form',
          field('公开 HTTPS / GitHub Raw 清单链接',urlInput,'仅允许公开 HTTPS 链接，绝不附带凭据或执行远端不可信代码。'),
          field('插件清单 JSON',rawJson),
          tools(pickBtn,fetchBtn)
        )
      );
    }else if(pluginTab==='create'){
      const idInput=nameField('custom-plugin-id','','例如：physics-lab-helper',64);
      const titleInput=nameField('custom-plugin-title','','例如：物理实验排版助手',64);
      const catInput=nameField('custom-plugin-cat','效率工具','例如：数学与图表、教学辅助',32);
      const descInput=area('custom-plugin-desc','',300,2,'简述插件用途与触发场景。');
      const skillInput=area('custom-plugin-skill','',8000,4,'可选：注入给 AI 的专业指令正文（启用后自动生效）。');
      const slashPrompt=area('custom-plugin-slash','',2000,3,'可选：输入框触发该插件斜杠命令时附带的指令模板。');
      const buildSpec=()=>({
        id:idInput.value.trim(),
        title:titleInput.value.trim(),
        category:catInput.value.trim()||'效率工具',
        description:descInput.value.trim(),
        ...(skillInput.value.trim()?{skills:[{id:idInput.value.trim(),description:descInput.value.trim(),body:skillInput.value.trim()}]}:{}),
        ...(slashPrompt.value.trim()?{
          actions:[{id:'insert',label:'插入模板',type:'insert',text:slashPrompt.value.trim()}],
          slashCommands:[{id:idInput.value.trim(),title:titleInput.value.trim(),description:descInput.value.trim(),prompt:slashPrompt.value.trim()}]
        }:{})
      });
      const createBtn=btn('创建并安装',async()=>{
        const created=createCustomPlugin(buildSpec());
        const next=installPluginFromManifest(prefs().plugins,created,{custom:true});
        await persist({plugins:next});
        pluginTab='installed';
        plugins();
      },'primary','plus');
      const copyJsonBtn=btn('复制清单 JSON',async()=>{
        const created=createCustomPlugin(buildSpec());
        await api.copyText?.(JSON.stringify(created,null,2));
      },'secondary mini','document');
      bodyNodes.push(
        box('h-form',
          field('插件 ID',idInput,'仅含字母、数字、短横线或下划线。'),
          field('插件名称',titleInput),
          field('分类',catInput),
          field('功能说明',descInput),
          field('附带技能指令（可选）',skillInput),
          field('斜杠命令模板（可选）',slashPrompt),
          tools(copyJsonBtn,createBtn)
        )
      );
    }

    page(bodyNodes);
  }
  function importPlugin(){
    const raw=area('plugin-json','',65536,12,'粘贴含 name/id、version 与 dshGo/inkbridge 清单的 JSON 内容');
    raw.classList.add('h-code');
    const pick=button('plugin-file','选择文件',async()=>{
      const text=await readFile(64*1024);
      if(text!=null)raw.value=text;
    },'secondary mini','folder');
    const install=button('plugin-install','安装并启用',async()=>{
      const next=typeof installPluginFromManifest==='function'
        ? installPluginFromManifest(prefs().plugins,raw.value)
        : installPlugin(prefs().plugins,raw.value);
      await persist({plugins:next});back();
    },'primary');
    edit([title('导入插件',pick),field('插件清单（支持 DSH Go v1 / InkBridge v2）',raw,'支持快捷动作、斜杠命令、预览检查与技能指令声明。只读取清单，不加载第三方不可信程序。')],[cancel(),install]);
  }
  show(Object.hasOwn(sections,section)?section:'general');
}
