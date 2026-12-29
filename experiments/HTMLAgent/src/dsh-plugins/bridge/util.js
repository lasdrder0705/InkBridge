// Adapted from DSH Go 9a2c6fe1 · MIT · Copyright (c) 2026 DSH-TUI (ccch1mneyyy). See LICENSE.
import { BACKEND_ID, SEMVER } from "./limits.js";

export const isPlainObject = (v) => typeof v === "object" && v !== null && !Array.isArray(v)
  && (Object.getPrototypeOf(v) === Object.prototype || Object.getPrototypeOf(v) === null);

/** JSON round trip: a plain JSON copy plus its UTF-8 size, or undefined when not serializable. */
export function toJson(value) {
  try {
    const text = JSON.stringify(value);
    if (text === undefined) return undefined;
    return { value: JSON.parse(text), text, bytes: utf8Bytes(text) };
  } catch {
    return undefined;
  }
}

export const utf8Bytes = (s) => new TextEncoder().encode(s).byteLength;
export const chars = (s) => [...s].length;
export const truncateChars = (s, n) => [...s].slice(0, n).join("");

/** Single-line display text: control characters and line breaks become spaces, runs collapse. */
export function cleanLine(s) {
  return s.replace(/[\u0000-\u001f\u007f-\u009f\u2028\u2029]+/g, " ").replace(/\s+/g, " ").trim();
}

/** Multi-line payload text (insert / copy): keeps \n and \t, drops other control characters. */
export function cleanBlock(s) {
  return s.replace(/\r\n?/g, "\n").replace(/[\u0000-\u0008\u000b-\u001f\u007f]/g, "");
}

export const LOCALE = /^[A-Za-z]{2,3}([_-][A-Za-z0-9]{2,8})*$/;

/** Validates a Text value (string or locale map); returns the cleaned value or undefined. */
export function parseText(v) {
  if (typeof v === "string") {
    const s = cleanLine(v);
    return s === "" ? undefined : s;
  }
  if (!isPlainObject(v)) return undefined;
  const out = {};
  for (const [k, raw] of Object.entries(v)) {
    if (!LOCALE.test(k) || typeof raw !== "string") continue;
    const s = cleanLine(raw);
    if (s !== "") out[k.toLowerCase().replaceAll("_", "-")] = s;
  }
  return Object.keys(out).length > 0 ? out : undefined;
}

/** Text -> string for a locale: exact, language part, en, zh, first value. */
export function resolveText(text, locale) {
  if (text === undefined || text === null) return undefined;
  if (typeof text === "string") return text;
  const want = typeof locale === "string" ? locale.toLowerCase().replaceAll("_", "-") : "";
  if (want && text[want] !== undefined) return text[want];
  const lang = want.split("-")[0];
  if (lang && text[lang] !== undefined) return text[lang];
  if (lang) {
    const prefixed = Object.keys(text).find((k) => k.split("-")[0] === lang);
    if (prefixed !== undefined) return text[prefixed];
  }
  return text.en ?? text.zh ?? Object.values(text)[0];
}

export function compareSemver(a, b) {
  const pa = SEMVER.exec(a) ?? [0, 0, 0, 0];
  const pb = SEMVER.exec(b) ?? [0, 0, 0, 0];
  for (let i = 1; i <= 3; i++) {
    const d = Number(pa[i]) - Number(pb[i]);
    if (d !== 0) return d < 0 ? -1 : 1;
  }
  return 0;
}

/** Parses optional slot `backends` filter. Absent -> undefined (omitted on wire, defaults to ["dsh"]). */
export function parseBackends(raw, push, at) {
  if (raw === undefined) return undefined;
  if (!Array.isArray(raw) || raw.length === 0 || raw.length > 16) {
    push(at("backends"), "invalid-field", "error", "backends must be a non-empty array of at most 16 backend targets");
    return undefined;
  }
  const out = [];
  raw.forEach((entry, i) => {
    if (typeof entry !== "string" || (entry !== "*" && entry !== "dsh" && entry !== "external" && !BACKEND_ID.test(entry))) {
      push(at("backends", i), "invalid-field", "error", "backend target must be dsh, external, * or a backend id");
      return;
    }
    if (!out.includes(entry)) out.push(entry);
  });
  return out.length > 0 ? out : undefined;
}

/** Whether a contribution's `backends` filter matches a concrete session backend id. */
export function matchesBackend(backends, backend) {
  const allowed = Array.isArray(backends) && backends.length > 0 ? backends : ["dsh"];
  const target = typeof backend === "string" && backend !== "" ? backend : "dsh";
  if (allowed.includes("*")) return true;
  if (target === "dsh") return allowed.includes("dsh");
  return allowed.includes("external") || allowed.includes(target);
}
