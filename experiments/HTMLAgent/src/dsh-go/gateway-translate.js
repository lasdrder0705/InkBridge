/*!
 * DSH Go · dsh-go-agent-host · AGPL-3.0-only
 * https://github.com/ccch1mneyyy/dsh-Go/blob/9a2c6fe1f1323c2e1cf013cd44e453a0ef8190f2/runtime/agent-host/lib/agents/gateway-translate.js
 * InkBridge adaptation (2026-12-26): selected schema and response decoding functions,
 * Web Crypto instead of node:crypto, expose decodeResponse to the WKWebView adapter.
 */
export class TranslateError extends Error {
  constructor(status, code, message) {
    super(message);
    this.status = status;
    this.code = code;
  }
}

const isObj = v => typeof v === 'object' && v !== null && !Array.isArray(v);

const genId = prefix => prefix+'_'+Array.from(crypto.getRandomValues(new Uint8Array(8)),b=>b.toString(16).padStart(2,'0')).join('');

function safeParseJsonObj(raw) {
  if (isObj(raw)) return raw;
  if (typeof raw !== 'string' || !raw.trim()) return {};
  try {
    const parsed = JSON.parse(raw);
    return isObj(parsed) ? parsed : { value: parsed };
  } catch {
    return {};
  }
}

function stringifyArgs(args) {
  if (typeof args === 'string') return args.trim() ? args : '{}';
  if (args === undefined || args === null) return '{}';
  return JSON.stringify(args);
}

function extractText(content) {
  if (typeof content === 'string') return content;
  if (!Array.isArray(content)) return content == null ? '' : JSON.stringify(content);
  return content.map(part => {
    if (typeof part === 'string') return part;
    if (!isObj(part)) return '';
    if (typeof part.text === 'string') return part.text;
    if (typeof part.content === 'string') return part.content;
    return JSON.stringify(part);
  }).filter(Boolean).join('\n');
}

const GEMINI_STRIP_KEYS = new Set([
  '$schema', '$id', '$comment', '$defs', 'definitions',
  'additionalProperties', 'const', 'default', 'examples',
  'exclusiveMinimum', 'exclusiveMaximum', 'propertyNames',
  'patternProperties', 'minProperties', 'maxProperties',
  'uniqueItems', 'contentMediaType', 'contentEncoding',
]);

/** Strips JSON Schema keywords rejected by Gemini REST API / older Gemini relays. */
export function sanitizeGeminiSchema(schema) {
  if (!isObj(schema)) return { type: 'object', properties: {} };
  const out = {};
  if (schema.const !== undefined && schema.enum === undefined
    && (typeof schema.const === 'string' || typeof schema.const === 'number' || typeof schema.const === 'boolean')) {
    out.enum = [schema.const];
  }
  for (const [key, value] of Object.entries(schema)) {
    if (GEMINI_STRIP_KEYS.has(key) || value === undefined) continue;
    if (key === 'type' && Array.isArray(value)) {
      const nonNull = value.filter(t => t !== 'null');
      out.type = nonNull[0] ?? 'string';
      if (value.includes('null')) out.nullable = true;
      continue;
    }
    if ((key === 'anyOf' || key === 'oneOf') && Array.isArray(value)) {
      const nonNull = value.filter(v => !(isObj(v) && v.type === 'null'));
      if (nonNull.length === 1 && value.length > 1) {
        Object.assign(out, sanitizeGeminiSchema(nonNull[0]), { nullable: true });
      } else {
        out[key] = nonNull.map(v => sanitizeGeminiSchema(v));
      }
      continue;
    }
    if (key === 'properties' && isObj(value)) {
      const props = {};
      for (const [pk, pv] of Object.entries(value)) props[pk] = sanitizeGeminiSchema(pv);
      out.properties = props;
      continue;
    }
    if (key === 'items') {
      out.items = Array.isArray(value) ? sanitizeGeminiSchema(value[0]) : sanitizeGeminiSchema(value);
      continue;
    }
    if (key === 'allOf' && Array.isArray(value)) {
      out.allOf = value.map(v => sanitizeGeminiSchema(v));
      continue;
    }
    out[key] = value;
  }
  if (out.required && Array.isArray(out.required) && isObj(out.properties)) {
    out.required = out.required.filter(k => Object.hasOwn(out.properties, k));
    if (out.required.length === 0) delete out.required;
  }
  if (!out.type && out.properties) out.type = 'object';
  return out;
}

function normalizeFinishReason(reason, hasToolCalls) {
  if (hasToolCalls) return 'tool_calls';
  const r = String(reason || '').toLowerCase();
  if (r === 'length' || r === 'max_tokens' || r === 'incomplete') return 'length';
  if (r === 'tool_calls' || r === 'tool_use' || r === 'function_call') return 'tool_calls';
  if (r === 'content_filter' || r === 'safety' || r === 'recitation') return 'content_filter';
  return 'stop';
}

function chatCacheRead(usage) {
  return usage.prompt_tokens_details?.cached_tokens ?? usage.prompt_cache_hit_tokens ?? usage.cached_tokens;
}

// Anthropic excludes both cache buckets from input_tokens. The gateway and
// OpenAI/Gemini count them inside the total prompt size.
function anthropicInput(usage) {
  const raw = usage.input_tokens ?? 0;
  const cachedTokens = usage.cache_read_input_tokens;
  const cacheWriteTokens = usage.cache_creation_input_tokens;
  return { inputTokens: raw + (cachedTokens ?? 0) + (cacheWriteTokens ?? 0), cachedTokens, cacheWriteTokens };
}

export function decodeResponse(protocol, body, opts = {}) {
  const sigStore = opts.thoughtSignatureStore;
  const out = {
    id: genId('resp'),
    model: opts.model ?? body?.model ?? '',
    thinking: '',
    thinkingSignature: '',
    text: '',
    toolCalls: [],
    finishReason: 'stop',
    usage: { inputTokens: 0, outputTokens: 0, reasoningTokens: 0 },
  };

  if (protocol === 'openai') {
    out.id = body.id || out.id;
    out.model = body.model || out.model;
    const choice = body.choices?.[0];
    const msg = choice?.message ?? {};
    out.thinking = msg.reasoning_content ?? msg.reasoning ?? '';
    out.text = typeof msg.content === 'string' ? msg.content : extractText(msg.content);
    for (const tc of Array.isArray(msg.tool_calls) ? msg.tool_calls : []) {
      const id = tc.id || genId('call');
      const name = tc.function?.name || 'tool';
      const argsStr = stringifyArgs(tc.function?.arguments);
      out.toolCalls.push({ id, name, arguments: argsStr, argsObj: safeParseJsonObj(argsStr) });
    }
    out.finishReason = normalizeFinishReason(choice?.finish_reason, out.toolCalls.length > 0);
    if (isObj(body.usage)) {
      out.usage.inputTokens = body.usage.prompt_tokens ?? 0;
      out.usage.outputTokens = body.usage.completion_tokens ?? 0;
      out.usage.cachedTokens = chatCacheRead(body.usage);
      out.usage.cacheWriteTokens = body.usage.prompt_tokens_details?.cache_write_tokens;
      out.usage.reasoningTokens = body.usage.completion_tokens_details?.reasoning_tokens ?? 0;
    }
    return out;
  }

  if (protocol === 'anthropic') {
    out.id = body.id || out.id;
    out.model = body.model || out.model;
    for (const block of Array.isArray(body.content) ? body.content : []) {
      if (!isObj(block)) continue;
      if (block.type === 'thinking') {
        out.thinking += block.thinking ?? '';
        if (block.signature) out.thinkingSignature = block.signature;
      } else if (block.type === 'text') {
        out.text += block.text ?? '';
      } else if (block.type === 'tool_use') {
        const id = block.id || genId('call');
        const argsObj = isObj(block.input) ? block.input : safeParseJsonObj(block.input);
        out.toolCalls.push({ id, name: block.name || 'tool', arguments: JSON.stringify(argsObj), argsObj });
      }
    }
    out.finishReason = normalizeFinishReason(body.stop_reason, out.toolCalls.length > 0);
    if (isObj(body.usage)) {
      Object.assign(out.usage, anthropicInput(body.usage));
      out.usage.outputTokens = body.usage.output_tokens ?? 0;
    }
    return out;
  }

  if (protocol === 'responses') {
    out.id = body.id || out.id;
    out.model = body.model || out.model;
    for (const item of Array.isArray(body.output) ? body.output : []) {
      if (!isObj(item)) continue;
      if (item.type === 'reasoning') {
        const s = Array.isArray(item.summary) ? item.summary.map(x => x?.text ?? '').join('') : '';
        out.thinking += s;
      } else if (item.type === 'message') {
        for (const c of Array.isArray(item.content) ? item.content : []) {
          if (c?.type === 'output_text' || c?.type === 'text') out.text += c.text ?? '';
        }
      } else if (item.type === 'function_call') {
        const id = item.call_id || item.id || genId('call');
        const argsStr = stringifyArgs(item.arguments);
        out.toolCalls.push({ id, name: item.name || 'tool', arguments: argsStr, argsObj: safeParseJsonObj(argsStr) });
      }
    }
    out.finishReason = normalizeFinishReason(body.status === 'incomplete' ? 'length' : 'stop', out.toolCalls.length > 0);
    if (isObj(body.usage)) {
      out.usage.inputTokens = body.usage.input_tokens ?? 0;
      out.usage.outputTokens = body.usage.output_tokens ?? 0;
      out.usage.cachedTokens = body.usage.input_tokens_details?.cached_tokens;
      out.usage.cacheWriteTokens = body.usage.input_tokens_details?.cache_write_tokens;
      out.usage.reasoningTokens = body.usage.output_tokens_details?.reasoning_tokens ?? 0;
    }
    return out;
  }

  if (protocol === 'gemini') {
    out.id = body.responseId || out.id;
    out.model = body.modelVersion || out.model;
    const cand = body.candidates?.[0];
    for (const part of Array.isArray(cand?.content?.parts) ? cand.content.parts : []) {
      if (!isObj(part)) continue;
      const sig = part.thoughtSignature ?? part.thought_signature;
      if (part.thought === true) {
        out.thinking += part.text ?? '';
        if (sig) out.thinkingSignature = sig;
      } else if (typeof part.text === 'string') {
        out.text += part.text;
      } else if (isObj(part.functionCall)) {
        const id = part.functionCall.id || genId('call');
        const argsObj = isObj(part.functionCall.args) ? part.functionCall.args : {};
        if (sig && sigStore) sigStore.set(id, sig);
        out.toolCalls.push({
          id,
          name: part.functionCall.name || 'tool',
          arguments: JSON.stringify(argsObj),
          argsObj,
          ...(sig ? { thoughtSignature: sig } : {}),
        });
      }
    }
    out.finishReason = normalizeFinishReason(cand?.finishReason, out.toolCalls.length > 0);
    const u = body.usageMetadata;
    if (isObj(u)) {
      out.usage.inputTokens = u.promptTokenCount ?? 0;
      out.usage.outputTokens = u.candidatesTokenCount ?? Math.max(0, (u.totalTokenCount ?? 0) - (u.promptTokenCount ?? 0));
      out.usage.cachedTokens = u.cachedContentTokenCount;
      out.usage.reasoningTokens = u.thoughtsTokenCount ?? 0;
    }
    return out;
  }

  throw new TranslateError(500, 'unsupported_protocol', `unsupported response protocol: ${protocol}`);
}
