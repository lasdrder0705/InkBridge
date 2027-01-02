// 进度只由宿主观察。模型自述、重读、重新截图、操作次数和消耗的 token 都不能重置停滞计数。
export function developmentProgress(initial, fingerprint, goal) {
  const seen = new Set([fingerprint(initial)]);
  const failures = new Set(), resolved = new Set();
  let highWater = remaining(), sequence = 0, pendingBrowser = false;
  function remaining() {
    return goal?.items?.filter(item => item.status === 'todo').length ?? 0;
  }
  function update(doc) {
    const key = fingerprint(doc);
    const pending = remaining();
    const advanced = !seen.has(key) || pending < highWater;
    seen.add(key);
    highWater = Math.min(highWater, pending);
    if (advanced) sequence++;
    return advanced;
  }
  function test(id, passed) {
    if (!passed) failures.add(id);
    if (!passed || !failures.has(id) || resolved.has(id)) return;
    resolved.add(id);
    sequence++;
  }
  // 在不同阶段分别判断停滞。某一轮有中间写入又退回旧稿时，按最终版本判定。
  function checkpoint(doc) {
    const versions = new Set([fingerprint(doc)]);
    let open = remaining(), fixed = resolved.size, stalls = 0;
    return next => {
      const key = fingerprint(next);
      const pending = remaining();
      const advanced = !versions.has(key) || pending < open || resolved.size > fixed;
      versions.add(key);
      open = Math.min(open, pending);
      fixed = resolved.size;
      stalls = advanced ? 0 : stalls + 1;
      return stalls;
    };
  }
  return {
    update, test, checkpoint,
    get sequence() { return sequence; },
    get pendingBrowser() { return pendingBrowser; },
    requireBrowser() { pendingBrowser = true; test('browser-action', false); },
    checkedBrowser() {
      if (!pendingBrowser) return;
      pendingBrowser = false;
      test('browser-action', true);
    }
  };
}

// 只用用户请求识别「应有实际改动」的情形。纯咨询、审查、规划不能驱动写入。
export function requestsDevelopment(prompt) {
  const text = String(prompt || '').trim();
  if (/^(?:怎么|如何|为什么|解释|分析一下|请分析|请问|how (?:do|can|would)|why\b)|(?:不要|别|无需|不用|禁止)(?:直接|实际|执行|进行|做任何)?(?:改|写|动|编辑|生成|修复)|只(?:读|看|检查|分析|解释|审查|给建议|做计划)|\b(?:read.only|do not (?:edit|change)|review only)\b/i.test(text)) return false;
  return /(?:制作|生成|新建|开发|实现|重构|编写|创建|完善|补齐|补全|修复|修好|改成|改为|改写|修改|替换|新增|添加|优化|调整|更新|美化|重做|重写|搭建|设计|续写|做[一份个张页套]|写[一份个张页套]|继续(?:做|开发|完成|修改)|\b(?:build|create|implement|fix|repair|change|update|replace|redesign|refactor|add)\b)/i.test(text);
}

export function unfinishedWork(text) {
  return /(?:尚未|仍未|还未|还没|未能)(?:全部|完全|实际)?(?:完成|实现|写入|修复|通过验证|通过检查)|(?:下一步|接下来)(?:我)?(?:还要|将要?|准备|会)(?:继续)?(?:实现|写|制作|修改|修复|补|添加|开发|验证|检查)|(?:请|需要你)(?:点击|回复|发送)[「“"]?(?:分步)?继续|(?:[Oo]nly (?:a )?placeholder|not (?:yet )?(?:implemented|finished|complete)\b)/.test(text || '');
}

export function failedCheck(report) {
  return !report || report.ok !== true || pageFailure(report) || !!report.checks?.some(c => c.ok === false);
}

// WebKit 将页面异常放入 errors，检查动作本身的异常放入 checks。
// 两者可同时发生，不能仅因为这一批调用了 evaluate 就忽略真实页面异常。
export function pageFailure(report) {
  return report.visualOk === false || !!report.visualIssues?.length || !!report.errors?.length;
}

export function failedProbeOnly(report) {
  const failures = report.checks?.filter(c => c.ok === false);
  return !pageFailure(report) && !!failures?.length &&
    failures.every(c => c.op === 'evaluate' || c.op === 'script');
}

export function checkProblem(report) {
  const scope = [report.width && report.height && (report.width + '×' + report.height),
    report.page > 0 && ('第 ' + report.page + ' 页')].filter(Boolean).join(' · ');
  const failed = report.checks?.find(c => c.ok === false);
  const kind = report.errors?.length ? '页面错误'
    : report.visualOk === false || report.visualIssues?.length ? '视觉检查'
    : failedProbeOnly(report) ? '检查脚本'
    : failed?.op === 'assert' || failed?.op === 'waitFor' ? '交互断言' : '页面检查';
  const reason = report.errors?.[0] || report.visualIssues?.[0] ||
    [failed?.op, failed?.detail, failed?.output].filter(Boolean).join(' ') || '未通过';
  return [scope, kind, String(reason).replace(/\s+/g, ' ').slice(0, 240)].filter(Boolean).join(' · ');
}

export function hasAssertion(actions) {
  return actions?.some(a => a.op === 'assert' || a.op === 'waitFor') === true;
}
