import {native} from './bridge.js';
import {el,btn,box,input,field,toast,showError,$,icon} from './ui.js';
import {addImage,assetToken} from './project.js';
import {publicLink} from './sources.js';
import {limit} from './edits.js';

const attachmentName=t=>({point:'点选',lasso:'圈选',image:'图片',page:'网页',code:'源码',link:'链接',file:'文件'}[t]||'引用');
export function createAttachments(api) {
  let items=[],picking='',serial=0;
  const draw=()=>api.changed();
  function updatePick(){
    for(const [action,type] of [['pickElement','point'],['circleElement','lasso']]){
      for(const button of document.querySelectorAll('[data-do="'+action+'"]'))button.setAttribute('aria-pressed',String(picking===type));
    }
  }
  function append(rows){
    if(items.length+rows.length>12)throw new Error('本次任务最多引用 12 项，请先移除部分附件。');
    if([...items,...rows].filter(a=>a.type==='image').length>8)throw new Error('每次最多添加 8 张图片。');
    items=[...items,...rows];draw();
  }
  function clear(){
    items=[];serial++;picking='';updatePick();draw();
  }
  function detachProject(){
    // A version switch invalidates positional references, but leaves new uploads and web quotes intact.
    items=items.filter(item=>['page','link'].includes(item.type)||item.type==='image'&&item.bytes);
    stopPick().catch(showError);draw();
  }
  function attachFiles(entries){
    if(!Array.isArray(entries)||!entries.length)return;
    const normalized=entries.map(e=>({
      type:'file',
      label:limit(e.name||e.path||'工程文件',64),
      path:e.path||e.name||'',
      name:e.name||e.path||'',
      mime:e.mime||'',
      category:e.category||'document',
      summary:limit(e.summary||'',220),
      excerpt:limit(e.excerpt||'',3200),
      ...(e.token?{token:e.token}:{})
    }));
    const space=Math.max(0,12-items.length);
    if(space>0)append(normalized.slice(0,space));
  }
  function remove(item){items=items.filter(i=>item!==i);draw()}
  function inspect(item) {
    const nodes=[];
    if(item.thumbnail) {
      const img=el('img','attachment-preview');
      img.alt=item.label;img.src=item.thumbnail;nodes.push(img);
    }
    nodes.push(el('p','dialog-text',item.label));
    if(item.summary)nodes.push(el('p','tiny',item.summary));
    if(item.elements?.length)for(const part of item.elements){
      nodes.push(box('two-lines',el('code','',limit(part.selector,260)),el('span','tiny',limit(part.text,240))));
    }
    if(item.url)nodes.push(el('p','tiny',item.url));
    if(item.excerpt)nodes.push(el('pre','quoted-text',item.excerpt));
    if(item.thumbnail)nodes.push(el('p','tiny',api.config()?.vision?'发送时会附带这张缩略图。可在「上下文」中关闭视觉输入。':'当前仅提供位置或素材编号，不发送图像内容。'));
    const actions=[btn('移除',()=>{api.close();remove(item)},'danger-link'),el('div','spacer')];
    if(item.url)actions.push(btn('浏览器打开',async()=>{api.close();await api.browse(item.url)}));
    actions.push(btn('完成',api.close,'primary'));
    api.modal(attachmentName(item.type)+'引用',nodes,actions,true);
  }
  function render(){
    const box=$('attachments');
    box.hidden=!items.length;
    box.replaceChildren();
    for(const item of items){
      const chip=el('div','item-chip');
      const b=btn('',()=>inspect(item),'chip-label');
      b.title=item.label;
      if(item.thumbnail){
        const img=el('img','chip-image');
        img.src=item.thumbnail;img.alt='';b.append(img);
      }else b.append(icon(({page:'globe',link:'link',code:'code',file:'folder'})[item.type]||'document'));
      b.append(el('span','',limit(item.label,32)));
      const cross=btn('',()=>remove(item),'icon-button chip-remove','close');
      cross.title='移除 '+item.label;cross.setAttribute('aria-label',cross.title);
      chip.append(b,cross);box.append(chip);
    }
  }
  async function stopPick(){
    if(!picking)return;
    serial++;picking='';updatePick();
    await native('pick',{mode:'cancel'});
  }
  async function select(mode){
    if(api.busy()==='file')api.noBusy();
    if(picking===mode){await stopPick();return}
    await stopPick();
    api.close();
    const token=++serial;
    const doc=await api.showPreview();
    if(!doc||token!==serial||api.busy()==='file')return;
    picking=mode;updatePick();
    toast(mode==='point'?'点一下预览中的内容。再按点选键可取消。':'圈住要修改的区域，抬笔完成。再按圈选键可取消。');
    try {
      const result=await native('pick',{mode});
      if(token!==serial||result.cancelled||api.current()!==doc||api.busy()==='file')return;
      if(!result.rect||!Array.isArray(result.elements))throw new Error('没有选中内容，请在预览中重试。');
      const name=(result.page>0?'第 '+result.page+' 页 · ':'')+attachmentName(mode)+' · '+
        limit(result.selected || result.elements[0]?.text || result.elements[0]?.tag || '局部区域',42);
      append([{...result,type:mode,label:name}]);
      $('toast').hidden=true;
      api.focus();
    } finally {if(token===serial){picking='';updatePick()}}
  }
  function quoteCode(){
    if(api.busy()==='file')api.noBusy();
    const t=$('code');
    const start=t.selectionStart,end=t.selectionEnd;
    if(end<=start){t.focus();toast('先选中一段源码，再点引用。');return}
    if(end-start>12000)throw new Error('一次最多引用 12,000 个字符，请缩小选择范围。');
    const line=pos=>(t.value.slice(0,pos).match(/\n/g)?.length||0)+1;
    const from=line(start),to=line(end-1);
    append([{type:'code',start,end,excerpt:t.value.slice(start,end),label:'源码 · 第 '+from+(from===to?'':'–'+to)+' 行'}]);
    api.focus();
  }
  function linkDialog(initial=''){
    if(api.busy()==='file')api.noBusy();
    const address=input(initial,'https://…','url');
    const title=input('','可选，便于区分资料');title.maxLength=100;
    address.id='link-input';address.maxLength=3072;
    function save(){
      const url=publicLink(address.value);
      append([{type:'link',url,label:title.value.trim()||new URL(url).hostname}]);
      api.close();api.focus();
    }
    address.onkeydown=e=>{if(e.key==='Enter'&&!e.isComposing){e.preventDefault();try{save()}catch(err){showError(err)}}};
    api.modal('添加链接',[
      field('公开网址',address),field('备注',title),
      el('p','tiny','发送后模型可以看到网址。只有开启本轮联网，助手才可以读取网页。请勿添加含个人凭据的链接。')
    ],[btn('取消',api.close),btn('添加链接',save,'primary','plus')]);
    address.focus();
  }
  function quotePage(page){
    const url=publicLink(page.url);
    const excerpt=el('textarea','control quote-edit');
    excerpt.value=page.excerpt||'';excerpt.maxLength=5000;excerpt.rows=8;
    api.modal(page.selected?'引用网页选区':'引用网页正文',[
      el('strong','',page.title||new URL(url).hostname),el('p','tiny',url),
      field('将随任务发送的内容',excerpt,'可以编辑或清空节选，只保留链接。网页内容仅作资料。')
    ],[btn('取消',api.close),btn('添加到输入框',()=>{
      append([{type:'page',url,excerpt:excerpt.value.trim(),label:limit(page.title||new URL(url).hostname,64)}]);
      api.close();api.focus();
    },'primary','plus')],true);
  }
  async function fromImages(files) {
    if(!files.length)return;
    if(items.filter(t=>t.type==='image').length+files.length>8)throw new Error('请一次选取不超过 8 张图片。');
    let draft=api.current();
    const entries=[];
    for(const file of files) {
      const result=addImage(draft,file.name,file.bytes);
      draft=result.project;
      const asset=draft.assets.find(a=>a.id===result.id);
      const thumbnail=await native('thumbnail',{data:asset.url.slice(asset.url.indexOf(',')+1)});
      entries.push({type:'image',label:file.name,thumbnail,bytes:file.bytes});
    }
    append(entries);
  }
  async function choose(kind='images'){
    api.close();
    await api.fileOperation(async()=>fromImages(await api.pickFiles(kind)),true);
    api.focus();
  }
  async function pasted(files) {
    await api.fileOperation(async()=>{
      if(files.length>8||files.reduce((n,f)=>n+f.size,0)>20*1024*1024)throw new Error('最多添加 8 张图片，合计不超过 20 MiB。');
      const values=[];
      for(const f of files)values.push({name:f.name||'粘贴图片.png',bytes:new Uint8Array(await f.arrayBuffer())});
      await fromImages(values);
    },true);
    api.focus();
  }
  function listen(){
    const surface=$('prompt').closest('.composer')||$('prompt');
    const receive=e=>{
      if(api.busy()==='file'||$('modal').open)return;
      const source=e.clipboardData||e.dataTransfer;
      const files=Array.from(source?.files||[]).filter(file=>file.type.startsWith('image/'));
      if(files.length){
        e.preventDefault();e.stopPropagation();pasted(files).catch(showError);
      }else if(e.type==='drop'){
        e.preventDefault();
        const link=source?.getData('text/uri-list')?.split('\n').find(x=>x&&!x.startsWith('#'));
        if(link)linkDialog(link);
      }
    };
    surface.addEventListener('paste',receive);
    surface.addEventListener('dragover',e=>{if(e.dataTransfer?.types?.some(t=>t==='Files'||t==='text/uri-list'))e.preventDefault()});
    surface.addEventListener('drop',receive);
  }
  async function mention(asset) {
    if(!asset.mime.startsWith('image/')||asset.mime==='image/svg+xml'){
      api.focus('请处理素材 '+assetToken(asset.id)+'（'+asset.name+'）');return;
    }
    const thumbnail=await api.fileOperation(()=>native('thumbnail',{data:asset.url.split(',')[1]}));
    append([{type:'image',label:asset.name,thumbnail,existing:asset.id,assetURL:asset.url}]);
    api.focus();
  }
  function prepare(project,vision){
    let doc=project;
    const images=[],data=[];
    for(const item of items){
      const {thumbnail,bytes,existing,assetURL,...meta}=item;
      if(item.type==='image') {
        if(existing&&doc.assets.some(a=>a.id===existing&&a.url===assetURL)){
          meta.token=assetToken(existing);
        } else {
          if(!bytes)throw new Error('这张素材已改变，请移除后再添加。');
          const added=addImage(doc,item.label,bytes);
          doc=added.project;meta.token=added.token;
          // A failed model call can leave a staged copy with this image. On
          // retry, reuse precisely that copy, never any other asset of this ID.
          item.existing=added.id;
          item.assetURL=doc.assets.find(a=>a.id===added.id).url;
        }
      }
      if(vision&&thumbnail){
        if(images.length===8)throw new Error('最多发送 8 张缩略图，请移除部分图片或关闭视觉输入。');
        images.push(thumbnail);meta.thumbnailNumber=images.length;
      }
      data.push(meta);
    }
    return {doc,data,images};
  }
  return {detachProject,get items(){return items},get picking(){return picking},get latest(){return items.findLast(r=>r.type==='point'||r.type==='lasso')},
    clear,render,select,stopPick,quoteCode,linkDialog,quotePage,choose,listen,mention,attachFiles,prepare,
    removeLast:()=>{items.pop();draw()}};
}
