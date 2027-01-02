// 脚本仅作为文本交给课件 WebKit，在当前页面中运行。永不在编辑器中执行。
// 记录可疑位置和原因，让模型对照课件意图判断；全交互态巡检在结束后自动还原初态。
// 拆分静态视觉审计与全交互态巡检为两个独立脚本（均严格 ≤6500 UTF-16 字符 / ≤16000 UTF-8 字节），
// 既完全满足 WebKit PreviewPlan 单脚本 ≤8000 字符硬限，又各自享有独立的 4000 字符输出与超时预算。

const SHARED_CORE = `
const W=innerWidth,H=innerHeight,D=document,E=D.documentElement,R=D.body||E,Z=globalThis,U=Z.window,G=getComputedStyle,M=Math.round,N=Math.min,X=Math.max;
const H4='h1,h2,h3,h4,p,',BN='button,a[href],[role=button],[role=tab]',KM='.katex,.MathJax,math,svg';
const TX=H4+'li,span,a,button,summary,td,th,label',SK='code,pre,kbd,samp,textarea,input,'+KM;
const Q=(s,r=D,n=120)=>r?.querySelectorAll?[...r.querySelectorAll(s)].slice(0,n):[],C=(e,s)=>!!e?.closest?.(s),A=(e,k)=>e?.getAttribute?.(k),B=e=>e.getBoundingClientRect(),P=e=>e?.parentElement,T=e=>e?.textContent||'',T3=n=>n?.nodeType==3?n.nodeValue:'',S8=(a,v)=>a.length<8&&a.push(v),F=e=>U?.InkBridgeMath?.[e?'render':'flush']?.(e);
const vis=(e,v=1)=>{if(!e||(e.nodeType??1)!=1||C(e,'[hidden],[aria-hidden=true],script,style')||(C(P(e),'details:not([open])')&&!C(e,'summary')))return 0;for(let n=e,s;n&&n!=E;n=P(n))if(!(s=G(n))||s.display=='none'||(n==e?s.visibility!='visible':s.visibility=='hidden')||+s.opacity==0)return 0;let r=v&&B(e);return!v||r.width>1&&r.height>1&&r.bottom>0&&r.top<H&&r.right>0&&r.left<W};
const cs=e=>(typeof e?.className=='string'&&e.className.trim()||'').split(/\\s+/).slice(0,2).join('.'),ss=e=>e?.id?'#'+e.id:(e?.localName||'el')+(cs(e)?'.'+cs(e):''),xs=e=>{if(!e||e.id)return ss(e);for(let p=P(e),d=0;p&&p!=R&&p!=E&&d++<3;p=P(p))if(p.id||cs(p))return ss(p)+' '+ss(e);return ss(e)},sk=e=>{for(let n=e;n&&n!=R&&n!=E;n=P(n))if(/sticky|fixed/.test(G(n).position))return 1};
const ov=sc=>{const z=[],b=Q(H4+BN+',.m-frac,.katex,svg,canvas,img,label',sc).flatMap(e=>{const r=vis(e)&&!(C(e,'svg')&&e.localName!='svg')&&B(e);return r&&(r.width<W*.95||r.height<H*.85)?[[e,r,r.width*r.height,xs(e),sk(e)]]:[]});for(let i=0;i<b.length&&z.length<8;i++)for(let j=i+1;j<b.length&&z.length<8;j++){const[u,a,p,s,k]=b[i],[v,c,q,t,l]=b[j],ix=N(a.right,c.right)-X(a.left,c.left),iy=N(a.bottom,c.bottom)-X(a.top,c.top);!u.contains?.(v)&&!v.contains?.(u)&&k==l&&ix>6&&iy>6&&ix*iy/X(1,N(p,q))>.2&&z.push({a:s,b:t,px:M(ix)+'x'+M(iy)})}return z};
const mRs=[['delim',/\\$\\$[^$\\n]{1,99}?\\$\\$|\\\\[\\[(][\\s\\S]{1,99}?\\\\[\\])]|\\$(?!\\s)(?!\\d+(?:[.,]\\d+)?\\$)[^$\\n]{1,80}(?<!\\s)\\$(?!\\d)/],['latex',/\\\\(?:[dt]?frac|sqrt|sum|int|lim|alpha|beta|gamma|delta|theta|pi|Delta|pm|times|cdot|[lg]eq?|neq?|infty|vec|overline)\\b/],['ascii',/(?<!\\w)(?:[\\da-z]\\^(?:\\{[^}]+\\}|\\([^)]+\\)|-?[\\da-z]+)|[a-z]_(?:\\{[^}]+\\}|\\d+|[a-z])(?!\\w)|log_?2\\s*[\\da-z(])|<=|>=|!=|<==>/i]];
const fM=(t,e)=>{const cl=t.replace(/https?:\\/\\/\\S+|\\b\\d{4}\\/\\d{1,2}(?:\\/\\d{1,2})?\\b|\\b(?!log_)[a-z]{2,}_\\w+\\b/gi,'');let m;for(const[k,r]of mRs)if(m=cl.match(r))return[k,m[0].slice(0,26)];if((m=cl.match(/(?<![\\w.:/-])(?:\\d*√(?:\\([^)]+\\)|[\\da-z]+)\\/\\d+|\\d+\\/\\d+[a-z]?|[a-zA-Z]\\/[a-zA-Z]|[A-Z]{2}\\/[A-Z]{2})(?![\\w.:/-])/))&&!/^(?:I\\/O|A\\/B|N\\/A|UI\\/UX|24\\/7|7\\/24|[mbBNV]\\/[shm])$/i.test(m[0])){const v=m[0],i=m.index;if(!C(e,'.page-num,.pagination,.counter,.step-indicator,[data-page-counter]')&&!/(?:第|页码?|步|题|共|进度|得分|Page|Step|Q|#)\\s*$/i.test(cl.slice(X(0,i-8),i))&&!/^\\s*[页题步项分]/.test(cl.slice(i+v.length,i+v.length+3))&&!(/^\\d+\\/\\d+$/.test(v)&&cl.trim()==v&&+v.split('/')[1]>=10))return['frac',v]}};
const tx=(sc,any,emR)=>{const em=[],rm=[],rt=sc||R,chk=(e,t)=>{if(!t||!e||!vis(e,!any)||C(e,SK))return;const a=emR&&t.match(emR),h=fM(t,e);a&&S8(em,{selector:xs(e),emoji:a[0]});h&&S8(rm,{selector:xs(e),kind:h[0],match:h[1],sample:t.slice(0,20)})};Q('.katex,.katex-display',rt,50).map(k=>{const p=P(k);vis(k,!any)&&!C(p,'.katex')&&/\\$\\s*$/.test(T3(k.previousSibling))&&/^\\s*\\$/.test(T3(k.nextSibling))&&S8(rm,{selector:xs(p||k),kind:'doubleWrap',match:'$<katex>$'})});if(D.createTreeWalker&&rt)for(let w=D.createTreeWalker(rt,4),n,c=0;(n=w.nextNode())&&++c<1600&&(rm.length<8||emR&&em.length<8);)chk(P(n),(n.nodeValue||'').trim());else Q(TX,rt?.querySelectorAll?rt:D).map(e=>chk(e,T(e).trim()));return{em,rm}};
const I=(s,r,f)=>({id:s.replace(/^#/,''),selector:s,reason:[r],...(f?{fix:f}:{})}),J=(a,f)=>a.map(x=>I(x.selector,f(x),x.fix));
`.trim();

const STATIC_AUDIT_BODY = `({stickyLimit:SL=72}={})=>{
${SHARED_CORE}
F();
const CTL=BN+',summary,select,input:not([type=hidden]):not([type=range])',emR=/[\\u{1F300}-\\u{1FAFF}\\u2614-\\u2712\\u274C\\u274E\\u2753-\\u2757]/u;
const rb=Q('header,nav,div,section').flatMap(e=>{const p=vis(e)&&G(e).position,r=/sticky|fixed/.test(p)&&B(e);return r&&r.height>8&&r.height<H*.45&&r.width>W*.35&&r.top<H*.45?[[e,r,p,xs(e)]]:[]}),bars=rb.filter(a=>!rb.some(b=>b!=a&&b[0].contains?.(a[0])));
let stkH=0,e0=-1;bars.map(x=>[X(0,x[1].top),N(H,x[1].bottom)]).sort((a,b)=>a[0]-b[0]).map(([a,b])=>{b>e0&&(stkH+=b-X(a,e0),e0=b)});stkH=M(stkH);
const bI=bars.map(([,r,p,s])=>({selector:s,position:p,height:M(r.height),top:M(r.top)})),SM={totalTopHeight:stkH,barCount:bars.length,limit:SL,tooTall:stkH>SL,bars:bI},ST=stkH>SL?{...SM,code:'stickyHeaderTooTall',totalHeight:stkH,suggestion:'建议合并为单层吸顶 ≤64px，二级导航放回正文流并配 scroll-margin-top'}:null;
const ov0=ov(D),tx0=tx(R,0,emR),tf=[],fw=[],st=[],tw=[];
Q(TX,D,140).map(e=>{if(!vis(e)||C(e,'sub,sup,.m-sup,.m-sub,'+KM))return;const t=(e.childNodes?.length?[...e.childNodes].map(T3).join(''):T(e)).trim(),fs=parseFloat(G(e).fontSize);if(!t||!(fs>0)||fs>=12)return;const s=xs(e),v=M(fs*10)/10,hd=fs<11.5&&(fs<9||e.matches?.(CTL)||!C(e,'.brand,.brand-sub,.watermark,[data-decorative]'));S8(hd?tf:fw,{selector:s,fontSize:v,computed:{fontSize:v},detail:s+': font-size '+v+'px '+(hd?'< 11.5px':'(建议 ≥12px)'),fix:s+'{font-size:12px}'})});
Q(CTL).map(t=>{if(!vis(t)||t.disabled||A(t,'aria-disabled')=='true')return;const g=G(t),tg=t.localName;if(g.pointerEvents=='none'||!/^(button|summary|a|input|select)$/.test(tg)&&!A(t,'role'))return;const r=B(t),w=M(r.width),h=M(r.height);if(w>=36&&h>=36)return;const s=xs(t),d=(h<36&&w<36?'width '+w+'px, height '+h:h<36?'height '+h:'width '+w)+'px < 36px';S8(tg=='a'&&g.display=='inline'&&C(t,'p,li')?tw:st,{selector:s,width:w,height:h,computed:{width:w,height:h},detail:s+': '+d,fix:s+'{min-height:36px;min-width:36px;padding:6px 12px}'})});
const issues=[...ov0.map(x=>I(x.a,'重叠 '+x.a+'与'+x.b)),...J(tf,x=>x.detail),...J(tx0.em,x=>'Emoji '+x.emoji),...J(tx0.rm,x=>'原始 ASCII 数学符号 '+x.match),...(ST?[I(bI[0]?.selector||'header','吸顶过高 '+stkH+'px>'+SL+'px',ST.suggestion)]:[]),...J(st,x=>'热区过小 '+x.detail)];
return{ok:!issues.length,viewport:[W,H],issues,warnings:[...fw,...tw].map(w=>w.detail),overlaps:ov0,stickyMetrics:SM,stickyHeaderTooTall:ST,tinyFonts:tf,fontWarnings:fw,smallTargets:st,targetWarnings:tw,emojiLeaks:tx0.em,asciiMathLeaks:tx0.rm};
}`;

const INTERACTIVE_SWEEP_BODY = `({maxTabs:MT=40,maxDetails:MD=40,budgetMs:BU=1450}={})=>{
${SHARED_CORE}
F();
const ov0=ov(D),tx0=tx(R,0),TM=Z.setTimeout||Z.requestAnimationFrame,aOk=!!(Z.Promise&&TM);
const dng=/重置|清空|清除|删除|复位|刷新|导出|下载|打印|提交|退出|关闭|reset|clear|delete|remove|export|download|print|submit|reload|close/i;
const sf=e=>e?.click&&!e.disabled&&A(e,'aria-disabled')!='true'&&!(e.localName=='a'&&/^https?:/i.test(A(e,'href')||''))&&!dng.test(T(e)+e.id+cs(e));
const ac=e=>/true/.test(A(e,'aria-selected')+A(e,'aria-pressed')+A(e,'data-active'))||!!A(e,'aria-current')||/\\b(active|is-active|selected)\\b/.test(e?.className||'');
const sn=new Set(),tabs=[],ad=e=>tabs.length<MT&&e&&!sn.has(e)&&vis(e,0)&&sf(e)&&(sn.add(e),tabs.push(e));
Q('[role=tab],[data-tab],[data-panel],[data-view],[data-section],[data-law],[data-topic],.tab,.tab-btn,.nav-tab,.seg-btn,.menu-btn,.law-btn').map(ad);
new Set(Q('button',D,90).map(P)).forEach(p=>{const k=p&&[...p.children].filter(x=>x.localName=='button'&&vis(x,0));k?.length>1&&k.length<=40&&(k.some(ac)||C(p,'[role=tablist],.tabs'))&&k.map(ad)});
const togs=Q('[aria-expanded=false]',D,MD).filter(e=>!sn.has(e)&&vis(e,0)&&sf(e)),hasD=Q('details').some(d=>typeof d.open=='boolean'&&vis(d,0));
const done=sw=>{const S={enabled:aOk,statesVisited:1,tabsVisited:0,detailsVisited:0,togglesVisited:0,restored:true,truncatedByBudget:false,failingStates:[],...sw},issues=[...ov0.map(x=>I(x.a,'重叠 '+x.a+'与'+x.b)),...J(tx0.rm,x=>'原始 ASCII 数学符号 '+x.match),...S.failingStates.map(s=>({id:s.state,state:s.state,reason:[s.state+': '+(s.rawMath[0]?.match||s.errors[0]||'重叠')]}))];return{ok:!issues.length,viewport:[W,H],issues,initial:{rawMath:tx0.rm,overlaps:ov0},sweep:S}};
if(!(tabs.length||hasD||togs.length)||!aOk)return done({});
const lb=(p,e)=>p+': '+((A(e,'aria-label')||T(e)).replace(/\\s+/g,' ').trim().slice(0,20)||xs(e)),tk=()=>new Promise(r=>{F();TM(r,0)}).then(()=>F()),Y=f=>{try{f()}catch{}};
return(async()=>{const t0=Date.now(),oA=tabs.filter(ac),oD=Q('details').map(d=>[d,!!d.open]),sx=U?.scrollX||0,sy=U?.scrollY||0,fl=[],sd=new Set();let er=[],oC=Z.console?.error,tv=0,dv=0,gv=0,tr=false;const stop=()=>Date.now()-t0>BU&&(tr=true),eh=v=>er.push(String(v?.message||v?.reason||'异常').slice(0,60)),L=m=>U?.[m]&&['error','unhandledrejection'].map(k=>U[m](k,eh,1));L('addEventListener');oC&&(console.error=(...a)=>(er.push(a.slice(0,2).join(' ').slice(0,60)),oC.apply(console,a)));const rc=(n,s,f)=>{const t=tx(s,1),o=ov(f?D:s);(t.rm.length||o.length||er.length)&&fl.push({state:n,rawMath:t.rm,overlaps:o,errors:er.slice(0,4)})},go=async(e,n,cb)=>{if(stop())return 1;er=[];e.click();await tk();rc(n,R,1);cb&&await cb()},swD=async pf=>{for(const d of Q('details'))if(typeof d.open=='boolean'&&!sd.has(d)&&vis(d,0)){if(dv>=MD||stop())break;sd.add(d);const w=d.open;er=[];if(!w){d.open=true;Z.Event&&d.dispatchEvent?.(new Event('toggle'))}F(d);await tk();dv++;rc(lb(pf,d.querySelector?.('summary')||d),d,0);if(!w){d.open=false;Z.Event&&d.dispatchEvent?.(new Event('toggle'))}}};try{for(const b of tabs){const nm=lb('页签',b);if(await go(b,nm,()=>swD(nm+'/展开')))break;tv++}await swD('展开面板');for(const g of togs)if(vis(g,0)){if(await go(g,lb('折叠',g),()=>A(g,'aria-expanded')=='true'&&(g.click(),tk())))break;gv++}}finally{oD.map(([d,p])=>Y(()=>d.open=p));oA.map(a=>Y(()=>a.isConnected!==false&&a.click()));Y(()=>U?.scrollTo?.(sx,sy));L('removeEventListener');oC&&(console.error=oC)}return done({statesVisited:1+tv+dv+gv,tabsVisited:tv,detailsVisited:dv,togglesVisited:gv,truncatedByBudget:tr,failingStates:fl})})();
}`;

export const VISUAL_AUDIT_MARKER = '/*inkbridge-visual-audit*/';

export function buildVisualAuditScript(options = {}) {
  const clean = {};
  if (Number.isInteger(options.stickyLimit) && options.stickyLimit !== 72) clean.stickyLimit = options.stickyLimit;
  const arg = Object.keys(clean).length ? JSON.stringify(clean) : '';
  return `${VISUAL_AUDIT_MARKER}return (${STATIC_AUDIT_BODY})(${arg});`;
}

export function buildInteractiveSweepScript(options = {}) {
  const clean = {};
  if (Number.isInteger(options.maxTabs) && options.maxTabs !== 40) clean.maxTabs = Math.max(0, Math.min(60, options.maxTabs));
  if (Number.isInteger(options.maxDetails) && options.maxDetails !== 40) clean.maxDetails = Math.max(0, Math.min(60, options.maxDetails));
  if (Number.isInteger(options.budgetMs) && options.budgetMs !== 1450) clean.budgetMs = options.budgetMs;
  const arg = Object.keys(clean).length ? JSON.stringify(clean) : '';
  return `/*inkbridge-interactive-sweep*/return (${INTERACTIVE_SWEEP_BODY})(${arg});`;
}

export const classroomChecks = [
  {
    id:'inkbridge-projection',
    title:'iPad 排版检查',
    description:'检查当前课件在 iPad 标准比例（1194 × 834）下的文字截断、横向越界、图片加载和变形。返回可疑元素位置，需结合设计判断。',
    prompt:'检查这份课件在 iPad 标准比例（1194 × 834）下的排版。请用排版检查插件检查 1194 × 834 下的题干、公式、图片和底部导航，定位并修复真实的截断及横向越界，复查改动。',
    script:`return (()=>{
      const w=innerWidth,h=innerHeight,issues=[];
      let visible=0;
      for(const e of Array.from(document.querySelectorAll('h1,h2,h3,h4,p,li,span,button,pre,td,math,svg,img,canvas')).slice(0,2000)){
        const r=e.getBoundingClientRect(),s=getComputedStyle(e);
        if(!r.width||!r.height||r.bottom<=0||r.top>=h||r.right<=0||r.left>=w||
           s.visibility!=='visible'||s.opacity==='0'||e.closest('[hidden],[aria-hidden="true"]'))continue;
        visible++;
        const reason=[];
        if(r.left < -2||r.right>w+2)reason.push('横向越界');
        if((/^(hidden|clip)$/.test(s.overflowX)&&e.scrollWidth>e.clientWidth+2)||
           (/^(hidden|clip)$/.test(s.overflowY)&&e.scrollHeight>e.clientHeight+2))reason.push('内容可能截断');
        if(e.tagName==='IMG'&&e.complete&&!e.naturalWidth)reason.push('图片未加载');
        if(e.tagName==='IMG'&&s.objectFit==='fill'&&e.naturalWidth&&e.naturalHeight&&
           Math.abs((r.width/r.height)/(e.naturalWidth/e.naturalHeight)-1)>0.08)reason.push('图片比例变化');
        if(reason.length&&issues.length<12)issues.push({element:e.localName,id:e.id.slice(0,50),
          text:(e.textContent||e.alt||'').trim().slice(0,48),x:Math.round(r.x),y:Math.round(r.y),reason});
      }
      return {ok:issues.length===0,viewport:[w,h],pageWidth:document.documentElement.scrollWidth,visible,issues}
    })()`
  },
  {
    id:'inkbridge-interaction',
    title:'交互控件',
    description:'检查按钮、折叠摘要与页签的触控热区（≥36px）、中心遮挡和禁用状态。',
    prompt:'用交互控件插件检查当前页面。实际点击、输入或拖动关键控件，修复意外遮挡、偏小热区（<36px）及失效交互并复验。',
    script:`return (()=>{
      const controls=document.querySelectorAll('button,summary,[role="tab"],a[href],input,select,textarea,[role=button],[role=slider],[onclick],canvas');
      let visible=0;
      const issues=[];
      const sel=e=>{
        if(e.id)return '#'+e.id;
        const c=e.className&&typeof e.className==='string'?'.'+e.className.trim().split(/\\s+/).slice(0,2).join('.'):'';
        const own=e.localName+c;
        const p=e.parentElement;
        if(p&&(p.id||(p.className&&typeof p.className==='string'&&p.className.trim()))){
          const pc=p.id?'#'+p.id:p.localName+'.'+p.className.trim().split(/\\s+/).slice(0,2).join('.');
          return pc+' '+own;
        }
        return own;
      };
      for(const e of Array.from(controls).slice(0,1000)){
        const r=e.getBoundingClientRect(),s=getComputedStyle(e);
        if(!r.width||!r.height||r.bottom<=0||r.top>=innerHeight||r.right<=0||r.left>=innerWidth||
           s.visibility!=='visible'||s.opacity==='0'||e.closest('[hidden],[aria-hidden="true"]'))continue;
        visible++;
        const x=(Math.max(0,r.left)+Math.min(innerWidth,r.right))/2,y=(Math.max(0,r.top)+Math.min(innerHeight,r.bottom))/2;
        const top=document.elementFromPoint(x,y),reason=[];
        if(e.disabled||e.getAttribute('aria-disabled')==='true')reason.push('已禁用');
        if(s.pointerEvents==='none')reason.push('不接收指针事件');
        else if(top&&!e.contains(top))reason.push('中心被覆盖 '+top.localName+'#'+top.id.slice(0,40));
        const rw=Math.round(r.width),rh=Math.round(r.height);
        const inlineLink=e.localName==='a'&&s.display==='inline'&&e.closest&&e.closest('p,li');
        if(!inlineLink&&Math.min(rw,rh)<36)reason.push('触控区域偏小('+rw+'x'+rh+'<36px)');
        if(reason.length&&issues.length<12){
          const selector=sel(e);
          issues.push({element:e.localName,id:(e.id||'').slice(0,50),selector,
            computed:{width:rw,height:rh},
            label:(e.getAttribute('aria-label')||e.textContent||'').trim().slice(0,48),
            x:Math.round(x),y:Math.round(y),reason,
            fix:Math.min(rw,rh)<36?selector+' { min-height: 36px; min-width: 36px; padding: 6px 12px; }':undefined});
        }
      }
      return {ok:issues.length===0,viewport:[innerWidth,innerHeight],visible,issues}
    })()`
  },
  {
    id:'inkbridge-visual-audit',
    title:'视觉、公式与全交互态巡检',
    description:'一键遍历页签/菜单/展开面板并还原初态，审计公式漏渲染、吸顶总高、真实重叠、字号分级与 36px 热区。',
    prompt:'运行视觉、公式与全交互态巡检插件，一次性排查全部隐藏页签/展开面板中的公式漏渲染、吸顶栏超厚、真实几何重叠、过小字号与 <36px 热区，按精确选择器修复后复验。',
    script:buildVisualAuditScript({ stickyLimit: 72 })
  }
];

export const builtinCommunityChecks = Object.freeze({
  'a11y-contrast': {
    id: 'inkbridge-a11y-contrast-audit',
    title: '无障碍对比度审计',
    description: '检测正文/控件 WCAG 对比度、缺失可访问名称的按钮与无 alt 图片。',
    script: `return (()=>{
      const W=innerWidth,H=innerHeight,D=document,G=getComputedStyle,issues=[];
      const parseRGB=s=>{const m=String(s||'').match(/rgba?\\((\\d+),\\s*(\\d+),\\s*(\\d+)(?:,\\s*([\\d.]+))?\\)/);return m?[+m[1],+m[2],+m[3],m[4]==null?1:+m[4]]:null};
      const lum=([r,g,b])=>[r,g,b].map(v=>{v/=255;return v<=0.03928?v/12.92:Math.pow((v+0.055)/1.055,2.4)}).reduce((a,v,i)=>a+v*[0.2126,0.7152,0.0722][i],0);
      const ratio=(a,b)=>{const l1=lum(a),l2=lum(b);return (Math.max(l1,l2)+0.05)/(Math.min(l1,l2)+0.05)};
      const bgOf=e=>{for(let n=e;n;n=n.parentElement){const c=parseRGB(G(n).backgroundColor);if(c&&c[3]>0.2)return c}return[255,255,255,1]};
      const vis=e=>{const r=e.getBoundingClientRect(),s=G(e);return r.width>1&&r.height>1&&r.bottom>0&&r.top<H&&r.right>0&&r.left<W&&s.visibility==='visible'&&+s.opacity>0&&!e.closest('[hidden],[aria-hidden="true"]')};
      const sel=e=>e.id?'#'+e.id:(e.localName+(typeof e.className==='string'&&e.className.trim()?'.'+e.className.trim().split(/\\s+/)[0]:''));
      for(const e of Array.from(D.querySelectorAll('h1,h2,h3,h4,p,li,a,button,label,span,td,th')).slice(0,220)){
        if(!vis(e)||issues.length>=10)continue;
        const txt=(e.textContent||'').trim();if(!txt)continue;
        const s=G(e),fg=parseRGB(s.color),bg=bgOf(e);
        if(fg&&bg){const cr=ratio(fg,bg),fs=parseFloat(s.fontSize)||14,min=fs>=18?3:4.5;if(cr<min)issues.push({id:sel(e),selector:sel(e),reason:['对比度偏低 '+cr.toFixed(2)+':1 (<'+min+':1)']})}
      }
      for(const b of Array.from(D.querySelectorAll('button,[role="button"]')).slice(0,120)){
        if(!vis(b)||issues.length>=14)continue;
        const name=(b.getAttribute('aria-label')||b.getAttribute('title')||b.textContent||'').trim();
        if(!name)issues.push({id:sel(b),selector:sel(b),reason:['按钮缺少可访问名称(aria-label/文本)']});
      }
      for(const img of Array.from(D.querySelectorAll('img')).slice(0,80)){
        if(!vis(img)||issues.length>=18)continue;
        if(!img.hasAttribute('alt'))issues.push({id:sel(img),selector:sel(img),reason:['图片缺少 alt 属性']});
      }
      return {ok:issues.length===0,viewport:[W,H],issues};
    })()`
  }
});
