// Test-only bridge for responsive UI inspection. Excluded from the native bundle.
// File, network and account actions are deliberately unavailable.
const docs=new Map();
let frame;
export async function native(method,args={}) {
  switch(method) {
    case 'layout':
      if(frame)frame.hidden=!args.visible;
      return true;
    case 'list':return Array.from(docs.values());
    case 'listConversations':return [];
    case 'updateConversation':return true;
    case 'beginRun':case 'endRun':return true;
    case 'save':docs.set(args.id,{...args,updated:Date.now()});return true;
    case 'read':return docs.get(args.id).payload;
    case 'delete':docs.delete(args.id);return true;
    case 'preview': {
      const parent=document.getElementById('paper');
      if(!frame) {
        frame=document.createElement('iframe');
        frame.sandbox='allow-scripts';
        frame.title='示例课件';
        frame.style.cssText='position:absolute;inset:0;width:100%;height:100%;border:0';
        parent.append(frame);
      }
      frame.srcdoc=args.html;
      return {ok:true,title:'示例',width:parent.clientWidth,height:parent.clientHeight,errors:[],warnings:[],checks:[]};
    }
    case 'check': return {ok:true,width:args.options.width,height:args.options.height,title:'浏览器布局夹具',
      errors:[],warnings:[],checks:(args.options.actions||[]).map(a=>({ok:true,detail:a.selector})),text:''};
    case 'licenses': return '测试环境';
    case 'reference':return {title:'寻找相等的角',total:0,page:0,anchor:'',selected:''};
    case 'resetPreview':frame?.remove();frame=null;return true;
    case 'stop':return true;
    case 'exportPDF':return true;
    case 'savePDFToShelf':return {saved:true,mode:'test',title:args.name||'文档'};
    default: throw Error('请在原生程序中操作。');
  }
}
