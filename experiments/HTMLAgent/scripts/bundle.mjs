import {build} from 'esbuild';
import {readFileSync,writeFileSync,mkdirSync,existsSync} from 'node:fs';
import path from 'node:path';
import {randomBytes} from 'node:crypto';
import {fileURLToPath} from 'node:url';
import {zlibSync} from 'fflate';
import {hasMathOrKatexHints} from '../src/compiler.js';
import {getBuiltinRuntimeCode} from '../src/runtimes.js';

process.chdir(fileURLToPath(new URL('..',import.meta.url)));
const output=process.env.LAB_RESOURCES||'build/resources', browser=process.argv.includes('--browser-test');
mkdirSync(output,{recursive:true});
const config={
  entryPoints:['src/main.js'],bundle:true,minify:true,target:'safari17',platform:'browser',
  format:'iife',charset:'utf8',write:false,metafile:true,legalComments:'inline',
  define:{'process.env.NODE_ENV':'"production"'},
  supported:{'inline-script':true},
  plugins:browser?[{name:'isolated-fixture',setup(plugin){
    plugin.onResolve({filter:/^\.\/bridge\.js$/},()=>({path:path.resolve('tests/browser-fixture.js')}));
  }}]:[]
};
const bundle=await build(config);
const code=bundle.outputFiles[0].text;
if (/<\/script[\s>]/i.test(code)) throw new Error('Inline script terminator in bundle');
const read=f=>readFileSync(f,'utf8');
// 将内置离线前端运行时（React 18 / ReactDOM 18 / Vue 3 / KaTeX / function-plot）以 zlib+base64 压缩嵌入
const runtimeSources = {
  react: 'node_modules/react/umd/react.production.min.js',
  'react-dom': 'node_modules/react-dom/umd/react-dom.production.min.js',
  vue: 'node_modules/vue/dist/vue.global.prod.js',
  katex: '../../vendor/katex/katex.min.js',
  'katex-css': '../../vendor/katex/katex.min.css',
  'function-plot': '../../vendor/function-plot/function-plot.js'
};
const embeddedRuntimes = {};
for (const [key, relPath] of Object.entries(runtimeSources)) {
  if (!existsSync(relPath)) throw new Error('Missing offline runtime asset: ' + relPath);
  const raw = readFileSync(relPath);
  embeddedRuntimes[key] = Buffer.from(zlibSync(raw, { level: 9 })).toString('base64');
}
const runtimeBootstrap = 'globalThis.__INK_EMBEDDED_RUNTIMES__=' + JSON.stringify(embeddedRuntimes) + ';\n';
if (/<\/script[\s>]/i.test(runtimeBootstrap)) throw new Error('Inline script terminator in runtime map');
let html=read('src/editor.html')
  .replace('/*__STYLE__*/',()=>read('src/style.css')+'\n'+read('src/controls.css')+'\n'+read('src/harness.css')+'\n'+
    read('src/code-workspace.css')+'\n'+read('src/slash-commands.css')+'\n'+
    ['shell','composer','thread','detail'].map(n=>read('src/dsh-go/'+n+'.css')).join('\n'))
  .replaceAll('__LAB_NONCE__',randomBytes(24).toString('base64'))
  .replace('/*__SCRIPT__*/',()=>runtimeBootstrap+code);
if(browser) html=html.replace("frame-src 'none'", "frame-src 'self' about:").replace(/script-src 'nonce-[^']+';/,"script-src 'unsafe-inline';");
const inputs=Object.keys(Object.values(bundle.metafile.outputs)[0].inputs);
const names=[...new Set([
  ...inputs.map(k=>k.match(/node_modules\/((@[^/]+\/)?[^/]+)/)?.[1]).filter(Boolean),
  'react','react-dom','vue',
  '@codemirror/state','@codemirror/view','@codemirror/commands','@codemirror/language',
  '@codemirror/search','@codemirror/autocomplete','@codemirror/lang-html','@codemirror/lang-javascript',
  '@codemirror/lang-css','@codemirror/lang-json','@codemirror/lang-markdown','@codemirror/lang-python',
  '@codemirror/lang-xml','@lezer/highlight','js-beautify'
])].sort();
const notices=['墨页课件工坊 · 0.3.0','随应用分发的开源组件',''];
notices.push('DSH Go · https://github.com/ccch1mneyyy/dsh-Go/tree/9a2c6fe1f1323c2e1cf013cd44e453a0ef8190f2',
  'iOS browser agent, Agent host (Peers, Handoff, gateway, session modes, task reports), HTML visual skill · adapted for InkBridge on 2026-12-26',
  read('src/dsh-go/LICENSE'),'Adaptive chat, drawer, composer, settings, appearance, timeline · adapted from DSH Go and PiPilot',read('src/dsh-go/COMPOSER_LICENSE'),'DSH Go plugin-kit & example plugins',read('src/dsh-plugins/LICENSE'));
if (existsSync('../../vendor/katex/LICENSE')) {
  notices.push('KaTeX · MIT\n' + read('../../vendor/katex/LICENSE'));
}
if (existsSync('../../vendor/function-plot/LICENSE')) {
  notices.push('function-plot · MIT\n' + read('../../vendor/function-plot/LICENSE'));
}
const copyrights=new Map();
for(const name of names) {
  const folder='node_modules/'+name+'/';
  const data=JSON.parse(read(folder+'package.json'));
  const file=['LICENSE','LICENSE.md','LICENSE.txt','license'].find(f=>existsSync(folder+f));
  let terms=file?read(folder+file):name==='@ai-sdk/provider-utils'?read('node_modules/ai/LICENSE'):null;
  if(!terms)throw new Error('Missing license: '+name);
  const tag=name+' '+data.version+' · '+data.license;
  notices.push(tag);
  const entries=copyrights.get(terms)||[];entries.push(tag);copyrights.set(terms,entries);
}
for(const [terms,names] of copyrights)notices.push('\n––––––––––––––––––––––––––––––––\n',names.join('\n'),'\n',terms);
writeFileSync(path.join(output,'editor.html'),html);
// 早期从编辑器写入书架的单文件可能只有题库，没有随预览一起加载的数学运行时。
// 使用同一套探测、样式和渲染器，文件本身与笔迹保持原样。
const readerMath = `(() => {
  if (location.protocol !== 'file:' || !document.body || window.InkBridgeMath?.render ||
      window.MathJax || window.renderMathInElement ||
      document.querySelector('script[data-ink-runtime="inkbridge-math"]')) return;
  const needsMath = (${hasMathOrKatexHints.toString()});
  if (!needsMath(document.body.textContent) &&
      !Array.from(document.scripts).some(s => needsMath(s.textContent) || /katex/i.test(s.src))) return;
  const sheet = document.createElement('style');
  sheet.dataset.inkBundle = 'runtime:reader-math';
  sheet.textContent = ${JSON.stringify(getBuiltinRuntimeCode('katex-css')+'\n'+getBuiltinRuntimeCode('inkbridge-math-css'))};
  (document.head || document.documentElement).appendChild(sheet);
  if (!window.katex?.renderToString) {
    ${read(runtimeSources.katex)}
  }
  ${getBuiltinRuntimeCode('inkbridge-math')}
})();`;
writeFileSync(path.join(output,'reader-math.js'),readerMath);
writeFileSync(path.join(output,'THIRD_PARTY.txt'),notices.join('\n'));
console.log('内嵌编辑器已打包，'+(names.length+2)+' 个运行组件，'+Buffer.byteLength(html).toLocaleString()+' 字节。');
