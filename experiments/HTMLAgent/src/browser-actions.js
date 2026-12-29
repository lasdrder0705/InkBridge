import { z } from 'zod';
import { buildInteractiveSweepScript as buildSweep, VISUAL_AUDIT_MARKER } from './dsh-plugins/checks.js';

const unit = z.number().min(0).max(1).optional();
const jsOps = ['evaluate', 'script', 'assert', 'waitFor'];
const namedOps = ['click', 'fill', 'select', 'press', 'scroll'];
const navigationKeys = ['Enter', 'Escape', 'Tab', 'ArrowUp', 'ArrowDown', 'ArrowLeft', 'ArrowRight', 'Home', 'End', 'Backspace', 'Delete'];

export const browserActionHelp = ' read 读控件，screenshot 截图，sweep(maxTabs/maxDetails) 巡检全部页签/展开态并还原。selector 或 role+name 操作控件；drag 用 0~1；js 动作限 50~2000ms，actions≤40。返回作数据。';

export const actions = z.array(z.object({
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
})).max(40);

export function buildInteractiveSweepScript(options = {}) {
  return buildSweep(options);
}

// 将前端扩展宏动作（op:'sweep' 与 inkbridge-visual-audit 插件）展开为原生 WebKit PreviewPlan 兼容的标准动作序列（每步 ≤8000 字符），无需修改 Swift 协议。
export function expandBrowserActions(items = []) {
  if (!Array.isArray(items) || !items.length) return [];
  const out = [];
  for (const item of items) {
    if (out.length >= 40) break;
    if (item?.op === 'sweep') {
      out.push({
        op: 'script',
        code: buildInteractiveSweepScript({
          maxTabs: item.maxTabs,
          maxDetails: item.maxDetails
        }),
        ms: item.ms != null ? Math.max(50, Math.min(2000, item.ms)) : 2000
      });
    } else if (item?.op === 'script' && typeof item.code === 'string' && item.code.startsWith(VISUAL_AUDIT_MARKER)) {
      out.push(item);
      if (out.length < 40) {
        out.push({
          op: 'script',
          code: buildInteractiveSweepScript(),
          ms: 2000
        });
      }
    } else {
      out.push(item);
    }
  }
  return out;
}

export function checkActions(items) {
  if (items.length > 40) throw new Error('单次页面检查最多执行 40 个动作。');
  for (const item of items) {
    const { op, selector, text, value, checked, key, ms, role, name, code, maxTabs, maxDetails } = item;
    if (op === 'wait') {
      if (ms != null && (ms < 0 || ms > 10_000)) throw new Error('单次等待时间不能超过 10000 毫秒。');
      continue;
    }
    if (op === 'screenshot') continue;
    if (op === 'sweep') {
      if (maxTabs != null && (!Number.isInteger(maxTabs) || maxTabs < 0 || maxTabs > 60)) {
        throw new Error('sweep 的 maxTabs 应为 0 至 60 的整数。');
      }
      if (maxDetails != null && (!Number.isInteger(maxDetails) || maxDetails < 0 || maxDetails > 60)) {
        throw new Error('sweep 的 maxDetails 应为 0 至 60 的整数。');
      }
      if (ms != null && (ms < 50 || ms > 2000)) throw new Error('sweep 超时时间为 50 至 2000 毫秒。');
      continue;
    }
    if (jsOps.includes(op)) {
      if (!code?.trim() || code.includes('\0') || new TextEncoder().encode(code).length > 16000)
        throw new Error(op + ' 需要非空的 code，最长 16000 字节。');
      if (ms != null && (ms < 50 || ms > 2000)) throw new Error('单个脚本超时时间为 50 至 2000 毫秒。');
      continue;
    }
    if (op === 'read') continue;
    if (role != null || name != null) {
      if (!namedOps.includes(op) || selector != null || !role?.trim() || name == null)
        throw new Error('需同时提供 role 与 name，不与 selector 并用。');
      if (op === 'scroll' && !item.direction) throw new Error('按名称滚动需要 direction。');
      if (op === 'press' && !navigationKeys.includes(key)) throw new Error('按名称派发按键仅支持导航键。');
    } else if (selector == null ? !['text', 'press', 'inspect'].includes(op) : !selector.trim() || new TextEncoder().encode(selector).length > 512)
      throw new Error(op + ' 需要有效的 CSS 选择器。');
    if (op === 'drag' && ['x', 'y', 'toX', 'toY'].some(k => !Number.isFinite(item[k]) || item[k] < 0 || item[k] > 1))
      throw new Error('拖动需要 x、y、toX、toY 四个 0～1 的相对坐标。');
    if (op === 'text' && !text) throw new Error('需要指定检查文字 text。');
    if ((op === 'fill' || op === 'select') && value == null) throw new Error('需要指定 value。');
    if (op === 'check' && typeof checked !== 'boolean') throw new Error('需要指定 checked。');
    if (op === 'press' && (!key || !/^(?:[ -~]|Enter|Escape|Tab|Backspace|Delete|Arrow(?:Up|Down|Left|Right)|Home|End|PageUp|PageDown|Space)$/.test(key)))
      throw new Error('请设置 key 为常用导航键或可打印 ASCII 字符。');
  }
}
