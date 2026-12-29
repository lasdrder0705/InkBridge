/*!
 * Ported to WebKit from DSH Go app/lib/ui/shell/adaptive/adaptive_layout.dart
 * 9a2c6fe1, AGPL-3.0. See LICENSE. Logical px correspond to Flutter dp.
 */
export const WindowClass = {
  mediumMin:600, expandedMin:840, compactHeight:480,
  of(width,height) {
    return height<this.compactHeight ? 'compact' : width>=this.expandedMin ? 'expanded' :
      width>=this.mediumMin ? 'medium' : 'compact';
  }
};
export const AdaptiveMetrics={
  key:44,edge:12,gap:8,railWidth:68,sidebarWidth:320,panelMin:320,
  panelIdealMin:360,panelMax:420,panelFraction:.3,panelStep:4,chatMin:400,chatComfort:600
};
export function resolveLayout({width,height,hasSession=true,sidebarOpen=true,panelOpen=true}){
  const windowClass=WindowClass.of(width,height);
  if(windowClass!=='expanded')return {windowClass,left:'none',panelWidth:0,panelShown:false,
    menuAction:'overlay',detail:windowClass==='compact'?'page':'sheet'};
  const m=AdaptiveMetrics,clamp=value=>Math.max(m.panelIdealMin,Math.min(m.panelMax,value));
  const ideal=clamp(Math.round(width*m.panelFraction/m.panelStep)*m.panelStep);
  const room=width-m.railWidth-m.chatMin;
  const panelWidth=Math.min(ideal,room);
  const available=hasSession&&panelWidth>=m.panelMin;
  const shown=available&&panelOpen;
  const sidebarRoom=width-m.sidebarWidth-m.chatComfort;
  const lower=clamp(width*m.panelFraction-m.panelStep/2);
  const fits=sidebarRoom>=(shown?lower:0);
  const fitted=shown&&fits?Math.min(panelWidth,Math.floor(sidebarRoom/m.panelStep)*m.panelStep):panelWidth;
  const left=sidebarOpen&&fits?'sidebar':'rail';
  return {windowClass,left,panelWidth:available?fitted:0,panelShown:shown,
    menuAction:left==='sidebar'?'collapse':fits?'expand':'overlay',detail:available?'panel':'sheet'};
}

// InkBridge uses the detail slot for the live editor as well. The real WKWebView
// needs more horizontal space than a timeline. Fold the sidebar while editing.
export function applyLayout(root,sidebarOpen){
  const c=root.classList,work=!c.contains('chat-only'),detail=c.contains('details-open');
  const w=root.clientWidth,h=root.clientHeight;
  const mode=resolveLayout({width:w,height:h,sidebarOpen,panelOpen:detail});
  if(work){
    mode.left=mode.windowClass==='expanded'&&!c.contains('expanded')?'rail':'none';
    mode.menuAction='overlay';
  }
  root.dataset.left=mode.left;
  root.dataset.size=mode.windowClass;
  root.dataset.menu=mode.menuAction;
  root.style.setProperty('--detail-width',mode.panelWidth+'px');
  return mode;
}
