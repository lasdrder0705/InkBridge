import {el,btn,box,input,field,dateText,toast} from './ui.js';
import {native} from './bridge.js';
import {syncWorkspace,attachWorkspace,currentBranch,invalidateGoal} from './workspaces.js';
import {restore} from './revisions.js';
import {gitLog,compareCommits,createBranch,switchBranch,renameBranch,deleteBranch,mergeBranch,exportGitZip} from './localgit.js';

function encode(bytes){
  let out='';
  for(let i=0;i<bytes.length;i+=24576)out+=btoa(String.fromCharCode(...bytes.subarray(i,i+24576)));
  return out;
}
export function gitPanel(api) {
  const {book,modal,close,confirmChoice,flush,fileOperation,save,refresh,keep,stageRestored}=api;
  const back=()=>btn('返回',show);
  const labelOf=name=>book.git.branches.find(b=>b.name===name);
  const guard=()=>{
    if(book.pending||book.buffer!=null)throw new Error('请先提交或放弃当前改动，再切换分支或合并。');
  };
  async function mutate(change,{moving=false,merging=false}={}){
    return fileOperation(async()=>{
      await flush();
      syncWorkspace(book);
      const previous={...book};
      try{
        const result=change();
        if(result?.kind==='conflict')return result;
        if(moving)attachWorkspace(book);
        if(merging&&result?.kind!=='up-to-date'){
          book.workspace=structuredClone(book.workspace);
          invalidateGoal(book);
        }
        await save();
        close();
        await refresh(moving||merging);
        return result;
      } catch(e) {
        Object.assign(book,previous);
        throw e;
      }
    });
  }
  function changeName(old='',fromN){
    const name=input(old, '例如 课堂演示、练习版 或 feature/图形');
    name.id='branch-input';name.maxLength=100;
    const apply=async()=>{
      const value=name.value.trim();
      if(!value)throw new Error('请填写分支名称。');
      if(old===value)return show();
      if(!old)guard();
      await mutate(()=>old?renameBranch(book,old,value):createBranch(book,value,fromN),{moving:!old});
      toast(old?'分支已更名为 '+value:'已创建并切换至 '+value);
    };
    modal(old?'重命名分支':'新建 Git 分支',[
      field('分支名',name),
      el('p','subtle',old?'只更改这个分支的名称，已提交的历史保持不变。':
        '从提交 #'+(fromN??currentBranch(book).head)+' 创建并切换到新分支。两个分支可以独立修改。')
    ],[back(),btn(old?'保存名称':'创建并切换',apply,'primary')]);
    name.focus();name.select();
  }
  function commit(){
    const t=input(book.pending?.label||'修改课件');
    t.id='commit-message';t.maxLength=150;
    modal('提交到 '+book.git.current,[
      field('提交说明',t,'这段文字会进入仓库历史。请勿写入密钥和私密信息。'),
      el('p','subtle','保存本次改动并在当前分支创建一次 Git 提交。')
    ],[back(),btn('提交',async()=>{close();await keep(t.value.trim()||'修改课件')},'primary','tick')]);
    t.focus();t.select();
  }
  function diff(from,to,after=show){
    const d=compareCommits(book,from,to);
    const list=el('div','changes-list');
    list.append(el('p','subtle','新增 '+d.added+' 行，删除 '+d.removed+' 行，'+d.assets.length+' 项素材变化。'));
    for(const text of d.assets)list.append(el('p','tiny',text));
    for(const part of d.segments){
      const block=el('div','diff '+part.kind);
      part.lines.forEach((s,i)=>block.append(box('diff-line',el('span','line-num',(part.kind==='add'?'+ ':'− ')+(part.start+i)),el('code','',s||' '))));
      list.append(block);
    }
    if(d.clipped)list.append(el('p','subtle','改动量较大，仅列出了部分行。'));
    modal('比较提交 #'+d.before.n+' → #'+d.after.n,[list],[btn('返回',after,'primary')],true);
  }
  async function merge(name,resolution){
    guard();
    const r=await mutate(()=>mergeBranch(book,name,resolution),{merging:true});
    if(r.kind==='conflict'){
      const confirmVersion=side=>confirmChoice('使用'+(side==='ours'?'当前':'来源')+'分支的完整版本？',
        '将保留两条提交历史，以所选一方的整份课件生成合并提交。另一侧本次的内容不会自动拼接。','确认合并',()=>merge(name,side));
      const reopen=()=>conflict();
      function conflict(){
        modal('存在合并冲突',[
          el('p','error',r.reason),
          el('p','subtle','分支内容未变。可以比较两个版本再决定，也可以返回修改后重新合并。'),
          btn('查看两版差异',()=>diff(r.ours,r.theirs,reopen),'secondary','diff')
        ],[back(),btn('保留当前整版',()=>confirmVersion('ours')),btn('采用来源整版',()=>confirmVersion('theirs'),'primary')],true);
      }
      conflict();return;
    }
    toast(r.kind==='up-to-date'?'当前分支已经包含这个版本。':'分支已合并到 #'+r.head+'，请再运行检查。');
  }
  function actions(name){
    const active=name===book.git.current;
    const items=[el('p','subtle','最新提交 #'+labelOf(name).head)];
    const add=(label,fn,glyph='')=>items.push(btn(label,fn,'secondary',glyph));
    if(!active){
      add('切换到此分支',async()=>{guard();await mutate(()=>switchBranch(book,name),{moving:true});toast('已切换至 '+name)},'arrow');
      add('与当前分支比较',()=>diff(currentBranch(book).head,labelOf(name).head,()=>actions(name)),'diff');
      add('合并到 '+book.git.current,()=>{guard();confirmChoice('合并分支？','将 '+name+' 的提交并入 '+book.git.current+'。存在冲突时会暂停，让你先比较和选择。','合并',()=>merge(name))},'plus');
    }
    add('查看提交记录',()=>log(name),'history');
    add('重命名分支',()=>changeName(name));
    if(!active)items.push(btn('删除已合并的分支',()=>confirmChoice('删除分支 '+name+'？','已被当前分支包含的提交仍会保留。这个分支独立的对话和目标将被删除。未合并内容会阻止删除。',
      '删除分支',async()=>{await mutate(()=>deleteBranch(book,name));toast('已删除 '+name)},true),'danger-link'));
    modal(name,[box('command-list',...items)],[back()]);
  }
  function log(name){
    const history=gitLog(book,name);
    const nodes=history.map(c=>{
      const when='#'+c.n+' · '+dateText(c.at)+(c.parents.length===2?' · 合并 #'+c.parents.join(' 与 #'):'');
      return box('record',box('two-lines',el('strong','',c.label),el('span','tiny',when)),
        btn('操作',()=>detail(c,name),'secondary mini'));
    });
    modal(name+' · '+history.length+' 次提交',nodes,[back()],true);
  }
  function detail(c,name){
    const head=currentBranch(book).head;
    const nodes=[el('p','dialog-text',c.label)];
    if(c.parents.length)nodes.push(btn('与上一版比较',()=>diff(c.parents[0],c.n,()=>detail(c,name)),'secondary','diff'));
    if(c.n!==head){
      nodes.push(btn('与当前版比较',()=>diff(head,c.n,()=>detail(c,name)),'secondary','diff'));
      nodes.push(btn('在当前分支预览此版',()=>{guard();restore(book,c.n);close();stageRestored()},'secondary','eye'));
    }
    nodes.push(btn('从这里建立分支',()=>{guard();changeName('',c.n)},'secondary','plus'));
    modal('提交 #'+c.n,[box('command-list',...nodes)],[btn('返回记录',()=>log(name))]);
  }
  function archive(){
    confirmChoice('导出本地 Git 仓库？','ZIP 内含各分支已提交的 HTML、内嵌图片和提交说明。相对路径引用的本地素材需另行保留。未提交的候选稿、对话、目标和连接设置不会进入仓库。解压后进入课件目录，就能使用 Git。','导出 ZIP',async()=>{
      await flush();
      await fileOperation(async()=>{
        const zip=await exportGitZip(book,bytes=>native('gitDigest',{data:encode(bytes)}));
        if(await native('exportArchive',{data:encode(zip),name:book.name}))toast('已导出本地 Git 仓库。');
      });
    });
  }
  function show(){
    const branch=currentBranch(book);
    const nodes=[
      box('record',box('two-lines',el('strong','',book.name),
        el('span','tiny','本机仓库 · '+branch.name+' · #'+branch.head)),
        book.pending||book.buffer!=null?btn('提交改动',commit,'primary mini','tick'):el('span','badge grey','已提交')),
      el('p','subtle','每次接受改动都会创建提交。分支分别保存课件、对话和目标。'),
      btn('提交记录与版本比较',()=>log(book.git.current),'secondary','history')
    ];
    for(const b of [branch,...book.git.branches.filter(b=>b!==branch)]){
      nodes.push(box('record',box('two-lines',btn(b.name,()=>actions(b.name),'name-link',b===branch?'tick':'branch'),
        el('span','tiny',(b===branch?'当前分支 · ':'')+'#'+b.head)),
        btn('管理',()=>actions(b.name),'secondary mini')));
    }
    modal('Git 分支',nodes,[btn('导出仓库',archive,'secondary','export'),btn('新建分支',()=>{guard();changeName()},'primary','plus')],true);
  }
  show();
}
