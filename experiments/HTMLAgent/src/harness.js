import { restorePlugins, pluginChecks, pluginSkills } from './dsh-plugins/index.js';
import { visualPreferences } from './dsh-go/preferences.js';
import { CRITIC_RUBRIC } from './design-system.js';
import touch from './dsh-go/touch.json' with { type: 'json' };

// 4 角色 Swarm 编排：架构与视觉规范总监、前端开发、独立视觉验收官、独立交互验收官
const agents = [
  {
    id: 'builder',
    name: '前端开发',
    readOnly: false,
    prompt: '负责完整前端与交互课件开发（支持多文件 HTML/CSS/JS/TS/TSX/Vue SFC/JSON/SVG）。先立 :root 设计令牌与信息架构，再精准编码；写完后默认仅在 iPad 标准比例（1194×834）用 run_browser(含 screenshot) 自检视觉与交互，除非用户本轮明确要求，严禁扩测手机/竖屏/桌面/投影/正方形等无关尺寸；根据验收官反馈精准定位修复。'
  },
  {
    id: 'architect',
    name: '架构与视觉总监',
    readOnly: true,
    prompt: '只读规划角色。负责分析用户需求与手绘草图，确定最优技术栈（vanilla-html / react-tsx / vue-sfc / math-interactive）、文件拆分结构、:root 纸墨设计令牌、面向 iPad 标准比例（1194×834）的布局结构与交互验收清单，严禁堆砌卡片与 AI 味装饰，不额外规划无关屏幕尺寸测试。'
  },
  {
    id: 'visual-critic',
    name: '视觉与排版验收官',
    readOnly: true,
    prompt: '独立只读视觉评审角色。仅围绕 iPad 标准比例（1194×834）的真实渲染截图与量化视觉探针（重叠、字号、溢出、Emoji、ASCII 数学符号）按 10 分制高效评审，严禁扩测无关尺寸。系统已附带默认截图与量化审计，最多追加 1～2 次 run_browser（硬上限 2 次，总步数 ≤5），严禁逐一通读全部源码或反复截屏；首检无阻断硬伤直接输出通过 JSON 结束。\n' + CRITIC_RUBRIC
  },
  {
    id: 'qa-verifier',
    name: '交互验收官',
    readOnly: true,
    prompt: '独立只读交互测试角色。仅在 iPad 标准比例（1194×834）下将核心点击、滑块与状态断言合并为 1～2 次 run_browser 批量验证（硬上限 3 次，总步数 ≤6），严禁逐个通读源码或逐按钮反复运行；核心交互正常且无脚本报错即立刻输出 passed: true 结束，仅对真实失效列出复现步骤。'
  }
].map(a => ({ ...a, builtin: true, readOnly: !!a.readOnly }));

const LEGACY_AGENT_MAP = {
  developer: 'builder',
  layout: 'architect',
  tester: 'qa-verifier',
  reviewer: 'visual-critic'
};

const skills = [
  touch,
  {
    id: 'projection',
    description: '验证课件的电视投影与横竖屏适配',
    body: '使用 run_browser 检查 1920×1080、1194×834、768×1024，并截取 screenshot 复核视觉平衡。运行投影排版与视觉量化审计插件，超界或重叠时定位 CSS 修复后回归。'
  },
  {
    id: 'interaction',
    description: '验证按钮、画布和拖动的交互结果',
    body: '用 run_browser 的 read 查看控件。点击前后分别读取界面状态，对文字或可见变化做 assert。对 canvas 先查坐标和事件代码，再用 drag 拖动，用 evaluate 或 script 验证结果。异步任务用 waitFor。'
  },
  {
    id: 'math-typesetting',
    description: '严格数学公式与 SVG 几何标注排版规范',
    body: '严禁任何可见文本出现 2^n、x^2、<=、>=、!=、1/2、AB/CD 等原始 ASCII 数学符号。幂次下标用 <sup>/<sub> 或 SVG <tspan baseline-shift>，真分数用 .m-frac 上下分式或内置离线 KaTeX，SVG 标注预留边距避免压线重叠。'
  },
  {
    id: 'pdf-authoring',
    description: '离线制作与编辑高精度中文/数学 PDF 讲义、试卷与批注文档',
    body: '制作含中文与数学公式的新 PDF 时，优先调用 create_pdf 传入精美 HTML（支持离线 KaTeX $/$$ 与 SVG，配 @page 打印留白与清晰层级）或结构化 Markdown，由离线引擎生成矢量多页 PDF；创建空白/横线/方格/康奈尔手写本或纯结构页可用 create_pdf(template/pages)。编辑已有 PDF 时先用 inspect_pdf 查看页数、尺寸与文本，再用 edit_pdf 组合执行 add_page/delete_pages/reorder_pages/rotate_pages/crop_or_scale/add_header_footer/add_watermark/add_overlay/merge_pdfs/extract_pages/fill_form，最后用 inspect_pdf 复核页数与尺寸并提示用户在「PDF」标签页预览、导出或放入书架。'
  }
].map(s => ({ ...s, builtin: true }));

export const allAgents = h => [...agents, ...(h?.agents || [])];
export const allSkills = h => [...skills, ...(h?.skills || [])];
export const enabledSkills = h => allSkills(h).filter(s => !(h?.disabledSkills || []).includes(s.id));
export const resolveAgentID = id => LEGACY_AGENT_MAP[id] || id;
export const activeAgent = h => {
  const target = resolveAgentID(h?.agent);
  return allAgents(h).find(a => a.id === target) || agents[0];
};

const idPattern = /^[\p{L}\p{N}_-]{1,64}$/u;
const reserved = new Set('permissions 权限 model 模型 goal 目标 branch git 分支 plan 计划 context 上下文 compact 压缩 think 思考 presets 预设 new 新对话 search 搜索 web 联网 help agent agents skill skills plugin plugins 技能 插件 设置 settings harness prompt 提示词 pdf grill-me browser-use make-skill learn-me lean-me learn'.split(' '));
const str = (v, max) => typeof v === 'string' ? v.slice(0, max) : '';

export const MAX_LEARNED_RULES = 48;

export function validateLearnedRule({ id, title, rule, category, createdAt, updatedAt } = {}) {
  const cleanTitle = str(title, 80).trim();
  const cleanRule = str(rule, 1200).trim();
  if (!cleanTitle || !cleanRule) {
    throw new Error('请填写经验标题和具体规则内容。');
  }
  const cleanCat = str(category || '通用', 24).trim() || '通用';
  const now = Date.now();
  const cleanId = typeof id === 'string' && /^[\p{L}\p{N}_-]{1,64}$/u.test(id)
    ? id
    : 'lr_' + now.toString(36) + '_' + Math.random().toString(36).slice(2, 7);
  return {
    id: cleanId,
    title: cleanTitle,
    rule: cleanRule,
    category: cleanCat,
    createdAt: Number.isFinite(createdAt) ? createdAt : now,
    updatedAt: Number.isFinite(updatedAt) ? updatedAt : now
  };
}

export function upsertLearnedRule(list = [], entry) {
  const nextItem = validateLearnedRule(entry);
  const current = Array.isArray(list) ? list.slice() : [];
  const norm = s => String(s || '').trim().toLowerCase().replace(/\s+/g, ' ');
  const targetTitle = norm(nextItem.title);
  const idx = current.findIndex(r => r.id === nextItem.id || norm(r.title) === targetTitle);
  if (idx >= 0) {
    const prev = current[idx];
    const merged = {
      ...prev,
      title: nextItem.title,
      rule: nextItem.rule,
      category: nextItem.category || prev.category || '通用',
      updatedAt: Date.now()
    };
    current.splice(idx, 1);
    return { rules: [merged, ...current].slice(0, MAX_LEARNED_RULES), item: merged, merged: true };
  }
  return { rules: [nextItem, ...current].slice(0, MAX_LEARNED_RULES), item: nextItem, merged: false };
}

export function removeLearnedRule(list = [], id) {
  return (Array.isArray(list) ? list : []).filter(r => r.id !== id);
}

export function validateSkill({ id, description, body }) {
  if (typeof id !== 'string' || !idPattern.test(id) || reserved.has(id.toLowerCase())) {
    throw new Error('技能名与命令冲突或格式有误。请使用 1 到 64 个文字、数字、短横线或下划线。');
  }
  if (!description.trim() || description.length > 500 || !body.trim() || body.length > 32000) {
    throw new Error('请填写技能说明和正文。说明上限 500 字，正文上限 32,000 字。');
  }
  return { id, description, body };
}

// The editor reads Markdown and its descriptive fields only. Never evaluate YAML tags.
export function parseSkill(markdown) {
  const match = markdown.replace(/^\uFEFF/, '').replace(/\r\n?/g, '\n').match(/^---[ \t]*\n([\s\S]*?)\n---[ \t]*\n([\s\S]+)$/);
  if (!match) throw new Error('请导入带有 ---、name、description 和正文的 SKILL.md。');
  const values = {};
  let key = null;
  for (const line of match[1].split('\n')) {
    if (key && /^\s+/.test(line)) { values[key] += ' ' + line.trim(); continue; }
    const entry = line.match(/^(name|description):\s*(.*)$/);
    key = null;
    if (!entry) continue;
    const value = entry[2].trim();
    if (/^[>|][-+]?$/.test(value)) { key = entry[1]; values[key] = ''; }
    else values[entry[1]] = value.replace(/^(["'])(.*)\1$/, '$2');
  }
  return validateSkill({ id: values.name || '', description: (values.description || '').trim(), body: match[2].trim() });
}

export function normalizedHarness(raw) {
  const h = raw || {};
  const result = {
    ...visualPreferences(h),
    replyPrefs: str(h.replyPrefs, 4000),
    globalPrompt: str(h.globalPrompt, 8000),
    showReasoning: h.showReasoning !== false,
    expandReasoning: h.expandReasoning === true,
    strictReview: h.strictReview !== false,
    autoCompact: h.autoCompact !== false,
    compactThreshold: typeof h.compactThreshold === 'number' && Number.isFinite(h.compactThreshold) && h.compactThreshold >= 0.55 && h.compactThreshold <= 0.95
      ? Math.round(h.compactThreshold * 100) / 100
      : 0.82,
    compactKeepRecentTurns: Number.isSafeInteger(h.compactKeepRecentTurns) && h.compactKeepRecentTurns >= 1 && h.compactKeepRecentTurns <= 12
      ? h.compactKeepRecentTurns
      : 4,
    busySendMode: h.busySendMode === 'queue' ? 'queue' : 'steer',
    team: h.team !== false,
    agent: 'builder',
    agents: [],
    skills: [],
    disabledSkills: [],
    learnedRules: [],
    plugins: restorePlugins(h.plugins)
  };
  for (const a of Array.isArray(h.agents) ? h.agents.slice(0, 24) : []) {
    const name = str(a?.name, 42).trim(), prompt = str(a?.prompt, 8000).trim();
    if (typeof a?.id === 'string' && idPattern.test(a.id) && name && prompt && !allAgents(result).some(r => r.id === a.id)) {
      result.agents.push({ id: a.id, name, prompt, readOnly: a.readOnly === true });
    }
  }
  const mappedAgent = resolveAgentID(h.agent);
  if (allAgents(result).some(a => a.id === mappedAgent)) result.agent = mappedAgent;
  for (const s of Array.isArray(h.skills) ? h.skills.slice(0, 48) : []) {
    if (typeof s?.id !== 'string' || allSkills(result).some(row => row.id === s.id)) continue;
    try { result.skills.push(validateSkill({ id: s.id, description: s.description, body: s.body })); } catch {}
  }
  result.disabledSkills = allSkills(result).filter(s => Array.isArray(h.disabledSkills) && h.disabledSkills.includes(s.id)).map(s => s.id);
  const seenRuleIds = new Set();
  for (const r of Array.isArray(h.learnedRules) ? h.learnedRules.slice(0, MAX_LEARNED_RULES) : []) {
    try {
      const valid = validateLearnedRule(r);
      if (seenRuleIds.has(valid.id)) continue;
      seenRuleIds.add(valid.id);
      result.learnedRules.push(valid);
    } catch {}
  }
  return result;
}

export function extractRequestedSkills(h, prompt = '', explicitIds = []) {
  const baseList = enabledSkills(h);
  const extraPluginSkills = typeof pluginSkills === 'function' ? pluginSkills(h?.plugins) : [];
  const merged = [...baseList];
  for (const ps of extraPluginSkills) {
    if (ps?.id && !merged.some(s => s.id === ps.id)) merged.push(ps);
  }
  if (!merged.length) return [];
  const requested = new Set([
    ...Array.from(String(prompt || '').matchAll(/^\/([\p{L}\p{N}_-]+)(?=\s|$)/gmu), m => m[1]),
    ...(Array.isArray(explicitIds) ? explicitIds : [])
  ]);
  return merged.filter(s => requested.has(s.id));
}

export function applyHarness({ h, projectPrompt, prompt, tools, define, rules, check, z, readOnly = false, plan = false, activeModes = [], explicitSkills = [], onPersistHarness = null }) {
  const active = activeAgent(h);
  rules.push('本轮 Agent · ' + active.name + '\n' + active.prompt);
  if (h.replyPrefs?.trim()) rules.push('用户回复偏好\n' + h.replyPrefs);
  if (h.globalPrompt.trim()) rules.push('用户全局提示词\n' + h.globalPrompt);
  if (projectPrompt?.trim()) rules.push('用户为当前课件设置的指令\n' + projectPrompt);
  if (Array.isArray(h.learnedRules) && h.learnedRules.length) {
    const lines = h.learnedRules.slice(0, 24).map((r, i) => `${i + 1}. [${r.category || '通用'}] ${r.title}：${r.rule}`);
    rules.push('已学经验（Learn Me，持续遵循）\n' + lines.join('\n'));
  }
  const list = enabledSkills(h).slice();
  const extraPluginSkills = typeof pluginSkills === 'function' ? pluginSkills(h.plugins) : [];
  for (const ps of extraPluginSkills) {
    if (ps?.id && !list.some(s => s.id === ps.id)) list.push(ps);
  }
  // 保持 System Prompt 跨轮 100% 稳定：不把按单条消息触发的 /skill 正文塞进 rules，改为返回给当轮 user 消息侧附带。
  const requestedSkills = extractRequestedSkills(h, prompt, explicitSkills);
  if (list.length) {
    rules.push('可按需用 load_skill 读取技能。' + JSON.stringify(list.map(({ id, description }) => ({ id, description }))));
    tools.load_skill = define('load_skill', '按 id 加载已启用技能的说明和正文。', { id: z.string().max(64) }, ({ id }) => {
      const entry = list.find(s => s.id === id);
      if (!entry) throw new Error('技能未启用或不存在。');
      return entry;
    });
  }
  const modes = Array.isArray(activeModes) ? activeModes : [];
  if (!readOnly && !plan && typeof onPersistHarness === 'function' && modes.includes('make-skill')) {
    tools.save_skill = define(
      'save_skill',
      '保存或更新自定义技能到设置并立即生效。',
      {
        id: z.string().min(1).max(64),
        description: z.string().min(1).max(500),
        body: z.string().min(1).max(32000)
      },
      async ({ id, description, body }) => {
        const record = validateSkill({ id: id.trim(), description: description.trim(), body: body.trim() });
        const existing = Array.isArray(h.skills) ? h.skills.slice() : [];
        if (allSkills({ skills: [] }).some(b => b.id === record.id)) {
          throw new Error(`技能名「${record.id}」与内置技能冲突，请换用自定义名称。`);
        }
        const idx = existing.findIndex(s => s.id === record.id);
        if (idx >= 0) existing[idx] = record;
        else {
          if (existing.length >= 48) throw new Error('自定义技能数量已达 48 上限，请先清理后再保存。');
          existing.unshift(record);
        }
        const disabledSkills = (h.disabledSkills || []).filter(k => k !== record.id);
        h.skills = existing;
        h.disabledSkills = disabledSkills;
        await onPersistHarness({ skills: existing, disabledSkills });
        return { ok: true, id: record.id, updated: idx >= 0, totalCustomSkills: existing.length };
      }
    );
  }
  if (!readOnly && !plan && typeof onPersistHarness === 'function' && modes.includes('learn-me')) {
    tools.save_learned_memory = define(
      'save_learned_memory',
      '新增或合并已学经验（Learn Me），可选同时沉淀为技能。',
      {
        title: z.string().min(1).max(80),
        rule: z.string().min(1).max(1200),
        category: z.string().max(24).optional(),
        alsoSkill: z.object({
          id: z.string().min(1).max(64),
          description: z.string().min(1).max(500),
          body: z.string().max(32000).optional()
        }).optional()
      },
      async ({ title, rule, category, alsoSkill }) => {
        const { rules: nextRules, item, merged } = upsertLearnedRule(h.learnedRules, { title, rule, category });
        const patch = { learnedRules: nextRules };
        let savedSkillId = null;
        if (alsoSkill) {
          const rec = validateSkill({
            id: alsoSkill.id.trim(),
            description: alsoSkill.description.trim(),
            body: (alsoSkill.body || `${item.title}\n\n${item.rule}`).trim()
          });
          const existing = Array.isArray(h.skills) ? h.skills.slice() : [];
          const idx = existing.findIndex(s => s.id === rec.id);
          if (idx >= 0) existing[idx] = rec;
          else if (existing.length < 48) existing.unshift(rec);
          patch.skills = existing;
          patch.disabledSkills = (h.disabledSkills || []).filter(k => k !== rec.id);
          h.skills = existing;
          h.disabledSkills = patch.disabledSkills;
          savedSkillId = rec.id;
        }
        h.learnedRules = nextRules;
        await onPersistHarness(patch);
        return { ok: true, id: item.id, title: item.title, merged, count: nextRules.length, ...(savedSkillId ? { savedSkillId } : {}) };
      }
    );
  }
  const checks = pluginChecks(h.plugins);
  if (checks.length) {
    tools.run_plugin = define(
      'run_plugin',
      '在课件预览中执行插件诊断，输出中的疑点需复核。可用插件 ' + JSON.stringify(checks.map(({ id, title, description }) => ({ id, title, description }))),
      {
        id: z.string(),
        width: z.number().int().min(240).max(4096).optional(),
        height: z.number().int().min(240).max(4096).optional(),
        page: z.number().int().min(1).max(5000).optional()
      },
      ({ id, ...settings }) => {
        const entry = checks.find(c => c.id === id);
        if (!entry) throw new Error('插件未启用或不存在。');
        return check({ width: 1194, height: 834, ...settings, actions: [{ op: 'script', code: entry.script }] });
      }
    );
  }
  return { requestedSkills };
}
