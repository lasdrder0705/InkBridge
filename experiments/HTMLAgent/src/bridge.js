// Only the packaged, trusted editor owns this channel. Courseware runs in a separate WKWebView.
export async function native(method, args={}) {
  const bridge = window.webkit?.messageHandlers?.lab;
  if(!bridge) throw new Error('请从课件工坊应用打开编辑器。');
  return bridge.postMessage({method,args});
}
