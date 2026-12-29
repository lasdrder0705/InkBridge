import { test } from 'node:test';
import assert from 'node:assert/strict';
import vm from 'node:vm';
import {
  defaultPlugins, installPlugin, invokePlugin, pluginActions, pluginCatalog, pluginChecks,
  removePlugin, restorePlugins, togglePlugin
} from '../src/dsh-plugins/index.js';

const toolbox='dsh-go-example-toolbox';
const quick='dsh-go-example-quick';
const example=(data={})=>JSON.stringify({
  name:'@lessons/sketch',version:'1.1.0',
  dshGo:{v:1,title:{zh:'几何',en:'Geometry'},contributes:{
    'composer.actions':[{id:'circle',label:{en:'Circle',zh:'圆'},effect:{type:'insert',text:'请绘制圆。'}}],
    'composer.commands':[{id:'radius',name:'radius',label:'半径',description:'画出半径',effect:{type:'insert',text:'并绘制半径。'}}],
    'emptyState.starters':[{id:'help',title:'帮助',effect:{type:'toast',text:'先点击标题。'}}]
  }},...data
});

test('已移植的 DSH Go 工具箱执行真实的 panel action 与输入框处理器',()=>{
  const p=defaultPlugins();
  assert.equal(pluginCatalog.length,6);
  const action=pluginActions(p).find(a=>a.label==='代码评审');
  assert.equal(action.plugin,toolbox);
  assert.deepEqual(invokePlugin(p,toolbox,action.id),{type:'insert',text:'评审这段改动，先说风险最高的问题。'});
  assert.deepEqual(invokePlugin(p,toolbox,'count',{draft:'圆📚'}),{type:'toast',text:'输入框里有 2 个字'});
  assert.equal(invokePlugin(p,quick,'summarize').type,'insert');
  assert.deepEqual(invokePlugin(p,'inkbridge-auto-compact','compact'),{type:'compact'});
});

test('开关和卸载状态跨 JSON 存储保留，悬留按钮不能调用被停用的插件',()=>{
  let p=togglePlugin(defaultPlugins(),toolbox,false);
  p=removePlugin(p,quick);
  p=restorePlugins(JSON.parse(JSON.stringify(p)));
  assert(!pluginActions(p).some(a=>[toolbox,quick].includes(a.plugin)));
  assert.throws(()=>invokePlugin(p,toolbox,'count'),/停用/);
  p=installPlugin(p,quick);
  assert.throws(()=>installPlugin(p,quick),/已安装/);
  assert(invokePlugin(p,quick,'summarize').text.includes('总结'));
  assert.deepEqual(restorePlugins([]),[]);
});

test('原生 DSH Go v1 和 v1.5 清单可以安装、按语言选择标签、执行、卸载',()=>{
  const p=installPlugin([],example({scripts:{prepare:'unused'},main:'ignored.js'}));
  assert.equal(p[0].title,'几何');
  assert(!JSON.stringify(p).includes('ignored.js'));
  assert.deepEqual(pluginActions(p).map(x=>x.label).sort(),['圆','帮助','半径'].sort());
  const restored=restorePlugins(JSON.parse(JSON.stringify(p)));
  assert.equal(invokePlugin(restored,p[0].id,'circle').text,'请绘制圆。');
  assert.equal(invokePlugin(restored,p[0].id,'radius').text,'并绘制半径。');
  assert.equal(invokePlugin(restored,p[0].id,'help').type,'toast');
  assert.deepEqual(removePlugin(restored,p[0].id),[]);
});

test('无可用处理器、请求权限命令、超额及重名清单会被拒绝',()=>{
  const one=(effect)=>example({dshGo:{v:1,contributes:{'composer.actions':[{id:'x',label:'新',effect}]}}});
  assert.throws(()=>installPlugin([],one()),/没有兼容/);
  assert.throws(()=>installPlugin([],one({type:'command',name:'permission'})),/清单有误/);
  assert.throws(()=>installPlugin([],one({type:'insert',text:'x'.repeat(2001)})),/清单有误/);
  assert.throws(()=>installPlugin([],example({name:toolbox})),/内置目录/);
  assert.throws(()=>installPlugin([],example({dshGo:{v:10,contributes:{}}})),/版本/);
  assert.throws(()=>installPlugin([],example({dshGo:{v:1,contributes:{'composer.actions':[
    {id:'x',label:'x',effect:{type:'toast',text:'hello'}},{id:'x',label:'y'}
  ]}}})),/重复/);
  const p=installPlugin([],example({script:'not-run'}));
  assert.deepEqual(pluginChecks(p),[]);
});

test('插件诊断脚本来自内置目录，只在预览中检查当前页面，停用即撤销工具',()=>{
  const p=defaultPlugins();
  const both=pluginChecks(p);
  assert.equal(both.length,3);
  const node={
    id:'nav',localName:'button',tagName:'BUTTON',textContent:'翻页 2^n',
    closest:()=>null,contains:el=>el===node,getAttribute:()=>null,
    getBoundingClientRect:()=>({x:995,y:20,left:995,top:20,right:1020,bottom:36,width:25,height:16})
  };
  const sandbox={innerWidth:1000,innerHeight:700,getComputedStyle:()=>({visibility:'visible',opacity:'1',fontSize:'14px'}),
    document:{querySelectorAll:()=>[node],documentElement:{scrollWidth:1020},elementFromPoint:()=>({localName:'div',id:'cover'})}};
  for(const {id,script} of both){
    const inspect=()=>vm.runInNewContext('(function(){'+script+'})()',sandbox);
    const result=inspect();
    assert.equal(result.ok,false);
    assert.equal(result.issues[0].id,'nav');
    const pattern=id==='inkbridge-projection'?/横向越界/:id==='inkbridge-interaction'?/中心被覆盖/:/ASCII/;
    assert.match(result.issues[0].reason.join(' '),pattern);
    assert(!pluginChecks(togglePlugin(p,id,false)).some(c=>c.id===id));
    assert(!pluginChecks(removePlugin(p,id)).some(c=>c.id===id));
  }
});
