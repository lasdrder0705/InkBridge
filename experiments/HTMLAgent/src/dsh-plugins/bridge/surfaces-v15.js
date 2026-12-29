// Adapted from DSH Go 9a2c6fe1 · MIT · Copyright (c) 2026 DSH-TUI (ccch1mneyyy). See LICENSE.
import { validate as validateEffect } from "./effects.js";
import {
  COMMAND_NAME, FILE_EXTENSION, ICON, ID, LIMITS, RESERVED_COMMANDS, RESERVED_CONTRIBUTION_IDS,
} from "./limits.js";
import { chars, isPlainObject, parseBackends, parseText, resolveText, truncateChars } from "./util.js";

export const V15_ACTION_SURFACES = [
  "chat.header.actions", "emptyState.starters", "quickPanel.entries", "drawer.shortcuts",
  "files.actions", "diff.actions", "artifacts.actions", "composer.commands",
];

const V15_ITEM_KEYS = {
  "chat.header.actions": new Set(["id", "label", "icon", "effect", "panel", "requires", "backends"]),
  "emptyState.starters": new Set(["id", "title", "subtitle", "icon", "effect", "panel", "requires", "backends"]),
  "quickPanel.entries": new Set(["id", "label", "subtitle", "icon", "effect", "panel", "requires", "backends"]),
  "drawer.shortcuts": new Set(["id", "label", "icon", "effect", "panel", "requires", "backends"]),
  "files.actions": new Set(["id", "label", "icon", "extensions", "effect", "panel", "requires", "backends"]),
  "diff.actions": new Set(["id", "label", "icon", "effect", "panel", "requires", "backends"]),
  "artifacts.actions": new Set(["id", "label", "icon", "extensions", "effect", "panel", "requires", "backends"]),
  "composer.commands": new Set(["id", "name", "label", "description", "hint", "icon", "effect", "panel", "requires", "backends"]),
};

const ACTION_LABEL_LIMIT = {
  "chat.header.actions": LIMITS.textChars.headerAction,
  "quickPanel.entries": LIMITS.textChars.quickPanelLabel,
  "drawer.shortcuts": LIMITS.textChars.drawerShortcut,
  "files.actions": LIMITS.textChars.fileAction,
  "diff.actions": LIMITS.textChars.diffAction,
  "artifacts.actions": LIMITS.textChars.artifactAction,
  "composer.commands": LIMITS.textChars.commandLabel,
};

function parseStaticEffects(rawEffect, panelIds, canvasIds, declaredCaps, at, push) {
  const list = Array.isArray(rawEffect) ? rawEffect : [rawEffect];
  const effects = [];
  let ok = list.length >= 1 && list.length <= LIMITS.effectsPerInvoke;
  if (ok) {
    list.forEach((e, j) => {
      const r = validateEffect(e, { panels: panelIds, canvases: canvasIds, static: true, capabilities: { declared: declaredCaps } });
      if (r.effect) effects.push(r.effect);
      if (r.issue && r.issue.code !== "too-long") {
        ok = false;
        push(at("effect", ...(Array.isArray(rawEffect) ? [j] : [])), "invalid-field", "error", r.issue.message);
      }
    });
  } else {
    push(at("effect"), "invalid-field", "error", `effect must be one effect or 1-${LIMITS.effectsPerInvoke} effects`);
  }
  return ok ? effects : undefined;
}

function parseExtensions(raw, at, push) {
  if (raw === undefined) return undefined;
  if (!Array.isArray(raw) || raw.length === 0 || raw.length > 16) {
    push(at("extensions"), "invalid-field", "error", "extensions must be 1-16 lowercase .ext strings");
    return undefined;
  }
  const out = [];
  raw.forEach((x, j) => {
    if (typeof x === "string" && FILE_EXTENSION.test(x)) { if (!out.includes(x)) out.push(x); }
    else push(at("extensions", j), "invalid-field", "error", "extension must match ^\\.[a-z0-9]{1,12}$");
  });
  return out.length > 0 ? out : undefined;
}

export function parseV15Surface(surface, list, ctx) {
  const { out, panelIds, canvasIds, declaredCaps, ptr } = ctx;
  const push = (path, code, severity, message) => out.issues.push({ path, code, severity, message });

  if (!Array.isArray(list)) {
    push(ptr("contributes", surface), "invalid-field", "error", `${surface} must be an array`);
    return;
  }
  out.items[surface] ??= [];
  const cap = LIMITS.perPlugin[surface];
  const seenCommands = new Set();

  list.forEach((raw, i) => {
    const at = (...p) => ptr("contributes", surface, i, ...p);
    if (!isPlainObject(raw)) { push(at(), "invalid-field", "error", "entry must be an object"); return; }
    for (const k of Object.keys(raw)) {
      if (!V15_ITEM_KEYS[surface].has(k)) push(at(k), "unknown-field", "warn", `unknown key ${k}`);
    }
    if (typeof raw.id !== "string" || !ID.test(raw.id)) {
      push(at("id"), raw.id === undefined ? "missing-field" : "invalid-field", "error", "id must match ^[A-Za-z0-9][A-Za-z0-9_.-]{0,39}$");
      return;
    }
    if (RESERVED_CONTRIBUTION_IDS.has(raw.id)) {
      push(at("id"), "invalid-field", "error", `id ${raw.id} is reserved`);
      return;
    }
    if (out.ids.has(raw.id)) { push(at("id"), "duplicate-id", "error", `id ${raw.id} is already used by ${out.ids.get(raw.id)}`); return; }
    if (out.items[surface].length >= cap) {
      if (out.items[surface].length === cap) push(at(), "too-many", "warn", `${surface} allows ${cap} per plugin; the rest are ignored`);
      out.items[surface].push(null);
      return;
    }

    const item = { id: raw.id };
    if (raw.icon !== undefined) {
      if (typeof raw.icon === "string" && ICON.test(raw.icon)) item.icon = raw.icon;
      else push(at("icon"), "invalid-field", "error", "icon must match ^[a-z][a-z0-9-]{0,31}$");
    }
    const backends = parseBackends(raw.backends, push, at);
    if (backends !== undefined) item.backends = backends;

    if (V15_ACTION_SURFACES.includes(surface)) {
      if (surface === "emptyState.starters") {
        const title = parseText(raw.title);
        if (title === undefined) { push(at("title"), raw.title === undefined ? "missing-field" : "invalid-field", "error", "title must be a non-empty string or locale map"); return; }
        item.title = title;
        if (raw.subtitle !== undefined) {
          const sub = parseText(raw.subtitle);
          if (sub !== undefined) item.subtitle = sub;
          else push(at("subtitle"), "invalid-field", "error", "subtitle must be a non-empty string or locale map");
        }
      } else {
        const label = parseText(raw.label);
        if (label === undefined) { push(at("label"), raw.label === undefined ? "missing-field" : "invalid-field", "error", "label must be a non-empty string or locale map"); return; }
        item.label = label;
        if (surface === "chat.header.actions" && item.icon === undefined) {
          push(at("icon"), "missing-field", "error", "chat.header.actions requires an icon");
          return;
        }
        if (surface === "quickPanel.entries" && raw.subtitle !== undefined) {
          const sub = parseText(raw.subtitle);
          if (sub !== undefined) item.subtitle = sub;
          else push(at("subtitle"), "invalid-field", "error", "subtitle must be a non-empty string or locale map");
        }
        if ((surface === "files.actions" || surface === "artifacts.actions") && raw.extensions !== undefined) {
          const exts = parseExtensions(raw.extensions, at, push);
          if (exts !== undefined) item.extensions = exts;
        }
        if (surface === "composer.commands") {
          if (typeof raw.name !== "string" || !COMMAND_NAME.test(raw.name) || RESERVED_COMMANDS.has(raw.name)) {
            push(at("name"), "invalid-field", "error", "command name must match ^[a-z0-9][a-z0-9_-]{0,31}$ and must not use a built-in command name");
            return;
          }
          if (seenCommands.has(raw.name)) { push(at("name"), "duplicate-id", "error", `duplicate command name ${raw.name}`); return; }
          const description = parseText(raw.description);
          if (description === undefined) { push(at("description"), raw.description === undefined ? "missing-field" : "invalid-field", "error", "description must be a non-empty string or locale map"); return; }
          seenCommands.add(raw.name);
          item.name = raw.name;
          item.description = description;
          if (raw.hint !== undefined) {
            const hint = parseText(raw.hint);
            if (hint !== undefined) item.hint = hint;
            else push(at("hint"), "invalid-field", "error", "hint must be a non-empty string or locale map");
          }
        }
      }
      if (raw.effect !== undefined) {
        const eff = parseStaticEffects(raw.effect, panelIds, canvasIds, declaredCaps, at, push);
        if (eff !== undefined) item.effect = eff;
      }
      if (raw.panel !== undefined) {
        if (raw.effect !== undefined) push(at("panel"), "invalid-field", "error", "write panel or effect, not both");
        else if (typeof raw.panel !== "string" || !panelIds.has(raw.panel)) push(at("panel"), "invalid-field", "error", "panel must be one of this plugin's panel ids");
        else item.effect = [validateEffect({ type: "open", page: `panel:${raw.panel}` }, { panels: panelIds, static: true }).effect];
      }
    }

    out.ids.set(raw.id, surface);
    out.rawIndex.set(raw.id, i);
    out.items[surface].push(item);
  });
  out.items[surface] = out.items[surface].filter((x) => x !== null);
}
/** Cleans references to rejected panels or rejected canvases across v1.5 surfaces. */
export function dropRejectedRefsV15(out, keptPanels, ptr) {
  const keptCanvases = new Set((out.items.canvases ?? []).map((c) => c.id));
  const opensRejected = (e) => e.type === "open"
    && ((e.page.startsWith("panel:") && !keptPanels.has(e.page.slice("panel:".length)))
      || (e.page.startsWith("canvas:") && !keptCanvases.has(e.page.slice("canvas:".length))));
  const report = (surface, id, msg) => {
    out.issues.push({ path: ptr("contributes", surface, out.rawIndex.get(id)), code: "invalid-field", severity: "error", message: msg });
  };
  for (const surface of V15_ACTION_SURFACES) {
    for (const item of out.items[surface] ?? []) {
      if (item.effect?.some(opensRejected)) {
        delete item.effect;
        report(surface, item.id, "opens a panel or canvas that was rejected");
      }
    }
  }
}

/** Renders all declared NA v1.5 surfaces into `row.contributes`. */
export function renderV15Surfaces(parsed, caps, live, row, issues, ptr) {
  const itemPtr = (surface, it, ...rest) => ptr("contributes", surface, parsed.rawIndex.get(it.id), ...rest);
  const text = (t, max, path) => {
    const s = resolveText(t, caps.locale);
    if (s === undefined) return undefined;
    if (chars(s) <= max) return s;
    issues.push({ path, code: "too-long", severity: "warn", message: `exceeds ${max} characters for locale ${caps.locale || "default"}; truncated` });
    return truncateChars(s, max);
  };
  const features = caps.features ?? [];
  const supports = (it) => (it.requires ?? []).every((x) => features.includes(x));
  const commonOpt = (it) => ({
    ...(it.icon === undefined ? {} : { icon: it.icon }),
    ...(it.requires === undefined ? {} : { requires: it.requires }),
    ...(it.backends === undefined ? {} : { backends: [...it.backends] }),
  });

  for (const surface of V15_ACTION_SURFACES) {
    if (parsed.items[surface] === undefined) continue;
    row.contributes[surface] = parsed.items[surface].map((it) => {
      const handled = it.effect !== undefined || live.handlers.has(it.id);
      const ready = handled && supports(it);
      if (!handled) issues.push({ path: itemPtr(surface, it), code: "no-handler", severity: "warn", message: `${it.id} has no effect and no on("${it.id}") handler` });
      const base = {
        id: it.id,
        ...commonOpt(it),
        ...(it.effect === undefined ? {} : { effect: it.effect }),
        ready,
      };
      if (surface === "emptyState.starters") {
        base.title = text(it.title, LIMITS.textChars.starterTitle, itemPtr(surface, it, "title"));
        if (it.subtitle !== undefined) base.subtitle = text(it.subtitle, LIMITS.textChars.starterSubtitle, itemPtr(surface, it, "subtitle"));
      } else {
        base.label = text(it.label, ACTION_LABEL_LIMIT[surface], itemPtr(surface, it, "label"));
        if (surface === "quickPanel.entries" && it.subtitle !== undefined) {
          base.subtitle = text(it.subtitle, LIMITS.textChars.quickPanelSubtitle, itemPtr(surface, it, "subtitle"));
        }
        if ((surface === "files.actions" || surface === "artifacts.actions") && it.extensions !== undefined) {
          base.extensions = [...it.extensions];
        }
        if (surface === "composer.commands") {
          base.name = it.name;
          base.description = text(it.description, LIMITS.textChars.commandDescription, itemPtr(surface, it, "description"));
          if (it.hint !== undefined) base.hint = text(it.hint, LIMITS.textChars.commandHint, itemPtr(surface, it, "hint"));
        }
      }
      return base;
    });
  }
}
