import { native } from './bridge.js';
import { el, $, btn, field, input, select, box, toast } from './ui.js';

import { protocols, presets, entries, identify, stripEndpoint } from './services.js';
import {outputTarget} from './runtime.js';

let dispose=null;
export function dismissSettings(){
  if(dispose?.()===false)return false;
  dispose=null;
  return true;
}

export const session = {
  config: null,
  criticConfig: null,
  hasUnifiedProvider: false,
  unifiedProfiles: [],
  turns: [],
  catalog: null,
  connectionWarning: ''
};
export function drawModel(){
  const c=session.config;
  const label=c?.model || '连接模型';
  $('model-name').textContent=label;
  $('model-dot').classList.toggle('connected',!!c);
  $('model').title=c
    ? (c.profileName ? c.profileName + ' · ' : '') + c.model + ' · ' + c.baseURL
    : session.hasUnifiedProvider ? '从墨页统一 AI 设置选择模型' : '独立配置编程模型';
  const scope=c?.unified?'统一 AI 池':c?.remember?'已保存在本机':'仅本次运行';
  const criticHint=session.criticConfig?.model ? ' · 验收 ' + session.criticConfig.model : '';
  $('privacy').lastElementChild.textContent=c
    ? '发送给 '+new URL(c.baseURL).hostname+' · '+scope+criticHint
    : session.connectionWarning
      ? '未能恢复本机连接，请打开模型设置'
      : session.hasUnifiedProvider
        ? '由墨页统一 AI 设置管理服务商与密钥'
        : '编程模型独立配置，与手写识别分开';
}
export function settings(modal,close,after,section,isRunning=false) {
  const old=session.config;
  const preset=select({'':'自定义地址'},'');
  for(const [label,rows] of presets){
    const group=el('optgroup');group.label=label;
    for(const [name] of rows)group.append(new Option(name,name));
    preset.append(group);
  }
  const provider=select(protocols,old?.provider||'openai');
  const address=input(old?.baseURL||'','粘贴服务地址或完整接口 URL','url');
  const key=input('',old?.hasKey?'本次会话已设置，留空可沿用':'粘贴这个服务的 API Key','password');
  key.autocomplete='off';key.maxLength=4096;address.maxLength=2048;
  const model=input(old?.model||'','从下方列表选择，或手动填写模型 ID');
  model.maxLength=256;
  const auth=select({auto:'自动匹配协议',bearer:'Authorization · Bearer',raw:'Authorization · 原始内容',
    anthropic:'x-api-key',google:'x-goog-api-key',azure:'api-key · Azure',none:'无认证'},old?.auth||'auto');
  const mode=select({native:'原生工具调用',text:'文本兼容 · JSON'},old?.mode||'native');
  const generationPath=input(old?.generationPath||'','可选，如 /v1/chat/completions');
  const modelsPath=input(old?.modelsPath||'','可选，如 /v1/models');
  const output=select({0:'自动',1024:'1,024',2048:'2,048',4096:'4,096',8192:'8,192',16384:'16,384',32768:'32,768',65536:'65,536',131072:'131,072'},String(old?.output||0));
  const tokenField=select({auto:'自动匹配',legacy:'max_tokens',completion:'max_completion_tokens'},old?.tokenField||'auto');
  const search=input('','搜索名称或 ID','search');
  for(const [id,node] of Object.entries({preset,provider,address,key,model,auth,mode,output,tokenField,generationPath,modelsPath,search})){
    node.id='service-'+id;
  }
  const status=el('span','discovery-status');
  status.id='catalog-status';status.setAttribute('role','status');
  const list=el('div','model-list');list.id='model-list';
  const results=box('model-results',search,list);
  const context=el('p','tiny service-context');
  const advanced=el('details','advanced');
  const manual=el('p','tiny','自定义路径从域名根目录开始，覆盖默认路径。路径中可用 {model} 代表模型 ID。');
  const row=(...nodes)=>box('service-columns',...nodes);
  const tokenControl=field('输出长度字段',tokenField);
  advanced.append(el('summary','','高级连接设置'),
    row(field('认证方式',auth),field('工具调用模式',mode)),
    row(field('模型列表路径',modelsPath),field('生成接口路径',generationPath)), manual,
    row(field('单轮最多输出 tokens',output),tokenControl),
    el('p','tiny','上限按每次模型请求计算，含思考与工具参数。生成长课件会分步进行。更高的上限可能增加用量。'));
  const footnote=el('p','tiny','模型由服务端列出，实际权限以调用结果为准。发送后模型会收到任务、选中引用、目标、课件信息、按需读取的源码与检查结果。可在「上下文与用量」中调整对话历史和图片发送方式。调用可能产生费用。');
  const hint=el('p','subtle',session.hasUnifiedProvider
    ? '已接入墨页统一 AI 服务商池，可直接切换角色模型或前往统一设置页管理密钥。'
    : window.inkNotebook
      ? '编程模型与手写识别分开配置。默认仅在本次运行中使用。'
      : '独立于手写识别。密钥只在本次会话使用，退出后清除。');
  const unifiedSection = el('div', 'unified-pool-box');
  if (session.hasUnifiedProvider) {
    const headerRow = box('option-actions',
      el('strong', '', '墨页统一 AI 服务商池'),
      el('div', 'spacer'),
      btn('前往统一 AI 设置', () => {
        close();
        native('inkOpenUnifiedSettings').catch(() => {});
      }, 'secondary mini', 'settings')
    );
    unifiedSection.append(headerRow);
    const profiles = Array.isArray(session.unifiedProfiles) ? session.unifiedProfiles : [];
    if (!profiles.length) {
      unifiedSection.append(el('p', 'tiny', '暂未在统一 AI 设置中添加服务商，请点右上角「前往统一 AI 设置」添加，或在下方临时填写。'));
    } else {
      const poolList = el('div', 'command-list');
      for (const p of profiles) {
        const isCurrentAuthoring = old?.profileID === p.id || (old?.baseURL === p.baseURL && old?.provider === p.provider && old?.model === p.defaultModel);
        const isCurrentCritic = session.criticConfig?.profileID === p.id;
        const chooseAuthoring = btn(
          '',
          async () => {
            if (working || !alive) return;
            lockSettings(true);
            try {
              const res = await native('inkSelectUnifiedProfile', { role: 'authoring', profileID: p.id, model: p.defaultModel || null });
              if (res?.config) session.config = res.config;
              if (res?.critic !== undefined) session.criticConfig = res.critic || null;
              if (Array.isArray(res?.profiles)) session.unifiedProfiles = res.profiles;
              session.connectionWarning = '';
              drawModel();
            } finally { lockSettings(false); }
            close();
            after();
            toast('已切换开发模型至 ' + (session.config?.model || p.defaultModel));
          },
          'menu-item option-item unified-profile-choice',
          isCurrentAuthoring ? 'tick' : 'dot'
        );
        chooseAuthoring.append(el('span', 'unified-profile-label', (p.name || p.provider) + ' · ' + (p.defaultModel || '默认模型')));
        const criticBtn = btn(
          isCurrentCritic ? '当前验收模型' : '设为视觉验收',
          async () => {
            if (working || !alive) return;
            lockSettings(true);
            try {
              const res = await native('inkSelectUnifiedProfile', { role: 'critic', profileID: p.id, model: p.defaultModel || null });
              if (res?.critic !== undefined) session.criticConfig = res.critic || null;
              if (Array.isArray(res?.profiles)) session.unifiedProfiles = res.profiles;
              drawModel();
            } finally { lockSettings(false); }
            close();
            after();
            toast('已更新视觉验收模型为 ' + (session.criticConfig?.model || p.defaultModel));
          },
          isCurrentCritic ? 'primary mini' : 'quiet mini'
        );
        poolList.append(box('record', chooseAuthoring, criticBtn));
      }
      unifiedSection.append(poolList);
      if (session.criticConfig?.model) {
        unifiedSection.append(el('p', 'tiny', '当前视觉验收官模型：' + session.criticConfig.model + '（留空时自动高思考复用开发模型）。'));
      }
    }
  }
  const remember=el('input');
  remember.type='checkbox';remember.id='service-remember';remember.autocomplete='off';
  remember.checked=old?.remember===true;
  const rememberLabel=el('label','check-label');
  rememberLabel.append(remember,'在本机记住连接');
  const rememberDetail=el('p','tiny');
  function describeStorage(){
    rememberDetail.textContent=remember.checked?'连接和密钥将存入本机钥匙串，下次启动自动恢复。':
      old?.remember||session.connectionWarning?'点「使用此模型」会移除原先保存的连接。':'勾选后，连接和密钥会保存在本机钥匙串。';
  }
  remember.onchange=describeStorage;
  describeStorage();
  // 新地址或新密钥需要单独选择是否保存，不沿用旧连接的勾选。
  if(old?.remember){
    for(const input of [preset,provider,address,key,auth,modelsPath,generationPath]){
      input.addEventListener('input',()=>{remember.checked=false;describeStorage()});
    }
  }
  const modelTip=el('p','tiny model-tip');
  const connect=el('div','service-form');
  let bound=!!old, alive=true, working=false, serial=0, activeID=null, timer=null;
  let catalog=session.catalog, root=!!old?.root, maxRows=60, keyOrigin=null;
  // A prefilled URL is not evidence that a newly pasted key belongs there.
  let addressConfirmed=!old, waitingForAddress=false;
  const refresh=btn('刷新',()=>discover(true),'quiet mini','refresh');
  refresh.id='refresh-models';
  const lookup=box('catalog-line',status,refresh);
  function note(text,state=''){
    status.textContent=text;status.className='discovery-status '+state;
  }
  function describe(){
    const which=provider.value;
    const isLAN=/^http:\/\/(?!localhost[:/]|127\.|\[::1\])/.test(address.value.trim());
    key.disabled=auth.value==='none';
    if(key.disabled){ key.value='';keyOrigin=null;waitingForAddress=false; }
    key.placeholder=key.disabled?'当前选择无认证':bound&&old?.hasKey?(old.remember?'密钥已保存在本机，可留空沿用':'已为本次会话设置，可留空沿用'):'粘贴这个服务的 API Key';
    tokenControl.hidden=which!=='openai';
    const tip=isLAN?'局域网 HTTP 明文传输，仅限可信网络和无认证服务。填入运行模型的电脑地址。':
      /(?:127\.0\.0\.1|localhost|\[::1\])/.test(address.value)?'本机地址指当前设备。要连接另一台电脑上的模型，请使用该电脑的局域网地址。':
      which==='bedrock'?'使用 Bedrock API Key。服务未开放同站目录时，请手填模型或推理配置 ID。':
      which==='google'?'Gemini 支持基础地址和完整 generateContent 地址。模型 ID 可省略 models/。':
      '填好地址和密钥后自动查询模型。查询不发送课件。';
    context.textContent=tip;
  }
  function renderList(){
    const rows=catalog?.models||[];
    results.hidden=!rows.length;
    search.hidden=rows.length<6;
    const q=search.value.trim().toLowerCase();
    const filtered=q?rows.filter(r=>(r.id+' '+r.label).toLowerCase().includes(q)):rows;
    list.replaceChildren();
    if(!filtered.length)list.append(el('p','empty-results','没有匹配的模型，可在上方手动输入 ID。'));
    const labels={yes:'支持工具',no:'建议文本兼容',unknown:''};
    const selectModel=r=>{
      model.value=r.id;
      model.dispatchEvent(new Event('input'));
      model.scrollIntoView({block:'nearest'});
    };
    for(const r of filtered.slice(0,maxRows)){
      const b=btn('',()=>selectModel(r),'model-entry');
      b.dataset.id=r.id;b.title=r.id;
      const name=box('model-row-label',el('span','model-code',r.id));
      if(r.label)name.append(el('span','model-caption',r.label));
      const features=[r.vision===true?'图片':'',r.context?Math.floor(r.context/1024)+'K 上下文':'',r.reasoning?'可调思考':''].filter(Boolean);
      if(features.length)name.append(el('span','model-caption',features.join(' · ')));
      b.append(name);
      if(labels[r.tools])b.append(el('span','capability '+r.tools,labels[r.tools]));
      b.append(el('span','model-choice','✓'));
      list.append(b);
    }
    if(filtered.length>maxRows)list.append(btn('再显示 60 个',()=>{maxRows+=60;renderList()},'quiet mini more'));
    updateSelection();
  }
  function updateSelection(){
    const target=outputTarget({model:model.value.trim(),provider:provider.value,baseURL:address.value.trim()});
    output.options[0].text='自动 · '+target.toLocaleString('zh-CN');
    for(const b of list.querySelectorAll('.model-entry'))b.setAttribute('aria-pressed',String(b.dataset.id===model.value.trim()));
    const picked=catalog?.models.find(r=>r.id===model.value.trim());
    modelTip.hidden=!(picked?.tools==='no'&&mode.value==='native');
    modelTip.textContent='服务未声明支持工具。可以在高级设置中选择文本兼容模式。';
  }
  function summary(){
    if(!catalog){note('等候填写连接信息');return;}
    const n=catalog.models.length;
    let msg=catalog.fixed?'已从地址识别部署名':n?'可选模型 '+n+' 个':'未列出可用的对话模型，可以手填 ID';
    if(catalog.skipped)msg+=' · 已跳过 '+catalog.skipped+' 项';
    if(catalog.partial)msg+=' · 已显示部分结果';
    note(msg,n?'green':'warn');
  }
  function connection(){
    const raw=address.value.trim(), found=identify(raw,provider.value);
    if(!raw)throw new Error('请先选择服务或填写 URL。');
    if(!found)throw new Error('请检查服务 URL。');
    if(key.value.trim()&&(!addressConfirmed||waitingForAddress||found.origin!==keyOrigin)){
      throw new Error('请核对服务地址，点击「刷新」后再使用新密钥。');
    }
    const args={provider:provider.value,baseURL:found.canonical||raw,auth:auth.value,
      modelsPath:modelsPath.value.trim(),generationPath:generationPath.value.trim(),root};
    if(!bound || key.value.trim() || auth.value==='none')args.key=key.value.trim();
    return args;
  }
  function abort(){
    clearTimeout(timer);timer=null;
    serial++;
    if(activeID)native('stopDiscovery',{id:activeID}).catch(()=>{});
    activeID=null;
    refresh.disabled=false;
  }
  function clearResults(){
    abort();
    catalog=null;
    search.value='';
    $('form-error')?.remove();
    renderList();
  }
  function changedURL(event){
    const raw=address.value.trim();
    const info=identify(raw,provider.value);
    if(key.value && keyOrigin && keyOrigin!==info?.origin){key.value='';keyOrigin=null}
    addressConfirmed=true;bound=false;root=false;
    preset.value=info?.preset||'';
    if(info)provider.value=info.provider;
    auth.value=info?.auth||'auto';
    modelsPath.value=info?.modelsPath||'';
    generationPath.value='';
    model.value=info?.id||'';
    // Deletion, undo, replacement and IME input may all temporarily form a valid host.
    waitingForAddress=!!key.value&&!keyOrigin&&event?.inputType!=='insertFromPaste';
    if(key.value&&!waitingForAddress)keyOrigin=info?.origin||null;
    schedule();
  }

  function schedule(delay=570){
    clearResults();
    describe();
    const found=identify(address.value.trim(),provider.value);
    if(!found) {note(address.value.trim()?'请检查服务 URL':'等候填写连接信息');return}
    if(key.value.trim()&&!addressConfirmed){note('新密钥尚未发送。请粘贴新地址，或核对当前地址后点「刷新」。');return}
    if(key.value.trim()&&waitingForAddress){note('完成地址输入后将自动查询');return}
    if(!key.disabled&&!key.value.trim()&&!(bound&&old?.hasKey)){
      note('填写 API Key 后自动查询');
      return;
    }
    note('准备查询模型…');
    timer=setTimeout(()=>discover(false),delay);
  }
  async function discover(manual){
    if(!alive||working)return;
    abort();
    const n=serial;
    const id='directory-'+Date.now()+'-'+n;
    try{
      if(manual&&key.value.trim()&&!keyOrigin){
        const found=identify(address.value.trim(),provider.value);
        if(found){ keyOrigin=found.origin;addressConfirmed=true;waitingForAddress=false; }
      }
      const args=connection();
      if(manual)$('form-error')?.remove();
      refresh.disabled=true;
      activeID=id;
      note('正在查询模型…');
      const found=await native('discover',{...args,id});
      if(!alive||serial!==n)return;
      catalog=found;
      root=!!found.service?.root;
      maxRows=60;search.value='';
      if(found.fixed&&found.models[0])model.value=found.models[0].id;
      summary();
      renderList();
      list.scrollTop=0;
    }catch(e){
      if(alive&&serial===n) {
        catalog=null;renderList();
        note(String(e?.message||e).replace(/^Error: /,'').slice(0,190),'warn');
      }
    }finally{
      if(alive&&serial===n){activeID=null;refresh.disabled=false}
    }
  }
  preset.onchange=()=>{
    const info=entries.find(e=>e[0]===preset.value);
    const [,p='openai',base='',options={}]=info||[];
    key.value='';bound=false;root=false;keyOrigin=null;
    addressConfirmed=true;waitingForAddress=false;
    model.value='';
    provider.value=p;address.value=base;
    address.placeholder=options.hint||'粘贴服务地址或完整接口 URL';
    auth.value=options.auth||'auto';
    modelsPath.value=options.modelsPath||'';generationPath.value='';
    tokenField.value='auto';mode.value='native';
    schedule();
    if(!base)address.focus();
  };
  provider.onchange=()=>{
    address.value=stripEndpoint(address.value.trim());
    const info=identify(address.value.trim(),provider.value);
    bound=false;
    root=false;
    preset.value=info?.provider===provider.value?info.preset:'';
    auth.value=info?.auth||'auto';
    if(info?.provider!==provider.value && !model.value.trim())model.value=info?.id||'';
    schedule();
  };
  address.oninput=changedURL;
  address.onblur=()=>{
    const found=identify(address.value.trim(),provider.value);
    if(found?.canonical)address.value=found.canonical;
    if(addressConfirmed&&key.value&&!keyOrigin&&found){keyOrigin=found.origin;waitingForAddress=false;schedule()}
  };
  address.onkeydown=e=>{if(e.key==='Enter'&&!e.isComposing){e.preventDefault();discover(true)}};
  key.oninput=e=>{
    if(!key.value)waitingForAddress=false;
    keyOrigin=key.value&&addressConfirmed&&!waitingForAddress?identify(address.value.trim(),provider.value)?.origin:null;
    schedule(e.inputType==='insertText'?1200:540);
  };
  key.onkeydown=e=>{if(e.key==='Enter'&&!e.isComposing){e.preventDefault();if(addressConfirmed)discover(true);else refresh.focus()}};
  for(const node of [auth,modelsPath,generationPath])node.oninput=()=>{bound=false;schedule()};
  mode.onchange=updateSelection;
  model.oninput=()=>{$('form-error')?.remove();updateSelection()};
  search.oninput=()=>{maxRows=60;renderList();list.scrollTop=0};
  search.onkeydown=e=>{if(e.key==='Enter'&&!e.isComposing){e.preventDefault();list.querySelector('.model-entry')?.click()}};
  function lockSettings(state) {
    working=state;
    $('modal').inert=state;
    for(const node of $('modal').querySelectorAll('button'))node.disabled=state;
  }
  const save=async()=>{
    if(working||!alive)return;
    const args=connection();
    const id=model.value.trim();
    if(!id){model.focus();throw new Error('请点选一个模型，或手动填写模型 ID。')}
    args.model=args.provider==='google'?id.replace(/^models\//,''):id;
    abort();
    lockSettings(true);
    const options={mode:mode.value,output:Number(output.value),tokenField:tokenField.value};
    try{
      const info=catalog?.models.find(item=>item.id===args.model) || (bound&&old?.model===args.model?old.info:null);
      const config=await native('config',window.inkNotebook?{...args,...options,remember:remember.checked,...(info?{info}:{})}:args);
      key.value='';
      session.connectionWarning='';
      session.config=window.inkNotebook?config:{...config,...options,info};
      session.catalog=catalog;
      drawModel();
    }finally{lockSettings(false)}
    close();
    const notice=after();
    toast('已选择 '+session.config.model+'。'+(notice||'首次发送任务时验证调用权限。'));
  };
  const footer=[];
  if((old||session.connectionWarning)&&!isRunning)footer.push(btn('清除连接',async()=>{
    if(working||!alive)return;
    abort();
    lockSettings(true);
    try {await native('forget')} finally {lockSettings(false)}
    key.value='';session.config=null;session.connectionWarning='';session.catalog=null;
    drawModel();close();after();toast('已清除编程模型连接。');
  },'danger-link'));
  footer.push(el('div','spacer'),btn('取消',close),btn('使用此模型',save,'primary'));
  const addressField=field('服务 URL',address);
  const apiField=field('API Key',key);
  if(session.connectionWarning)connect.append(el('p','error',session.connectionWarning));
  connect.append(row(field('服务预设',preset),field('接口协议',provider)),addressField,apiField,context);
  if(window.inkNotebook)connect.append(box('field',rememberLabel,rememberDetail));
  connect.append(lookup,field('模型 ID',model),modelTip,results,advanced,footnote);
  if(old)preset.value=identify(old.baseURL,old.provider)?.preset||'';
  const runningBanner=isRunning?el('p','next-turn-notice','当前任务继续运行，修改将在下一次发送消息时生效'):null;
  modal('编程模型设置',[runningBanner,hint,...(session.hasUnifiedProvider?[unifiedSection]:[]),connect].filter(Boolean),footer,true);
  dispose=()=>{if(working)return false;alive=false;abort();key.value='';catalog=null;return true};
  describe();summary();renderList();
  if(section==='output'){
    advanced.open=true;
    output.scrollIntoView({block:'center'});
  }else if(old&&!catalog)schedule();
}
