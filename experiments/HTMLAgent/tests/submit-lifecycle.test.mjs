import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { withTimeoutAndAbort } from '../src/bridge.js';
import { createRunStopper, settleJobLifecycle, createFollowUpScheduler } from '../src/jobs.js';
import { applyEdits, applyLineEdits } from '../src/edits.js';
import { runAgent, runTask } from '../src/agent.js';
import { isValidSessionState } from '../src/compact.js';
import { normalizedHarness } from '../src/harness.js';
import { fromHTML } from '../src/project.js';
import { createFollowUpQueue } from '../src/dsh-go/follow-up-queue.js';
import { notebookActivity } from '../src/notebook.js';
import { runUsage } from '../src/dsh-go/run-info.js';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');

function fakeOpenAI(replies) {
  let i = 0;
  const sent = [];
  return {
    sent,
    transmit: async (payload, signal) => {
      if (signal?.aborted) throw new DOMException('操作已停止。', 'AbortError');
      sent.push(JSON.parse(payload));
      const next = replies[i++];
      if (!next) throw new Error('测试回复耗尽');
      const body = typeof next === 'function' ? await next(payload, signal) : next;
      return { status: 200, body: JSON.stringify(body) };
    }
  };
}

function toolReply(name, args, text = '', id = 'call_1') {
  return {
    id: 'chat_' + id,
    object: 'chat.completion',
    created: 1700000000,
    model: 'test-model',
    choices: [{
      index: 0,
      finish_reason: 'tool_calls',
      message: {
        role: 'assistant',
        content: text,
        tool_calls: [{ id, type: 'function', function: { name, arguments: JSON.stringify(args) } }]
      }
    }],
    usage: { prompt_tokens: 1200, completion_tokens: 80 }
  };
}

function textReply(text, id = 'text_1') {
  return {
    id: 'chat_' + id,
    object: 'chat.completion',
    created: 1700000000,
    model: 'test-model',
    choices: [{
      index: 0,
      finish_reason: 'stop',
      message: { role: 'assistant', content: text }
    }],
    usage: { prompt_tokens: 1300, completion_tokens: 60 }
  };
}

test('withTimeoutAndAbort：超时与 AbortSignal 立即中断挂起 Promise，且迟到 reject 不泄漏未处理异常', async () => {
  // 1. 超时立即脱困
  let lateReject;
  const hung = new Promise((_, rej) => { lateReject = rej; });
  await assert.rejects(
    withTimeoutAndAbort(hung, { timeoutMs: 30, timeoutMessage: '桥接超时' }),
    /桥接超时/
  );
  // 模拟迟到 reject，验证已被内部吞掉不触发 unhandledRejection
  lateReject(new Error('late boom'));
  await new Promise(r => setTimeout(r, 15));

  // 2. AbortSignal 中途触发立即以 AbortError 退出
  const ac = new AbortController();
  const hung2 = new Promise(() => {});
  const p = withTimeoutAndAbort(hung2, { timeoutMs: 5000, signal: ac.signal });
  setTimeout(() => ac.abort(), 20);
  await assert.rejects(p, err => err?.name === 'AbortError');

  // 3. 预取消信号直接拒绝
  const ac2 = new AbortController();
  ac2.abort();
  await assert.rejects(
    withTimeoutAndAbort(Promise.resolve('ok'), { signal: ac2.signal }),
    err => err?.name === 'AbortError'
  );
});

test('settleJobLifecycle：复现截图现场（重复失败熔断 + endRun/save/finished 抛错或超时）仍 100% 释放 jobs 并解锁 UI', async () => {
  const jobs = new Map();
  const chat = { id: 'chat-1', name: '三角函数课件', updatedAt: 0 };
  const owner = { id: 'book-1', name: '三角函数.html' };
  const answer = {
    role: 'assistant',
    status: 'warn',
    text: '页面骨架与视觉样式已完成。',
    notice: '有编辑或页面操作未成功执行，请查看工具记录。\n模型重复提交了同一个失败的工具调用。',
    steps: [{ id: 1, name: 'replace_text', status: 'error' }, { id: 2, name: 'run_browser', status: 'busy' }],
    metrics: { steps: 3, tools: 10, input: 92000, output: 8900 }
  };
  const job = { owner, chat, kind: 'agent', startedAt: Date.now() - 2500, runID: 'run-1', settling: false, settled: false };
  jobs.set(chat.id, job);

  const errors = [];
  let releasedUI = false;
  let usageFinished = false;
  const usage = runUsage(1024 * 1024);
  usage.begin('req-1', 12000);

  await settleJobLifecycle({
    job,
    jobs,
    chatID: chat.id,
    onCleanupError: err => errors.push(err.message),
    cleanupSteps: [
      async () => {
        // 模拟 endRun 永不返回，被超时拦截
        await withTimeoutAndAbort(new Promise(() => {}), { timeoutMs: 25, timeoutMessage: 'endRun timeout' });
      },
      async () => {
        usage.finish();
        usageFinished = true;
      },
      async () => {
        // 模拟保存抛异常
        throw new Error('disk full');
      },
      async () => {
        // 模拟 notebookTasks.finished 挂起超时
        await withTimeoutAndAbort(new Promise(() => {}), { timeoutMs: 25, timeoutMessage: 'finished timeout' });
      }
    ],
    guaranteeRelease: () => {
      for (const s of answer.steps) if (s.status === 'busy') s.status = 'error';
      if (!Number.isFinite(answer.elapsedMs)) answer.elapsedMs = Math.max(0, Date.now() - job.startedAt);
      releasedUI = true;
    }
  });

  assert.equal(job.settling, true);
  assert.equal(job.settled, true);
  assert.equal(jobs.has(chat.id), false, '无论清理步骤抛错或超时，jobs 必须 100% 释放');
  assert.equal(usageFinished, true, '单步超时/报错不能阻断其余清理步骤');
  assert.equal(releasedUI, true, '必须执行 UI 解锁回调');
  assert.equal(answer.steps[1].status, 'error', '残留 busy 步骤必须收敛');
  assert.ok(Number.isFinite(answer.elapsedMs) && answer.elapsedMs >= 2000, '必须写入 answer.elapsedMs，避免详情卡显示 —');
  assert.equal(errors.length, 3, '应记录三处失败但绝不向外泄漏中断结算');
});

test('createRunStopper：首次点击停止后若底层挂死，超时自动强制释放；二次点击立即强制释放且不误伤后续任务', async () => {
  // 场景 A：超时强制脱困
  {
    const jobs = new Map();
    const token = new AbortController();
    const job = { chat: { id: 'c1' }, kind: 'agent', settling: false, settled: false };
    jobs.set('c1', job);
    let nativeStops = 0;
    let forceReleases = 0;
    const stopper = createRunStopper({
      job, jobs, chatID: 'c1', token, graceMs: 40,
      onNativeStop: () => { nativeStops++; },
      onForceRelease: () => { forceReleases++; }
    });
    stopper.stop();
    assert.equal(token.signal.aborted, true);
    assert.equal(nativeStops, 1);
    assert.equal(forceReleases, 0);
    await new Promise(r => setTimeout(r, 70));
    assert.equal(forceReleases, 1, '超时后必须强制释放僵尸任务');
    assert.equal(jobs.has('c1'), false);
    assert.equal(stopper.forceReleased, true);

    // 强制释放后用户立即发起新任务，旧任务的迟到 settleJobLifecycle 绝不能删除新 job 或覆写 UI
    const newJob = { chat: { id: 'c1' }, kind: 'agent', settling: false, settled: false };
    jobs.set('c1', newJob);
    let staleGuaranteeCalled = false;
    await settleJobLifecycle({
      job, jobs, chatID: 'c1',
      wasForceReleased: () => stopper.forceReleased,
      guaranteeRelease: () => { staleGuaranteeCalled = true; }
    });
    assert.equal(jobs.get('c1'), newJob, '旧任务迟到结算绝不能删掉新任务');
    assert.equal(staleGuaranteeCalled, false, '已强制释放的旧任务不应再次触发陈旧 UI 回调');
  }

  // 场景 B：用户二次点击停止立即强制释放
  {
    const jobs = new Map();
    const token = new AbortController();
    const job = { chat: { id: 'c2' }, kind: 'agent', settling: false, settled: false };
    jobs.set('c2', job);
    let forceReleases = 0;
    const stopper = createRunStopper({
      job, jobs, chatID: 'c2', token, graceMs: 5000,
      onForceRelease: () => { forceReleases++; }
    });
    stopper.stop();
    assert.equal(forceReleases, 0);
    stopper.stop();
    assert.equal(forceReleases, 1, '二次点击停止应立即强制释放');
    assert.equal(jobs.has('c2'), false);
  }
});

test('收尾期（settling）实时纠偏自动转排队，结算结束后立即自动出队接力', async () => {
  const jobs = new Map();
  const queues = createFollowUpQueue(() => 'q1');
  const job = { chat: { id: 'c3' }, kind: 'agent', steerQueue: [], settling: true, settled: false };
  jobs.set('c3', job);
  // 模拟 main.js steerJob 的收尾期保护逻辑
  const routeMidRunInput = (targetJob, text) => {
    if (targetJob.settling || targetJob.settled) {
      queues.enqueue(targetJob.chat.id, text);
      return 'queued';
    }
    targetJob.steerQueue.push(text);
    return 'steered';
  };
  assert.equal(routeMidRunInput(job, '继续'), 'queued');
  assert.equal(job.steerQueue.length, 0, '绝不能将收尾期输入塞入无人消费的 steerQueue');
  const next = queues.shiftNext('c3', { aborted: false, leaving: false, canSubmit: true });
  assert.equal(next?.text, '继续');
});

test('applyEdits 与 applyLineEdits：提供可行动报错提示，降低模型重复提交相同失败工具调用概率', () => {
  const src = '<html>\n<body>\n<h1>旧标题</h1>\n<p>内容段落</p>\n</body>\n</html>';
  assert.throws(
    () => applyEdits(src, [{ before: '<h1>旧标题</h1>', after: '<h1>旧标题</h1>' }]),
    /本批未产生修改.*第 1 项.*before 与 after 完全相同.*请勿重复提交/
  );
  assert.throws(
    () => applyEdits(src, [{ before: '<h1>旧标题</h1>\n<p>不存在的行</p>', after: '<h1>新标题</h1>' }]),
    /第 1 项原文不匹配.*第 3 行附近.*replace_lines/
  );
  assert.throws(
    () => applyLineEdits(src, [{ op: 'replace', startLine: 3, endLine: 3, content: '<h1>旧标题</h1>' }]),
    /本批按行操作未产生修改.*请勿重复提交/
  );
});

test('runTask：两段式 repeatedToolError（2 次注入纠偏自救 / 3 次或 A↔B 死循环熔断 + 闭合 sessionState 留存 + automatic 解锁 autoFix）', async () => {
  const doc = fromHTML('lesson.html', '<!doctype html><html><body><h1>三角函数</h1></body></html>');
  const sameBadEdit = { changes: [{ before: '<h1>三角函数</h1>', after: '<h1>三角函数</h1>' }] };

  // 场景 1：连续 2 次相同失败 -> 注入纠偏提醒（不熔断），模型第 3 步改参后优雅自救完成
  {
    const tx = fakeOpenAI([
      toolReply('replace_text', sameBadEdit, '', 'r1'),
      toolReply('replace_text', sameBadEdit, '', 'r2'),
      toolReply('replace_text', { changes: [{ before: '<h1>三角函数</h1>', after: '<h1>和差化积</h1>' }] }, '', 'r3'),
      textReply('已按防重复提醒改为有效替换。')
    ]);
    const res = await runTask({
      project: doc,
      prompt: '完善三角函数课件',
      config: { provider: 'openai', model: 'test-model', context: 65536, output: 4096 },
      transmit: tx.transmit,
      runTests: async () => ({ ok: true, visualOk: true, width: 1194, height: 834, errors: [], warnings: [], checks: [] }),
      automatic: false
    });
    assert.equal(res.stopped, false, '第 2 次失败应先给纠偏机会，不得直接硬杀');
    assert.equal(res.changed, true);
    assert.match(res.project.source, /<h1>和差化积<\/h1>/);
    assert.match(JSON.stringify(tx.sent[2].messages), /系统防重复纠偏提醒/, '第 3 步请求必须携带防重复纠偏提示');
  }

  // 场景 2：连续 3 次相同失败 -> 触发熔断干净结束，且保留合法闭合 sessionState 与真实 contextTokens（绝不跌回 64 tokens）
  {
    const tx = fakeOpenAI([
      toolReply('replace_text', sameBadEdit, '', 'c1'),
      toolReply('replace_text', sameBadEdit, '', 'c2'),
      toolReply('replace_text', sameBadEdit, '准备补齐公式。', 'c3')
    ]);
    const res = await runTask({
      project: doc,
      prompt: '完善三角函数课件',
      config: { provider: 'openai', model: 'test-model', context: 65536, output: 4096 },
      transmit: tx.transmit,
      runTests: async () => ({ ok: true, visualOk: true, width: 1194, height: 834, errors: [], warnings: [], checks: [] }),
      automatic: false
    });
    assert.equal(res.stopped, true);
    assert.equal(res.stoppedByRepeatedError, true);
    assert.equal(res.incomplete, true);
    assert.match(res.stopReason, /模型重复提交了同一个失败的工具调用/);
    assert.ok(res.sessionState, '熔断后必须保留闭合 sessionState 避免下一轮失忆');
    assert.equal(isValidSessionState(res.sessionState), true, '闭合后的 sessionState 必须通过 isValidSessionState 校验');
    assert.ok(res.contextTokens >= 1200, '熔断后必须保留真实服务端上下文用量，不得跌回 64 tokens');
  }

  // 场景 3：近 4 步 A→B→A→B 交替失败死循环 -> 熔断
  {
    const badA = { changes: [{ before: '不存在A', after: 'x' }] };
    const badB = { changes: [{ before: '不存在B', after: 'y' }] };
    const tx = fakeOpenAI([
      toolReply('replace_text', badA, '', 'ab1'),
      toolReply('replace_text', badB, '', 'ab2'),
      toolReply('replace_text', badA, '', 'ab3'),
      toolReply('replace_text', badB, '', 'ab4')
    ]);
    const res = await runTask({
      project: doc,
      prompt: '测试交替死循环',
      config: { provider: 'openai', model: 'test-model', context: 65536, output: 4096 },
      transmit: tx.transmit,
      runTests: async () => ({ ok: true, visualOk: true, width: 1194, height: 834, errors: [], warnings: [], checks: [] }),
      automatic: false
    });
    assert.equal(res.stopped, true);
    assert.equal(res.stoppedByRepeatedError, true);
    assert.match(res.stopReason, /模型重复提交了同一个失败的工具调用/);
  }

  // 场景 4：熔断后若有待处理实时纠偏 -> 非 automatic 模式也能消费纠偏并恢复完成
  {
    const steers = [];
    const tx = fakeOpenAI([
      toolReply('replace_text', sameBadEdit, '', 's1'),
      toolReply('replace_text', sameBadEdit, '', 's2'),
      () => {
        steers.push('改用新标题「和差化积」');
        return toolReply('replace_text', sameBadEdit, '', 's3');
      },
      toolReply('replace_text', { changes: [{ before: '<h1>三角函数</h1>', after: '<h1>和差化积</h1>' }] }, '', 's4'),
      textReply('已按纠偏更新标题为和差化积。')
    ]);
    const res = await runTask({
      project: doc,
      prompt: '完善三角函数课件',
      config: { provider: 'openai', model: 'test-model', context: 65536, output: 4096 },
      transmit: tx.transmit,
      runTests: async () => ({ ok: true, visualOk: true, width: 1194, height: 834, errors: [], warnings: [], checks: [] }),
      peekSteer: () => steers.length > 0,
      consumeSteer: () => steers.splice(0, steers.length),
      automatic: false
    });
    assert.equal(res.stopped, false);
    assert.equal(res.changed, true);
    assert.match(res.project.source, /<h1>和差化积<\/h1>/);
  }

  // 场景 5：automatic 模式下首轮写入带语法报错代码后撞上 repeatedToolError 熔断 -> autoFix 自动接管修好并清零错误
  {
    const tx = fakeOpenAI([
      toolReply('replace_text', { changes: [{ before: '<h1>三角函数</h1>', after: '<h1>三角函数</h1><script>BROKEN</script>' }] }, '', 'af1'),
      toolReply('replace_text', { changes: [{ before: '不存在的锚点', after: 'x' }] }, '', 'af2'),
      toolReply('replace_text', { changes: [{ before: '不存在的锚点', after: 'x' }] }, '', 'af3'),
      toolReply('replace_text', { changes: [{ before: '不存在的锚点', after: 'x' }] }, '', 'af4'),
      // 首轮因 repeatedToolError 中止后，validate 测出 SyntaxError，autoFix 接管并携带错误诊断：
      toolReply('replace_text', { changes: [{ before: '<script>BROKEN</script>', after: '<script>window.ok=true;</script>' }] }, '', 'af5'),
      textReply('已根据页面检查报错修复脚本语法错误。')
    ]);
    const res = await runTask({
      project: doc,
      prompt: '制作三角函数教学页',
      config: { provider: 'openai', model: 'test-model', context: 65536, output: 4096 },
      transmit: tx.transmit,
      runTests: async (html, o) => {
        const broken = html.includes('BROKEN');
        return {
          ok: !broken,
          visualOk: !broken,
          width: o.width || 1194,
          height: o.height || 834,
          errors: broken ? ["脚本错误（第 38 行）：SyntaxError: Unexpected token '<'"] : [],
          warnings: [],
          checks: []
        };
      },
      automatic: true
    });
    assert.equal(res.stopped, false, 'autoFix 修复完成后应清除首轮熔断标记');
    assert.equal(res.incomplete, false, 'autoFix 成功修改并验证通过后 incomplete 应为 false');
    assert.ok(res.project.source.includes('window.ok=true;'), 'autoFix 必须真正修掉页面语法错误');
    assert.ok(res.reports.every(r => r.ok && r.visualOk !== false), '最终页面检查必须全部通过');
    assert.match(JSON.stringify(tx.sent[4].messages), /SyntaxError: Unexpected token/, 'autoFix 必须收到页面检查报错详情');
  }

  // 场景 6：effectiveMaxToolCalls 触发停止时，stopReason 不得误报「重复提交了同一个失败的工具调用」
  {
    const tx = fakeOpenAI([
      {
        id: 'chat_multi_tc',
        object: 'chat.completion',
        created: 1700000000,
        model: 'test-model',
        choices: [{
          index: 0,
          finish_reason: 'tool_calls',
          message: {
            role: 'assistant',
            content: '',
            tool_calls: [
              { id: 'tc1', type: 'function', function: { name: 'inspect_project', arguments: '{}' } },
              { id: 'tc2', type: 'function', function: { name: 'list_files', arguments: '{}' } },
              { id: 'tc3', type: 'function', function: { name: 'inspect_project', arguments: '{}' } }
            ]
          }
        }],
        usage: { prompt_tokens: 1200, completion_tokens: 80 }
      }
    ]);
    const res = await runAgent({
      project: doc,
      prompt: '检查项目',
      config: { provider: 'openai', model: 'test-model', context: 65536, output: 4096 },
      transmit: tx.transmit,
      maxToolCalls: 1,
      runTests: async () => ({ ok: true, visualOk: true, width: 1194, height: 834, errors: [], warnings: [], checks: [] })
    });
    assert.equal(res.stopped, true);
    assert.equal(res.stoppedByRepeatedError, false);
    assert.equal(res.stopReason, '已达到验收工具调用上限。');
  }
});

test('main.js 与 notebookActivity 关键回归契约：变量作用域提升、收尾期纠偏转排队与结束清理', async () => {
  const mainSrc = fs.readFileSync(path.join(ROOT, 'src/main.js'), 'utf8');
  const submitIdx = mainSrc.indexOf('async function submit(');
  assert.ok(submitIdx > 0);
  const submitBody = mainSrc.slice(submitIdx, mainSrc.indexOf('async function about()', submitIdx));
  const declIdx = submitBody.indexOf('let result,updatedSession=false,limitFailureMeta=null;');
  const tryIdx = submitBody.indexOf('\n  try{');
  assert.ok(declIdx > 0 && tryIdx > 0 && declIdx < tryIdx, 'updatedSession 与 limitFailureMeta 必须声明在 submit() 的 try 块之前');
  assert.match(submitBody, /settleJobLifecycle\(/, 'submit() 必须经由 settleJobLifecycle 做三段式铁壁结算');
  assert.match(submitBody, /createRunStopper\(/, 'submit() 必须使用 createRunStopper 提供停止兜底');
  assert.match(submitBody, /staleAfterForce=stopper\.forceReleased\|\|\(jobs\.has\(chat\.id\)&&jobs\.get\(chat\.id\)!==job\)/, '迟到 catch 必须校验 forceReleased 与新任务接管，不污染输入框');
  assert.match(submitBody, /const commitEditOnce=/, 'onForceRelease 与 cleanupSteps 必须共享幂等 commitEditOnce');
  const forceBlock = submitBody.slice(submitBody.indexOf('onForceRelease:()=>'), submitBody.indexOf('job.stop=stopper.stop;'));
  assert.ok(
    forceBlock.indexOf("answer.text='任务已强制停止。'") < forceBlock.indexOf('commitEditOnce(false)'),
    'onForceRelease 必须先置停机文案再执行 commitEditOnce，防止分支提示被覆写丢失'
  );
  assert.match(mainSrc, /if\(job\.settling\|\|job\.settled\)\{\s*enqueueFollowUp\(/, 'steerJob 必须在收尾期自动转入排队');
  assert.match(mainSrc, /const followUpScheduler=createFollowUpScheduler\(/, '排队续发必须经由 createFollowUpScheduler 管控延后标记');
  assert.match(mainSrc, /finally\s*\{\s*syncBusy\(\);\s*drawComposer\(\);\s*followUpScheduler\.onFileOperationFinished\(\);\s*\}/, 'fileOperation 完成后仅通过 onFileOperationFinished 补发合法延后的会话，绝不误发手动停止项');

  // 验证 notebookActivity.finished 正常删除 jobs
  const jobs = new Map();
  const act = notebookActivity({ jobs, persist: async () => {}, notify: async () => {} });
  const j = { owner: { id: 'o1', name: 'a.html' }, chat: { id: 'ch1', name: '测试' } };
  jobs.set('ch1', j);
  await act.finished(j, true, false);
  assert.equal(jobs.has('ch1'), false);
});

test('settleJobLifecycle 并发接管竞态：若清理间隙 chatID 已被新 job2 接管，绝不删除 job2 且不执行旧 guaranteeRelease', async () => {
  const jobs = new Map();
  const job1 = { chat: { id: 'c-race' }, kind: 'agent', settling: false, settled: false };
  const job2 = { chat: { id: 'c-race' }, kind: 'agent', settling: false, settled: false };
  jobs.set('c-race', job1);

  let oldReleaseCalled = false;
  await settleJobLifecycle({
    job: job1,
    jobs,
    chatID: 'c-race',
    cleanupSteps: [
      async () => {
        // 模拟 notebookTasks.finished 先删掉 job1，随后 await 期间用户立即启动了 job2
        jobs.delete('c-race');
        jobs.set('c-race', job2);
      }
    ],
    guaranteeRelease: () => {
      oldReleaseCalled = true;
    }
  });

  assert.equal(jobs.get('c-race'), job2, '绝不能删除新接管的 job2');
  assert.equal(oldReleaseCalled, false, '已被新任务接管时绝不执行旧 guaranteeRelease 覆盖 UI');
});

test('applyEdits 超大单行压缩 HTML 原文不匹配：报错有界不撑爆上下文', () => {
  const hugeLine = '<div>' + 'x'.repeat(60000) + '</div>';
  let msg = '';
  try {
    applyEdits(hugeLine, [{ before: '<span>' + 'y'.repeat(20000) + '</span>', after: '<p>z</p>' }]);
  } catch (err) {
    msg = err.message;
  }
  assert.match(msg, /第 1 项原文不匹配/);
  assert.ok(msg.length < 200, '单条报错必须保持精炼有界，实际长度：' + msg.length);
});

test('runTask 达 MAX_STEER_CONTINUATIONS 上限后：第 9 条纠偏绝不跳过最终 validate 与 criticGate，也不会误判 criticPassed=true', async () => {
  const doc = fromHTML('lesson.html', '<!doctype html><html><body><h1>标题0</h1></body></html>');
  const steers = [];
  const steerInterrupts = new Set();
  const pushSteer = text => {
    steers.push(text);
    for (const fn of [...steerInterrupts]) fn();
  };

  let editCounter = 0;
  let browserCalls = 0;
  let criticCalls = 0;

  // 初始修改 + 8 次纠偏续跑，每次都在回复前追加下一条纠偏；第 8 次续跑后额外压入第 9 条超限纠偏
  const mainReplies = [];
  for (let i = 0; i <= 8; i++) {
    const prev = `<h1>标题${i}</h1>`;
    const next = `<h1>标题${i + 1}</h1>`;
    mainReplies.push(
      toolReply('replace_text', { changes: [{ before: prev, after: next }] }, '', `edit_${i}`),
      () => {
        if (i < 8) pushSteer(`纠偏第 ${i + 1} 次`);
        return textReply(`已完成标题${i + 1}`, `done_${i}`);
      }
    );
  }
  let mainIdx = 0;
  const transmit = async (payload, signal) => {
    if (signal?.aborted) throw new DOMException('操作已停止。', 'AbortError');
    const req = JSON.parse(payload);
    const sysText = req.messages
      .filter(m => m.role === 'system')
      .map(m => typeof m.content === 'string' ? m.content : JSON.stringify(m.content))
      .join('\n');
    const isVisualCritic = sysText.includes('本轮 Agent · 视觉与排版验收官');
    const isQaVerifier = sysText.includes('本轮 Agent · 交互验收官');
    if (isVisualCritic || isQaVerifier) {
      criticCalls++;
      // 模拟第 9 条超限纠偏恰好在 Critic 运行中到达：绝不能打断 Critic！
      if (criticCalls === 1) pushSteer('第 9 条超限纠偏');
      if (isVisualCritic) {
        return { status: 200, body: JSON.stringify(textReply('```json\n{"score":9.2,"passed":true,"blockingIssues":[],"fixes":[]}\n```', 'vc')) };
      }
      // QA 验收官调用一次 run_browser 后返回通过
      const hasToolRes = req.messages.some(m => m.role === 'tool');
      if (!hasToolRes) {
        return { status: 200, body: JSON.stringify(toolReply('run_browser', { width: 1194, height: 834, actions: [] }, '', 'qa_b')) };
      }
      return { status: 200, body: JSON.stringify(textReply('{"passed":true}', 'qa_ok')) };
    }
    const next = mainReplies[mainIdx++];
    const body = typeof next === 'function' ? next() : next;
    return { status: 200, body: JSON.stringify(body) };
  };

  const fakeShot = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8/5+hHgAHggJ/PchI7wAAAABJRU5ErkJggg==';
  const res = await runTask({
    project: doc,
    prompt: '制作三角函数课件',
    config: { provider: 'openai', model: 'test-model', context: 65536, output: 4096, vision: true },
    harness: normalizedHarness({ team: true, strictReview: true, agent: 'builder' }),
    criticGate: true,
    automatic: true,
    transmit,
    runTests: async (_html, opt) => {
      browserCalls++;
      return {
        ok: true,
        visualOk: true,
        width: opt.width || 1194,
        height: opt.height || 834,
        errors: [],
        warnings: [],
        checks: [],
        screenshot: fakeShot
      };
    },
    peekSteer: () => steers.length > 0,
    consumeSteer: () => steers.splice(0, steers.length),
    registerSteerInterrupt: fn => {
      steerInterrupts.add(fn);
      return () => steerInterrupts.delete(fn);
    },
    onChange: () => { editCounter++; }
  });

  assert.equal(editCounter, 9, '应完成首轮 + 8 次纠偏续跑共 9 次修改');
  assert.match(res.project.source, /<h1>标题9<\/h1>/);
  assert.ok(browserCalls >= 1, '达纠偏上限后仍必须完整执行最终 validate 浏览器检查');
  assert.ok(criticCalls >= 2, '第 9 条超限纠偏绝不能打断 Critic 验收，两位验收官必须完整执行');
  assert.equal(res.criticPassed, true, '两位验收官真实通过后才可置 criticPassed = true');
  assert.equal(steers.length, 0, '退出 runTask 时应清理剩余超限纠偏队列');
});

test('createFollowUpScheduler：手动停止后绝不因后续 fileOperation 误发排队消息；合法延后则在文件操作结束后补发', async () => {
  let seq = 0;
  const followUpQueues = createFollowUpQueue(() => `q-${++seq}`);
  const jobs = new Map();
  const ownerA = { id: 'book-a' };
  let currentBook = ownerA;
  let currentChat = 'chat-a';
  let busy = '';
  const dispatched = [];

  const scheduler = createFollowUpScheduler({
    followUpQueues,
    jobs,
    getBusy: () => busy,
    getBook: () => currentBook,
    getChatID: () => currentChat,
    canSubmitNow: () => true,
    onDispatch: (item, id) => dispatched.push({ id, text: item.text })
  });

  // 场景 1：运行中排队 Q1，用户手动停止（aborted: true）后执行任意 fileOperation（保留/撤回/导出/切换）绝不误发
  followUpQueues.enqueue('chat-a', '停止后不该误发的排队指令');
  scheduler.schedule({ targetOwner: ownerA, targetChatID: 'chat-a', aborted: true, canSubmit: true });
  assert.equal(scheduler.hasDeferred('chat-a'), false);
  busy = 'file';
  busy = '';
  scheduler.onFileOperationFinished();
  await new Promise(r => setTimeout(r, 0));
  assert.equal(dispatched.length, 0, '手动停止后即便执行 fileOperation 也绝不可自动发出排队消息');
  assert.equal(followUpQueues.list('chat-a').length, 1, '排队项应继续保留供用户审阅或取消');

  // 场景 2：正常结束（aborted: false）撞上同步 busy==='file' 时不丢消息，文件操作结束后可靠补发
  busy = 'file';
  scheduler.schedule({ targetOwner: ownerA, targetChatID: 'chat-a', aborted: false, canSubmit: true });
  assert.equal(scheduler.hasDeferred('chat-a'), true);
  assert.equal(followUpQueues.list('chat-a').length, 1, 'busy===file 期间不得提前出队');
  busy = '';
  scheduler.onFileOperationFinished();
  await new Promise(r => setTimeout(r, 0));
  assert.deepEqual(dispatched, [{ id: 'chat-a', text: '停止后不该误发的排队指令' }]);
  assert.equal(followUpQueues.list('chat-a').length, 0);

  // 场景 3：微任务排队后、微任务触发前 fileOperation 抢占 busy==='file'，结束后同样可靠补发
  followUpQueues.enqueue('chat-a', '微任务竞态补发');
  scheduler.schedule({ targetOwner: ownerA, targetChatID: 'chat-a', aborted: false, canSubmit: true });
  busy = 'file';
  await new Promise(r => setTimeout(r, 0));
  assert.equal(dispatched.length, 1, 'busy===file 期间微任务绝不强发');
  assert.equal(scheduler.hasDeferred('chat-a'), true);
  busy = '';
  scheduler.onFileOperationFinished();
  await new Promise(r => setTimeout(r, 0));
  assert.equal(dispatched.length, 2);
  assert.equal(dispatched[1].text, '微任务竞态补发');

  // 场景 4：延后期间用户取消队列项或切换对话，fileOperation 结束后均不再误发
  const added1 = followUpQueues.enqueue('chat-a', '待取消项1');
  followUpQueues.enqueue('chat-a', '剩余项2');
  busy = 'file';
  scheduler.schedule({ targetOwner: ownerA, targetChatID: 'chat-a', aborted: false, canSubmit: true });
  assert.equal(scheduler.hasDeferred('chat-a'), true);
  followUpQueues.cancel('chat-a', added1.item.id);
  scheduler.clearDeferred('chat-a');
  busy = '';
  scheduler.onFileOperationFinished();
  await new Promise(r => setTimeout(r, 0));
  assert.equal(dispatched.length, 2, '取消操作已清除延后标记，fileOperation 结束后不误发剩余项');

  // 场景 5：延后期间 fileOperation 切换至 chat-b，之后切回 chat-a 亦不触发陈旧延后记录
  busy = 'file';
  scheduler.schedule({ targetOwner: ownerA, targetChatID: 'chat-a', aborted: false, canSubmit: true });
  assert.equal(scheduler.hasDeferred('chat-a'), true);
  currentChat = 'chat-b';
  busy = '';
  scheduler.onFileOperationFinished();
  await new Promise(r => setTimeout(r, 0));
  assert.equal(scheduler.hasDeferred('chat-a'), false, '切走后陈旧延后标记应清空');
  // 再次切回 chat-a 并执行 fileOperation
  busy = 'file';
  currentChat = 'chat-a';
  busy = '';
  scheduler.onFileOperationFinished();
  await new Promise(r => setTimeout(r, 0));
  assert.equal(dispatched.length, 2, '切回原对话后绝不因陈旧延后记录意外发出');
});
