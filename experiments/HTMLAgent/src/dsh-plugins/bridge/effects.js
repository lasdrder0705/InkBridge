// Adapted from DSH Go 9a2c6fe1 · MIT · Copyright (c) 2026 DSH-TUI (ccch1mneyyy). See LICENSE.
// Effect whitelist (docs/design/native-plugins-protocol.md §5): shorthand expansion, validation
// and normalization of what a handler returns, and of manifest static effects.
import { LIMITS } from "./limits.js";
import { chars, cleanBlock, cleanLine, isPlainObject, truncateChars } from "./util.js";
const SHORTHAND = ["insert", "toast", "open"];
const PAGE = /^(?:panel:([A-Za-z0-9][A-Za-z0-9_.-]{0,39})|canvas:([A-Za-z0-9][A-Za-z0-9_.-]{0,39})|[a-z][a-z0-9-]{0,31})$/;
/** Handler return value -> list of raw effect candidates. Returns undefined for a malformed shape. */
export function expand(result) {
  if (result === undefined || result === null) return [];
  const list = Array.isArray(result) ? result : [result];
  const out = [];
  for (const item of list) {
    if (!isPlainObject(item)) return undefined;
    if (typeof item.type === "string") { out.push(item); continue; }
    const keys = Object.keys(item).filter((k) => SHORTHAND.includes(k));
    if (keys.length === 0) return undefined;
    for (const k of keys) out.push(fromShorthand(k, item[k]));
  }
  return out;
}

function fromShorthand(key, v) {
  switch (key) {
    case "insert": case "toast": return { type: key, text: v };
    case "open": return isPlainObject(v)
      ? { type: "open", page: v.page, ...(v.params !== undefined ? { params: v.params } : {}) }
      : { type: "open", page: v };
  }
  return { type: key };
}

export function validate(e, opts) {
  const bad = (message) => ({ issue: { code: "bad-effect", message, violation: true } });
  if (!isPlainObject(e) || typeof e.type !== "string") return bad("effect must be an object with a string type");
  switch (e.type) {
    case "insert": {
      if (typeof e.text !== "string") return bad(`${e.type}.text must be a string`);
      const text = cleanBlock(e.text);
      const max = LIMITS.insertChars;
      if (text === "" || chars(text) > max) return bad(`${e.type}.text must be 1-${max} characters`);
      return { effect: { type: e.type, text } };
    }
    case "toast": {
      if (typeof e.text !== "string") return bad("toast.text must be a string");
      const text = cleanLine(e.text);
      if (text === "") return bad("toast.text is empty");
      if (chars(text) > LIMITS.textChars.toast) {
        return { effect: { type: "toast", text: truncateChars(text, LIMITS.textChars.toast) },
          issue: { code: "too-long", message: `toast exceeds ${LIMITS.textChars.toast} characters; truncated`, violation: false } };
      }
      return { effect: { type: "toast", text } };
    }
    case "open": {
      const m = typeof e.page === "string" ? PAGE.exec(e.page) : null;
      if (!m) return bad("open.page must be an app page id, panel:<id> or canvas:<id>");
      let targetPage = e.page;
      if (m[1] !== undefined && !opts.panels.has(m[1])) return bad(`open.page names a panel this plugin does not declare: ${m[1]}`);
      if (!m[1] || e.params !== undefined) return bad("only local plugin panels are supported");
      return { effect: {type: "open", page: targetPage} };
    }
  }
  return bad("unsupported effect: " + e.type);
}
/**
 * A handler result -> { effects, issues, violation }. Malformed results, structurally bad
 * effects and too many effects count as a violation; unknown types and toast truncation do not.
 */
export function normalize(result, opts) {
  const issues = [];
  const list = expand(result);
  if (list === undefined) {
    return { effects: [], issues: [{ path: "/runtime/effects", code: "bad-effect", severity: "warn", message: "handler returned neither an effect, an effect list nor a shorthand object" }], violation: true };
  }
  let violation = false;
  const effects = [];
  for (const [i, raw] of list.entries()) {
    if (effects.length >= LIMITS.effectsPerInvoke) {
      issues.push({ path: `/runtime/effects/${i}`, code: "too-many", severity: "warn", message: `more than ${LIMITS.effectsPerInvoke} effects; the rest were dropped` });
      violation = true;
      break;
    }
    const r = validate(raw, opts);
    if (r.issue) {
      issues.push({ path: `/runtime/effects/${i}`, code: r.issue.code, severity: "warn", message: r.issue.message });
      if (r.issue.violation) violation = true;
    }
    if (r.effect) effects.push(r.effect);
  }
  return { effects, issues, violation };
}

/** SDK alias: handler return value -> { effects, issues, violation } (opts as for normalize). */
export const checkEffects = normalize;
