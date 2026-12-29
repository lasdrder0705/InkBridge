// DSH Go 插件的课件宿主。只有打包进应用的处理器可以注册。导入的 package.json
// 是数据，永不解析 main、执行安装脚本，或取得带有原生消息桥的编辑器窗口。
import {parseManifest,renderPlugin} from './bridge/manifest.js';
import {normalize} from './bridge/effects.js';
import {PKG,PROTOCOL} from './bridge/limits.js';
import {V15_ACTION_SURFACES} from './bridge/surfaces-v15.js';
import {cleanLine,isPlainObject,matchesBackend,utf8Bytes} from './bridge/util.js';
import toolbox from './toolbox.json' with {type:'json'};
import quick from './quick.json' with {type:'json'};
import {apply as registerToolbox} from './toolbox.js';
import {classroomChecks} from './checks.js';

export const AUTO_COMPACT_PLUGIN_ID='inkbridge-auto-compact';
const surfaces=['composer.actions','composer.tools','session.actions',...V15_ACTION_SURFACES];
// 兼容的 DSH Go 版本取自迁入 SDK 同一提交的 app/pubspec.yaml。
const caps={versions:[PROTOCOL],app:'2.3.3',locale:'zh',surfaces,features:[]};
const MAX_PLUGINS=20;
const MAX_MANIFEST_SOURCE=64*1024;
const MAX_STORAGE=64*1024;
const allowedEffect=e=>e?.type==='insert'||e?.type==='toast';
const allowedBuiltinEffect=e=>allowedEffect(e)||e?.type==='compact';

function compile(pkg, register){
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
  for(const surface of surfaces){
    for(const item of row.contributes[surface]||[]){
      const original=pkg.dshGo.contributes[surface][parsed.rawIndex.get(item.id)];
      if(!item.ready||!matchesBackend(item.backends,'dsh')||original.requires?.length)continue;
      const label=item.label||item.title;
      const effects=item.effect;
      if(effects?.length===1&&effects[0].type==='open'){
        // 工具箱的模板列表直接放入工坊的插件菜单，保留原插件的 action 和 args。
        const panel=panels.get(effects[0].page.slice('panel:'.length));
        if(panel?.view?.type!=='list')continue;
        panel.view.items.forEach(({title,action},i)=>{
          const fn=panel.actions[action.id];
          if(typeof fn==='function')actions.push({id:item.id+':'+i,label:title,
            run:scope=>fn(scope,{value:action.args,locale:caps.locale})});
        });
      }else if(effects?.length===1&&allowedEffect(effects[0])){
        actions.push({id:item.id,label,run:()=>effects[0]});
      }else if(handlers.has(item.id)){
        actions.push({id:item.id,label,run:scope=>handlers.get(item.id)(scope,{locale:caps.locale})});
      }
    }
  }
  if(!actions.length)throw new Error('没有兼容的插件动作。请使用带有静态 insert 或 toast 动作的 DSH Go 插件清单。');
  const description=typeof pkg.description==='string'?cleanLine(pkg.description).slice(0,200):'';
  return {info:{id:row.pkg,title:row.title,description:description||'DSH Go · '+actions.map(a=>a.label).join('、'),version:row.version},actions};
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

const bundled=[
  compile(autoCompactManifest,registerAutoCompact),
  compile({...toolbox,description:'DSH Go · 代码评审、交互回归和输入框字数统计。'},registerToolbox),
  compile({...quick,description:'DSH Go · 将总结对话的提示词插入输入框。'}),
  ...classroomChecks.map(({id,title,description,prompt})=>compile({
    name:id,version:'1.0.0',description,
    dshGo:{v:1,title,contributes:{'composer.actions':[{id:'audit',label:title,effect:{type:'insert',text:prompt}}]}}
  }))
];
const registry=new Map(bundled.map(entry=>[entry.info.id,entry]));
export const pluginCatalog=bundled.map(entry=>({...entry.info}));

function imported(raw){
  const pkg=typeof raw==='string'?JSON.parse(raw):raw;
  if(!isPlainObject(pkg)||typeof pkg.name!=='string'||pkg.name.length>214||!PKG.test(pkg.name))
    throw new Error('请粘贴包含 name 和 dshGo 的 package.json。');
  if(registry.has(pkg.name))throw new Error('同名插件已在内置目录中，请从目录安装。');
  if(typeof pkg.version!=='string'||!/^[0-9A-Za-z.+-]{1,64}$/.test(pkg.version))
    throw new Error('插件需要有效的 version。');
  if(!isPlainObject(pkg.dshGo))throw new Error('未找到 dshGo 插件声明。');
  const {name,version,dshGo}=pkg;
  // 不保存外部包中的脚本、依赖项、仓库地址或自定义凭据字段。
  const manifest={name,version,dshGo};
  if(typeof pkg.description==='string')manifest.description=cleanLine(pkg.description).slice(0,200);
  const entry=compile(manifest);
  return {...entry.info,enabled:true,manifest};
}

function installed(idOrJSON){
  if(typeof idOrJSON!=='string'||!idOrJSON.trim())throw new Error('请粘贴 DSH Go 插件的 package.json。');
  const text=idOrJSON.trim();
  const builtin=registry.get(text);
  if(builtin)return {...builtin.info,enabled:true};
  if(utf8Bytes(text)>MAX_MANIFEST_SOURCE)throw new Error('插件清单超过 64 KB。');
  try{return imported(text)}
  catch(e){
    if(e instanceof SyntaxError)throw new Error('无法解析插件，请检查 package.json 格式。');
    throw e;
  }
}

export function defaultPlugins(){return pluginCatalog.map(p=>({...p,enabled:true}))}
export function restorePlugins(value){
  if(!Array.isArray(value))return defaultPlugins();
  const out=[];
  for(const stored of value){
    if(!isPlainObject(stored)||typeof stored.enabled!=='boolean')continue;
    try{
      const item=stored.manifest?imported(stored.manifest):installed(stored.id);
      if(stored.id!==item.id||out.some(p=>p.id===item.id))continue;
      if(utf8Bytes(JSON.stringify([...out,item]))>MAX_STORAGE)continue;
      out.push({...item,enabled:stored.enabled});
      if(out.length===MAX_PLUGINS)break;
    }catch{/* 单个旧清单失效不影响其他插件和模型偏好。 */}
  }
  return out;
}
export function installPlugin(plugins,idOrJSON){
  const item=installed(idOrJSON);
  if(plugins.some(p=>p.id===item.id))throw new Error('插件已安装。');
  const next=[...plugins,item];
  if(next.length>MAX_PLUGINS||utf8Bytes(JSON.stringify(next))>MAX_STORAGE)
    throw new Error('插件空间不足，请先卸载不用的插件。');
  return next;
}
export function togglePlugin(plugins,id,enabled){
  return plugins.map(item=>item.id===id?{...item,enabled:enabled===true}:item);
}
export function removePlugin(plugins,id){return plugins.filter(p=>p.id!==id)}

function activeActions(plugins){
  return plugins.filter(item=>item.enabled).flatMap(item=>{
    const compiled=registry.get(item.id)??compile(item.manifest);
    return compiled.actions.map(a=>({...a,plugin:item.id,title:compiled.info.title}));
  });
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
  return entry ? entry.enabled!==false : true;
}
export function pluginChecks(plugins){
  // 预览脚本来自当前应用内置的列表，绝不执行外部清单或偏好里夹带的脚本。
  return classroomChecks.filter(c=>plugins.some(p=>p.enabled&&p.id===c.id))
    .map(({id,title,description,script})=>({id,title,description,script}));
}
