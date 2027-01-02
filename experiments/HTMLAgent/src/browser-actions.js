import { z } from 'zod';
import { buildInteractiveSweepScript as buildSweep, VISUAL_AUDIT_MARKER } from './dsh-plugins/checks.js';

const unit = z.number().min(0).max(1).optional();
const jsOps = ['evaluate', 'script', 'assert', 'waitFor'];
const namedOps = ['click', 'fill', 'select', 'press', 'scroll'];
const navigationKeys = ['Enter', 'Escape', 'Tab', 'ArrowUp', 'ArrowDown', 'ArrowLeft', 'ArrowRight', 'Home', 'End', 'Backspace', 'Delete'];

export const browserActionHelp = ' read控件，screenshot截图，sweep巡检；selector或role+name定位；evaluate/assert/waitFor/script均填code。';

// 模型声明只保留 WebKit 的一个 code 字段。Zod 去除未知字段前，先归一化
// 明确标作脚本的同义字段。绝不能把 text、value、selector 等当成可执行代码。
function scriptInput(item, context) {
  if (!jsOps.includes(item?.op)) return item;
  const fields = ['code', 'js', 'javascript', 'script'];
  if (item.op !== 'script') fields.push('expression', 'expr');
  if (item.op === 'assert' || item.op === 'waitFor') fields.push('condition');
  const keys = fields.filter(name => Object.hasOwn(item, name));
  if (!keys.length) return item;
  const code = item[keys[0]];
  if (keys.some(name => item[name] !== code)) {
    context.addIssue({ code:'custom', path:['code'], params:{ conflictingScript:true },
      message:'脚本字段互相冲突，请只提交一个 code 字符串。' });
    return z.NEVER;
  }
  return keys[0] === 'code' ? item : { ...item, code };
}

const action = z.object({
  op: z.enum([...namedOps, 'exists', 'visible', 'text', 'wait', 'check', 'inspect', 'read', 'drag', 'screenshot', 'sweep', ...jsOps]),
  selector: z.string().max(220).optional(),
  label: z.string().max(80).optional(),
  text: z.string().max(500).optional(),
  value: z.string().max(500).optional(),
  checked: z.boolean().optional(),
  key: z.string().max(20).optional(),
  role: z.string().max(40).optional(),
  name: z.string().max(200).optional(),
  direction: z.enum(['up', 'down', 'left', 'right']).optional(),
  code: z.string().max(8000).optional(),
  x: unit, y: unit, toX: unit, toY: unit,
  ms: z.number().int().min(0).max(10_000).optional(),
  maxTabs: z.number().int().min(0).max(60).optional(),
  maxDetails: z.number().int().min(0).max(60).optional()
});
export const actions = z.array(z.preprocess(scriptInput, action)).max(40);

export function buildInteractiveSweepScript(options = {}) {
  return buildSweep(options);
}

const isVisualAudit = item => item?.op === 'script' && typeof item.code === 'string' && item.code.startsWith(VISUAL_AUDIT_MARKER);
function checkActionCount(items) {
  if (items.length > 40 || items.length + items.filter(isVisualAudit).length > 40) {
    throw new Error('页面检查展开后最多执行 40 个动作，请将 actions 拆分为多批。');
  }
}

// 将前端扩展宏动作（op:'sweep' 与 inkbridge-visual-audit 插件）展开为原生 WebKit PreviewPlan 兼容的标准动作序列（每步 ≤8000 字符），无需修改 Swift 协议。
export function expandBrowserActions(items = []) {
  if (!Array.isArray(items) || !items.length) return [];
  checkActionCount(items);
  const out = [];
  for (const item of items) {
    if (item?.op === 'sweep') {
      out.push({
        op: 'script',
        code: buildInteractiveSweepScript({
          maxTabs: item.maxTabs,
          maxDetails: item.maxDetails
        }),
        ms: item.ms != null ? Math.max(50, Math.min(2000, item.ms)) : 2000
      });
    } else if (isVisualAudit(item)) {
      out.push(item);
      out.push({ op: 'script', code: buildInteractiveSweepScript(), ms: 2000 });
    } else {
      out.push(item);
    }
  }
  return out;
}

export function checkActions(items) {
  checkActionCount(items);
  for (const [index, item] of items.entries()) {
    const { op, selector, text, value, checked, key, ms, role, name, code, maxTabs, maxDetails } = item;
    const field = name => 'actions[' + index + '].' + name;
    if (op === 'wait') {
      if (ms != null && (ms < 0 || ms > 10_000)) throw new Error(field('ms') + ' 等待时间应为 0 至 10000 毫秒。');
      continue;
    }
    if (op === 'screenshot') continue;
    if (op === 'sweep') {
      if (maxTabs != null && (!Number.isInteger(maxTabs) || maxTabs < 0 || maxTabs > 60)) {
        throw new Error(field('maxTabs') + ' 应为 0 至 60 的整数。');
      }
      if (maxDetails != null && (!Number.isInteger(maxDetails) || maxDetails < 0 || maxDetails > 60)) {
        throw new Error(field('maxDetails') + ' 应为 0 至 60 的整数。');
      }
      if (ms != null && (ms < 50 || ms > 2000)) throw new Error(field('ms') + ' 巡检超时时间为 50 至 2000 毫秒。');
      continue;
    }
    if (jsOps.includes(op)) {
      if (typeof code !== 'string' || !code.trim()) {
        const sample = { evaluate: 'document.title', script: 'return document.title',
          assert: 'document.body.children.length > 0', waitFor: 'document.readyState === "complete"' };
        throw new Error(field('code') + ' 缺少 ' + op + ' 的脚本。格式示例 ' +
          JSON.stringify({actions:[{op,code:sample[op]}]}) +
          '。请填写实际检查内容。也可先用 {"actions":[{"op":"read"},{"op":"screenshot"}]} 查看页面，再补交所需检查。');
      }
      if (code.includes('\0') || code.length > 8000 || new TextEncoder().encode(code).length > 16000)
        throw new Error(field('code') + ' 不得含空字符，最多 8000 个 UTF-16 单位、16000 字节。');
      if (ms != null && (ms < 50 || ms > 2000)) throw new Error(field('ms') + ' 脚本超时时间为 50 至 2000 毫秒。');
      continue;
    }
    if (op === 'read') continue;
    if (role != null || name != null) {
      if (!namedOps.includes(op)) throw new Error(field('selector') + ' 请用 CSS 选择器，' + op + ' 不支持 role 与 name。');
      if (selector != null) throw new Error(field('selector') + ' 不与 role 和 name 并用，请选一种定位方式。');
      if (!role?.trim() || name == null)
        throw new Error(field(!role?.trim() ? 'role' : 'name') + ' 定位控件需同时提供 role 与 name。');
      if (op === 'scroll' && !item.direction) throw new Error(field('direction') + ' 需指定 up、down、left 或 right。');
      if (op === 'press' && !navigationKeys.includes(key)) throw new Error(field('key') + ' 按名称派发按键仅支持导航键。');
    } else if (selector == null ? !['text', 'press', 'inspect'].includes(op) : !selector.trim() || new TextEncoder().encode(selector).length > 512)
      throw new Error(field('selector') + ' 需要非空 CSS 选择器，最多 512 字节。');
    if (op === 'drag') {
      const bad = ['x', 'y', 'toX', 'toY'].find(k => !Number.isFinite(item[k]) || item[k] < 0 || item[k] > 1);
      if (bad) throw new Error(field(bad) + ' 拖动需要 x、y、toX、toY 四个 0～1 的相对坐标。');
    }
    if (op === 'text' && !text) throw new Error(field('text') + ' 需要指定非空检查文字。');
    if ((op === 'fill' || op === 'select') && value == null) throw new Error(field('value') + ' 需填写控件的值。');
    if (op === 'check' && typeof checked !== 'boolean') throw new Error(field('checked') + ' 需为布尔值。');
    if (op === 'press' && (!key || !/^(?:[ -~]|Enter|Escape|Tab|Backspace|Delete|Arrow(?:Up|Down|Left|Right)|Home|End|PageUp|PageDown|Space)$/.test(key)))
      throw new Error(field('key') + ' 请使用常用导航键或可打印 ASCII 字符。');
  }
}
