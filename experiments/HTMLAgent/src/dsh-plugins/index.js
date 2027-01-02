// DSH Go & InkBridge v2 插件的课件宿主。
// 只有打包进应用的处理器和经过严格声明式安全校验的 v1/v2 清单可以注册。
// 导入的 package.json 始终作为纯数据解析，永不解析 main、执行安装脚本，或取得带有原生消息桥的编辑器窗口。
import {parseManifest,renderPlugin} from './bridge/manifest.js';
import {normalize} from './bridge/effects.js';
import {COMMAND_NAME,ID,LIMITS,PKG,PROTOCOL,RESERVED_COMMANDS} from './bridge/limits.js';
import {V15_ACTION_SURFACES} from './bridge/surfaces-v15.js';
import {chars,cleanBlock,cleanLine,isPlainObject,matchesBackend,resolveText,utf8Bytes} from './bridge/util.js';
import toolbox from './toolbox.json' with {type:'json'};
import quick from './quick.json' with {type:'json'};
import {apply as registerToolbox} from './toolbox.js';
import {classroomChecks,builtinCommunityChecks} from './checks.js';
import {BROWSER_USE_PLUGIN_ID,browserUseManifest} from './browser-use.js';
import {buildCommunityCatalog,COMMUNITY_CATEGORIES} from './community.js';

export {BROWSER_USE_PLUGIN_ID,COMMUNITY_CATEGORIES};
export const AUTO_COMPACT_PLUGIN_ID='inkbridge-auto-compact';

const surfaces=['composer.actions','composer.tools','session.actions',...V15_ACTION_SURFACES];
// 兼容的 DSH Go 版本取自迁入 SDK 同一提交的 app/pubspec.yaml。
const caps={versions:[PROTOCOL],app:'2.3.3',locale:'zh',surfaces,features:[]};
export const MAX_PLUGINS=48;
export const MAX_MANIFEST_SOURCE=96*1024;
export const MAX_STORAGE=256*1024;
const allowedEffect=e=>e?.type==='insert'||e?.type==='toast';
const allowedBuiltinEffect=e=>allowedEffect(e)||e?.type==='compact';

// 隔离预览脚本静态安全边界：即使 v2 声明了自定义预览巡检脚本，也严禁访问网络、原生桥或动态求值。
const UNSAFE_CHECK_SCRIPT_RE=/\b(?:fetch|XMLHttpRequest|WebSocket|EventSource|importScripts|eval|Function|webkit|postMessage|localStorage|sessionStorage|indexedDB|cookie|openDatabase|SharedWorker|Worker)\b|import\s*\(|location\s*\.\s*(?:href|assign|replace)|document\s*\.\s*write\b/i;

function safeHttpUrl(raw){
  if(typeof raw!=='string'||!raw.trim())return undefined;
  try{
    const u=new URL(raw.trim());
    if(u.protocol==='https:'||u.protocol==='http:')return u.href.slice(0,400);
  }catch{}
  return undefined;
}

function validateSafeEffect(rawEffect,pathHint){
  if(!isPlainObject(rawEffect))throw new Error('插件清单有误 '+pathHint+' · effect 必须是对象。');
  if(!allowedEffect(rawEffect))throw new Error('插件清单有误 '+pathHint+' · 第三方插件仅支持 insert 或 toast 动作。');
  const res=normalize(rawEffect,{panels:new Set()});
  if(res.violation||res.effects.length!==1||!allowedEffect(res.effects[0])){
    const msg=res.issues[0]?.message||'effect 字段不符合安全规范。';
    throw new Error('插件清单有误 '+pathHint+' · '+msg);
  }
  return res.effects[0];
}

function compileV1Contributes(pkg,register){
  const handlers=new Map(),panels=new Map();
  if(register){
    const dshGo={
      on(id,fn){handlers.set(id,fn)},
      panel(id,spec){panels.set(id,spec)}
    };
    register({inject(services,bind){
      if(services.length!==1||services[0]!=='dshGo')throw new Error('课件工坊不提供这个插件服务。');
      bind({dshGo});
    }});
  }
  const parsed=parseManifest(pkg);
  const row=renderPlugin(parsed,caps,{handlers,panels,strips:new Set(),runtimeIssues:[]});
  const fatal=row.issues.find(x=>x.severity==='error'||x.code==='too-many');
  if(row.state==='unsupported'||row.state==='needs-app')throw new Error('插件需要不同版本的 DSH Go。');
  if(fatal){
    const reason={
      'too-many':'动作数量超过 SDK 上限。','duplicate-id':'动作 ID 重复。','missing-field':'缺少必填项。',
      'invalid-manifest':'清单格式错误或超过大小限制。','invalid-field':'字段值不符合插件规范。'
    }[fatal.code];
    throw new Error('插件清单有误 '+fatal.path+' · '+(reason||fatal.message));
  }
  const actions=[];
  const slashCommands=[];
  for(const surface of surfaces){
    for(const item of row.contributes[surface]||[]){
      const original=pkg.dshGo.contributes[surface][parsed.rawIndex.get(item.id)];
      if(!item.ready||!matchesBackend(item.backends,'dsh')||original.requires?.length)continue;
      const label=item.label||item.title;
      const effects=item.effect;
      if(effects?.length===1&&effects[0].type==='open'){
        const panel=panels.get(effects[0].page.slice('panel:'.length));
        if(panel?.view?.type!=='list')continue;
        panel.view.items.forEach(({title,action},i)=>{
          const fn=panel.actions[action.id];
          if(typeof fn==='function')actions.push({id:item.id+':'+i,label:title,
            run:scope=>fn(scope,{value:action.args,locale:caps.locale})});
        });
      }else if(effects?.length===1&&allowedEffect(effects[0])){
        actions.push({id:item.id,label,run:()=>effects[0]});
        if(surface==='composer.commands'&&item.name){
          slashCommands.push({
            id:item.id,
            name:item.name,
            label:label||item.name,
            description:item.description||'',
            hint:item.hint||'',
            effect:effects[0]
          });
        }
      }else if(handlers.has(item.id)){
        actions.push({id:item.id,label,run:scope=>handlers.get(item.id)(scope,{locale:caps.locale})});
      }
    }
  }
  return {row,actions,slashCommands};
}

function compileV2Extensions(pkg,isBuiltin){
  const m=pkg.dshGo;
  const actions=[];
  const slashCommands=[];
  const skills=[];
  const checks=[];
  const packages=[];
  let browserUse=null;
  const seenActionIds=new Set();
  const seenCmdNames=new Set();

  // 1. 若 v2 清单同时携带 v1 contributes，先复用 v1 编译保证向下兼容
  let titleFromV1='';
  if(isPlainObject(m.contributes)&&Object.keys(m.contributes).length>0){
    const compatPkg={...pkg,dshGo:{v:1,title:m.title,icon:m.icon,contributes:m.contributes}};
    const v1=compileV1Contributes(compatPkg,null);
    titleFromV1=v1.row.title;
    for(const a of v1.actions){
      seenActionIds.add(a.id);
      actions.push(a);
    }
    for(const c of v1.slashCommands){
      seenCmdNames.add(c.name);
      slashCommands.push(c);
    }
  }

  // 2. v2 actions
  if(m.actions!==undefined){
    if(!Array.isArray(m.actions)||m.actions.length>12)throw new Error('插件清单有误 /dshGo/actions · actions 必须是数组且最多 12 项。');
    m.actions.forEach((raw,i)=>{
      if(!isPlainObject(raw))throw new Error('插件清单有误 /dshGo/actions/'+i+' · 动作必须是对象。');
      if(typeof raw.id!=='string'||!ID.test(raw.id))throw new Error('插件清单有误 /dshGo/actions/'+i+'/id · 无效的动作 ID。');
      if(seenActionIds.has(raw.id))throw new Error('插件清单有误 /dshGo/actions/'+i+'/id · 动作 ID 重复。');
      const label=cleanLine(resolveText(raw.label,'zh')||'');
      if(!label||chars(label)>40)throw new Error('插件清单有误 /dshGo/actions/'+i+'/label · 缺少有效标题（1~40 字）。');
      const effect=validateSafeEffect(raw.effect,'/dshGo/actions/'+i+'/effect');
      seenActionIds.add(raw.id);
      actions.push({id:raw.id,label,run:()=>effect});
    });
  }

  // 3. v2 slashCommands
  if(m.slashCommands!==undefined){
    if(!Array.isArray(m.slashCommands)||m.slashCommands.length>8)throw new Error('插件清单有误 /dshGo/slashCommands · 必须是数组且最多 8 项。');
    m.slashCommands.forEach((raw,i)=>{
      if(!isPlainObject(raw))throw new Error('插件清单有误 /dshGo/slashCommands/'+i+' · 命令必须是对象。');
      const name=typeof raw.name==='string'?raw.name.trim().toLowerCase():'';
      if(!COMMAND_NAME.test(name)||RESERVED_COMMANDS.has(name))
        throw new Error('插件清单有误 /dshGo/slashCommands/'+i+'/name · 命令名不合法或与系统内置命令冲突。');
      if(seenCmdNames.has(name))throw new Error('插件清单有误 /dshGo/slashCommands/'+i+'/name · 命令名重复。');
      const label=cleanLine(resolveText(raw.label,'zh')||name).slice(0,32);
      const description=cleanLine(resolveText(raw.description,'zh')||'').slice(0,120);
      const hint=cleanLine(resolveText(raw.hint,'zh')||'').slice(0,60);
      let effect;
      if(raw.effect!==undefined){
        effect=validateSafeEffect(raw.effect,'/dshGo/slashCommands/'+i+'/effect');
      }else if(typeof raw.prompt==='string'&&cleanBlock(raw.prompt).trim()){
        effect=validateSafeEffect({type:'insert',text:raw.prompt},'/dshGo/slashCommands/'+i+'/prompt');
      }else{
        effect={type:'insert',text:'/'+name+' '};
      }
      seenCmdNames.add(name);
      slashCommands.push({id:'cmd:'+name,name,label,description,hint,effect});
    });
  }

  // 4. v2 skills（纯文本技能指令注入）
  if(m.skills!==undefined){
    if(!Array.isArray(m.skills)||m.skills.length>4)throw new Error('插件清单有误 /dshGo/skills · 必须是数组且最多 4 项。');
    m.skills.forEach((raw,i)=>{
      if(!isPlainObject(raw))throw new Error('插件清单有误 /dshGo/skills/'+i+' · 技能必须是对象。');
      const id=typeof raw.id==='string'?raw.id.trim():'';
      if(!/^[\p{L}\p{N}_-]{1,64}$/u.test(id))throw new Error('插件清单有误 /dshGo/skills/'+i+'/id · 技能 ID 无效。');
      const description=cleanLine(resolveText(raw.description,'zh')||'').slice(0,300);
      const body=cleanBlock(String(raw.body||'')).trim();
      if(!description||!body||body.length>8000)throw new Error('插件清单有误 /dshGo/skills/'+i+' · 技能需提供说明与正文（≤8000 字）。');
      const title=cleanLine(resolveText(raw.title,'zh')||id).slice(0,48);
      skills.push({id,title,description,body});
    });
  }

  // 5. v2 checks（隔离预览/浏览器审计脚本，严格禁止网络/原生桥/动态求值）
  if(m.checks!==undefined){
    if(!Array.isArray(m.checks)||m.checks.length>4)throw new Error('插件清单有误 /dshGo/checks · 必须是数组且最多 4 项。');
    m.checks.forEach((raw,i)=>{
      if(!isPlainObject(raw))throw new Error('插件清单有误 /dshGo/checks/'+i+' · 检查项必须是对象。');
      if(typeof raw.builtinCheck==='string'&&Object.hasOwn(builtinCommunityChecks,raw.builtinCheck)){
        const ref=builtinCommunityChecks[raw.builtinCheck];
        checks.push({
          id:typeof raw.id==='string'&&ID.test(raw.id)?raw.id:ref.id,
          title:cleanLine(resolveText(raw.title,'zh')||ref.title).slice(0,48),
          description:cleanLine(resolveText(raw.description,'zh')||ref.description).slice(0,200),
          script:ref.script,
          builtinCheck:raw.builtinCheck
        });
        return;
      }
      const id=typeof raw.id==='string'?raw.id.trim():'';
      if(!ID.test(id))throw new Error('插件清单有误 /dshGo/checks/'+i+'/id · 检查 ID 无效。');
      const title=cleanLine(resolveText(raw.title,'zh')||id).slice(0,48);
      const description=cleanLine(resolveText(raw.description,'zh')||'').slice(0,200);
      const script=typeof raw.script==='string'?raw.script.trim():'';
      if(!script||script.length>6000)throw new Error('插件清单有误 /dshGo/checks/'+i+'/script · 预览检查脚本不能为空且 ≤6000 字符。');
      if(UNSAFE_CHECK_SCRIPT_RE.test(script))throw new Error('插件清单有误 /dshGo/checks/'+i+'/script · 包含禁止的网络、桥接或动态执行调用。');
      checks.push({id,title,description,script});
    });
  }

  // 6. v2 packages（前端依赖提示）
  if(m.packages!==undefined){
    if(!Array.isArray(m.packages)||m.packages.length>8)throw new Error('插件清单有误 /dshGo/packages · 必须是数组且最多 8 项。');
    m.packages.forEach((raw,i)=>{
      if(!isPlainObject(raw)||typeof raw.name!=='string'||!raw.name.trim())
        throw new Error('插件清单有误 /dshGo/packages/'+i+' · 依赖项必须包含 name。');
      packages.push({
        name:cleanLine(raw.name).slice(0,80),
        version:typeof raw.version==='string'?cleanLine(raw.version).slice(0,32):'',
        globalName:typeof raw.globalName==='string'?cleanLine(raw.globalName).slice(0,48):'',
        note:typeof raw.note==='string'?cleanLine(raw.note).slice(0,160):''
      });
    });
  }

  // 7. v2 browserUse（浏览器自动化预设）
  if(m.browserUse!==undefined){
    if(!isPlainObject(m.browserUse))throw new Error('插件清单有误 /dshGo/browserUse · 必须是对象。');
    const validOps=new Set(['open','open_file','snapshot','click','fill','select','press','scroll','hover','wait','extract','back','forward']);
    const allowedActions=Array.isArray(m.browserUse.allowedActions)
      ? m.browserUse.allowedActions.filter(a=>typeof a==='string'&&validOps.has(a))
      : [];
    const presets=[];
    if(Array.isArray(m.browserUse.presets)){
      if(m.browserUse.presets.length>8)throw new Error('插件清单有误 /dshGo/browserUse/presets · 预设最多 8 项。');
      m.browserUse.presets.forEach((p,i)=>{
        if(!isPlainObject(p)||typeof p.id!=='string'||!ID.test(p.id))
          throw new Error('插件清单有误 /dshGo/browserUse/presets/'+i+' · 预设需要合法 id。');
        presets.push({
          id:p.id,
          label:cleanLine(resolveText(p.label,'zh')||p.id).slice(0,48),
          description:cleanLine(resolveText(p.description,'zh')||'').slice(0,160),
          url:safeHttpUrl(p.url),
          steps:Array.isArray(p.steps)?p.steps.slice(0,12).filter(s=>isPlainObject(s)&&typeof s.action==='string'&&validOps.has(s.action)):[]
        });
      });
    }
    browserUse={
      allowedActions,
      extractHint:typeof m.browserUse.extractHint==='string'?cleanLine(m.browserUse.extractHint).slice(0,240):'',
      presets
    };
  }

  const hasContribution=actions.length||slashCommands.length||skills.length||checks.length||packages.length||browserUse;
  if(!hasContribution)throw new Error('没有兼容的插件能力声明。请至少提供 actions、slashCommands、skills、checks、packages 或 browserUse。');

  const resolvedTitle=cleanLine(resolveText(m.title,'zh')||titleFromV1||pkg.name).slice(0,LIMITS.textChars.pluginTitle);
  const description=typeof pkg.description==='string'?cleanLine(pkg.description).slice(0,200):'';
  const summaryParts=[];
  if(actions.length)summaryParts.push(actions.map(a=>a.label).join('、'));
  if(skills.length)summaryParts.push('技能 '+skills.length+' 项');
  if(checks.length)summaryParts.push('审计 '+checks.length+' 项');
  if(browserUse)summaryParts.push('浏览器预设');
  return {
    info:{
      id:pkg.name,
      title:resolvedTitle,
      description:description||('InkBridge v2 · '+summaryParts.join(' · ')),
      version:pkg.version
    },
    actions,
    slashCommands,
    skills,
    checks,
    packages,
    browserUse,
    isBuiltin
  };
}

function compile(pkg,register){
  if(!isPlainObject(pkg?.dshGo))throw new Error('未找到 dshGo 插件声明。');
  const v=pkg.dshGo.v;
  if(v===2)return compileV2Extensions(pkg,Boolean(register));
  if(v!==PROTOCOL)throw new Error('插件需要不同版本的 DSH Go。');
  const {row,actions,slashCommands}=compileV1Contributes(pkg,register);
  if(!actions.length)throw new Error('没有兼容的插件动作。请使用带有静态 insert 或 toast 动作的 DSH Go 插件清单。');
  const description=typeof pkg.description==='string'?cleanLine(pkg.description).slice(0,200):'';
  return {
    info:{id:row.pkg,title:row.title,description:description||'DSH Go · '+actions.map(a=>a.label).join('、'),version:row.version},
    actions,
    slashCommands,
    skills:[],
    checks:[],
    packages:[],
    browserUse:null
  };
}

const autoCompactManifest={
  name:AUTO_COMPACT_PLUGIN_ID,
  version:'1.0.0',
  description:'满窗自动压缩较早历史为结构化摘要锚点，保留完整前缀以最大化 Prompt 缓存命中；支持 /compact 手动压缩。',
  dshGo:{
    v:1,
    title:{zh:'自动上下文压缩',en:'Auto Compact'},
    icon:'broom',
    contributes:{
      'composer.actions':[
        {id:'compact',label:{zh:'立即压缩上下文 (/compact)',en:'Compact Context'}}
      ]
    }
  }
};
function registerAutoCompact(ctx){
  ctx.inject(['dshGo'],({dshGo})=>{
    dshGo.on('compact',()=>({type:'compact'}));
  });
}

// 保持 pluginCatalog 为既有 6 个核心 DSH-Go 与课堂诊断插件（确保旧版单测与目录计数 100% 兼容）。
const coreBundled=[
  compile(autoCompactManifest,registerAutoCompact),
  compile({...toolbox,description:'DSH Go · 代码评审、交互回归和输入框字数统计。'},registerToolbox),
  compile({...quick,description:'DSH Go · 将总结对话的提示词插入输入框。'}),
  ...classroomChecks.map(({id,title,description,prompt})=>compile({
    name:id,version:'1.0.0',description,
    dshGo:{v:1,title,contributes:{'composer.actions':[{id:'audit',label:title,effect:{type:'insert',text:prompt}}]}}
  }))
];
const browserUseCompiled=compile(browserUseManifest,true);

const registry=new Map([
  ...coreBundled.map(entry=>[entry.info.id,entry]),
  [browserUseCompiled.info.id,browserUseCompiled]
]);

export const pluginCatalog=coreBundled.map(entry=>({...entry.info}));
export const communityPluginCatalog=buildCommunityCatalog({autoCompactManifest});
const communityById=new Map(communityPluginCatalog.map(entry=>[entry.id,entry]));

function sanitizeManifest(pkg){
  const {name,version,dshGo}=pkg;
  // 不保存外部包中的 scripts、main、bin、dependencies、仓库凭据或任意可执行字段。
  const manifest={name,version,dshGo};
  if(typeof pkg.description==='string')manifest.description=cleanLine(pkg.description).slice(0,200);
  return manifest;
}

function imported(raw,meta={}){
  const pkg=typeof raw==='string'?JSON.parse(raw):raw;
  if(!isPlainObject(pkg)||typeof pkg.name!=='string'||pkg.name.length>214||!PKG.test(pkg.name))
    throw new Error('请粘贴包含 name 和 dshGo 的 package.json。');
  if(registry.has(pkg.name))throw new Error('同名插件已在内置目录中，请从目录安装。');
  if(typeof pkg.version!=='string'||!/^[0-9A-Za-z.+-]{1,64}$/.test(pkg.version))
    throw new Error('插件需要有效的 version。');
  if(!isPlainObject(pkg.dshGo))throw new Error('未找到 dshGo 插件声明。');
  const manifest=sanitizeManifest(pkg);
  const entry=compile(manifest);
  const out={...entry.info,enabled:true,manifest};
  if(typeof meta.category==='string'&&meta.category.trim())out.category=cleanLine(meta.category).slice(0,32);
  if(typeof meta.author==='string'&&meta.author.trim())out.author=cleanLine(meta.author).slice(0,48);
  const src=safeHttpUrl(meta.sourceUrl);
  if(src)out.sourceUrl=src;
  if(meta.custom===true)out.custom=true;
  return out;
}

function installed(idOrJSON,meta={}){
  if(typeof idOrJSON==='string'){
    const text=idOrJSON.trim();
    if(!text)throw new Error('请粘贴 DSH Go 插件的 package.json。');
    const builtin=registry.get(text);
    if(builtin)return {...builtin.info,enabled:true};
    const community=communityById.get(text);
    if(community){
      return imported(community.manifest,{
        category:community.category,
        author:community.author,
        sourceUrl:community.sourceUrl,
        ...meta
      });
    }
    if(utf8Bytes(text)>MAX_MANIFEST_SOURCE)throw new Error('插件清单超过 96 KB。');
    try{return imported(text,meta);}
    catch(e){
      if(e instanceof SyntaxError)throw new Error('无法解析插件，请检查 package.json 格式。');
      throw e;
    }
  }
  if(isPlainObject(idOrJSON)){
    const text=JSON.stringify(idOrJSON);
    if(utf8Bytes(text)>MAX_MANIFEST_SOURCE)throw new Error('插件清单超过 96 KB。');
    return imported(idOrJSON,meta);
  }
  throw new Error('请粘贴 DSH Go 插件的 package.json。');
}

export function defaultPlugins(){
  return [
    ...pluginCatalog.map(p=>({...p,enabled:true})),
    {...browserUseCompiled.info,enabled:true}
  ];
}

export function restorePlugins(value){
  if(!Array.isArray(value))return defaultPlugins();
  const out=[];
  for(const stored of value){
    if(!isPlainObject(stored)||typeof stored.enabled!=='boolean')continue;
    try{
      const meta={
        category:stored.category,
        author:stored.author,
        sourceUrl:stored.sourceUrl,
        custom:stored.custom===true
      };
      const item=stored.manifest?imported(stored.manifest,meta):installed(stored.id,meta);
      if(stored.id!==item.id||out.some(p=>p.id===item.id))continue;
      if(utf8Bytes(JSON.stringify([...out,item]))>MAX_STORAGE)continue;
      out.push({...item,enabled:stored.enabled});
      if(out.length===MAX_PLUGINS)break;
    }catch{/* 单个旧清单失效不影响其他插件和模型偏好。 */}
  }
  return out;
}

export function installPlugin(plugins,idOrJSON){
  return installPluginFromManifest(plugins,idOrJSON);
}

export function installPluginFromManifest(plugins,rawOrObj,meta={}){
  const list=Array.isArray(plugins)?plugins:[];
  const item=installed(rawOrObj,meta);
  const existingIdx=list.findIndex(p=>p.id===item.id);
  if(existingIdx!==-1){
    if(meta?.replace===true&&!registry.has(item.id)){
      const next=list.map((p,i)=>i===existingIdx?{...item,enabled:p.enabled}:p);
      if(utf8Bytes(JSON.stringify(next))>MAX_STORAGE)throw new Error('插件空间不足，请先卸载不用的插件。');
      return next;
    }
    throw new Error('插件已安装。');
  }
  const next=[...list,item];
  if(next.length>MAX_PLUGINS||utf8Bytes(JSON.stringify(next))>MAX_STORAGE)
    throw new Error('插件空间不足，请先卸载不用的插件。');
  return next;
}

export function togglePlugin(plugins,id,enabled){
  return plugins.map(item=>item.id===id?{...item,enabled:enabled===true}:item);
}
export function removePlugin(plugins,id){return plugins.filter(item=>item.id!==id)}

function compileInstalled(item){
  const builtin=registry.get(item.id);
  if(builtin)return builtin;
  if(item.manifest)return compile(item.manifest);
  const community=communityById.get(item.id);
  if(community)return compile(community.manifest);
  return null;
}

function activeCompiled(plugins){
  if(!Array.isArray(plugins))return [];
  const out=[];
  for(const item of plugins){
    if(!item?.enabled)continue;
    try{
      const c=compileInstalled(item);
      if(c)out.push({item,compiled:c});
    }catch{/* 忽略损坏条目 */}
  }
  return out;
}

function activeActions(plugins){
  return activeCompiled(plugins).flatMap(({item,compiled})=>
    compiled.actions.map(a=>({...a,plugin:item.id,title:compiled.info.title}))
  );
}
export function pluginActions(plugins){
  return activeActions(plugins).map(({plugin,id,label,title})=>({plugin,id,label,title}));
}
export function invokePlugin(plugins,plugin,id,{draft='',sessionId=''}={}){
  const action=activeActions(plugins).find(a=>a.plugin===plugin&&a.id===id);
  if(!action)throw new Error('插件操作不存在或已停用。');
  const raw=action.run({sessionId,draft});
  // 受控内置动作（如 compact）仅允许本机内置插件触发，绝不开放给第三方导入清单。
  if(registry.has(plugin)&&raw?.type==='compact')return {type:'compact',...(typeof raw.focus==='string'?{focus:raw.focus.slice(0,600)}:{})};
  const result=normalize(raw,{panels:new Set()});
  const ok=registry.has(plugin)?allowedBuiltinEffect:allowedEffect;
  if(result.violation||result.effects.length!==1||!ok(result.effects[0]))
    throw new Error('插件没有返回可用的输入框动作。');
  return result.effects[0];
}

export function isAutoCompactPluginEnabled(plugins){
  if(!Array.isArray(plugins))return true;
  const entry=plugins.find(p=>p?.id===AUTO_COMPACT_PLUGIN_ID);
  return entry?entry.enabled!==false:true;
}

export function isBrowserUsePluginEnabled(plugins){
  if(!Array.isArray(plugins))return true;
  const entry=plugins.find(p=>p?.id===BROWSER_USE_PLUGIN_ID);
  return entry?entry.enabled!==false:false;
}

export function pluginChecks(plugins){
  if(!Array.isArray(plugins))return [];
  const out=[];
  const seen=new Set();
  // 1. 保持既有内置课堂诊断脚本（按注册顺序）
  for(const c of classroomChecks){
    if(plugins.some(p=>p.enabled&&p.id===c.id)){
      seen.add(c.id);
      out.push({id:c.id,title:c.title,description:c.description,script:c.script});
    }
  }
  // 2. 收集已启用的 v2 插件安全审计脚本（经静态白名单校验，仅交给隔离预览执行）
  for(const {item,compiled} of activeCompiled(plugins)){
    for(const chk of compiled.checks||[]){
      if(seen.has(chk.id))continue;
      seen.add(chk.id);
      out.push({id:chk.id,plugin:item.id,title:chk.title,description:chk.description,script:chk.script});
    }
  }
  return out;
}

export function pluginSkills(plugins){
  const out=[];
  const seen=new Set();
  for(const {item,compiled} of activeCompiled(plugins)){
    for(const sk of compiled.skills||[]){
      const key=item.id+':'+sk.id;
      if(seen.has(key))continue;
      seen.add(key);
      out.push({
        id:sk.id,
        plugin:item.id,
        pluginTitle:compiled.info.title,
        title:sk.title||sk.id,
        description:sk.description,
        body:sk.body,
        ...(compiled.packages?.length?{packages:compiled.packages}:{}),
        ...(compiled.browserUse?{browserUse:compiled.browserUse}:{})
      });
    }
  }
  return out;
}

export function pluginSlashItems(plugins){
  const out=[];
  const seen=new Set();
  for(const {item,compiled} of activeCompiled(plugins)){
    for(const cmd of compiled.slashCommands||[]){
      const key=item.id+':'+cmd.name;
      if(seen.has(key))continue;
      seen.add(key);
      out.push({
        id:cmd.id,
        command:'/'+cmd.name,
        name:cmd.name,
        plugin:item.id,
        pluginTitle:compiled.info.title,
        label:cmd.label,
        description:cmd.description,
        hint:cmd.hint||'',
        effectType:cmd.effect?.type||'insert',
        insertText:cmd.effect?.type==='insert'?cmd.effect.text:''
      });
    }
  }
  return out;
}

export function searchPluginCommunity(query='',installedPlugins=[]){
  const installedMap=new Map((Array.isArray(installedPlugins)?installedPlugins:[]).map(p=>[p.id,p]));
  let text='';
  let category='';
  let tag='';
  if(typeof query==='string'){
    text=query.trim().toLowerCase();
  }else if(isPlainObject(query)){
    text=String(query.query||query.q||'').trim().toLowerCase();
    category=String(query.category||'').trim();
    tag=String(query.tag||'').trim().toLowerCase();
  }
  if(category==='全部')category='';
  const tokens=text?text.split(/\s+/).filter(Boolean):[];

  return communityPluginCatalog
    .filter(entry=>{
      if(category&&entry.category!==category)return false;
      if(tag&&!entry.tags.some(t=>t.toLowerCase()===tag))return false;
      if(!tokens.length)return true;
      const hay=[
        entry.id,entry.title,entry.category,entry.author,entry.description,
        ...(entry.tags||[]),...(entry.capabilities||[])
      ].join(' ').toLowerCase();
      return tokens.every(tok=>hay.includes(tok));
    })
    .map(entry=>{
      const inst=installedMap.get(entry.id);
      return {
        ...entry,
        installed:Boolean(inst),
        enabled:inst?inst.enabled===true:false
      };
    });
}

function slugifyPluginId(raw,title){
  const src=String(raw||'').trim().toLowerCase();
  if(src&&PKG.test(src))return src;
  const cleaned=src.replace(/[^a-z0-9._-]+/g,'-').replace(/^[^a-z0-9]+|[-._]+$/g,'').slice(0,48);
  if(cleaned&&PKG.test(cleaned))return cleaned;
  const fromTitle=String(title||'').toLowerCase().replace(/[^a-z0-9]+/g,'-').replace(/^-+|-+$/g,'').slice(0,28);
  let hash=0;
  for(const ch of String(title||raw||'plugin'))hash=(hash*31+ch.charCodeAt(0))>>>0;
  const suffix=hash.toString(36).slice(0,6);
  return 'custom-'+(fromTitle?fromTitle+'-':'')+suffix;
}

export function createCustomPlugin(spec={}){
  if(!isPlainObject(spec))throw new Error('请提供有效的自定义插件配置对象。');
  const title=cleanLine(String(spec.title||'')).slice(0,LIMITS.textChars.pluginTitle);
  if(!title)throw new Error('自定义插件需要填写标题（title）。');
  const id=slugifyPluginId(spec.id||spec.name,title);
  if(registry.has(id))throw new Error('插件 ID 与内置插件冲突，请换一个名称。');
  const version=typeof spec.version==='string'&&/^[0-9A-Za-z.+-]{1,64}$/.test(spec.version.trim())
    ? spec.version.trim() : '1.0.0';
  const description=cleanLine(String(spec.description||'')).slice(0,200);
  const dshGo={v:2,title:{zh:title}};

  if(Array.isArray(spec.actions)&&spec.actions.length){
    dshGo.actions=spec.actions.map((a,idx)=>{
      const aid=typeof a?.id==='string'&&ID.test(a.id)?a.id:'action-'+(idx+1);
      const label=cleanLine(String(a?.label||a?.title||('动作 '+(idx+1)))).slice(0,40);
      const effect=isPlainObject(a?.effect)
        ? a.effect
        : {type:a?.type==='toast'?'toast':'insert',text:String(a?.text||a?.prompt||'')};
      return {id:aid,label,effect};
    });
  }
  if(Array.isArray(spec.slashCommands)&&spec.slashCommands.length){
    dshGo.slashCommands=spec.slashCommands;
  }
  if(Array.isArray(spec.skills)&&spec.skills.length){
    dshGo.skills=spec.skills;
  }
  if(Array.isArray(spec.checks)&&spec.checks.length){
    dshGo.checks=spec.checks;
  }
  if(Array.isArray(spec.packages)&&spec.packages.length){
    dshGo.packages=spec.packages;
  }
  if(isPlainObject(spec.browserUse)){
    dshGo.browserUse=spec.browserUse;
  }
  // 若仅给了 prompt 字段，自动生成默认插入动作方便一键使用
  if(!dshGo.actions&&!dshGo.slashCommands&&!dshGo.skills&&!dshGo.checks&&!dshGo.packages&&!dshGo.browserUse&&typeof spec.prompt==='string'&&spec.prompt.trim()){
    dshGo.actions=[{id:'run',label:title.slice(0,20),effect:{type:'insert',text:spec.prompt.trim()}}];
  }

  const manifest={name:id,version,description:description||('自定义插件 · '+title),dshGo};
  return imported(manifest,{
    category:spec.category||'自定义插件',
    author:spec.author||'本机自定义',
    sourceUrl:spec.sourceUrl,
    custom:true
  });
}
