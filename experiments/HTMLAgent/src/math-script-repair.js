import {parse} from 'sucrase/dist/parser/index.js';
import {TokenType as T} from 'sucrase/dist/parser/tokenizer/types.js';
import {normalizeSource, sourceFiles} from './project.js';

// 只处理 WebKit 已经定位到的普通字符串数据。模板、正则、代码、注释和合法 JS 转义原样保留。
const latex = new Set((
  'frac dfrac tfrac sqrt text vec cdot cdots ldots dots left right overline underline underbrace overbrace ' +
  'overset underset uparrow updownarrow overrightarrow binom times div bar hat sum prod int lim to infty ' +
  'sin cos tan cot sec csc arcsin arccos arctan log lg ln max min mathbb mathrm mathcal mathbf begin end ' +
  'alpha beta gamma delta epsilon varepsilon zeta eta theta lambda mu nu xi pi rho sigma tau phi varphi chi psi omega ' +
  'Delta Omega Sigma Phi Gamma Theta pm mp le ge ne leq geq neq sim approx equiv in notin cap cup mid subset ' +
  'subseteq supset supseteq complement emptyset forall exists neg Leftrightarrow Rightarrow implies circ perp parallel ' +
  'angle triangle therefore because degree partial nabla quad qquad'
).split(' '));
const brokenUnicode = /(?:^|[^\\])\\u(?:nderbrace|nderline|nderset|parrow|pdownarrow)\b/;
export function mayNeedMathRepair(project) {
  return !project.files && !!project.source && project.source.length<=1_000_000 && brokenUnicode.test(project.source);
}
const declarations = new Set([T._const, T._let, T._var]);
const dataTokens = new Set([T.bracketL,T.bracketR,T.braceL,T.braceR,T.colon,T.comma,T.string,T.num,T._true,T._false,T._null]);

function parseData(script) {
  try { return {script, tokens:parse(script,false,false,false).tokens}; }
  catch (err) {
    // 分块写入的静态题库有时缺最后一个 ]。只在新声明边界尝试一次，
    // 下方还要检查该括号正好闭合同一静态数组，并通过真实预览。
    const at=err.pos;
    if (!Number.isInteger(at) || !/^(?:const|let|var|function)\s/.test(script.slice(at)) ||
        !/\n[ \t]*$/.test(script.slice(0,at))) return null;
    const candidate=script.slice(0,at)+'];\n'+script.slice(at);
    try { return {script:candidate,tokens:parse(candidate,false,false,false).tokens,closing:at}; }
    catch { return null; }
  }
}

function literalEnd(tokens, start) {
  let depth=0;
  for(let i=start;i<tokens.length;i++){
    const type=tokens[i].type;
    if(type===T.bracketL)depth++;
    if(type===T.bracketR && --depth===0)return i;
    if(!dataTokens.has(type) && !(type===T.name && tokens[i+1]?.type===T.colon))return -1;
  }
  return -1;
}

function escapeFormula(raw) {
  const math=/\$[^$]*\$/.test(raw);
  if(!math && (raw.includes('://') || /[A-Za-z]:\\/.test(raw)))return raw;
  const cases=raw.includes('\\begin{cases}') && raw.includes('\\end{cases}');
  return raw.replace(/(\\+)([a-zA-Z]+|[{}!,;: ])/g,(part,slashes,name)=>{
    if(slashes.length===1 && (latex.has(name) || (math && /^[{}!,;: ]$/.test(name))))return '\\'+part;
    if(cases && slashes.length===2 && /^[a-zA-Z]$/.test(name))return '\\\\'+part;
    return part;
  });
}

// 候选结果不写文件。调用方只可在完全权限下对工作副本复查通过后提交。
export function mathRepairCandidate(project,report) {
  const issue=report?.errors?.find(e=>/^【源码 .+?\.js 第 \d+ 行/.test(e) && /SyntaxError.*(?:\\u|unicode)/i.test(e));
  if(!issue || !mayNeedMathRepair(project))return;
  const [,path,row]=/^【源码 (.+?\.js) 第 (\d+) 行/.exec(issue);
  const slots=sourceFiles(project.source).files.filter(f=>f.tag==='script' && f.path===path);
  if(slots.length!==1)return;
  const {start,end}=slots[0];
  const parsed=parseData(project.source.slice(start,end));
  if(!parsed)return;
  const {script,tokens,closing}=parsed;
  const lines=script.split('\n');
  if(!brokenUnicode.test(lines[Number(row)-1]||''))return;
  const lineStart=lines.slice(0,Number(row)-1).reduce((n,l)=>n+l.length+1,0);
  const lineEnd=lineStart+lines[Number(row)-1].length;
  for(let i=3;i<tokens.length && tokens[i].start<=lineEnd;i++){
    if(tokens[i].type!==T.bracketL || tokens[i-1].type!==T.eq || tokens[i-2].type!==T.name ||
       !declarations.has(tokens[i-3].type))continue;
    const last=literalEnd(tokens,i);
    if(last<0 || (closing!=null && tokens[last].start!==closing))continue;
    const values=tokens.slice(i+1,last).filter(t=>t.type===T.string);
    if(!values.some(t=>t.start>=lineStart && t.start<lineEnd && brokenUnicode.test(script.slice(t.start,t.end)) &&
      /\$[^$]*\$/.test(script.slice(t.start,t.end))))continue;
    let cursor=0, fixed=0;
    const parts=[];
    for(const t of values){
      const raw=script.slice(t.start,t.end);
      const corrected=escapeFormula(raw);
      if(corrected===raw)continue;
      parts.push(script.slice(cursor,t.start),corrected);
      cursor=t.end;
      fixed++;
    }
    if(!fixed)return;
    parts.push(script.slice(cursor));
    const source=project.source.slice(0,start)+parts.join('')+project.source.slice(end);
    return {project:normalizeSource(project,source),path,fixed,closedArray:closing!=null};
  }
}
