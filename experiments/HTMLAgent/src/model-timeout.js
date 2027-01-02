// 只接受原生网关标记的这一笔模型请求超时。页面、工具和服务返回的文本不能触发补发。
const phases = {
  first: '等待模型首次输出超时',
  stall: '模型生成中途停止输出',
  duration: '本次模型请求达到时长上限',
  transport: '模型服务连接超时'
};

export class ModelRequestTimeout extends Error {
  constructor(phase) {
    const key = Object.hasOwn(phases, phase) ? phase : 'transport';
    super(phases[key] + '。');
    this.name = 'ModelRequestTimeout';
    this.phase = key;
  }
}

// 超时重试与 JSON 纠错分开计数，但所有阶段按连续无进展计数，有实际进展后重置。
export const MAX_TIMEOUTS_PER_STEP = 2;
export const MAX_TIMEOUTS_WITHOUT_PROGRESS = 4;

export function waitToResume(attempt, signal) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      signal?.removeEventListener('abort', stop);
      resolve();
    }, attempt === 1 ? 800 : 2000);
    function stop() {
      clearTimeout(timer);
      reject(new DOMException('操作已停止。', 'AbortError'));
    }
    if (signal?.aborted) stop();
    else signal?.addEventListener('abort', stop, { once: true });
  });
}
