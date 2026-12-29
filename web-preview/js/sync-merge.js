// =====================================================================
// 墨页 InkBridge Browser Studio · 三方合并与撤销栈重基引擎（R1/R2/R11/R12 + N2/N10）
// 1. 纸张页按稳定 page.id 配对三方合并，杜绝按数组下标混写与删页复活（R1）
// 2. 层内同 ID 对象（textBoxes/tapes/pinnedCards/images/strokes）字段级三方合并（N2）
// 3. 书架 library 按 note.id 字段级三方合并，墓碑集合按共同基准+时间戳三方合并，
//    确保重新导入/恢复的条目绝不被旧窗口重新删除（R2 / N10）
// 4. 自动合并后按 remoteDelta 对 undoStacks / redoStacks 做字段级增量重基（R11）
// =====================================================================

import { deepClone, uid } from './constants.js';

const LAYER_ITEM_FIELDS = ['strokes', 'tapes', 'textBoxes', 'pinnedCards', 'images'];

function jsonEqual(a, b) {
  return JSON.stringify(a) === JSON.stringify(b);
}

function isPlainObject(v) {
  return Boolean(v && typeof v === 'object' && !Array.isArray(v));
}

function stableItemKey(item, idx) {
  if (item && typeof item.id === 'string' && item.id) return item.id;
  return `__noid_${idx}:${JSON.stringify(item || null)}`;
}

/**
 * 保证笔记内每个页面与所有可编辑对象均拥有稳定 id（兼容无 id 的旧数据，原地补全）。
 */
export function ensureStableNoteIds(noteData) {
  if (!noteData || typeof noteData !== 'object') return noteData;

  const ensureLayer = (layer) => {
    if (!layer || typeof layer !== 'object') return;
    for (const field of ['strokes', 'tapes', 'textBoxes', 'pinnedCards']) {
      if (!Array.isArray(layer[field])) layer[field] = [];
      for (const item of layer[field]) {
        if (item && typeof item === 'object' && !item.id) {
          item.id = uid(field.slice(0, 2));
        }
      }
    }
    if (Array.isArray(layer.images)) {
      for (const item of layer.images) {
        if (item && typeof item === 'object' && !item.id) {
          item.id = uid('im');
        }
      }
    }
  };

  if (noteData.docType === 'paper' && Array.isArray(noteData.pages)) {
    noteData.pages.forEach((p, idx) => {
      if (p && typeof p === 'object') {
        if (!p.id) p.id = `page_${idx + 1}`;
        ensureLayer(p);
      }
    });
  } else {
    if (noteData.globalLayer) ensureLayer(noteData.globalLayer);
    if (noteData.layers && typeof noteData.layers === 'object') {
      for (const layer of Object.values(noteData.layers)) {
        ensureLayer(layer);
      }
    }
  }
  return noteData;
}

/**
 * N2 核心：对同 ID 对象（文本框、胶带、贴入卡片、图片、笔迹等）执行严格字段级三方合并。
 * 例如 A 修改 text: "orig" -> "A-result"，B 修改 fontSize: 18 -> 20，
 * 结果无冲突合并为 { text: "A-result", fontSize: 20 }；仅当双方改动同一字段且结果不同时标 hadConflict = true。
 */
export function threeWayMergeObject(baseObj, serverObj, localObj) {
  if (jsonEqual(serverObj, localObj)) {
    return { merged: deepClone(serverObj), hadConflict: false };
  }
  if (baseObj && jsonEqual(serverObj, baseObj)) {
    return { merged: deepClone(localObj), hadConflict: false };
  }
  if (baseObj && jsonEqual(localObj, baseObj)) {
    return { merged: deepClone(serverObj), hadConflict: false };
  }
  if (!isPlainObject(serverObj) || !isPlainObject(localObj)) {
    return { merged: deepClone(localObj), hadConflict: true };
  }

  const out = deepClone(serverObj);
  const allKeys = new Set([
    ...Object.keys(isPlainObject(baseObj) ? baseObj : {}),
    ...Object.keys(serverObj),
    ...Object.keys(localObj),
  ]);
  let hadConflict = false;

  for (const key of allKeys) {
    if (key === 'id') continue;
    const hasB = Boolean(isPlainObject(baseObj) && Object.prototype.hasOwnProperty.call(baseObj, key));
    const hasS = Object.prototype.hasOwnProperty.call(serverObj, key);
    const hasL = Object.prototype.hasOwnProperty.call(localObj, key);
    const bv = hasB ? baseObj[key] : undefined;
    const sv = hasS ? serverObj[key] : undefined;
    const lv = hasL ? localObj[key] : undefined;

    if (jsonEqual(sv, lv)) {
      if (hasS) out[key] = deepClone(sv);
      else delete out[key];
      continue;
    }

    if (isPlainObject(baseObj) && hasB === hasS && jsonEqual(sv, bv)) {
      // 仅本地改动了该字段（如 B 点 A+ 改 fontSize、拖动 x/y、改颜色等）
      if (hasL) out[key] = deepClone(lv);
      else delete out[key];
    } else if (isPlainObject(baseObj) && hasB === hasL && jsonEqual(lv, bv)) {
      // 仅服务端改动了该字段（如 A 修改了 text: "orig" -> "A-result"）
      if (hasS) out[key] = deepClone(sv);
      else delete out[key];
    } else if (isPlainObject(sv) && isPlainObject(lv)) {
      const sub = threeWayMergeObject(isPlainObject(bv) ? bv : null, sv, lv);
      out[key] = sub.merged;
      if (sub.hadConflict) hadConflict = true;
    } else {
      // 真正同字段冲突：保留本地最新输入并标真冲突（调用方同步留存远端备份）
      if (hasL) out[key] = deepClone(lv);
      else delete out[key];
      hadConflict = true;
    }
  }

  return { merged: out, hadConflict };
}

/**
 * 对单个对象列表（strokes/tapes/textBoxes/pinnedCards/images）按稳定 id 执行字段级三方合并。
 * 同时返回 server 相对 base 的远端增量（供 R11 重基撤销栈）。
 */
function threeWayMergeItemList(baseList = [], serverList = [], localList = []) {
  const baseMap = new Map();
  const serverMap = new Map();
  const localMap = new Map();

  (baseList || []).forEach((it, i) => baseMap.set(stableItemKey(it, i), it));
  (serverList || []).forEach((it, i) => serverMap.set(stableItemKey(it, i), it));
  (localList || []).forEach((it, i) => localMap.set(stableItemKey(it, i), it));

  const merged = [];
  const emitted = new Set();
  let hadConflict = false;

  // 计算远端增量（server vs base），用于撤销栈安全重基
  const remoteAdded = [];
  const remoteRemovedIds = [];
  const remoteUpdated = new Map();

  for (const [k, s] of serverMap.entries()) {
    if (!baseMap.has(k)) {
      remoteAdded.push(deepClone(s));
    } else if (!jsonEqual(s, baseMap.get(k))) {
      remoteUpdated.set(k, deepClone(s));
    }
  }
  for (const k of baseMap.keys()) {
    if (!serverMap.has(k)) {
      remoteRemovedIds.push(k);
    }
  }

  // 1. 先按 server 顺序合并：同 ID 对象按字段级三方合并、保留 server 新增项、尊重 local 合法删除
  for (const [k, s] of serverMap.entries()) {
    const b = baseMap.get(k);
    const l = localMap.get(k);

    if (l !== undefined) {
      const objRes = threeWayMergeObject(b, s, l);
      merged.push(objRes.merged);
      if (objRes.hadConflict) hadConflict = true;
      emitted.add(k);
    } else if (b !== undefined) {
      // base 有、local 删除了它
      if (!jsonEqual(s, b)) {
        // 删除 vs 远端修改冲突：优先保留远端修改防止丢内容
        merged.push(deepClone(s));
        emitted.add(k);
        hadConflict = true;
      }
      // 若 server 未改动该项，则尊重 local 删除，不输出
    } else {
      // base 无、local 无、server 新增 -> 保留 server 新增项
      merged.push(deepClone(s));
      emitted.add(k);
    }
  }

  // 2. 再按 local 顺序补充仅在 local 中存在的项：保留 local 新增项、尊重 server 合法删除
  for (const [k, l] of localMap.entries()) {
    if (emitted.has(k)) continue;
    const b = baseMap.get(k);
    if (b !== undefined) {
      // base 有、server 删除了它
      if (!jsonEqual(l, b)) {
        // 远端删除 vs 本地修改冲突：保留本地修改
        merged.push(deepClone(l));
        emitted.add(k);
        hadConflict = true;
      }
      // 若 local 未改动该项，则尊重 server 删除，不输出
    } else {
      // base 无、server 无、local 新增 -> 保留 local 新增项
      merged.push(deepClone(l));
      emitted.add(k);
    }
  }

  return {
    merged,
    hadConflict,
    delta: {
      added: remoteAdded,
      removedIds: remoteRemovedIds,
      updated: remoteUpdated,
      baseMap,
    },
  };
}

function layerChanged(layerA, layerB) {
  if (!layerA && !layerB) return false;
  if (!layerA || !layerB) return true;
  const pick = (ly) => ({
    title: ly.title || '',
    template: ly.template || '',
    paperColor: ly.paperColor || '',
    width: ly.width || 0,
    height: ly.height || 0,
    strokes: ly.strokes || [],
    tapes: ly.tapes || [],
    textBoxes: ly.textBoxes || [],
    pinnedCards: ly.pinnedCards || [],
    images: ly.images || [],
  });
  return !jsonEqual(pick(layerA), pick(layerB));
}

function threeWayMergeLayer(baseLayer, serverLayer, localLayer) {
  if (!serverLayer && !localLayer) {
    return { merged: null, hadConflict: false, layerDelta: null };
  }
  if (!serverLayer) {
    return { merged: deepClone(localLayer), hadConflict: false, layerDelta: null };
  }
  if (!localLayer) {
    return { merged: deepClone(serverLayer), hadConflict: false, layerDelta: null };
  }

  const out = deepClone(serverLayer);
  // 元数据字段做三方合并
  for (const prop of ['title', 'template', 'paperColor', 'width', 'height']) {
    const bv = baseLayer ? baseLayer[prop] : undefined;
    const sv = serverLayer[prop];
    const lv = localLayer[prop];
    if (lv !== undefined && lv !== sv) {
      if (baseLayer && sv === bv) {
        out[prop] = lv;
      } else if (baseLayer && lv === bv) {
        out[prop] = sv;
      } else {
        out[prop] = lv;
      }
    }
  }

  let hadConflict = false;
  const layerDelta = {};
  for (const field of LAYER_ITEM_FIELDS) {
    const hasAny = Array.isArray(baseLayer?.[field]) || Array.isArray(serverLayer?.[field]) || Array.isArray(localLayer?.[field]);
    if (!hasAny && field === 'images') continue;
    const res = threeWayMergeItemList(
      baseLayer ? baseLayer[field] : [],
      serverLayer[field] || [],
      localLayer[field] || []
    );
    out[field] = res.merged;
    if (res.hadConflict) hadConflict = true;
    layerDelta[field] = res.delta;
  }

  return { merged: out, hadConflict, layerDelta };
}

/**
 * 对整份笔记数据执行共同基准三方合并（R1 / R11 / R12 / N2）。
 * 返回 { merged, hadConflict, remoteDelta }。
 */
export function threeWayMergeNoteData(baseRaw, serverRaw, localRaw) {
  const server = ensureStableNoteIds(deepClone(serverRaw));
  const local = ensureStableNoteIds(deepClone(localRaw));
  const base = baseRaw ? ensureStableNoteIds(deepClone(baseRaw)) : null;

  const remoteDelta = {
    byLayerKey: {},
    removedLayerKeys: new Set(),
    hasStructuralConflict: false,
  };
  let hadConflict = false;

  if (local.docType === 'paper' && Array.isArray(server?.pages) && Array.isArray(local?.pages)) {
    const basePages = Array.isArray(base?.pages) ? base.pages : [];
    const baseMap = new Map(basePages.map((p) => [p.id, p]));
    const serverMap = new Map(server.pages.map((p) => [p.id, p]));
    const localMap = new Map(local.pages.map((p) => [p.id, p]));

    for (const bp of basePages) {
      if (!serverMap.has(bp.id)) {
        remoteDelta.removedLayerKeys.add(bp.id);
      }
    }

    const activeLocalPageId = local.pages[local.activePageIndex]?.id || local.pages[0]?.id || null;
    const mergedPages = [];
    const emittedPageIds = new Set();

    for (const sp of server.pages) {
      const bp = baseMap.get(sp.id) || null;
      const lp = localMap.get(sp.id) || null;
      if (lp) {
        const res = threeWayMergeLayer(bp, sp, lp);
        mergedPages.push(res.merged);
        emittedPageIds.add(sp.id);
        if (res.hadConflict) hadConflict = true;
        if (res.layerDelta) remoteDelta.byLayerKey[sp.id] = res.layerDelta;
      } else if (bp) {
        if (layerChanged(bp, sp)) {
          mergedPages.push(deepClone(sp));
          emittedPageIds.add(sp.id);
          hadConflict = true;
          remoteDelta.hasStructuralConflict = true;
        }
      } else {
        mergedPages.push(deepClone(sp));
        emittedPageIds.add(sp.id);
      }
    }

    for (const lp of local.pages) {
      if (emittedPageIds.has(lp.id)) continue;
      const bp = baseMap.get(lp.id) || null;
      if (bp) {
        if (layerChanged(bp, lp)) {
          mergedPages.push(deepClone(lp));
          emittedPageIds.add(lp.id);
          hadConflict = true;
          remoteDelta.hasStructuralConflict = true;
        }
      } else {
        mergedPages.push(deepClone(lp));
        emittedPageIds.add(lp.id);
      }
    }

    if (mergedPages.length === 0) {
      mergedPages.push({
        id: uid('page'),
        title: '第 1 页',
        template: 'lined',
        paperColor: 'ivory',
        width: 880,
        height: 1220,
        strokes: [],
        tapes: [],
        textBoxes: [],
        pinnedCards: [],
      });
    }

    const nextActiveIdx = activeLocalPageId
      ? Math.max(0, mergedPages.findIndex((p) => p.id === activeLocalPageId))
      : Math.min(local.activePageIndex || 0, mergedPages.length - 1);

    const merged = {
      ...deepClone(server),
      ...deepClone(local),
      pages: mergedPages,
      activePageIndex: nextActiveIdx,
    };
    return { merged, hadConflict, remoteDelta };
  }

  // HTML / PDF 章节图层模式三方合并
  const baseLayers = base?.layers || {};
  const serverLayers = server?.layers || {};
  const localLayers = local?.layers || {};
  const allKeys = new Set([
    ...(server?.layerOrder || []),
    ...Object.keys(serverLayers),
    ...(local?.layerOrder || []),
    ...Object.keys(localLayers),
  ]);

  const mergedLayers = {};
  const mergedOrder = [];
  for (const key of allKeys) {
    const bl = baseLayers[key] || null;
    const sl = serverLayers[key] || null;
    const ll = localLayers[key] || null;

    if (sl && ll) {
      const res = threeWayMergeLayer(bl, sl, ll);
      mergedLayers[key] = res.merged;
      mergedOrder.push(key);
      if (res.hadConflict) hadConflict = true;
      if (res.layerDelta) remoteDelta.byLayerKey[key] = res.layerDelta;
    } else if (sl && !ll) {
      if (!bl || layerChanged(bl, sl)) {
        mergedLayers[key] = deepClone(sl);
        mergedOrder.push(key);
      }
    } else if (!sl && ll) {
      if (!bl || layerChanged(bl, ll)) {
        mergedLayers[key] = deepClone(ll);
        mergedOrder.push(key);
      }
    }
  }

  let mergedGlobal = local.globalLayer || server?.globalLayer || null;
  if (server?.globalLayer || local?.globalLayer) {
    const gRes = threeWayMergeLayer(base?.globalLayer || null, server?.globalLayer || null, local?.globalLayer || null);
    mergedGlobal = gRes.merged;
    if (gRes.hadConflict) hadConflict = true;
    if (gRes.layerDelta) remoteDelta.byLayerKey['global:blackboard'] = gRes.layerDelta;
  }

  const activeSceneKey = mergedLayers[local.activeSceneKey]
    ? local.activeSceneKey
    : (mergedOrder[0] || local.activeSceneKey || 'doc:default');

  const merged = {
    ...deepClone(server || {}),
    ...deepClone(local),
    layers: mergedLayers,
    layerOrder: mergedOrder,
    globalLayer: mergedGlobal,
    activeSceneKey,
  };
  return { merged, hadConflict, remoteDelta };
}

/**
 * 冲突自动合并成功后，对 undoStacks / redoStacks 执行字段级增量重基（R11 + N2）：
 * 远端新增对象注入历史快照、远端删除同步剔除、远端字段修改按字段叠加进历史快照，
 * 确保按撤销只撤销本窗口自身操作，绝不把其他标签页已保存的笔迹或正文一起撤掉。
 */
export function rebaseUndoRedoStacks(undoStacks, redoStacks, remoteDelta) {
  if (!remoteDelta) return { rebased: true, clearedLayers: [] };
  const clearedLayers = [];

  for (const removedKey of remoteDelta.removedLayerKeys || []) {
    if (undoStacks.has(removedKey)) {
      undoStacks.delete(removedKey);
      clearedLayers.push(removedKey);
    }
    if (redoStacks.has(removedKey)) {
      redoStacks.delete(removedKey);
    }
  }

  const rebaseMap = (stackMap) => {
    for (const [layerKey, snapshots] of stackMap.entries()) {
      const layerDelta = remoteDelta.byLayerKey?.[layerKey];
      if (!layerDelta || !Array.isArray(snapshots) || snapshots.length === 0) continue;

      for (const snap of snapshots) {
        for (const field of LAYER_ITEM_FIELDS) {
          const fd = layerDelta[field];
          if (!fd) continue;
          if (!Array.isArray(snap[field]) && field === 'images') continue;
          const list = Array.isArray(snap[field]) ? snap[field] : [];
          const removedSet = new Set(fd.removedIds || []);
          const existingIds = new Set();
          const nextList = [];

          for (const item of list) {
            const k = item?.id;
            if (k && removedSet.has(k)) {
              const baseItem = fd.baseMap?.get(k);
              if (baseItem && jsonEqual(item, baseItem)) {
                continue;
              }
            }
            if (k && fd.updated?.has(k)) {
              const baseItem = fd.baseMap?.get(k);
              const remoteItem = fd.updated.get(k);
              if (baseItem) {
                const rebasedObj = threeWayMergeObject(baseItem, remoteItem, item);
                nextList.push(rebasedObj.merged);
                existingIds.add(k);
                continue;
              }
            }
            nextList.push(item);
            if (k) existingIds.add(k);
          }

          for (const addedItem of fd.added || []) {
            if (!addedItem?.id || !existingIds.has(addedItem.id)) {
              nextList.push(deepClone(addedItem));
              if (addedItem?.id) existingIds.add(addedItem.id);
            }
          }

          snap[field] = nextList;
        }
      }
    }
  };

  rebaseMap(undoStacks);
  rebaseMap(redoStacks);
  return { rebased: true, clearedLayers };
}

/**
 * N10 核心：基于共同基准 base 与 tombstoneMeta（deletedAt / restoredAt）对墓碑集合执行真正三方合并。
 * - 若条目在 base 中已被删除、在 server 中被显式重新导入/恢复（已从 server 墓碑移除）且 local 未再次删除它，
 *   则保留恢复结果，绝不让旧标签页把已解除的旧墓碑带回来！
 * - 若条目在某侧新删（不在 base），则保留新墓碑防止旧标签复活已删条目！
 */
function threeWayMergeTombstoneSet(baseArr, serverArr, localArr, serverMeta = {}, localMeta = {}) {
  const baseSet = new Set(Array.isArray(baseArr) ? baseArr : []);
  const serverSet = new Set(Array.isArray(serverArr) ? serverArr : []);
  const localSet = new Set(Array.isArray(localArr) ? localArr : []);
  const all = new Set([...baseSet, ...serverSet, ...localSet]);
  const out = [];

  for (const id of all) {
    const inB = baseSet.has(id);
    const inS = serverSet.has(id);
    const inL = localSet.has(id);
    const sMeta = serverMeta?.[id] || {};
    const lMeta = localMeta?.[id] || {};
    const sDel = Number(sMeta.deletedAt || 0);
    const sRes = Number(sMeta.restoredAt || 0);
    const lDel = Number(lMeta.deletedAt || 0);
    const lRes = Number(lMeta.restoredAt || 0);

    if (inS && inL) {
      // 两侧都在墓碑中
      out.push(id);
    } else if (inB && !inS && inL) {
      // base 在墓碑中，server 已显式恢复/重导，local 仍带着旧墓碑：
      // 仅当 local 明确在 server 恢复之后再次删除才保留墓碑，否则尊重恢复！
      if (lDel > Math.max(sRes, sDel) && lDel > 0) {
        out.push(id);
      }
    } else if (inB && inS && !inL) {
      // base 在墓碑中，local 已显式恢复/重导，server 仍带着旧墓碑：
      if (sDel > Math.max(lRes, lDel) && sDel > 0) {
        out.push(id);
      }
    } else if (!inB && inS && !inL) {
      // server 新删除：仅当 local 没有在更新时间戳重新导入时保留墓碑
      if (!(lRes > sDel && lRes > 0)) {
        out.push(id);
      }
    } else if (!inB && !inS && inL) {
      // local 新删除：仅当 server 没有在更新时间戳重新导入时保留墓碑
      if (!(sRes > lDel && sRes > 0)) {
        out.push(id);
      }
    }
  }
  return out;
}

function mergeTombstoneMeta(serverMeta = {}, localMeta = {}) {
  const out = {};
  const keys = new Set([...Object.keys(serverMeta || {}), ...Object.keys(localMeta || {})]);
  for (const k of keys) {
    const s = serverMeta?.[k] || {};
    const l = localMeta?.[k] || {};
    out[k] = {
      deletedAt: Math.max(Number(s.deletedAt || 0), Number(l.deletedAt || 0)),
      restoredAt: Math.max(Number(s.restoredAt || 0), Number(l.restoredAt || 0)),
    };
  }
  return out;
}

function mergeRecordsById(baseList = [], serverList = [], localList = [], deletedIdSet = new Set()) {
  const baseMap = new Map((baseList || []).map((x) => [x.id, x]));
  const serverMap = new Map((serverList || []).map((x) => [x.id, x]));
  const localMap = new Map((localList || []).map((x) => [x.id, x]));

  const merged = [];
  const emitted = new Set();

  const mergeOne = (b, s, l) => {
    const out = deepClone(s);
    const keys = new Set([...Object.keys(b || {}), ...Object.keys(s || {}), ...Object.keys(l || {})]);
    for (const k of keys) {
      if (k === 'id') continue;
      const bv = b ? b[k] : undefined;
      const sv = s[k];
      const lv = l[k];
      if (jsonEqual(sv, lv)) {
        if (sv !== undefined) out[k] = deepClone(sv);
        continue;
      }
      if (b && jsonEqual(sv, bv)) {
        if (lv === undefined) delete out[k];
        else out[k] = deepClone(lv);
      } else if (b && jsonEqual(lv, bv)) {
        if (sv === undefined) delete out[k];
        else out[k] = deepClone(sv);
      } else if (k === 'updatedAt') {
        out[k] = Math.max(Number(sv) || 0, Number(lv) || 0);
      } else {
        out[k] = deepClone(lv !== undefined ? lv : sv);
      }
    }
    return out;
  };

  for (const s of serverList || []) {
    if (!s?.id || deletedIdSet.has(s.id)) continue;
    const b = baseMap.get(s.id);
    const l = localMap.get(s.id);
    if (l) {
      merged.push(mergeOne(b, s, l));
      emitted.add(s.id);
    } else if (!b) {
      merged.push(deepClone(s));
      emitted.add(s.id);
    }
  }

  for (const l of localList || []) {
    if (!l?.id || emitted.has(l.id) || deletedIdSet.has(l.id)) continue;
    const b = baseMap.get(l.id);
    if (!b) {
      merged.unshift(deepClone(l));
      emitted.add(l.id);
    }
  }

  return merged;
}

export function threeWayMergeLibrary(baseRaw, serverRaw, localRaw) {
  const base = baseRaw ? deepClone(baseRaw) : null;
  const server = serverRaw ? deepClone(serverRaw) : {};
  const local = localRaw ? deepClone(localRaw) : {};

  const sMeta = isPlainObject(server.tombstoneMeta) ? server.tombstoneMeta : {};
  const lMeta = isPlainObject(local.tombstoneMeta) ? local.tombstoneMeta : {};

  const deletedNoteIds = threeWayMergeTombstoneSet(
    base?.deletedNoteIds,
    server.deletedNoteIds,
    local.deletedNoteIds,
    sMeta,
    lMeta
  );
  const purgedCourseIds = threeWayMergeTombstoneSet(
    base?.purgedCourseIds,
    server.purgedCourseIds,
    local.purgedCourseIds,
    sMeta,
    lMeta
  );
  const purgedCourseUrls = threeWayMergeTombstoneSet(
    base?.purgedCourseUrls,
    server.purgedCourseUrls,
    local.purgedCourseUrls,
    sMeta,
    lMeta
  );
  const tombstoneMeta = mergeTombstoneMeta(sMeta, lMeta);

  const effectiveDeletedNotes = new Set(deletedNoteIds);
  const mergedNotes = mergeRecordsById(base?.notes || [], server.notes || [], local.notes || [], effectiveDeletedNotes);
  const mergedDividers = mergeRecordsById(base?.dividers || [], server.dividers || [], local.dividers || []);
  const mergedSubjects = mergeRecordsById(base?.subjects || [], server.subjects || [], local.subjects || []);

  return {
    merged: {
      ...deepClone(server),
      ...deepClone(local),
      dividers: mergedDividers,
      subjects: mergedSubjects,
      notes: mergedNotes,
      deletedNoteIds,
      purgedCourseIds,
      purgedCourseUrls,
      tombstoneMeta,
    },
    hadConflict: false,
  };
}
