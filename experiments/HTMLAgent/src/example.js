import { MODERN_BLANK_HTML } from './design-system.js';
export const blankHTML = MODERN_BLANK_HTML;

export const exampleHTML = `<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>对顶角 · 探索活动</title>
<style>
:root{--accent:#0f67d4;--ink:#1b1c20;--quiet:#616779;--paper:#ffffff;--hot:#cf632a}
*{box-sizing:border-box}
body{margin:0;background:var(--paper);color:var(--ink);font:16px/1.6 -apple-system,"PingFang SC",sans-serif}
main{min-height:100vh;display:flex;flex-direction:column;padding:clamp(19px,4vw,58px) 6vw clamp(18px,4vw,54px);max-width:1440px;margin:auto}
header,footer,.tune,.actions{display:flex;align-items:center;justify-content:space-between;gap:12px}
header{font-weight:600;font-size:clamp(12px,1.5vw,17px);color:var(--accent);letter-spacing:.06em}
.unit{font:italic 600 20px Georgia;color:var(--hot)} .unit span{font:500 13px -apple-system;color:var(--quiet)}
h1{font-size:clamp(27px,4.55vw,65px);letter-spacing:-.05em;line-height:1.28;margin:.65em 0 .32em;font-family:"Songti SC","STSong",serif}
.intro{color:var(--quiet);font-size:clamp(14px,1.85vw,23px);margin:0}
.figure{display:grid;grid-template-columns:minmax(0,1.6fr) minmax(180px,1fr);gap:5%;flex:1;align-items:center;margin:clamp(14px,3.5vh,35px) 0}
.diagram{position:relative;background:radial-gradient(circle,#ced7e5 .9px,transparent 1.1px);background-size:17px 17px;border-radius:15px;background-color:#f4f7fc;border:1px solid #dee4ee;padding:9px 15px 16px}
svg{display:block;width:100%;overflow:visible;max-height:44vh;min-height:150px}svg text{font:italic 23px Georgia;fill:var(--ink)}
.tune{font-size:13px;color:var(--quiet);font-weight:500;padding:0 5px}input{accent-color:var(--accent);width:100%;margin:0;min-width:38px}
.tune label{white-space:nowrap}.tune output{color:var(--accent);font-weight:700;min-width:32px;text-align:right}
.question{font-size:clamp(16px,2.25vw,31px);line-height:1.55;margin:7px 0 13px;font-weight:600}
small{font-weight:700;color:var(--hot);font-size:clamp(12px,1.48vw,19px);letter-spacing:.09em}
.math{font:italic 600 clamp(17px,2.5vw,28px) Georgia;color:var(--accent)}
#answer{color:var(--accent);font-weight:500;font-size:clamp(13px,1.65vw,21px);margin-top:14px;border-left:3px solid var(--accent);padding-left:12px}
button{font:inherit;cursor:pointer;border:0;background:var(--accent);border-radius:11px;color:white;padding:10px 20px;font-size:clamp(14px,1.6vw,19px);font-weight:600}
footer{border-top:1px solid #e1e5ed;padding-top:14px;color:var(--quiet);font-size:clamp(12px,1.4vw,16px)}
footer b{color:var(--accent);font-family:Georgia;margin-right:6px}footer button{font-size:inherit;color:var(--accent);padding:4px;background:transparent}
@media (max-width:560px){.figure{grid-template-columns:1fr;gap:20px}svg{max-height:32vh}.question{margin:4px 0 12px}main{padding:22px}.diagram{padding:8px 10px 13px}footer{margin-top:12px}}
</style>
</head>
<body>
<main>
  <header><span>七年级数学　/　相交线</span><div class="unit">01 <span>· 观察与猜想</span></div></header>
  <h1>寻找相等的角</h1>
  <p class="intro">拖动滑块，观察直线 AB 和 CD 相交时，两个涂色的角有什么关系。</p>
  <div class="figure">
    <div class="diagram">
      <svg viewBox="0 0 410 295" role="img" aria-label="直线 AB 与 CD 相交于 O，涂色角为一对对顶角">
        <g transform="translate(205 147)">
          <g id="sectors" fill="var(--accent)" fill-opacity=".23" stroke="var(--accent)" stroke-width="2">
            <path id="sector1"/><path id="sector2" transform="rotate(180)"/>
          </g>
          <g fill="none" stroke="var(--ink)" stroke-width="2.6" stroke-linecap="round">
            <path d="M-175 0 H175"/><path id="ray" d="M-139 0 H139"/>
          </g>
          <g><text x="-188" y="24">A</text><text x="175" y="24">B</text>
            <text id="c">C</text><text id="d">D</text><text x="-7" y="-14">O</text></g>
          <text id="a1" style="fill:var(--accent)">1</text><text id="a2" style="fill:var(--accent)">2</text>
          <circle r="4.6" fill="var(--ink)"/>
        </g>
      </svg>
      <div class="tune"><label for="angle">调整角度</label><input id="angle" type="range" min="30" max="78" value="48"><output id="degrees">48°</output></div>
    </div>
    <section>
      <small>想一想</small>
      <p class="question">转动直线 CD，<br><span class="math">∠1</span> 和 <span class="math">∠2</span> 还相等吗？</p>
      <button id="reveal">揭晓答案</button>
      <div id="answer" hidden>∠1 = ∠2。它们都和同一个角互补，所以对顶角相等。</div>
    </section>
  </div>
  <footer><span><b>O</b> 为两条直线的交点</span><button id="reset">重新观察 ↻</button></footer>
</main>
<script>
const get = id => document.getElementById(id);
function plot(){
  const angle = Number(get('angle').value), t = angle * Math.PI / 180;
  const x = Math.cos(t), y = Math.sin(t);
  get('ray').setAttribute('transform','rotate(' + (-angle) + ')');
  const arc = 'M0 0 H60 A60 60 0 0 0 ' + (60*x) + ' ' + (-60*y) + ' Z';
  get('sector1').setAttribute('d',arc);
  get('sector2').setAttribute('d',arc);
  function at(id, a, b){get(id).setAttribute('x',a);get(id).setAttribute('y',b)}
  at('c',-136*x-19,129*y+7);at('d',136*x+3,-129*y+4);
  at('a1',82*Math.cos(t/2)-6,-82*Math.sin(t/2)+7);
  at('a2',-82*Math.cos(t/2)-6,82*Math.sin(t/2)+7);
  get('degrees').textContent=angle+'°';
}
get('angle').oninput=plot;
get('reveal').onclick=()=>{const a=get('answer');a.hidden=!a.hidden;get('reveal').textContent=a.hidden?'揭晓答案':'收起答案'};
get('reset').onclick=()=>{get('angle').value=48;get('answer').hidden=true;get('reveal').textContent='揭晓答案';plot()};
plot();
</script>
</body>
</html>`;

export const demoPrompt = '把标题改为“对顶角为什么相等？”，用靛蓝色强调两个角，再点击“揭晓答案”验证。';
export const demoConfig = { provider: 'openai', model: 'offline-example' };

// A deterministic transport. The real agent, tools, preview and assertions still run locally.
export function demoTransport() {
  let turn = 0;
  const calls = [
    ['find_text',{query:'寻找相等的角'}],
    ['find_text',{query:'--accent:'}],
    ['replace_text',{changes:[
      {before:'<h1>寻找相等的角</h1>',after:'<h1>对顶角为什么相等？</h1>'},
      {before:'--accent:#0f67d4',after:'--accent:#5147bc'}
    ]}],
    ['run_browser',{width:1194,height:834,actions:[
      {op:'text',selector:'h1',text:'对顶角为什么相等？'},
      {op:'click',selector:'#reveal'}, {op:'visible',selector:'#answer'},
      {op:'text',selector:'#answer',text:'对顶角相等'}
    ]}]
  ];
  return async (body, signal) => {
    const request = JSON.parse(body);
    if (request.model !== demoConfig.model) throw new Error('演示模型配置无效。');
    await new Promise(resolve=>setTimeout(resolve,280));
    if (signal?.aborted) throw new DOMException('已停止','AbortError');
    const call = calls[turn++];
    const previous = request.messages.at(-1);
    const ok = previous?.role === 'tool' && JSON.parse(previous.content).ok;
    const message = call ? { role:'assistant',content:null,tool_calls:[
      {type:'function', id:'demo_'+turn, function:{name:call[0],arguments:JSON.stringify(call[1])}}
    ]} : {role:'assistant',content:ok
      ? '已改为提问式标题，并用靛蓝色标出两个对顶角。页面检查已点击“揭晓答案”，确认答案可见且结论正确。可以切到「改动」核对。'
      : '已完成演示步骤。检查发现问题，请打开「检查」查看详情。'};
    return {status:200,body:JSON.stringify({id:'demo',object:'chat.completion', created:1, model:demoConfig.model,
      choices:[{index:0,finish_reason:call?'tool_calls':'stop',message}]})};
  };
}
