import { $, box, el, btn, empty, heading, icon, dateText } from './ui.js';
import { base, active } from './revisions.js';
import { differences } from './edits.js';
import { missingImages, assetToken } from './project.js';

function mediaChanges(before,now){
  const old=new Map(before.assets.map(a=>[a.id,a]));
  const result=[];
  for (const a of now.assets) {
    const prev=old.get(a.id);
    if(!prev) result.push('新增素材　'+a.name);
    else if(prev.url!==a.url||prev.name!==a.name) result.push('替换素材　'+prev.name+' → '+a.name);
    old.delete(a.id);
  }
  for(const a of old.values()) result.push('移除素材　'+a.name);
  return result;
}

export function showChanges(book) {
  const holder=$('changes');
  holder.replaceChildren();
  const before=book.pending?base(book):book.versions.at(-2)?.project;
  if(!before) {
    holder.append(empty('diff','还没有改动','修改课件后，这里会列出每处新增、移除和换图。'));
    return;
  }
  const current=active(book);
  const {added,removed,segments,clipped}=differences(before.source,current.source);
  const assets=mediaChanges(before,current);
  holder.append(heading(book.pending?.chatID?'正在修改':book.pending?'待确认的改动':'最近一次改动',book.pending?.chatID?'助手会自动保存改动。':book.pending?'当前预览展示候选版本。放弃后可回到上次确认的内容。':'比较最近两个已保存的版本。'),
    box('diff-labels',el('span','badge green','+ '+added+' 行'),el('span','badge red','− '+removed+' 行'),el('span','badge grey',assets.length+' 项素材变化')));
  if(clipped)holder.append(el('p','notice','改动较多，以下仅显示部分内容。请切到源码查看完整结果。'));
  for (const line of assets)holder.append(el('div','note-line',line));
  for (const part of segments) {
    const list=el('div','diff '+part.kind);
    part.lines.forEach((s,i)=>list.append(box('diff-line',el('span','line-num',(part.kind==='add'?'+ ':'− ')+(part.start+i)),el('code','',s||' '))));
    holder.append(list);
  }
}

export function showAssets(book, api) {
  const doc=active(book), holder=$('assets'), missing=missingImages(doc);
  holder.replaceChildren(heading('课件素材','素材保存在副本里。替换后，引用它的地方会一起更新。',
    btn('添加图片',api.add,'primary','plus')));
  if(missing.length){
    const issue=box('notice',el('h3','','有 '+missing.length+' 张本地图片需要补齐'),
      el('p','',missing.slice(0,10).join('、')), btn('选择同名图片',api.attach,'secondary','folder'));
    holder.append(issue);
  }
  for(const warning of doc.warnings.slice(0,6)){
    if (!warning.startsWith('尚未嵌入的本地图片'))holder.append(el('p','notice',warning));
  }
  if (!doc.assets.length) {
    holder.append(empty('image','添加一张本地图片','选好图片后，可以把它交给助手放进课件，也可以直接在源码中插入。'));
    return;
  }
  const grid=el('div','asset-grid');
  for(const a of doc.assets) {
    const token=assetToken(a.id);
    const picture=a.mime.startsWith('image/');
    const thumb=box('thumb');
    if(picture) {
      const img=el('img');img.src=a.url;img.alt=a.name;img.loading='lazy';thumb.append(img);
    } else thumb.append(icon('document'));
    const name=el('strong','truncate',a.name);
    name.title=a.name;
    const buttons=box('asset-controls');
    if(picture) buttons.append(btn('替换',()=>api.replace(a.id),'secondary mini'),
      btn('让助手使用',()=>api.mention(a),'secondary mini'),btn('插入',()=>api.insert(a),'quiet mini'));
    const used = new RegExp(token+'(?![0-9])').test(doc.source);
    grid.append(box('asset', thumb,name,el('div','tiny',token+' · '+(used?'已引用':'待使用')),buttons));
  }
  holder.append(grid);
}

// 所有标识和样式均来自不可信课件，只经 el 的 textContent 展示。
function elementDetails(info) {
  const name=node=>(node.tag||'元素')+(node.id?'#'+node.id:'')+
    (node.classes||[]).map(cls=>'.'+cls).join('');
  const details=el('details','element-info'), metrics=el('dl','element-metrics');
  const row=(label,value)=>metrics.append(el('dt','',label),el('dd','',value));
  const state=[info.visible?'视口内可见':'当前不可见'];
  if(info.disabled)state.push('已禁用');
  if(typeof info.checked==='boolean')state.push(info.checked?'已选中':'未选中');
  row('元素',name(info));
  row('状态',state.join(' · '));
  if(info.centerCoveredBy)row('中心遮挡',name(info.centerCoveredBy));
  const {x,y,width,height}=info.rect;
  row('视口坐标',`x ${x} px · y ${y} px`);
  row('外框尺寸',`${width} × ${height} px`);
  row('内部尺寸',`${info.clientWidth} × ${info.clientHeight} px`);
  row('滚动区域',`${info.scrollWidth} × ${info.scrollHeight} px`);
  const children=(info.children||[]).map(name);
  if(info.childCount>children.length)children.push('…');
  row('子元素',[`${info.childCount} 个`,...children].join(' · '));
  details.append(el('summary','','元素布局与样式'),metrics);
  const styles=el('dl','element-styles');
  for(const [key,value] of Object.entries(info.style||{})){
    if(!value)continue;
    const property=key.replace(/[A-Z]/g,c=>'-'+c.toLowerCase());
    styles.append(box('',el('dt','',property),el('dd','',value)));
  }
  if(styles.childElementCount)details.append(styles);
  return details;
}

export function showChecks(reports, api){
  const holder=$('checks');
  holder.replaceChildren(heading('页面检查','在独立窗口内加载当前副本，检查脚本、图片和布局。不会改变你正在看的那一页。'));
  const controls=box('controls',
    btn('横屏 1194 × 834',()=>api.test('landscape'),'secondary'),
    btn('竖屏 768 × 1024',()=>api.test('portrait'),'secondary'),
    btn('投影 1920 × 1080',()=>api.test('projection'),'secondary'),
    btn('横竖屏都检查',()=>api.test('both'),'primary','play'));
  holder.append(controls);
  if(!reports.length) {
    holder.append(empty('check','准备检查','点击上方按钮运行。助手测试按钮或文字时，操作结果也会显示在这里。'));
    return;
  }
  for(const result of reports){
    const errors=result.errors||[],warnings=result.warnings||[],visualIssues=result.visualIssues||[];
    const visualFailed=result.visualOk===false;
    const passed=result.ok&&!visualFailed;
    const label=!result.ok?'检查未通过':visualFailed?'视觉待修':warnings.length?'有提醒':'检查通过';
    const badgeCls=!result.ok?'red':visualFailed?'red':warnings.length?'amber':'green';
    const status=box('report-title',el('strong','',result.width?`${result.width} × ${result.height}`:'页面加载'),
      el('span','badge '+badgeCls,label));
    const r=box('report',status,el('div','subtle',result.title||'未设置页面标题'));
    const counts=result.structure;
    if(counts) {
      const details=[];
      for (const [k,v] of [['slides','页'],['buttons','个按钮'],['images','张图片'],['svg','个 SVG']]) {
        if(Number.isInteger(counts[k])&&counts[k]) details.push(counts[k]+' '+v);
      }
      if(details.length)r.append(el('p','tiny',details.join('　·　')));
    }
    for(const c of result.checks || []) {
      r.append(box('line-item '+(c.ok?'ok':'error'),icon(c.ok?'tick':'warning'),el('span','',c.detail)));
      if(c.output!=null){
        const d=el('details','diagnostic');
        d.append(el('summary','','查看返回值'),el('pre','',typeof c.output==='string'?c.output:JSON.stringify(c.output,null,2)));
        r.append(d);
      }
      if(c.element?.rect)r.append(elementDetails(c.element));
    }
    for(const msg of errors) r.append(box('line-item error',icon('warning'),el('span','',msg)));
    for(const msg of visualIssues) r.append(box('line-item error',icon('warning'),el('span','','视觉阻断：'+msg)));
    const visualWarnings=result.visualWarnings||[];
    for(const msg of visualWarnings) r.append(box('line-item warn',icon('warning'),el('span','','视觉提醒：'+msg)));
    for(const msg of warnings) {
      if(!visualIssues.includes(msg)&&!visualWarnings.includes(msg)) r.append(box('line-item warn',icon('warning'),el('span','',msg)));
    }
    if(typeof result.screenshot==='string'&&result.screenshot.startsWith('data:image/')){
      const img=el('img','check-shot');img.src=result.screenshot;img.alt='页面检查渲染截图';
      r.append(img);
    }
    if(!passed||warnings.length)r.append(btn('让助手处理',()=>api.fix(result),'secondary mini','stars'));
    holder.append(r);
  }
  holder.append(el('p','tiny','离线预览会限制外部链接、联网资源和弹窗，导出 HTML 后运行环境可能不同。'));
}

export function historyRows(book, load) {
  return [...book.versions].reverse().map((v,i)=>{
    const title = box('two-lines',el('strong','',v.label),el('span','tiny',dateText(v.at)+' · '+v.project.assets.length+' 项素材'));
    return box('record',el('span','badge grey','v'+v.n),title,
      i===0?el('span','badge green','当前'):btn('预览此版',()=>load(v.n),'secondary mini','undo'));
  });
}
