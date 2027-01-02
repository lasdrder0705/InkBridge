// Harness 对话框 `/` 斜杠命令面板与工作流模式引擎（纯 DOM 构造，零 innerHTML，零 emoji）。
import { isBrowserUsePluginEnabled, pluginSkills, pluginSlashItems } from './dsh-plugins/index.js';

const SVG_NS = 'http://www.w3.org/2000/svg';

const BUILTIN_SKILL_STUBS = [
  { id: 'touch', description: 'iPad 与触屏交互、字号与安全区规范', body: '' },
  { id: 'projection', description: '验证课件的电视投影与横竖屏适配', body: '' },
  { id: 'interaction', description: '验证按钮、画布和拖动的交互结果', body: '' },
  { id: 'math-typesetting', description: '严格数学公式与 SVG 几何标注排版规范', body: '' },
  { id: 'pdf-authoring', description: '离线制作与编辑高精度中文/数学 PDF 讲义、试卷与批注文档', body: '' }
];

const ICON_PATHS = {
  target: ['M12 22a10 10 0 1 0 0-20 10 10 0 0 0 0 20Z', 'M12 18a6 6 0 1 0 0-12 6 6 0 0 0 0 12Z', 'M12 14a2 2 0 1 0 0-4 2 2 0 0 0 0 4Z'],
  plan: ['M9 6h11', 'M9 12h11', 'M9 18h11', 'M4 6h.01', 'M4 12h.01', 'M4 18h.01'],
  grill: ['M9.1 9a3 3 0 0 1 5.8 1c0 2-3 2.5-3 4', 'M12 17h.01', 'M12 22a10 10 0 1 0 0-20 10 10 0 0 0 0 20Z'],
  globe: ['M12 22a10 10 0 1 0 0-20 10 10 0 0 0 0 20Z', 'M2 12h20', 'M12 2a15.3 15.3 0 0 1 4 10 15.3 15.3 0 0 1-4 10 15.3 15.3 0 0 1-4-10 15.3 15.3 0 0 1 4-10Z'],
  skill: ['M12 3 4 7l8 4 8-4-8-4Z', 'M4 12l8 4 8-4', 'M4 17l8 4 8-4'],
  memory: ['M4 19.5A2.5 2.5 0 0 1 6.5 17H20', 'M6.5 2H20v20H6.5A2.5 2.5 0 0 1 4 19.5v-15A2.5 2.5 0 0 1 6.5 2Z', 'M9 7h6', 'M9 11h6'],
  compact: ['M4 14h6v6', 'M20 10h-6V4', 'M14 10l7-7', 'M3 21l7-7'],
  plugin: ['M12 2v4', 'M8 6h8v5a4 4 0 0 1-8 0V6Z', 'M12 15v7'],
  command: ['M7 8l4 4-4 4', 'M13 16h4']
};

export const WORKFLOW_MODES = Object.freeze({
  goal: Object.freeze({
    id: 'goal',
    command: '/goal',
    aliases: Object.freeze(['目标', '长期目标']),
    label: '目标执行',
    shortLabel: '目标闭环',
    description: '免弹窗直接把输入框内容或工程 PLAN.md 作为目标持续执行',
    hint: '输入目标，留空则直接读取 PLAN.md 执行',
    icon: 'target',
    readOnly: false,
    immediate: false,
    badge: '闭环'
  }),
  plan: Object.freeze({
    id: 'plan',
    command: '/plan',
    aliases: Object.freeze(['计划', '规划']),
    label: '架构规划',
    shortLabel: '规划模式',
    description: '调研工程并输出完整 PLAN.md 架构计划，完成后一键执行（不锁只读）',
    hint: '输入要规划的功能或改动',
    icon: 'plan',
    readOnly: false,
    immediate: false,
    badge: 'PLAN.md'
  }),
  'grill-me': Object.freeze({
    id: 'grill-me',
    command: '/grill-me',
    aliases: Object.freeze(['grill', '追问', '深度追问', '需求对齐']),
    label: '深度追问',
    shortLabel: '追问对齐',
    description: '以交互选择题卡片提出 2~4 个带推荐选项的关键问题，勾选后即刻实施',
    hint: '描述初步想法，让助手生成设计决策选择题',
    icon: 'grill',
    readOnly: true,
    immediate: false,
    badge: '选择题'
  }),
  'browser-use': Object.freeze({
    id: 'browser-use',
    command: '/browser-use',
    aliases: Object.freeze(['browser', '浏览器', '网页操作', '操控浏览器']),
    label: '浏览器操控',
    shortLabel: 'Browser-Use',
    description: '启用交互式 Browser-Use：蒸馏页面元素、点击填写、提取与截图复核',
    hint: '输入网址、本地文件或页面操作任务',
    icon: 'globe',
    readOnly: false,
    immediate: false,
    badge: '浏览器'
  }),
  'make-skill': Object.freeze({
    id: 'make-skill',
    command: '/make-skill',
    aliases: Object.freeze(['skill', '制作技能', '创建技能', '提炼技能']),
    label: '制作技能',
    shortLabel: '制作技能',
    description: '将需求、工作流或规范提炼为可复用技能并持久化到技能库',
    hint: '描述想沉淀的技能主题或复用规范',
    icon: 'skill',
    readOnly: false,
    immediate: false,
    badge: '技能'
  }),
  'learn-me': Object.freeze({
    id: 'learn-me',
    command: '/learn-me',
    aliases: Object.freeze(['lean-me', 'learn', '学习', '自学习', '学习记忆', '记住']),
    label: '自我学习',
    shortLabel: 'Learn Me',
    description: '沉淀偏好、纠错与领域经验为跨会话持久化记忆（兼容 /lean-me）',
    hint: '输入想记住的习惯或让助手总结本轮经验',
    icon: 'memory',
    readOnly: false,
    immediate: false,
    badge: '记忆'
  }),
  compact: Object.freeze({
    id: 'compact',
    command: '/compact',
    aliases: Object.freeze(['压缩', '压缩上下文', '清理上下文']),
    label: '压缩上下文',
    shortLabel: '压缩',
    description: '将较早对话压缩为结构化摘要锚点，释放上下文窗口',
    hint: '可选填写压缩时重点保留的焦点',
    icon: 'compact',
    readOnly: false,
    immediate: true,
    badge: '立即'
  })
});

export const WORKFLOW_MODE_LIST = Object.freeze(Object.values(WORKFLOW_MODES));

const MODE_ALIAS_MAP = new Map();
for (const mode of WORKFLOW_MODE_LIST) {
  MODE_ALIAS_MAP.set(mode.id.toLowerCase(), mode.id);
  for (const alias of mode.aliases) {
    MODE_ALIAS_MAP.set(alias.toLowerCase(), mode.id);
  }
}

const IMMEDIATE_QUICK_COMMANDS = Object.freeze({
  web: { id: 'web', command: '/web', aliases: ['联网', '联网搜索'], label: '切换联网搜索', description: '开启或关闭当前对话的实时联网检索能力', icon: 'globe' },
  plugins: { id: 'plugins', command: '/plugins', aliases: ['插件', '插件社区'], label: '打开插件社区', description: '浏览分类开源插件、安装清单或新建自定义插件', icon: 'plugin' },
  skills: { id: 'skills', command: '/skills', aliases: ['技能', '技能库'], label: '管理技能库', description: '查看、开关或导入 SKILL.md 技能指令', icon: 'skill' },
  memory: { id: 'memory', command: '/memory', aliases: ['记忆', '已学经验'], label: '查看已学经验', description: '浏览与维护 /learn-me 沉淀的持久化规则记忆', icon: 'memory' }
});

const QUICK_CMD_ALIAS_MAP = new Map();
for (const cmd of Object.values(IMMEDIATE_QUICK_COMMANDS)) {
  QUICK_CMD_ALIAS_MAP.set(cmd.id, cmd.id);
  for (const a of cmd.aliases) QUICK_CMD_ALIAS_MAP.set(a.toLowerCase(), cmd.id);
}

export function resolveModeAlias(token) {
  const clean = String(token || '').trim().replace(/^\/+/, '').toLowerCase();
  return MODE_ALIAS_MAP.get(clean) || null;
}

function collectEnabledSkills(harness) {
  if (!harness) return BUILTIN_SKILL_STUBS.map(s => ({ ...s, builtin: true }));
  const disabled = new Set(Array.isArray(harness.disabledSkills) ? harness.disabledSkills : []);
  const out = [];
  const seen = new Set();
  const baseSkills = Array.isArray(harness.enabledSkills)
    ? harness.enabledSkills
    : [
        ...(Array.isArray(harness.builtinSkills) ? harness.builtinSkills : BUILTIN_SKILL_STUBS),
        ...(Array.isArray(harness.skills) ? harness.skills : [])
      ];
  for (const sk of baseSkills) {
    if (!sk?.id || disabled.has(sk.id) || seen.has(sk.id)) continue;
    seen.add(sk.id);
    out.push(sk);
  }
  for (const psk of pluginSkills(harness.plugins)) {
    if (!psk?.id || disabled.has(psk.id) || seen.has(psk.id)) continue;
    seen.add(psk.id);
    out.push({ id: psk.id, description: psk.description, body: psk.body, plugin: psk.plugin, pluginTitle: psk.pluginTitle });
  }
  return out;
}

function subsequenceScore(query, target) {
  if (!query || !target) return 0;
  let qi = 0;
  let streak = 0;
  let score = 0;
  for (let ti = 0; ti < target.length && qi < query.length; ti++) {
    if (target[ti] === query[qi]) {
      qi++;
      streak++;
      score += 10 + streak * 4;
    } else {
      streak = 0;
    }
  }
  return qi === query.length ? score : 0;
}

function scoreSlashItem(item, rawQuery) {
  const q = String(rawQuery || '').trim().replace(/^\/+/, '').toLowerCase();
  if (!q) return 1;
  const cmdName = String(item.command || '').replace(/^\/+/, '').toLowerCase();
  const id = String(item.id || '').toLowerCase();
  const label = String(item.label || '').toLowerCase();
  const desc = String(item.description || '').toLowerCase();
  const aliases = (item.aliases || []).map(a => String(a).toLowerCase());

  if (cmdName === q || id === q || aliases.includes(q)) return 1000;
  if (cmdName.startsWith(q) || id.startsWith(q)) return 850 - cmdName.length;
  if (aliases.some(a => a.startsWith(q))) return 800;
  if (label.startsWith(q)) return 760;
  if (cmdName.includes(q) || id.includes(q)) return 640;
  if (aliases.some(a => a.includes(q))) return 600;
  if (label.includes(q)) return 560;
  if (desc.includes(q)) return 420;

  const sub = Math.max(
    subsequenceScore(q, cmdName),
    subsequenceScore(q, label),
    ...aliases.map(a => subsequenceScore(q, a))
  );
  return sub > 0 ? 150 + sub : 0;
}

export function filterSlashCatalog(catalog, query = '') {
  const groups = Array.isArray(catalog)
    ? [{ id: 'all', label: '命令', items: catalog }]
    : (catalog?.groups || []);
  const q = String(query || '').trim().replace(/^\/+/, '');
  const filteredGroups = [];
  const flatItems = [];
  for (const g of groups) {
    const scored = [];
    for (const item of g.items || []) {
      const score = scoreSlashItem(item, q);
      if (score > 0) scored.push({ item, score });
    }
    if (q) scored.sort((a, b) => b.score - a.score);
    if (scored.length) {
      const items = scored.map(s => s.item);
      filteredGroups.push({ id: g.id, label: g.label, items });
      flatItems.push(...items);
    }
  }
  return { groups: filteredGroups, items: flatItems, query: q };
}

/**
 * 分组构造 `/` 斜杠命令目录：工作流模式、插件与扩展、已启用技能、常用命令。
 */
export function buildSlashCatalog({ harness = null, webEnabled = false, planActive = false, goalActive = false, query = '' } = {}) {
  const plugins = Array.isArray(harness?.plugins) ? harness.plugins : [];
  const browserUseOn = isBrowserUsePluginEnabled(harness?.plugins);

  const modeItems = WORKFLOW_MODE_LIST.map(m => {
    const active = (m.id === 'plan' && planActive)
      || (m.id === 'goal' && goalActive)
      || (m.id === 'browser-use' && browserUseOn && webEnabled);
    return {
      id: 'mode:' + m.id,
      kind: 'mode',
      modeId: m.id,
      command: m.command,
      aliases: [...m.aliases],
      label: m.label,
      description: m.description,
      hint: m.hint,
      icon: m.icon,
      badge: active ? '进行中' : m.badge,
      active,
      immediate: m.immediate,
      readOnly: m.readOnly,
      group: 'modes',
      groupLabel: '工作流模式'
    };
  });

  const pluginItems = [];
  const seenPluginCommands = new Set();
  for (const cmd of pluginSlashItems(plugins)) {
    seenPluginCommands.add(cmd.command.toLowerCase());
    pluginItems.push({
      id: 'plugin-cmd:' + cmd.plugin + ':' + cmd.name,
      kind: 'plugin-command',
      pluginId: cmd.plugin,
      actionId: cmd.id,
      command: cmd.command,
      aliases: [cmd.name, cmd.pluginTitle, cmd.label],
      label: cmd.label,
      description: cmd.description || (cmd.pluginTitle + ' 快捷命令'),
      hint: cmd.hint,
      insertText: cmd.insertText,
      effectType: cmd.effectType,
      icon: 'plugin',
      badge: cmd.pluginTitle,
      active: true,
      group: 'plugins',
      groupLabel: '插件与扩展'
    });
  }
  const sortedPlugins = [...plugins].sort((a, b) => Number(b.enabled === true) - Number(a.enabled === true));
  for (const p of sortedPlugins) {
    if (!p?.id) continue;
    const command = '/plugin:' + p.id;
    if (seenPluginCommands.has(command.toLowerCase())) continue;
    pluginItems.push({
      id: 'plugin:' + p.id,
      kind: 'plugin',
      pluginId: p.id,
      command,
      aliases: [p.id, p.title || '', '插件'],
      label: p.title || p.id,
      description: p.description || '调用已安装插件能力',
      icon: 'plugin',
      badge: p.enabled ? '已启用' : '已停用',
      active: p.enabled === true,
      disabled: p.enabled !== true,
      group: 'plugins',
      groupLabel: '插件与扩展'
    });
  }

  const skillItems = collectEnabledSkills(harness).map(sk => ({
    id: 'skill:' + sk.id,
    kind: 'skill',
    skillId: sk.id,
    command: '/' + sk.id,
    aliases: [sk.id, sk.pluginTitle || '', '技能'].filter(Boolean),
    label: sk.title || sk.id,
    description: sk.description || '启用该技能指导本轮生成',
    icon: 'skill',
    badge: sk.pluginTitle ? '插件技能' : '技能',
    active: false,
    group: 'skills',
    groupLabel: '已启用技能'
  }));

  const commandItems = Object.values(IMMEDIATE_QUICK_COMMANDS).map(c => ({
    id: 'cmd:' + c.id,
    kind: 'command',
    commandId: c.id,
    command: c.command,
    aliases: [...c.aliases],
    label: c.label,
    description: c.description,
    icon: c.icon,
    badge: c.id === 'web' ? (webEnabled ? '已开启' : '已关闭') : '快捷',
    active: c.id === 'web' && !!webEnabled,
    immediate: true,
    group: 'commands',
    groupLabel: '常用命令'
  }));

  const catalog = {
    groups: [
      { id: 'modes', label: '工作流模式', items: modeItems },
      ...(pluginItems.length ? [{ id: 'plugins', label: '插件与扩展', items: pluginItems }] : []),
      ...(skillItems.length ? [{ id: 'skills', label: '已启用技能', items: skillItems }] : []),
      { id: 'commands', label: '常用命令', items: commandItems }
    ],
    items: [...modeItems, ...pluginItems, ...skillItems, ...commandItems],
    query: ''
  };
  return query ? filterSlashCatalog(catalog, query) : catalog;
}

/**
 * 解析输入框文本开头的斜杠指令链（支持叠加如 `/plan /grill-me /math-typesetting ...`）。
 */
export function parseLeadingSlashDirectives(promptText, harness = null) {
  const raw = String(promptText || '');
  const enabledSkillList = collectEnabledSkills(harness);
  const skillMap = new Map(enabledSkillList.map(s => [s.id.toLowerCase(), s]));
  const plugins = Array.isArray(harness?.plugins) ? harness.plugins : [];
  const pluginById = new Map(plugins.map(p => [String(p.id).toLowerCase(), p]));
  const pluginCmdMap = new Map(pluginSlashItems(plugins).map(c => [c.name.toLowerCase(), c]));

  const modes = [];
  const skills = [];
  const matchedPlugins = [];
  const seenModes = new Set();
  const seenSkills = new Set();
  const seenPlugins = new Set();
  let immediateCommand = null;

  let rest = raw.trimStart();
  while (rest.startsWith('/')) {
    const m = /^\/([^\s/]+)(?:\s+|$)/.exec(rest);
    if (!m) break;
    const token = m[1];
    const lower = token.toLowerCase();
    let matched = false;

    // 1. /plugin:<id>
    if (lower.startsWith('plugin:')) {
      const pid = token.slice('plugin:'.length).trim();
      if (pid) {
        const entry = pluginById.get(pid.toLowerCase());
        const key = (entry?.id || pid).toLowerCase();
        if (!seenPlugins.has(key)) {
          seenPlugins.add(key);
          matchedPlugins.push({
            id: entry?.id || pid,
            title: entry?.title || pid,
            enabled: entry ? entry.enabled === true : false,
            command: '/plugin:' + (entry?.id || pid)
          });
        }
        matched = true;
      }
    }

    // 2. 工作流模式（含 /lean-me -> learn-me 等别名）
    if (!matched) {
      const modeId = MODE_ALIAS_MAP.get(lower);
      if (modeId) {
        if (WORKFLOW_MODES[modeId]?.immediate) {
          immediateCommand = { id: modeId, command: '/' + modeId, args: '' };
        } else if (!seenModes.has(modeId)) {
          seenModes.add(modeId);
          modes.push(modeId);
        }
        matched = true;
      }
    }

    // 3. 快捷命令（/web, /plugins, /skills, /memory）
    if (!matched) {
      const quickId = QUICK_CMD_ALIAS_MAP.get(lower);
      if (quickId) {
        immediateCommand = { id: quickId, command: '/' + quickId, args: '' };
        matched = true;
      }
    }

    // 4. 插件贡献的斜杠命令（/mermaid, /chart, /plot 等）
    if (!matched && pluginCmdMap.has(lower)) {
      const cmd = pluginCmdMap.get(lower);
      const key = cmd.plugin.toLowerCase() + ':' + cmd.name;
      if (!seenPlugins.has(key)) {
        seenPlugins.add(key);
        matchedPlugins.push({
          id: cmd.plugin,
          title: cmd.pluginTitle,
          enabled: true,
          command: cmd.command,
          name: cmd.name,
          actionId: cmd.id,
          insertText: cmd.insertText
        });
      }
      matched = true;
    }

    // 5. 已启用技能（/math-typesetting, /touch 等）
    if (!matched && skillMap.has(lower)) {
      const sk = skillMap.get(lower);
      const key = sk.id.toLowerCase();
      if (!seenSkills.has(key)) {
        seenSkills.add(key);
        skills.push(sk);
      }
      matched = true;
    }

    if (!matched) break;
    rest = rest.slice(m[0].length).trimStart();
  }

  const cleanPrompt = rest.trim();
  if (immediateCommand) immediateCommand.args = cleanPrompt;
  return {
    cleanPrompt,
    modes,
    skills,
    plugins: matchedPlugins,
    immediateCommand
  };
}

/** 提取光标处活跃的 `/` 触发词元（行首或空白后紧跟 `/`）。 */
export function extractSlashToken(value, caretPos) {
  const text = String(value || '');
  const pos = Number.isInteger(caretPos) ? Math.max(0, Math.min(caretPos, text.length)) : text.length;
  const before = text.slice(0, pos);
  const m = /(?:^|[\s])(\/[^\s]*)$/.exec(before);
  if (!m) return null;
  const raw = m[1];
  const start = pos - raw.length;
  // 排除路径如 a/b 或 https://
  if (start > 0 && !/\s/.test(text[start - 1])) return null;
  return { start, end: pos, raw, query: raw.slice(1) };
}

function createIconSvg(doc, name) {
  const paths = ICON_PATHS[name] || ICON_PATHS.command;
  if (typeof doc.createElementNS !== 'function') {
    const s = doc.createElement('span');
    s.className = 'slash-icon';
    s.setAttribute('aria-hidden', 'true');
    return s;
  }
  const svg = doc.createElementNS(SVG_NS, 'svg');
  svg.setAttribute('viewBox', '0 0 24 24');
  svg.setAttribute('class', 'slash-icon icon');
  svg.setAttribute('aria-hidden', 'true');
  svg.setAttribute('fill', 'none');
  svg.setAttribute('stroke', 'currentColor');
  svg.setAttribute('stroke-width', '1.75');
  svg.setAttribute('stroke-linecap', 'round');
  svg.setAttribute('stroke-linejoin', 'round');
  for (const d of paths) {
    const p = doc.createElementNS(SVG_NS, 'path');
    p.setAttribute('d', d);
    svg.append(p);
  }
  return svg;
}

/**
 * 在对话框挂载浮动 `/` 斜杠命令面板，支持方向键/Tab/Enter/Esc 导航与触控点击。
 */
export function createSlashMenu({ textarea, anchor, getCatalog, onSelect }) {
  if (!textarea) throw new Error('createSlashMenu requires a textarea element.');
  const doc = textarea.ownerDocument || document;
  const host = anchor || textarea.closest?.('.composer') || textarea.parentElement || doc.body;

  const panel = doc.createElement('div');
  panel.className = 'slash-menu';
  panel.setAttribute('role', 'listbox');
  panel.setAttribute('aria-label', '斜杠命令与工作流模式');
  panel.hidden = true;

  const header = doc.createElement('div');
  header.className = 'slash-menu-head';
  const titleEl = doc.createElement('span');
  titleEl.className = 'slash-menu-title';
  titleEl.textContent = '命令与工作流模式';
  const queryEl = doc.createElement('span');
  queryEl.className = 'slash-menu-query';
  header.append(titleEl, queryEl);

  const listEl = doc.createElement('div');
  listEl.className = 'slash-menu-list';

  const footer = doc.createElement('div');
  footer.className = 'slash-menu-foot';
  footer.textContent = '↑↓ 切换 · Enter / Tab 选中 · Esc 关闭';

  panel.append(header, listEl, footer);
  if (host && typeof host.append === 'function') {
    if (host.style && (!host.style.position || host.style.position === 'static')) {
      host.classList?.add('slash-anchor');
    }
    host.append(panel);
  }

  let open = false;
  let manualOpen = false;
  let activeIndex = 0;
  let flatItems = [];
  let activeToken = null;
  let buttonNodes = [];

  function setHighlight(nextIndex) {
    if (!flatItems.length) {
      activeIndex = 0;
      return;
    }
    activeIndex = ((nextIndex % flatItems.length) + flatItems.length) % flatItems.length;
    buttonNodes.forEach((btn, idx) => {
      const selected = idx === activeIndex;
      btn.classList?.toggle('is-active', selected);
      btn.setAttribute?.('aria-selected', String(selected));
      if (selected && typeof btn.scrollIntoView === 'function') {
        try { btn.scrollIntoView({ block: 'nearest' }); } catch {}
      }
    });
  }

  function replaceTokenInTextarea(replacement = '', tokenOverride = activeToken) {
    const val = String(textarea.value || '');
    const token = tokenOverride;
    if (!token) {
      const pos = Number.isInteger(textarea.selectionStart) ? textarea.selectionStart : val.length;
      const before = val.slice(0, pos);
      const after = val.slice(pos);
      const needSpace = before && !/\s$/.test(before) && replacement ? ' ' : '';
      const next = before + needSpace + replacement + after;
      textarea.value = next;
      const caret = (before + needSpace + replacement).length;
      textarea.setSelectionRange?.(caret, caret);
      return next;
    }
    const before = val.slice(0, token.start);
    const after = val.slice(token.end).replace(/^\s+/, m => (replacement ? m : ''));
    const next = before + replacement + after;
    textarea.value = next;
    const caret = (before + replacement).length;
    textarea.setSelectionRange?.(caret, caret);
    return next;
  }

  function pickItem(item) {
    if (!item) return;
    const savedToken = activeToken ? { ...activeToken } : null;
    const ctx = {
      token: savedToken,
      start: savedToken?.start ?? (textarea.selectionStart || 0),
      end: savedToken?.end ?? (textarea.selectionEnd || 0),
      replaceToken: (replacement = '') => replaceTokenInTextarea(replacement, savedToken)
    };
    close();
    if (typeof onSelect === 'function') {
      onSelect(item, ctx);
    } else {
      replaceTokenInTextarea(item.insertText || (item.command + ' '), savedToken);
    }
  }

  function render(catalog, query) {
    const filtered = filterSlashCatalog(catalog, query);
    flatItems = filtered.items;
    buttonNodes = [];
    queryEl.textContent = query ? '/' + query : '输入关键词筛选';

    const frag = doc.createDocumentFragment();
    if (!filtered.groups.length) {
      const empty = doc.createElement('div');
      empty.className = 'slash-empty';
      empty.textContent = query ? `未找到匹配「/${query}」的命令、插件或技能` : '暂无可用命令';
      frag.append(empty);
    } else {
      let runningIdx = 0;
      for (const group of filtered.groups) {
        const gHead = doc.createElement('div');
        gHead.className = 'slash-group-label';
        gHead.textContent = group.label;
        frag.append(gHead);
        for (const item of group.items) {
          const idx = runningIdx++;
          const btn = doc.createElement('button');
          btn.type = 'button';
          btn.className = 'slash-item' + (item.disabled ? ' is-disabled' : '') + (item.active ? ' is-on' : '');
          btn.setAttribute('role', 'option');
          btn.setAttribute('data-slash-id', item.id);
          btn.setAttribute('data-slash-cmd', item.command);

          const iconWrap = doc.createElement('span');
          iconWrap.className = 'slash-item-icon';
          iconWrap.append(createIconSvg(doc, item.icon));

          const main = doc.createElement('span');
          main.className = 'slash-item-main';
          const top = doc.createElement('span');
          top.className = 'slash-item-top';
          const cmdEl = doc.createElement('span');
          cmdEl.className = 'slash-item-cmd';
          cmdEl.textContent = item.command;
          const labelEl = doc.createElement('span');
          labelEl.className = 'slash-item-label';
          labelEl.textContent = item.label || '';
          top.append(cmdEl, labelEl);

          const descEl = doc.createElement('span');
          descEl.className = 'slash-item-desc';
          descEl.textContent = item.description || '';
          main.append(top, descEl);

          btn.append(iconWrap, main);
          if (item.badge) {
            const badge = doc.createElement('span');
            badge.className = 'slash-item-badge' + (item.active ? ' active' : '');
            badge.textContent = item.badge;
            btn.append(badge);
          }

          btn.addEventListener?.('pointerdown', e => e.preventDefault?.());
          btn.addEventListener?.('mousedown', e => e.preventDefault?.());
          btn.addEventListener?.('mouseenter', () => setHighlight(idx));
          btn.addEventListener?.('click', e => {
            e.preventDefault?.();
            e.stopPropagation?.();
            pickItem(item);
          });

          buttonNodes.push(btn);
          frag.append(btn);
        }
      }
    }
    listEl.replaceChildren(frag);
    if (activeIndex >= flatItems.length) activeIndex = 0;
    setHighlight(activeIndex);
  }

  function show(query) {
    const rawCatalog = typeof getCatalog === 'function' ? getCatalog(query) : buildSlashCatalog();
    render(rawCatalog, query);
    open = true;
    panel.hidden = false;
  }

  function close() {
    open = false;
    manualOpen = false;
    activeToken = null;
    panel.hidden = true;
  }

  function update() {
    const pos = Number.isInteger(textarea.selectionStart) ? textarea.selectionStart : String(textarea.value || '').length;
    const token = extractSlashToken(textarea.value, pos);
    if (token) {
      activeToken = token;
      manualOpen = false;
      show(token.query);
      return true;
    }
    if (manualOpen) {
      activeToken = null;
      show('');
      return true;
    }
    if (open) close();
    return false;
  }

  function openMenu() {
    const pos = Number.isInteger(textarea.selectionStart) ? textarea.selectionStart : String(textarea.value || '').length;
    const token = extractSlashToken(textarea.value, pos);
    activeToken = token;
    manualOpen = !token;
    activeIndex = 0;
    show(token ? token.query : '');
    textarea.focus?.();
  }

  function handleKeyDown(event) {
    if (!open || !event) return false;
    const key = event.key;
    if (key === 'Escape') {
      event.preventDefault?.();
      event.stopPropagation?.();
      close();
      return true;
    }
    if (key === 'ArrowDown') {
      event.preventDefault?.();
      setHighlight(activeIndex + 1);
      return true;
    }
    if (key === 'ArrowUp') {
      event.preventDefault?.();
      setHighlight(activeIndex - 1);
      return true;
    }
    if ((key === 'Enter' && !event.shiftKey && !event.isComposing) || key === 'Tab') {
      if (!flatItems.length) {
        close();
        return false;
      }
      event.preventDefault?.();
      event.stopPropagation?.();
      pickItem(flatItems[activeIndex] || flatItems[0]);
      return true;
    }
    return false;
  }

  const onInput = () => update();
  const onDocPointerDown = (e) => {
    if (!open) return;
    const t = e?.target;
    if (t && (panel.contains?.(t) || t === textarea)) return;
    close();
  };

  textarea.addEventListener?.('input', onInput);
  doc.addEventListener?.('pointerdown', onDocPointerDown);

  function destroy() {
    close();
    textarea.removeEventListener?.('input', onInput);
    doc.removeEventListener?.('pointerdown', onDocPointerDown);
    panel.remove?.();
  }

  return {
    update,
    handleKeyDown,
    close,
    isOpen: () => open,
    openMenu,
    destroy,
    element: panel
  };
}
