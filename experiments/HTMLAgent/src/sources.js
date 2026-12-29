import { limit } from './edits.js';

export function publicLink(input) {
  const text=String(input||'').trim();
  let url;
  try {url=new URL(/^[\w.-]+\.[a-z]{2,}([/?#]|$)/i.test(text)?'https://'+text:text)}
  catch {throw new Error('请输入完整的网址，例如 https://example.org/。')}
  if(url.protocol==='http:')url.protocol='https:';
  const h=url.hostname.toLowerCase();
  if(url.protocol!=='https:'||url.port||url.username||url.password||url.href.length>3072||
    !/^([a-z0-9][a-z0-9-]{0,62}\.)+[a-z][a-z0-9-]{1,62}$/.test(h)||
    /\.(localhost|local|internal|onion|lan|arpa|home)$/.test(h))
    throw new Error('请输入公开的 HTTPS 链接，不要附带用户名或密码。');
  // Nested links, signed download URLs and OAuth callbacks may carry secrets
  // after the fragment, in an encoded query string or using camel-case keys.
  for(let query of [url.search,url.hash]) {
    for(let i=0;i<4;i++){
      const normalized=query.normalize('NFKC').toLowerCase();
      const sensitive=normalized.split(/[?&#;\/]/).some(part=>{
        if(!/[=:]/.test(part))return false;
        const key=part.split(/[=:]/,1)[0].replace(/[^a-z0-9]/g,'');
        return /(?:token|signature|credential|secret|apikey|accesskey(?:id)?|password|passwd|authorization|sessionid|securitykey|signedheaders)$/.test(key)||
          /^(?:key|sig|auth|code|jwt|session|bearer|pwd|cookie|oauth|assertion|ticket|samlresponse)$/.test(key);
      });
      if(sensitive||/(?:^|[#?&=])eyj[a-z0-9_-]+\.[a-z0-9_-]+\./i.test(normalized))
        throw new Error('此地址可能带有访问凭据，请移除敏感参数后再引用。');
      let decoded;
      try{decoded=decodeURIComponent(query)}catch{decoded=query.replace(/%([0-9a-f]{2})/ig,(_,x)=>String.fromCharCode(parseInt(x,16)))}
      if(decoded===query)break;
      if(i===3)throw new Error('此链接包含多层编码，请粘贴简化后的公开网址。');
      query=decoded;
    }
  }
  return url.href;
}
export function readableText({body,plain}) {
  if(plain)return {title:'',excerpt:limit(body,8400)};
  // Parse in an inert document. Never import, render, or run any of its nodes.
  const page=new DOMParser().parseFromString(body,'text/html');
  for(const node of page.querySelectorAll('script,noscript,style,svg,iframe,template,form,nav,aside,footer,dialog,[hidden],[aria-hidden="true"]'))node.remove();
  const main=page.querySelector('article,main,[role=main]')||page.body;
  const parts=[];
  let count=0;
  const iter=page.createNodeIterator(main,NodeFilter.SHOW_TEXT);
  let node;
  while((node=iter.nextNode())&&count<10000){
    const part=node.data.slice(0,10000).trim();
    if(part){count+=part.length;parts.push(part)}
  }
  const excerpt=limit(parts.join(' ').replace(/\s+/g,' ').trim(),8400);
  if(!excerpt)throw new Error('没有可摘录的正文。动态网页可以在浏览器中手动打开后引用。');
  return {title:limit(page.title,150),excerpt};
}

// The assistant can open only IDs from this turn. No arbitrary request URL,
// method, headers, body, cookies or privileged browser commands from a model.
export function makeSources(links,fetchPage,confirmSearch,parse=readableText) {
  let attempts=0;
  const sources=[];
  function add(row){
    let url;
    try{url=publicLink(row.url)}catch{return null}
    let entry=sources.find(item=>item.url===url);
    if(!entry){
      entry={id:sources.length+1,url,title:limit(row.title||new URL(url).hostname,160),excerpt:limit(row.excerpt,480)};
      sources.push(entry);
    }
    return entry;
  }
  for(const row of links)add(row);
  return {
    sources,
    async search(query) {
      const plain=query.normalize('NFKC').trim();
      if(!plain||plain.length>160||/[\0-\x1f<>]|(?:data|inkasset|file|https?):|(?:bearer|authorization|api[-_ ]?key|password|access[-_ ]?token)\s*[:= ]|(?:%[a-f0-9]{2}){5,}|[a-z0-9+/=_-]{40,}|\bsk-[\w-]{12,}/i.test(plain))
        throw new Error('请使用简短通用关键词，不能包含代码、地址、凭据或编码数据。');
      if(++attempts>6)throw new Error('本次最多使用 6 次联网工具。');
      if(!await confirmSearch(query))throw new Error('用户未同意这次搜索，请使用现有资料。');
      const {results}=await fetchPage('search',query);
      const items=results.slice(0,6).map(add).filter(Boolean);
      if(!items.length)throw new Error('没有可以安全打开的结果。');
      return {results:items};
    },
    async read(id) {
      if(++attempts>6)throw new Error('本次最多使用 6 次联网工具。');
      const item=sources.find(row=>row.id===id);
      if(!item)throw new Error('来源编号不存在，请从可用结果选择。');
      const data=await fetchPage('read',item.url);
      const info=parse(data);
      return {id,url:item.url,title:info.title||item.title,excerpt:info.excerpt};
    }
  };
}
