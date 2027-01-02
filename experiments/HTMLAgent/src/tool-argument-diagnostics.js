import {checkActions} from './browser-actions.js';

// 只在 JSON.parse 已失败后定位首处语法错误。WebKit 的异常不一定有列号，
// 异常原文还可能含有源码。只返回位置、固定原因和工具声明中确实存在的字段名。
export function describeInvalidJSON(raw, schema) {
  if (typeof raw !== 'string' || !raw.trim()) return '未收到参数内容，需要一个完整的 JSON 对象。';
  let i = 0;
  const scalar = /(?:true|false|null|-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?)/y;
  const skip = () => { while (i < raw.length && /[ \t\r\n]/.test(raw[i])) i++; };
  function fail(path, problem) {
    let line = 1, column = 1;
    for (let j = 0; j < i; j++) {
      if (raw[j] === '\n' || (raw[j] === '\r' && raw[j + 1] !== '\n')) { line++; column = 1; }
      else column++;
    }
    throw { diagnostic: (path ? '参数 ' + path + '，' : '') +
      '第 ' + line + ' 行第 ' + column + ' 列（UTF-16 偏移 ' + i + '，总长 ' + raw.length + '），' + problem };
  }
  function string(path) {
    i++;
    while (i < raw.length) {
      if (raw[i] === '"') { i++; return; }
      if (raw.charCodeAt(i) < 32) fail(path, '字符串含未转义的换行或控制字符。');
      if (raw[i] !== '\\') { i++; continue; }
      i++;
      if (i === raw.length) fail(path, '反斜杠后的转义序列不完整。');
      if (raw[i] === 'u') {
        i++;
        for (let n = 0; n < 4; n++, i++) {
          if (i >= raw.length || !/[0-9a-f]/i.test(raw[i])) fail(path, 'Unicode 转义需要四位十六进制数。');
        }
      } else {
        if (!'"\\/bfnrt'.includes(raw[i])) fail(path, '无效的 JSON 转义，公式或代码的反斜杠需要写成双反斜杠。');
        i++;
      }
    }
    fail(path, '字符串未闭合，缺少结束双引号。');
  }
  function value(type, path, depth) {
    if (depth > 48) fail(path, '嵌套过深，请拆成较小的对象。');
    skip();
    if (raw[i] === '"') return string(path);
    if (raw[i] !== '{' && raw[i] !== '[') {
      scalar.lastIndex = i;
      if (!scalar.test(raw)) fail(path, '此处缺少合法的 JSON 值。');
      i = scalar.lastIndex;
      return;
    }
    const array = raw[i++] === '[', end = array ? ']' : '}';
    skip();
    if (raw[i] === end) { i++; return; }
    for (let n = 0; ; n++) {
      if (i === raw.length) fail(path, '内容提前结束，缺少后续内容或 ' + end + '。');
      let child;
      if (array) {
        child = path + '[' + n + ']';
        value(type?.items, child, depth + 1);
      } else {
        if (raw[i] !== '"') fail(path, '对象字段名需要双引号。');
        const start = i;
        string(path);
        const key = i - start <= 80 ? JSON.parse(raw.slice(start, i)) : '';
        const known = type?.properties && Object.hasOwn(type.properties, key);
        child = known ? (path ? path + '.' : '') + key : path;
        skip();
        if (raw[i] !== ':') fail(child, '字段名后缺少冒号。');
        i++;
        value(known ? type.properties[key] : null, child, depth + 1);
      }
      skip();
      if (raw[i] === end) { i++; return; }
      if (raw[i] !== ',') fail(child, '此处需要逗号或 ' + end + '，请检查括号和字符串内的引号。');
      i++;
      skip();
      if (raw[i] === end) fail(path, '结束括号前多了逗号。');
    }
  }
  try {
    value(schema, '', 0);
    skip();
    if (i < raw.length) fail('', '完整值后有多余内容，每个工具只能有一个参数对象。');
  } catch (error) {
    if (error.diagnostic) return error.diagnostic;
  }
  return '参数不是合法的 JSON 对象，请核对字段、引号和括号。';
}

// SDK 默认逐个执行调用。如果后一个调用缺必填字段，前一个可能已经写入。
// 用工具自己的 Zod 定义预检整批，不把 Zod 的原始错误（可能含源码）带入下次请求。
export function firstToolInputIssue(content, tools) {
  return firstToolInputProblem(content, tools)?.message;
}

export function firstToolInputProblem(content, tools) {
  let index = 0;
  for (const call of content) {
    if (call.type !== 'tool-call' || call.providerExecuted) continue;
    const message = toolInputIssue(call, tools, ++index);
    if (message) return { toolName: call.toolName, message };
  }
}

function toolInputIssue(call, tools, index) {
  const prefix = '第 ' + index + ' 个工具';
  if (!Object.hasOwn(tools, call.toolName)) return prefix + '不在可用工具中，请从当前声明中选择。';
  const schema = tools[call.toolName].inputSchema;
  if (!schema?.safeParse) return;
  const label = prefix + ' ' + call.toolName + '，';
  let input;
  try { input = JSON.parse(call.input); }
  catch { return label + describeInvalidJSON(call.input); }
  const checked = schema.safeParse(input);
  if (checked.success) {
    // code 只在执行脚本的动作中必填。检查 Zod 过滤后的实际参数，避免把空检查交给 WebKit。
    if (call.toolName === 'run_browser' && checked.data.actions) {
      try { checkActions(checked.data.actions); }
      catch (error) { return label + '参数 ' + error.message; }
    }
    return;
  }
  const error = checked.error.issues[0];
  if (call.toolName === 'run_browser' && error.code === 'unrecognized_keys' && !error.path.length)
    return label + '顶层只接受 page、width、height 和 actions。请把每个操作放进 actions 数组，例如 {"actions":[{"op":"evaluate","code":"document.title"}]}。';
  let path = '', node = schema, value = input;
  for (const key of error.path) {
    while (node?.type === 'optional' || node?.type === 'default') node = node.unwrap();
    // z.preprocess 在输入对象外包了一层 Zod 管道。定位失败字段时仍用声明里的真实路径。
    if (node?.type === 'pipe' && node.in?.type === 'transform') node = node.out;
    if (Number.isInteger(key) && node?.type === 'array') {
      path += '[' + key + ']';
      node = node.element;
    } else if (node?.shape && Object.hasOwn(node.shape, key)) {
      path += (path ? '.' : '') + key;
      node = node.shape[key];
    } else break;
    value = value?.[key];
  }
  const field = label + (path ? '参数 ' + path + '，' : '');
  if (call.toolName === 'run_browser' && error.code === 'custom' && error.params?.conflictingScript)
    return field + '脚本字段互相冲突。请移除重复字段，只提交一个 code 字符串。';
  if (error.code === 'invalid_type') {
    const type = { string: '字符串', number: '数值', int: '整数', boolean: '布尔值', object: '对象', array: '数组' };
    const missing = value === undefined && !(call.toolName === 'run_browser' && path.endsWith('.code'));
    return field + (missing ? '缺少必填字段' : '字段类型不符') + '，需要' + (type[error.expected] || '按工具定义传值') + '。';
  }
  if (error.code === 'too_small' || error.code === 'too_big') {
    const unit = error.origin === 'array' ? '元素个数' : error.origin === 'string' ? '字符串长度' : '数值';
    return field + unit + (error.code === 'too_small' ? '下限为 ' + error.minimum : '上限为 ' + error.maximum) + '。';
  }
  return field + '参数未通过工具校验，请按字段定义重新填写。';
}
