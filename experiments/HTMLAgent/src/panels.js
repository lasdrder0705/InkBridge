import { $, box, el, btn, empty, heading, icon, dateText } from './ui.js';
import { base, active } from './revisions.js';
import { differences } from './edits.js';
import { missingImages, assetToken, listPDFs } from './project.js';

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

function renderDiffCode(container, text, lang, highlightCode) {
  if (typeof highlightCode === 'function' && text) {
    try {
      const highlighted = highlightCode(document, text, lang);
      if (highlighted) {
        container.append(highlighted);
        return;
      }
    } catch {}
  }
  container.textContent = text || ' ';
}

export function computeProjectDiffSummary(before, current) {
  if (!before || !current) return { files: [], added: 0, removed: 0, clipped: false };
  const beforeFiles = before.files && Object.keys(before.files).length ? before.files : null;
  const currentFiles = current.files && Object.keys(current.files).length ? current.files : null;
  if (beforeFiles || currentFiles) {
    const oldMap = beforeFiles || { 'index.html': before.source || '' };
    const newMap = currentFiles || { 'index.html': current.source || '' };
    const allPaths = [...new Set([...Object.keys(oldMap), ...Object.keys(newMap)])].sort();
    const files = [];
    let added = 0, removed = 0, clipped = false;
    for (const path of allPaths) {
      const oldText = Object.hasOwn(oldMap, path) ? oldMap[path] : null;
      const newText = Object.hasOwn(newMap, path) ? newMap[path] : null;
      if (oldText === newText) continue;
      const status = oldText == null ? 'added' : newText == null ? 'deleted' : 'modified';
      const diff = differences(oldText || '', newText || '');
      added += diff.added;
      removed += diff.removed;
      if (diff.clipped) clipped = true;
      files.push({ path, status, added: diff.added, removed: diff.removed, segments: diff.segments, clipped: diff.clipped });
    }
    return { files, added, removed, clipped };
  }
  const diff = differences(before.source || '', current.source || '');
  const changed = before.source !== current.source;
  return {
    files: changed ? [{ path: current.name || 'index.html', status: 'modified', added: diff.added, removed: diff.removed, segments: diff.segments, clipped: diff.clipped }] : [],
    added: diff.added,
    removed: diff.removed,
    clipped: diff.clipped
  };
}

export function showChanges(book, api = {}) {
  const holder=$('changes');
  holder.replaceChildren();
  const before=book.pending?base(book):book.versions.at(-2)?.project;
  if(!before) {
    holder.append(empty('diff','还没有改动','修改课件后，这里会列出每处新增、移除和换图。'));
    return;
  }
  const current=active(book);
  const summary=computeProjectDiffSummary(before,current);
  const assets=mediaChanges(before,current);
  const fileCount=summary.files.length;
  holder.append(
    heading(
      book.pending?.chatID?'正在修改':book.pending?'待确认的改动':'最近一次改动',
      book.pending?.chatID?'助手会自动保存改动。':book.pending?'当前预览展示候选版本。放弃后可回到上次确认的内容。':'比较最近两个已保存的版本。'
    ),
    box('diff-labels',
      el('span','badge grey',(fileCount||1)+' 个文件'),
      el('span','badge green','+ '+summary.added+' 行'),
      el('span','badge red','− '+summary.removed+' 行'),
      el('span','badge grey',assets.length+' 项素材变化'))
  );
  if(summary.clipped)holder.append(el('p','notice','改动较多，以下仅显示部分内容。请切到代码工作台查看完整结果。'));
  for (const line of assets)holder.append(el('div','note-line',line));
  const showFileHeaders=summary.files.length>1||(current.files&&Object.keys(current.files).length>0);
  for (const file of summary.files) {
    const ext=(file.path.split('.').pop()||'html').toLowerCase();
    if(showFileHeaders){
      const statusText=file.status==='added'?'新增':file.status==='deleted'?'已删':'修改';
      const statusCls=file.status==='added'?'green':file.status==='deleted'?'red':'grey';
      const openBtn=file.status!=='deleted'&&typeof api.openFile==='function'
        ? btn(file.path,()=>api.openFile(file.path),'diff-file-link','code')
        : box('diff-file-static',icon('code'),el('span','',file.path));
      holder.append(box('diff-file-head',
        openBtn,
        el('span','badge '+statusCls,statusText),
        el('span','spacer'),
        el('span','tiny diff-file-stat','+'+file.added+' / −'+file.removed)
      ));
    }
    for (const part of file.segments) {
      const list=el('div','diff '+part.kind);
      part.lines.forEach((s,i)=>{
        const codeNode=el('code');
        renderDiffCode(codeNode,s,ext,api.highlightCode);
        list.append(box('diff-line',el('span','line-num',(part.kind==='add'?'+ ':'− ')+(part.start+i)),codeNode));
      });
      holder.append(list);
    }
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
    const isPDF=a.mime.toLowerCase()==='application/pdf';
    const thumb=box('thumb');
    if(picture) {
      const img=el('img');img.src=a.url;img.alt=a.name;img.loading='lazy';thumb.append(img);
    } else if(isPDF) {
      thumb.append(box('pdf-asset-thumb',icon('pdf'),el('span','tiny','PDF')));
    } else thumb.append(icon('document'));
    const name=el('strong','truncate',a.name);
    name.title=a.name;
    const buttons=box('asset-controls');
    if(picture) buttons.append(btn('替换',()=>api.replace(a.id),'secondary mini'),
      btn('让助手使用',()=>api.mention(a),'secondary mini'),btn('插入',()=>api.insert(a),'quiet mini'));
    else if(isPDF) buttons.append(
      btn('预览',()=>api.previewPDF?.(a.id),'primary mini'),
      btn('导出',()=>api.exportPDF?.(a.id),'secondary mini'),
      btn('让助手编辑',()=>api.mention(a),'quiet mini')
    );
    const used = new RegExp(token+'(?![0-9])').test(doc.source);
    const metaLabel = isPDF ? 'PDF 文档' : (used?'已引用':'待使用');
    grid.append(box('asset', thumb,name,el('div','tiny',token+' · '+metaLabel),buttons));
  }
  holder.append(grid);
}

function formatByteSize(bytes) {
  if (!Number.isFinite(bytes) || bytes <= 0) return '0 B';
  if (bytes < 1024) return bytes + ' B';
  if (bytes < 1024 * 1024) return (bytes / 1024).toFixed(1) + ' KB';
  return (bytes / (1024 * 1024)).toFixed(2) + ' MB';
}

export function showPDFPanel(book, state, api) {
  const holder = $('pdf-panel');
  if (!holder) return;
  holder.replaceChildren();
  const doc = active(book);
  const pdfs = listPDFs(doc);

  if (!pdfs.length) {
    const emptyBox = empty(
      'pdf',
      'PDF 制作与编辑',
      '可导入本地 PDF 让助手编辑、旋转、拆分、加批注与水印，也可将当前 HTML 课件直接排版为高清 PDF 或让助手从零生成中英文数学讲义。'
    );
    emptyBox.append(box('pdf-empty-actions',
      btn('导入本地 PDF', () => api.importPDF(), 'primary', 'folder'),
      btn('当前 HTML 转 PDF', () => api.htmlToPDF(), 'secondary', 'pdf')
    ));
    holder.append(emptyBox);
    return;
  }

  const currentPDF = pdfs.find(p => p.id === state.activeId) || pdfs.at(-1);
  const pageCount = state.info?.pageCount || 1;
  const currentPage = Math.max(1, Math.min(pageCount, state.page || 1));
  const pageMeta = Array.isArray(state.info?.pages) ? state.info.pages[currentPage - 1] : null;
  const sizeDesc = pageMeta
    ? `${Math.round(pageMeta.width * 0.3528)} × ${Math.round(pageMeta.height * 0.3528)} mm`
    : '';
  const metaParts = [
    state.info ? `${pageCount} 页` : '解析中',
    sizeDesc,
    formatByteSize(currentPDF.byteLength)
  ].filter(Boolean);

  const titleNode = pdfs.length > 1
    ? (() => {
      const sel = el('select', 'control pdf-select');
      sel.setAttribute('aria-label', '选择 PDF 文档');
      for (const item of pdfs) {
        const opt = new Option(`${item.name} (${formatByteSize(item.byteLength)})`, item.id);
        sel.append(opt);
      }
      sel.value = currentPDF.id;
      sel.onchange = () => api.selectPDF(sel.value);
      return sel;
    })()
    : el('strong', 'truncate pdf-title', currentPDF.name);

  const bar = box('pdf-toolbar',
    titleNode,
    el('span', 'tiny pdf-meta', metaParts.join(' · ')),
    el('div', 'spacer'),
    btn('导入', () => api.importPDF(), 'quiet mini', 'folder'),
    btn('HTML 转 PDF', () => api.htmlToPDF(), 'quiet mini', 'filePlus'),
    btn('让助手编辑', () => api.mentionPDF(currentPDF.id), 'secondary mini', 'stars'),
    btn('导出 PDF', () => api.exportPDF(currentPDF.id), 'secondary mini', 'export'),
    btn('放入书架', () => api.savePDFToShelf(currentPDF.id), 'primary mini', 'bookOpen')
  );
  bar.lastElementChild.title = '作为 PDF 笔记直接放入墨页书架并手写批注';
  holder.append(bar);

  const stage = el('div', 'pdf-stage');
  if (state.loading) {
    stage.append(el('div', 'pdf-status tiny', `正在渲染第 ${currentPage} 页…`));
  } else if (state.error) {
    stage.append(box('pdf-status',
      el('p', 'error', state.error),
      btn('重新渲染', () => api.refresh(), 'secondary mini', 'refresh')
    ));
  } else if (state.pageImage) {
    const sheet = el('div', 'pdf-sheet');
    const zoomPct = Math.max(60, Math.min(180, state.zoom || 100));
    sheet.style.width = `min(${zoomPct}%, ${Math.round(760 * zoomPct / 100)}px)`;
    const img = el('img', 'pdf-page-img');
    img.src = state.pageImage;
    img.alt = `${currentPDF.name} 第 ${currentPage} 页预览`;
    sheet.append(img);
    stage.append(sheet);
  } else {
    const card = box('pdf-fallback-sheet',
      box('pdf-fallback-head',
        el('strong', '', `${currentPDF.name} · 第 ${currentPage} / ${pageCount} 页`),
        el('span', 'tiny', pageMeta ? `${pageMeta.width} × ${pageMeta.height} pt · 旋转 ${pageMeta.rotation || 0}°` : '')
      ),
      el('pre', 'pdf-fallback-text', pageMeta?.text?.trim() || '（本页为图形或空白页；在原生墨页 App 中自动启用 PDFKit 高清栅格预览）')
    );
    stage.append(card);
  }
  holder.append(stage);

  const prevBtn = btn('', () => api.goPage(currentPage - 1), 'icon-button mini', 'back');
  prevBtn.title = '上一页';
  prevBtn.setAttribute('aria-label', '上一页');
  prevBtn.disabled = currentPage <= 1;

  const nextBtn = btn('', () => api.goPage(currentPage + 1), 'icon-button mini', 'arrow');
  nextBtn.title = '下一页';
  nextBtn.setAttribute('aria-label', '下一页');
  nextBtn.disabled = currentPage >= pageCount;

  const zoomOutBtn = btn('−', () => api.zoom(-15), 'quiet mini');
  zoomOutBtn.title = '缩小';
  zoomOutBtn.disabled = (state.zoom || 100) <= 60;
  const zoomInBtn = btn('+', () => api.zoom(15), 'quiet mini');
  zoomInBtn.title = '放大';
  zoomInBtn.disabled = (state.zoom || 100) >= 180;

  const delPageBtn = btn('删此页', () => api.quickDeletePage(currentPDF.id, currentPage), 'quiet mini', 'trash');
  delPageBtn.disabled = pageCount <= 1;

  const footer = box('pdf-footer',
    box('pdf-group', prevBtn, el('span', 'tiny pdf-page-label', `第 ${currentPage} / ${pageCount} 页`), nextBtn),
    box('pdf-group', zoomOutBtn, el('span', 'tiny pdf-zoom-label', `${state.zoom || 100}%`), zoomInBtn),
    el('div', 'spacer'),
    box('pdf-group',
      btn('旋转 90°', () => api.quickRotate(currentPDF.id, currentPage), 'quiet mini', 'refresh'),
      btn('加空白页', () => api.quickAddBlankPage(currentPDF.id, currentPage), 'quiet mini', 'plus'),
      delPageBtn,
      btn('移除', () => api.removePDF(currentPDF.id), 'danger-link mini')
    )
  );
  holder.append(footer);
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
