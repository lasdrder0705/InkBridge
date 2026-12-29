import test from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
import { unzipSync } from 'fflate';
import { fromHTML, materialize } from '../src/project.js';
import { newBook, active, base, accept, reject, stage, restore, encodeBook, decodeBook } from '../src/revisions.js';
import { createBranch, switchBranch, renameBranch, deleteBranch, gitLog, getCommit, mergeBranch,
  compareCommits, exportGitZip } from '../src/localgit.js';

const asset = 'data:image/png;base64,QUJD';
const html = '<h1>标题</h1>\r\n<img src="'+asset+'">\r\n<p>段落</p>';
const lesson = () => newBook(fromHTML('演示.html',html),'起点');
const roundTrip = b => decodeBook(encodeBook(b),b.id);
const branch = b => b.git.branches.find(r=>r.name===b.git.current);
function edit(b, before, after, label) {
  const project = base(b);
  stage(b,{...project,source:project.source.replace(before,after)},'自动标题');
  return accept(b,label);
}
function splitHistory(original, feature, main) {
  const b = newBook(fromHTML('重复行.html',original),'初始');
  createBranch(b,'feat');
  edit(b,original,feature,'分支修改');
  switchBranch(b,'main');
  edit(b,original,main,'主线修改');
  return b;
}

test('迁移旧副本时保留原版本号、草稿和中断会话，旧记录可从完整日志恢复',()=>{
  const revision = (n,source) => ({n,source,at:n*1000,label:'第'+n+'版',assets:[]});
  const payload = JSON.stringify({format:1,id:'legacy',name:'旧.html',truncated:true,
    versions:[revision(1,0),revision(9,1)],pending:revision(10,2),buffer:3,
    sources:['初版','最近确认','候选','未预览'],urls:[],messages:[{status:'busy',steps:[{status:'busy'}]}]});
  const b = decodeBook(payload,'legacy');
  assert.equal(b.git.current,'main');
  assert.deepEqual(getCommit(b).parents,[1]);
  assert.equal(b.messages[0].steps[0].status,'error');
  assert.equal(b.buffer,'未预览');
  assert.equal(active(b).source,'候选');
  assert.throws(()=>accept(b),/预览/);
  reject(b);
  for (let i=0;i<18;i++) edit(b,'最近确认','最近确认!', '继续修改');
  const saved = roundTrip(b);
  assert.equal(saved.versions.length,12);
  assert.equal(saved.truncated,true);
  assert.deepEqual(gitLog(saved).slice(-3).map(c=>c.n),[10,9,1]);
  assert.equal(gitLog(saved).length,20);
  restore(saved,9);
  assert.equal(active(saved).source,'最近确认');
  assert.equal(getCommit(saved).n,27);
  assert.deepEqual(accept(saved).parents,[27]);
});

test('分支切换保护未确认源码，提交、还原与会话各自独立，重开仍复用同一素材',()=>{
  const b = lesson();
  branch(b).workspace = {chats:[{id:'c',items:[]}],activeChat:'c',goal:{title:'步骤一'}};
  createBranch(b,'教学/方案甲');
  branch(b).workspace.goal.title = '步骤二';
  branch(b).workspace.chats[0].items.push('仅在方案甲');
  assert.equal(b.git.branches[0].workspace.goal.title,'步骤一');
  b.buffer = '';
  assert.throws(()=>switchBranch(b,'main'),/未提交/);
  assert.throws(()=>createBranch(b,'新分支'),/未提交/);
  assert.throws(()=>mergeBranch(b,'main'),/未提交/);
  assert.equal(b.buffer,'');
  stage(b,{...base(b),source:'甲稿'},'临时说明');
  assert.throws(()=>switchBranch(b,'main'),/未提交/);
  assert.equal(accept(b,'班级甲').n,2);
  renameBranch(b,'教学/方案甲','教学/甲');
  assert.equal(b.git.current,'教学/甲');
  assert.throws(()=>deleteBranch(b,'教学/甲'),/当前/);
  switchBranch(b,'main');
  assert.equal(materialize(active(b)),html);
  assert.throws(()=>deleteBranch(b,'教学/甲'),/未合并/);
  assert.equal(edit(b,'标题','乙稿','班级乙').n,3);
  const raw = JSON.parse(encodeBook(b));
  assert.deepEqual(raw.urls,[asset]);
  assert.equal(raw.sources.length,3);
  assert.equal(raw.git.commits.some(c=>'workspace' in c),false);
  const copy = roundTrip(b);
  assert.deepEqual(gitLog(copy).map(c=>c.n),[3,1]);
  assert.deepEqual(gitLog(copy,'教学/甲').map(c=>c.n),[2,1]);
  assert.equal(getCommit(copy,2).label,'班级甲');
  assert.equal(branch(copy).workspace.goal.title,'步骤一');
  switchBranch(copy,'教学/甲');
  assert.deepEqual(branch(copy).workspace.chats[0].items,['仅在方案甲']);
  assert.equal(active(copy).source,'甲稿');
  createBranch(copy,'起点',1);
  assert.equal(branch(copy).workspace,undefined);
  assert.deepEqual(gitLog(copy).map(c=>c.n),[1]);
  restore(copy,3);
  assert.match(active(copy).source,/乙稿/);
  reject(copy);
  assert.equal(materialize(active(copy)),html);
  assert.deepEqual(compareCommits(copy,1,3).segments.map(s=>s.kind),['delete','add']);
});

test('分支路径和持久化图经过校验，错误不覆盖工作区',async()=>{
  const b = lesson();
  for (const name of ['','MAIN','main/sub','../config','-abc','/abs','abc/','a//b','a/.hidden',
    'HEAD','a..b','a.lock','a\\b','bad\nname','x@{1}','NUL','a:2','x'.repeat(129)]) {
    assert.throws(()=>createBranch(b,name),/分支/);
  }
  assert.equal(b.git.branches.length,1);
  createBranch(b,'lesson/one');
  assert.throws(()=>renameBranch(b,'main','lesson'),/冲突/);
  assert.throws(()=>createBranch(b,'LESSON/two'),/冲突/);
  assert.equal(b.git.current,'lesson/one');
  edit(b,'标题','课题','一个提交');
  for (const corrupt of [
    git=>git.commits[1].parents=[2], git=>git.commits[1].parents=[1,1], git=>git.branches[0].head=7,
    git=>git.branches[0].name='../hooks', git=>git.current='gone', git=>git.branches[1].head=1,
    git=>git.commits[0].assets[0].data=5,
  ]) {
    const raw = JSON.parse(encodeBook(b));
    corrupt(raw.git);
    assert.throws(()=>decodeBook(JSON.stringify(raw),b.id));
  }
  branch(b).workspace = {chats:['文'.repeat(180000)]};
  assert.doesNotThrow(()=>encodeBook(b));
  branch(b).workspace = {chats:['文'.repeat(1400000)]};
  assert.throws(()=>encodeBook(b),/4 MiB/);
  b.git.branches[0].name = '../../outside';
  await assert.rejects(exportGitZip(b),/分支/);
});

test('快进、已合并和安全删除按可达关系判断，并保留目标分支的会话',()=>{
  const b = lesson();
  branch(b).workspace = {goal:{title:'主线'}};
  createBranch(b,'补充');
  branch(b).workspace.goal.title = '支线';
  edit(b,'标题','新标题','修改标题');
  switchBranch(b,'main');
  assert.equal(mergeBranch(b,'补充').kind,'fast-forward');
  assert.equal(branch(b).workspace.goal.title,'主线');
  assert.equal(getCommit(b).n,2);
  assert.equal(mergeBranch(b,'补充').kind,'up-to-date');
  deleteBranch(b,'补充');
  assert.equal(roundTrip(b).git.branches.length,1);
});

test('三方合并保留两边互不重叠的行、CRLF 和素材，双亲提交可追溯',()=>{
  const b = lesson();
  createBranch(b,'新图');
  const image = {...base(b).assets[0],url:'data:image/png;base64,REVG'};
  stage(b,{...base(b),assets:[image],source:base(b).source.replace('段落','摘要')},'改图文');
  accept(b);
  switchBranch(b,'main');
  edit(b,'标题','主标题','改标题');
  assert.equal(mergeBranch(b,'新图').kind,'merged');
  assert.equal(materialize(base(b)),html.replace('标题','主标题').replace('段落','摘要').replace(asset,image.url));
  assert.equal(compareCommits(b,3).assets.length,1);
  assert.deepEqual(getCommit(b).parents,[3,2]);
  deleteBranch(b,'新图');
  const saved = roundTrip(b);
  assert.deepEqual(gitLog(saved).map(c=>c.n),[4,3,2,1]);
  assert.deepEqual(saved.versions.map(c=>c.n),[1,3,4]);
});

test('重复的四道填空题按原行合并，保留题数、相同修改、换行符和末行',()=>{
  for (const sep of ['\n','\r\n','\r']) {
    const list = (...items)=>['<ol>',...Array.from({length:4},(_,i)=>'<li>'+(items[i] || '待填写')+'</li>'),'</ol>'].join(sep);
    const b = splitHistory(list(),list('第一题'),list(null,'第二题'));
    assert.equal(mergeBranch(b,'feat').kind,'merged');
    assert.equal(base(b).source,list('第一题','第二题'));
    const many = splitHistory(list(),list('甲',null,'丙'),list(null,'乙','丙','丁'));
    assert.equal(mergeBranch(many,'feat').kind,'merged');
    assert.equal(base(many).source,list('甲','乙','丙','丁'));
  }
});

test('无法区分重复行的增删或会粘连末行时不写入，位置明确的增删可以合并',()=>{
  const repeat = n=>'<ol>\n'+'待填写\n'.repeat(n)+'</ol>';
  for (const [original,feature,main] of [
    [repeat(4),repeat(5),repeat(3)],
    [repeat(4),repeat(3),repeat(4).replace('待填写','已填写')],
    ['待填写\n待填写','待填写','待填写\n已填写'],
    ['标题\n','标题','标题\n正文\n'],
  ]) {
    const b = splitHistory(original,feature,main);
    const snapshot = encodeBook(b);
    assert.equal(mergeBranch(b,'feat').kind,'conflict');
    assert.equal(encodeBook(b),snapshot);
  }
  const b = splitHistory('甲\n乙\n丙\n','甲\n丙\n','甲\n乙\n丙\n丁\n');
  assert.equal(mergeBranch(b,'feat').kind,'merged');
  assert.equal(base(b).source,'甲\n丙\n丁\n');
});

test('大段共同源码先裁剪，不对超大改写做不确定合并',()=>{
  const middle = '占位\n'.repeat(100001);
  const original = '开头\n'+middle+'末尾';
  const b = splitHistory(original,'序言\n'+middle+'末尾','开头\n'+middle+'小结');
  assert.equal(mergeBranch(b,'feat').kind,'merged');
  assert.equal(base(b).source,'序言\n'+middle+'小结');
  const rewrite = splitHistory(original,'更新\n'.repeat(100001),'开头\n'+middle+'小结');
  assert.equal(mergeBranch(rewrite,'feat').kind,'conflict');
  assert.equal(getCommit(rewrite).n,3);
});

test('同一行或同编号素材冲突时原封保留两边，用户明确选择后才生成合并提交',()=>{
  for (const conflict of ['行','图']) {
    const b = lesson();
    createBranch(b,'来源');
    for (const [name,text,url] of [['来源','来源标题','REVG'],['main','主线标题','R0hJ']]) {
      switchBranch(b,name);
      if (conflict === '行') edit(b,'标题',text,'改标题');
      else {
        const image = {...base(b).assets[0],url:'data:image/png;base64,'+url};
        stage(b,{...base(b),assets:[image]},'替换图片');
        accept(b);
      }
    }
    const prior = encodeBook(b);
    const result = mergeBranch(b,'来源');
    assert.equal(result.kind,'conflict');
    assert.match(result.reason,conflict === '行' ? /行/ : /素材/);
    assert.throws(()=>mergeBranch(b,'来源','unknown'));
    assert.equal(encodeBook(b),prior);
    for (const resolution of ['ours','theirs']) {
      const fork = roundTrip(b);
      assert.equal(mergeBranch(fork,'来源',resolution).kind,'merged');
      assert.deepEqual(getCommit(fork).parents,[3,2]);
      assert.deepEqual(base(fork),getCommit(fork,result[resolution]).project);
    }
  }
});

test('替换图片与移除图片引用冲突时不会让换图悄然消失',()=>{
  const b = lesson();
  createBranch(b,'换图');
  const image = {...base(b).assets[0],url:'data:image/png;base64,REVG'};
  stage(b,{...base(b),assets:[image]},'替换素材');
  accept(b);
  switchBranch(b,'main');
  edit(b,'<img src="inkasset://a1">','','移除图片');
  const current = encodeBook(b);
  const result = mergeBranch(b,'换图');
  assert.equal(result.kind,'conflict');
  assert.match(result.reason,/引用/);
  assert.equal(encodeBook(b),current);
});

test('Git ZIP 经桌面 git fsck、log、status 与双向 checkout 验证，工作树不带草稿或会话',async t=>{
  const b = lesson();
  createBranch(b,'教学/甲');
  edit(b,'段落','小结','调整正文');
  switchBranch(b,'main');
  edit(b,'标题','新标题','调整标题');
  mergeBranch(b,'教学/甲');
  branch(b).workspace = {goal:{title:'不导出的目标'},chats:[{id:'私密对话'}]};
  stage(b,{...base(b),source:'未提交的修改'},'候选');
  b.buffer='未预览的源码';
  const entries = unzipSync(await exportGitZip(b));
  const dir = mkdtempSync(join(tmpdir(),'inkbridge-localgit-'));
  t.after(()=>rmSync(dir,{recursive:true,force:true}));
  for (const [path,bytes] of Object.entries(entries)) {
    assert.match(path,/^(?:index\.html|\.git\/(?:HEAD|config|index|objects\/[0-9a-f]{2}\/[0-9a-f]{38}|refs\/heads\/(?:main|教学\/甲)))$/u);
    const file = join(dir,path);
    mkdirSync(dirname(file),{recursive:true});
    writeFileSync(file,bytes);
  }
  const git = (...args) => execFileSync('git',['-c','core.hooksPath=/dev/null',...args],{
    cwd:dir,encoding:'utf8',env:{PATH:process.env.PATH,HOME:dir,GIT_CONFIG_NOSYSTEM:'1',GIT_CONFIG_GLOBAL:'/dev/null'},
  });
  assert.equal(git('fsck','--full','--strict'),'');
  assert.equal(git('status','--porcelain'),'');
  assert.equal(git('branch','--show-current').trim(),'main');
  assert.equal(git('rev-list','--count','--all').trim(),'4');
  assert.equal(git('log','-1','--format=%P').trim().split(' ').length,2);
  const messages = git('log','--all','--format=%B');
  assert.match(messages,/调整正文/);
  assert.doesNotMatch(messages,/目标|私密|候选/);
  const original = materialize(base(b));
  assert.equal(readFileSync(join(dir,'index.html'),'utf8'),original);
  git('checkout','-q','教学/甲');
  assert.equal(readFileSync(join(dir,'index.html'),'utf8'),materialize(getCommit(b,2).project));
  git('checkout','-q','main');
  assert.equal(git('show','HEAD:index.html'),original);
  assert.equal(git('status','--porcelain'),'');
  const expected = git('rev-parse','HEAD').trim();
  t.mock.getter(globalThis,'crypto',()=>({}));
  const fallback = bytes=>createHash('sha1').update(bytes).digest('hex');
  const alternate = unzipSync(await exportGitZip(roundTrip(b),fallback));
  assert.equal(new TextDecoder().decode(alternate['.git/refs/heads/main']).trim(),expected);
  assert.deepEqual(alternate['.git/index'],entries['.git/index']);
  await assert.rejects(exportGitZip(b,()=> 'bad'),/计算失败/);
});
