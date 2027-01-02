import {ModelRequestTimeout} from './model-timeout.js';

// Only the packaged, trusted editor owns this channel. Courseware runs in a separate WKWebView.
export function withTimeoutAndAbort(promise, {
  timeoutMs = 0,
  signal = null,
  timeoutMessage = '操作超时，请稍后重试。',
  abortMessage = '操作已停止。'
} = {}) {
  const source = Promise.resolve(promise);
  if (signal?.aborted) {
    source.catch(() => {});
    return Promise.reject(new DOMException(abortMessage, 'AbortError'));
  }
  const hasTimeout = Number.isFinite(timeoutMs) && timeoutMs > 0;
  if (!hasTimeout && !signal) return source;
  return new Promise((resolve, reject) => {
    let settled = false;
    let timer = null;
    const cleanup = () => {
      if (timer != null) { clearTimeout(timer); timer = null; }
      signal?.removeEventListener('abort', onAbort);
    };
    const finish = (fn, value) => {
      if (settled) return;
      settled = true;
      cleanup();
      fn(value);
    };
    const onAbort = () => finish(reject, new DOMException(abortMessage, 'AbortError'));
    if (signal) signal.addEventListener('abort', onAbort, { once: true });
    if (hasTimeout) {
      timer = setTimeout(() => finish(reject, new Error(timeoutMessage)), timeoutMs);
    }
    source.then(
      value => finish(resolve, value),
      error => finish(reject, error)
    );
  });
}

export async function native(method, args = {}, guard = null) {
  const bridge = window.webkit?.messageHandlers?.lab;
  if (!bridge) throw new Error('请从课件工坊应用打开编辑器。');
  if (guard?.signal?.aborted) {
    throw new DOMException(guard.abortMessage || '操作已停止。', 'AbortError');
  }
  const call = bridge.postMessage({ method, args });
  const result = guard ? await withTimeoutAndAbort(call, guard) : await call;
  if (method === 'model' && result?.modelError === 'timeout') throw new ModelRequestTimeout(result.phase);
  return result;
}
