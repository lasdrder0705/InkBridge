export const $ = id => document.getElementById(id);
export const all = selector => Array.from(document.querySelectorAll(selector));
export const el = (tag='div', cls='', text=null) => {
  const node = document.createElement(tag);
  if (cls) node.className = cls;
  if (text!=null) node.textContent = text;
  return node;
};
export function box(cls, ...children) {
  const node = el('div', cls);
  node.append(...children.filter(x=>x!=null));
  return node;
}
// 24 × 24 网格、单一路径、圆头描边。线宽与颜色由 .icon 样式统一控制。
const paths = {
  menu:'M3 5h18M3 12h18M3 19h18',
  rightPanel:'M2 4h20v16H2zM15 4v16',
  bookOpen:'M3 5q4-2 9 1 5-3 9-1v14q-4-2-9 1-5-3-9-1zM12 6v14M5.7 10l1.3 2 2-4',
  swap:'M8 8l4-4 4 4M8 16l4 4 4-4',
  sort:'M4 7h11M4 12h8M4 17h5M17 6v12M14.5 15.5L17 18l2.5-2.5',
  dots:'M4 12h.3M12 12h.3M20 12h.3',
  nine:'M4 5h.3M12 5h.3M20 5h.3M4 12h.3M12 12h.3M20 12h.3M4 19h.3M12 19h.3M20 19h.3',
  gear:'M12 2l3.3 2.9 4.4.4.4 4.3 2.1 2.4-2.1 2.4-.4 4.3-4.4.4L12 22l-3.3-2.9-4.4-.4-.4-4.3L1.8 12l2.1-2.4.4-4.3 4.4-.4Z M16 12a4 4 0 1 0-8 0 4 4 0 1 0 8 0',
  // 方向与基础操作
  up:'M6 15l6-6 6 6',
  down:'M6 9l6 6 6-6',
  back:'M19.5 12h-15M11 5.5L4.5 12l6.5 6.5',
  arrow:'M4.5 12h15M13 5.5l6.5 6.5-6.5 6.5',
  arrowUp:'M12 19.5V5M5.5 11.5L12 5l6.5 6.5',
  plus:'M12 5v14M5 12h14',
  close:'M6.5 6.5l11 11M17.5 6.5l-11 11',
  tick:'M4.5 12.5l5 5 10-11',
  undo:'M8.5 4.5L4 9l4.5 4.5M4 9h10a5.25 5.25 0 0 1 0 10.5h-3.5',
  refresh:'M19.8 4v5h-5M19.4 9A8 8 0 1 0 20 12.5',
  search:'M10.5 17a6.5 6.5 0 1 0 0-13 6.5 6.5 0 0 0 0 13ZM15.3 15.3L20 20',
  trash:'M4.5 6.5h15M9.5 6.5V5A1.5 1.5 0 0 1 11 3.5h2A1.5 1.5 0 0 1 14.5 5v1.5M6.5 6.5l.8 11.7a2.5 2.5 0 0 0 2.5 2.3h4.4a2.5 2.5 0 0 0 2.5-2.3l.8-11.7M10.2 10.5l.3 6M13.8 10.5l-.3 6',
  broom:'M14 10.5l6-7M4 18.5l4-7.2c1.2-1.9 3-2.3 4.8-1l1.9 1.6c1.6 1.5 1.7 3.2.2 5L11 21.5ZM7.2 20l1.9-3M15.5 21h5',
  play:'M7 5v14a.9.9 0 0 0 1.4.8l10.8-7a.9.9 0 0 0 0-1.6L8.4 4.2A.9.9 0 0 0 7 5Z',
  stop:'M7.8 6h8.4A1.8 1.8 0 0 1 18 7.8v8.4a1.8 1.8 0 0 1-1.8 1.8H7.8A1.8 1.8 0 0 1 6 16.2V7.8A1.8 1.8 0 0 1 7.8 6Z',
  expand:'M14.5 3.5h6v6M20.5 3.5l-7 7M9.5 20.5h-6v-6M3.5 20.5l7-7',
  shrink:'M20 10h-6V4M14 10l6.5-6.5M4 14h6v6M10 14l-6.5 6.5',
  dot:'M12 10a2 2 0 1 1 0 4 2 2 0 0 1 0-4Z',
  // 课件与版本
  document:'M13.5 3h-7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2H17a2 2 0 0 0 2-2V8.5ZM13.5 3v5.5H19M8.5 13h6.5M8.5 16.5h4.5',
  pdf:'M13.5 3h-7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2H17a2 2 0 0 0 2-2V8.5ZM13.5 3v5.5H19M8 15.5v-3h1.8a1.2 1.2 0 0 1 0 2.4H8M13 15.5v-3h1.2a1.5 1.5 0 0 1 0 3H13',
  filePlus:'M13.5 3h-7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2H17a2 2 0 0 0 2-2V8.5ZM13.5 3v5.5H19M11.8 11.5v6M8.8 14.5h6',
  folder:'M4.5 19h12.8a2 2 0 0 0 1.9-1.4l1.7-5.4a1 1 0 0 0-1-1.3H7.8a2 2 0 0 0-1.9 1.4L4.4 17M4.5 19a2 2 0 0 1-2-2V6.8a2 2 0 0 1 2-2h3.4a2 2 0 0 1 1.5.7l.9 1.1a2 2 0 0 0 1.5.7h5.1a2 2 0 0 1 2 2v1.6',
  export:'M12 15V3.5M7.5 8L12 3.5 16.5 8M4 14.5V18a2.5 2.5 0 0 0 2.5 2.5h11A2.5 2.5 0 0 0 20 18v-3.5',
  history:'M3.5 12a8.5 8.5 0 1 0 2.6-6.1L3.5 8.3M3.5 3.8v4.5H8M12 7.5V12l3 2',
  branch:'M7 8.5v7M7 8.5a2.5 2.5 0 1 0 0-5 2.5 2.5 0 0 0 0 5ZM7 20.5a2.5 2.5 0 1 0 0-5 2.5 2.5 0 0 0 0 5ZM17 8.5a2.5 2.5 0 1 0 0-5 2.5 2.5 0 0 0 0 5ZM17 8.5v1a4 4 0 0 1-4 4H7',
  settings:'M3.5 7.5h6.2M15.3 7.5h5.2M12.5 10.3a2.8 2.8 0 1 0 0-5.6 2.8 2.8 0 0 0 0 5.6ZM3.5 16.5h2.2M11.3 16.5h9.2M8.5 19.3a2.8 2.8 0 1 0 0-5.6 2.8 2.8 0 0 0 0 5.6Z',
  // 工作区视图
  eye:'M2.5 12S6 5.5 12 5.5 21.5 12 21.5 12 18 18.5 12 18.5 2.5 12 2.5 12ZM12 14.8a2.8 2.8 0 1 0 0-5.6 2.8 2.8 0 0 0 0 5.6Z',
  code:'M8 7l-5 5 5 5M16 7l5 5-5 5M13.5 5l-3 14',
  image:'M6 4h12a2.5 2.5 0 0 1 2.5 2.5v11A2.5 2.5 0 0 1 18 20H6a2.5 2.5 0 0 1-2.5-2.5v-11A2.5 2.5 0 0 1 6 4ZM4 17.2l4.4-4.4a1.5 1.5 0 0 1 2.1 0l7 7M14.2 16.4l1.6-1.6a1.5 1.5 0 0 1 2.1 0l2.4 2.4M15.9 8.8a1.2 1.2 0 1 1-2.4 0 1.2 1.2 0 0 1 2.4 0Z',
  diff:'M6 3.5h12A2.5 2.5 0 0 1 20.5 6v12a2.5 2.5 0 0 1-2.5 2.5H6A2.5 2.5 0 0 1 3.5 18V6A2.5 2.5 0 0 1 6 3.5ZM12 7v6M9 10h6M9 16.5h6',
  check:'M20.5 11.2v.8a8.5 8.5 0 1 1-5-7.7M8.5 11.3l3 3 9-9.3',
  globe:'M12 20.5a8.5 8.5 0 1 0 0-17 8.5 8.5 0 0 0 0 17ZM3.5 12h17M12 3.5c2.4 2.3 3.6 5.1 3.6 8.5s-1.2 6.2-3.6 8.5c-2.4-2.3-3.6-5.1-3.6-8.5s1.2-6.2 3.6-8.5Z',
  window:'M5.5 4h13A2.5 2.5 0 0 1 21 6.5v11a2.5 2.5 0 0 1-2.5 2.5h-13A2.5 2.5 0 0 1 3 17.5v-11A2.5 2.5 0 0 1 5.5 4ZM3 9h18',
  sidebar:'M5.5 4h13A2.5 2.5 0 0 1 21 6.5v11a2.5 2.5 0 0 1-2.5 2.5h-13A2.5 2.5 0 0 1 3 17.5v-11A2.5 2.5 0 0 1 5.5 4ZM9.5 4v16',
  panel:'M5.5 4h13A2.5 2.5 0 0 1 21 6.5v11a2.5 2.5 0 0 1-2.5 2.5h-13A2.5 2.5 0 0 1 3 17.5v-11A2.5 2.5 0 0 1 5.5 4ZM9.5 4v16M16.5 9.2L13.7 12l2.8 2.8',
  desktop:'M5 4h14a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2ZM12 17v3.5M8.5 20.5h7',
  tablet:'M6.5 2.5h11a2 2 0 0 1 2 2v15a2 2 0 0 1-2 2h-11a2 2 0 0 1-2-2v-15a2 2 0 0 1 2-2ZM11 18.3h2',
  phone:'M8.5 2.5h7a2 2 0 0 1 2 2v15a2 2 0 0 1-2 2h-7a2 2 0 0 1-2-2v-15a2 2 0 0 1 2-2ZM11 18.3h2',
  // 对话与输入
  chat:'M6.5 4.5h11A2.5 2.5 0 0 1 20 7v7.5a2.5 2.5 0 0 1-2.5 2.5H11l-4.5 3.5V17A2.5 2.5 0 0 1 4 14.5V7a2.5 2.5 0 0 1 2.5-2.5Z',
  compose:'M12 4.5H6.5A2.5 2.5 0 0 0 4 7v10.5A2.5 2.5 0 0 0 6.5 20H17a2.5 2.5 0 0 0 2.5-2.5V12M18.2 3.7a1.9 1.9 0 0 1 2.7 2.7l-7.6 7.5-3.5.8.8-3.5Z',
  stars:'M10.5 5.5l1.5 4.3a2 2 0 0 0 1.2 1.2l4.3 1.5-4.3 1.5a2 2 0 0 0-1.2 1.2l-1.5 4.3L9 15.2A2 2 0 0 0 7.8 14l-4.3-1.5L7.8 11A2 2 0 0 0 9 9.8ZM18 3v5M15.5 5.5h5',
  goal:'M12 20.5a8.5 8.5 0 1 0 0-17 8.5 8.5 0 0 0 0 17ZM12 16a4 4 0 1 0 0-8 4 4 0 0 0 0 8ZM12 12v.01',
  plan:'M11 6.5h9M11 12h9M11 17.5h9M3.8 6.5l1.3 1.3 2.4-2.7M3.8 12l1.3 1.3 2.4-2.7M3.8 17.5l1.3 1.3 2.4-2.7',
  presets:'M7.5 3.5h9A1.5 1.5 0 0 1 18 5v15.5l-6-4-6 4V5a1.5 1.5 0 0 1 1.5-1.5Z',
  thinking:'M9 17.5h6M10 20.8h4M12 3.2a6.3 6.3 0 0 0-3.9 11.2c.6.5.9 1.1.9 1.9v1.2h6v-1.2c0-.8.3-1.4.9-1.9A6.3 6.3 0 0 0 12 3.2Z',
  context:'M12 3.5l8.5 4.5-8.5 4.5L3.5 8ZM3.5 12l8.5 4.5 8.5-4.5M3.5 16l8.5 4.5 8.5-4.5',
  link:'M10 13.2a4.3 4.3 0 0 0 6.5.5l2.9-2.9a4.3 4.3 0 0 0-6.1-6.1l-1.6 1.6M14 10.8a4.3 4.3 0 0 0-6.5-.5l-2.9 2.9a4.3 4.3 0 0 0 6.1 6.1l1.6-1.6',
  pick:'M4 9V6.5A2.5 2.5 0 0 1 6.5 4H9M15 4h2.5A2.5 2.5 0 0 1 20 6.5V9M9 20H6.5A2.5 2.5 0 0 1 4 17.5V15M11 11l9.5 3.5-4.2 1.8-1.8 4.2Z',
  circle:'M9 16.7c1 .2 2 .3 3 .3 4.7 0 8.5-2.8 8.5-6.3S16.7 4.5 12 4.5s-8.5 2.7-8.5 6.2c0 1.9 1.1 3.6 2.9 4.7M9.2 17.1a1.9 1.9 0 1 1-3.8 0 1.9 1.9 0 0 1 3.8 0ZM7.3 19c0 1-.5 1.9-1.6 2.5',
  quote:'M4.5 17.5c2.8-.8 4.5-2.8 4.5-6v-4H4.5V12H9M15 17.5c2.8-.8 4.5-2.8 4.5-6v-4H15V12h4.5',
  lock:'M7.5 10.5v-3a4.5 4.5 0 0 1 9 0v3M6.5 10.5h11a2 2 0 0 1 2 2v6a2 2 0 0 1-2 2h-11a2 2 0 0 1-2-2v-6a2 2 0 0 1 2-2Z',
  info:'M12 20.5a8.5 8.5 0 1 0 0-17 8.5 8.5 0 0 0 0 17ZM12 11.2v5M12 7.8v.01',
  warning:'M10.3 4.3L2.7 17.5a2 2 0 0 0 1.7 3h15.2a2 2 0 0 0 1.7-3L13.7 4.3a2 2 0 0 0-3.4 0ZM12 9.5v4M12 17v.01',
  mic:'M12 3.5a3 3 0 0 0-3 3v5a3 3 0 0 0 6 0v-5a3 3 0 0 0-3-3ZM6 10.5a6 6 0 0 0 12 0M12 16.5v4M9 20.5h6',
  slash:'M15.5 4.5l-7 15',
  plug:'M9 3.5v5M15 3.5v5M6.5 8.5h11v2.5a5.5 5.5 0 0 1-11 0ZM12 16.5v4',
  brain:'M9.5 4.5a3 3 0 0 0-3 3c0 .6.2 1.2.5 1.7a3.2 3.2 0 0 0-1.5 2.7c0 1.4.9 2.6 2.2 3a2.8 2.8 0 0 0 2.8 2.6H11v-13ZM14.5 4.5a3 3 0 0 1 3 3c0 .6-.2 1.2-.5 1.7a3.2 3.2 0 0 1 1.5 2.7c0 1.4-.9 2.6-2.2 3a2.8 2.8 0 0 1-2.8 2.6H13v-13Z',
  wand:'M4.5 19.5l10-10M15 5l1-2 1 2 2 1-2 1-1 2-1-2-2-1ZM18.5 12.5l.7-1.4.7 1.4 1.4.7-1.4.7-.7 1.4-.7-1.4-1.4-.7Z',
  format:'M4 6h16M4 11h11M4 16h14M16 14l2.5 2.5L21 14'
};
export function icon(key) {
  const svg = document.createElementNS('http://www.w3.org/2000/svg','svg');
  svg.setAttribute('viewBox','0 0 24 24');
  svg.setAttribute('class','icon');
  svg.setAttribute('aria-hidden','true');
  const path = document.createElementNS(svg.namespaceURI,'path');
  path.setAttribute('d',paths[key]||paths.dot);
  svg.append(path);
  return svg;
}
export function btn(label,handler,cls='secondary',glyph='') {
  const b=el('button',cls);
  if(glyph) b.append(icon(glyph));
  b.append(label);
  b.type='button';
  b.addEventListener('click',()=>Promise.resolve().then(handler).catch(showError));
  return b;
}
export function toast(message, error=false) {
  clearTimeout(toast.timer);
  $('toast').hidden=false;
  $('toast').className=error?'bad':'';
  $('toast').textContent=message;
  toast.timer=setTimeout(()=>$('toast').hidden=true,error?6500:3200);
}
export function showError(err) {
  const message = String(err?.message || err || '操作未能完成。').replace(/^Error: /,'');
  if ($('modal').open) {
    let warning=$('form-error');
    if(!warning) { warning=el('p','error');warning.id='form-error';$('modal-body').append(warning); }
    warning.textContent=message.slice(0,400);
    warning.scrollIntoView({block:'nearest'});
  } else toast(message.slice(0,300), true);
}
export const dateText = date => new Date(date).toLocaleString('zh-CN',{month:'numeric',day:'numeric',hour:'2-digit',minute:'2-digit',hour12:false});
export function input(value='',placeholder='',type='text'){
  const e=el('input','control');
  e.type=type; e.value=value; e.placeholder=placeholder;
  e.spellcheck=false; e.autocomplete='off'; e.autocapitalize='off';
  return e;
}
export function select(values, current) {
  const s=el('select','control');
  for (const [value,label] of Object.entries(values)) s.append(new Option(label,value));
  s.value=current;
  return s;
}
export function field(name,control,detail) {
  const label=el('label','field'); label.append(el('span','field-name',name),control);
  if(detail)label.append(el('span','tiny',detail));
  return label;
}
export function empty(glyph,title,description) {
  return box('empty',box('empty-icon',icon(glyph)),el('h3','',title),el('p','subtle',description));
}
export function heading(title,subtitle,...actions) {
  return box('heading',box('heading-text',el('h2','',title),el('p','subtle',subtitle)),...actions);
}
// iPad 的 WebKit 只有在文档监听了 touchstart 时才会呈现按钮的 :active 按下反馈。
globalThis.document?.addEventListener('touchstart',()=>{},{passive:true});
