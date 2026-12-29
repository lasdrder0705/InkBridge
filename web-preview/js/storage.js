// =====================================================================
// 墨页 InkBridge Browser Studio · 持久化存储与后端 API 封装
// 特性：
//   1. 每标签页独立 clientId + 按 (key, clientId) 隔离的本地离线账本，标签 A 在线保存绝不清除标签 B 的离线草稿（N3）
//   2. 原子化本地缓存落盘（正文 + 每客户端草稿 + 同步元数据）：遇 QuotaExceededError 绝不静默吞错或误报 local-only，
//      显式发出 save-failed 且不写脏标记，保留内存数据供重试或立即导出（N4）
//   3. HTTP 409 冲突在串行队列层处理：每次 await（409、冲突备份 PUT、重试 PUT）之后均重新校验 deleted / writeSeq /
//      最新 pendingData，若有新编辑自动重算合并与刷新备份，真同字段冲突时同步留存远端副本（N1 / N2 / R12）
//   4. 原子化快照与版本号交付，支持启动加载与后台离线补传合并的严格代次去重（N11）
// =====================================================================

const LS_PREFIX = 'inkbridge.studio.v1.';
const SYNC_META_PREFIX = 'inkbridge.studio.sync.v1.';
const CLIENT_PENDING_PREFIX = 'inkbridge.studio.pending.v1.';
const CLIENT_ID_SESSION_KEY = 'inkbridge.studio.clientId';

const keyStates = new Map();
const syncStatusListeners = new Set();

function resolveClientId() {
  try {
    if (typeof sessionStorage !== 'undefined') {
      let id = sessionStorage.getItem(CLIENT_ID_SESSION_KEY);
      if (!id) {
        id = `cli_${Date.now().toString(36)}_${Math.random().toString(36).slice(2, 8)}`;
        sessionStorage.setItem(CLIENT_ID_SESSION_KEY, id);
      }
      return id;
    }
  } catch (_) {}
  return `cli_${Date.now().toString(36)}_${Math.random().toString(36).slice(2, 8)}`;
}

export const STUDIO_CLIENT_ID = resolveClientId();

function lsKey(key) {
  return LS_PREFIX + key;
}

function syncMetaKey(key) {
  return SYNC_META_PREFIX + key;
}

function clientPendingKey(key, clientId = STUDIO_CLIENT_ID) {
  return `${CLIENT_PENDING_PREFIX}${key}.${clientId}`;
}

function safeClone(val) {
  if (val === undefined || val === null) return val;
  return JSON.parse(JSON.stringify(val));
}

function readSyncMeta(key) {
  try {
    const raw = localStorage.getItem(syncMetaKey(key));
    if (!raw) return null;
    const parsed = JSON.parse(raw);
    return parsed && typeof parsed === 'object' ? parsed : null;
  } catch (_) {
    return null;
  }
}

function readClientPendingRecord(key, clientId = STUDIO_CLIENT_ID) {
  try {
    const raw = localStorage.getItem(clientPendingKey(key, clientId));
    if (!raw) return null;
    const parsed = JSON.parse(raw);
    return parsed && typeof parsed === 'object' && parsed.data !== undefined ? parsed : null;
  } catch (_) {
    return null;
  }
}

function buildUpdatedSyncMeta(existingMeta, clientId, clientEntry) {
  const clients = {};
  if (existingMeta && existingMeta.clients && typeof existingMeta.clients === 'object') {
    for (const [cid, rec] of Object.entries(existingMeta.clients)) {
      if (rec && typeof rec === 'object') clients[cid] = { ...rec };
    }
  }
  if (clientEntry) {
    clients[clientId] = clientEntry;
  } else {
    delete clients[clientId];
  }
  const activeIds = Object.keys(clients);
  if (activeIds.length === 0) return null;

  // 汇总最新一条供兼容检查使用
  const latest = activeIds
    .map((cid) => clients[cid])
    .sort((a, b) => (b.updatedAt || 0) - (a.updatedAt || 0))[0];

  return {
    unsynced: true,
    clients,
    baseRev: latest?.baseRev,
    localRev: latest?.localRev,
    updatedAt: latest?.updatedAt || Date.now(),
  };
}

/**
 * N3 & N4：原子持久化当前客户端的未同步草稿、兼容正文缓存与每客户端同步索引。
 * 任一步抛出 QuotaExceededError 或其他存储异常时立即回滚本次写入并返回 { ok: false, error }，
 * 绝不留下「旧正文 + unsynced: true」的不一致脏状态！
 */
function persistLocalDraftAtomically(key, snapshot, { opSeq, baseRev, localRev, baseSnapshot }) {
  const serializedMain = JSON.stringify(snapshot);
  const clientKey = clientPendingKey(key, STUDIO_CLIENT_ID);
  const prevMainRaw = (() => {
    try { return localStorage.getItem(lsKey(key)); } catch (_) { return null; }
  })();
  const prevClientRaw = (() => {
    try { return localStorage.getItem(clientKey); } catch (_) { return null; }
  })();
  const prevSyncRaw = (() => {
    try { return localStorage.getItem(syncMetaKey(key)); } catch (_) { return null; }
  })();

  let wroteMain = false;
  const buildPendingPayload = (includeBase) => JSON.stringify({
    clientId: STUDIO_CLIENT_ID,
    opSeq,
    baseRev,
    localRev,
    updatedAt: Date.now(),
    data: snapshot,
    ...(includeBase && baseSnapshot ? { baseSnapshot } : {}),
  });

  try {
    // 1. 先写本客户端独占草稿（若含 baseSnapshot 触发配额，降级省去 baseSnapshot 重试；仍失败则直接报错）
    try {
      localStorage.setItem(clientKey, buildPendingPayload(true));
    } catch (err1) {
      localStorage.setItem(clientKey, buildPendingPayload(false));
    }

    // 2. 再写兼容主正文缓存（如 N4 仅阻断 inkbridge.studio.v1.note_D，这里会立即抛出 QuotaExceededError！）
    localStorage.setItem(lsKey(key), serializedMain);
    wroteMain = true;

    // 3. 最后更新同步索引，仅登记当前 clientId（保留其他离线标签页的 clients 条目！）
    const existingMeta = readSyncMeta(key);
    const nextMeta = buildUpdatedSyncMeta(existingMeta, STUDIO_CLIENT_ID, {
      opSeq,
      baseRev,
      localRev,
      updatedAt: Date.now(),
    });
    localStorage.setItem(syncMetaKey(key), JSON.stringify(nextMeta));
    return { ok: true };
  } catch (err) {
    // 严格回滚本次写入，绝不把旧正文搭配新 unsynced 标记留在 localStorage！
    try {
      if (prevClientRaw != null) localStorage.setItem(clientKey, prevClientRaw);
      else localStorage.removeItem(clientKey);
    } catch (_) {}
    try {
      if (wroteMain && localStorage.getItem(lsKey(key)) === serializedMain) {
        if (prevMainRaw != null) localStorage.setItem(lsKey(key), prevMainRaw);
        else localStorage.removeItem(lsKey(key));
      }
    } catch (_) {}
    try {
      if (prevSyncRaw != null) localStorage.setItem(syncMetaKey(key), prevSyncRaw);
      else localStorage.removeItem(syncMetaKey(key));
    } catch (_) {}
    return { ok: false, error: err };
  }
}

/**
 * N3：当前客户端某次提交确认落盘后，仅清理当前 clientId 对应的待同步记录（绝不抹掉其他离线标签页的草稿！）。
 */
function clearClientPendingEntry(key, clientId = STUDIO_CLIENT_ID, confirmedSnapshot = null) {
  try {
    localStorage.removeItem(clientPendingKey(key, clientId));
  } catch (_) {}

  const existingMeta = readSyncMeta(key);
  const nextMeta = buildUpdatedSyncMeta(existingMeta, clientId, null);
  try {
    if (nextMeta) {
      localStorage.setItem(syncMetaKey(key), JSON.stringify(nextMeta));
    } else {
      localStorage.removeItem(syncMetaKey(key));
    }
  } catch (_) {}

  // 仅当没有其他客户端存在未同步草稿时，更新共享正文缓存为本次已确认数据，避免污染共享缓存视图
  if (confirmedSnapshot !== null && !nextMeta) {
    try {
      localStorage.setItem(lsKey(key), JSON.stringify(confirmedSnapshot));
    } catch (_) {}
  }
}

function clearAllPendingEntriesForKey(key) {
  const existingMeta = readSyncMeta(key);
  if (existingMeta?.clients && typeof existingMeta.clients === 'object') {
    for (const cid of Object.keys(existingMeta.clients)) {
      try { localStorage.removeItem(clientPendingKey(key, cid)); } catch (_) {}
    }
  }
  try { localStorage.removeItem(clientPendingKey(key, STUDIO_CLIENT_ID)); } catch (_) {}
  try { localStorage.removeItem(syncMetaKey(key)); } catch (_) {}
}

/**
 * 查找本地可恢复的未同步客户端草稿：优先当前标签页 clientId，其次其他仍未同步的客户端草稿（N3 / R3）。
 */
function findRecoverablePendingDraft(key) {
  // 1. 优先恢复本标签页自己的未同步草稿
  const ownRec = readClientPendingRecord(key, STUDIO_CLIENT_ID);
  if (ownRec) {
    return { clientId: STUDIO_CLIENT_ID, record: ownRec };
  }

  const meta = readSyncMeta(key);
  if (!meta?.unsynced) return null;

  // 2. 检索 syncMeta.clients 中仍有效的其他客户端草稿
  if (meta.clients && typeof meta.clients === 'object') {
    const sorted = Object.entries(meta.clients)
      .sort((a, b) => (b[1]?.updatedAt || 0) - (a[1]?.updatedAt || 0));
    for (const [cid] of sorted) {
      const rec = readClientPendingRecord(key, cid);
      if (rec) return { clientId: cid, record: rec };
    }
  }

  // 3. 兼容旧格式（仅有 syncMeta 无 clients 分槽）
  if (!meta.clients) {
    try {
      const rawLocal = localStorage.getItem(lsKey(key));
      if (rawLocal != null) {
        return {
          clientId: STUDIO_CLIENT_ID,
          record: {
            clientId: STUDIO_CLIENT_ID,
            opSeq: 1,
            baseRev: meta.baseRev,
            localRev: meta.localRev,
            updatedAt: meta.updatedAt || Date.now(),
            data: JSON.parse(rawLocal),
            baseSnapshot: meta.baseSnapshot || null,
          },
        };
      }
    } catch (_) {}
  }
  return null;
}

function notifySyncStatus(key, status, detail = null) {
  for (const fn of syncStatusListeners) {
    try {
      fn({ key, status, detail });
    } catch (_) {}
  }
}

export function onSyncStatusChange(listener) {
  if (typeof listener !== 'function') return () => {};
  syncStatusListeners.add(listener);
  return () => syncStatusListeners.delete(listener);
}

function ensureKeyState(key) {
  let st = keyStates.get(key);
  if (!st) {
    st = {
      pendingData: null,
      hasPending: false,
      deleted: false,
      writeSeq: 0,
      confirmedSeq: 0,
      lastConfirmedRev: undefined,
      baseSnapshot: null,
      pendingBaseRev: undefined,
      recoveredFromClientId: null,
      localPersistFailed: false,
      localPersistError: null,
      mergeResolver: null,
      backupPrefix: null,
      activeListener: null,
      pendingResolvedDelivery: null,
      timer: null,
      retryTimer: null,
      retryAttempt: 0,
      inFlight: Promise.resolve(),
    };
    keyStates.set(key, st);
  }
  return st;
}

export function registerKeySyncConfig(key, { mergeResolver = null, backupPrefix = null } = {}) {
  const st = ensureKeyState(key);
  if (mergeResolver) st.mergeResolver = mergeResolver;
  if (backupPrefix !== null) st.backupPrefix = backupPrefix;
}

export function setKeyActiveListener(key, listener) {
  const st = ensureKeyState(key);
  st.activeListener = listener || null;
  // 若在 loadStorage 与编辑器挂载之间的极短窗口内后台合并已完成，立即投递最新合并快照（消除 N3/N11 竞态窗口）
  if (st.activeListener && st.pendingResolvedDelivery && typeof st.activeListener.onResolved === 'function') {
    const payload = st.pendingResolvedDelivery;
    st.pendingResolvedDelivery = null;
    try {
      st.activeListener.onResolved(payload);
    } catch (_) {}
  }
}

export function clearKeyActiveListener(key, sessionId) {
  const st = keyStates.get(key);
  if (!st || !st.activeListener) return;
  if (sessionId === undefined || st.activeListener.sessionId === sessionId) {
    st.activeListener = null;
  }
}

export function getKeyBaseSnapshot(key) {
  const st = keyStates.get(key);
  return st?.baseSnapshot ? safeClone(st.baseSnapshot) : null;
}

export function getKeyConfirmedRev(key) {
  const st = keyStates.get(key);
  return st?.lastConfirmedRev;
}

export function getKeyLatestSnapshot(key) {
  const st = keyStates.get(key);
  if (!st || st.deleted) return null;
  if (st.hasPending && st.pendingData) {
    return { data: safeClone(st.pendingData), rev: st.lastConfirmedRev ?? 0, pending: true };
  }
  if (st.baseSnapshot) {
    return { data: safeClone(st.baseSnapshot), rev: st.lastConfirmedRev ?? 0, pending: false };
  }
  return null;
}

function scheduleRetryFlush(key, st) {
  if (st.retryTimer) {
    clearTimeout(st.retryTimer);
    st.retryTimer = null;
  }
  if (st.deleted || !st.hasPending) return;
  st.retryAttempt = Math.min((st.retryAttempt || 0) + 1, 6);
  const delay = Math.min(15000, 900 * Math.pow(1.7, st.retryAttempt - 1));
  st.retryTimer = setTimeout(() => {
    st.retryTimer = null;
    if (!st.deleted && st.hasPending) {
      flushKey(key);
    }
  }, delay);
}

async function writeConflictBackupDirect(backupPrefix, snapshot, fixedKey = null) {
  if (!backupPrefix || !snapshot) return null;
  const backupKey = fixedKey || `${backupPrefix}${Date.now()}_${Math.random().toString(36).slice(2, 6)}`;
  const serialized = JSON.stringify(snapshot);
  try {
    localStorage.setItem(lsKey(backupKey), serialized);
  } catch (_) {}
  try {
    await fetch(`/api/storage/${encodeURIComponent(backupKey)}`, {
      method: 'PUT',
      headers: { 'Content-Type': 'application/json' },
      body: serialized,
    });
  } catch (_) {}
  return backupKey;
}

export async function getJSON(key, fallback = null, { rejectUnreadable = false } = {}) {
  const st = ensureKeyState(key);

  // 1. 本地已删则绝不从旧服务端复活
  if (st.deleted) {
    return fallback;
  }

  // 2. 内存中存在未确认待写数据，直接返回最新副本（P1-01 / N4）
  if (st.hasPending) {
    return safeClone(st.pendingData);
  }

  // 3. 页面刷新后优先检查本客户端/其他未同步离线账本（R3 / N3）
  const recovered = findRecoverablePendingDraft(key);
  if (recovered?.record?.data !== undefined) {
    const rec = recovered.record;
    st.writeSeq += 1;
    st.deleted = false;
    st.hasPending = true;
    st.pendingData = safeClone(rec.data);
    st.recoveredFromClientId = recovered.clientId;
    if (rec.baseSnapshot && !st.baseSnapshot) {
      st.baseSnapshot = safeClone(rec.baseSnapshot);
    }
    if (Number.isFinite(rec.baseRev)) {
      st.pendingBaseRev = rec.baseRev;
      st.lastConfirmedRev = rec.baseRev;
    }
    // 后台立即触发补传并按需三方合并
    queueMicrotask(() => {
      if (!st.deleted && st.hasPending) flushKey(key);
    });
    return safeClone(rec.data);
  }

  const readSeq = st.writeSeq;
  // 读取期间的新编辑可能已写完并清除了 hasPending。迟到的响应只能返回最新快照，
  // 包括等待 response.json() 的窗口，不能用空白模板或旧数据回滚编辑器。
  const superseded = () => st.deleted || st.hasPending || st.writeSeq !== readSeq;
  const latest = () => st.deleted ? fallback : safeClone(st.hasPending ? st.pendingData : st.baseSnapshot ?? fallback);

  // 4. 从 Studio 本地持久化后端读取最新数据
  try {
    const resp = await fetch(`/api/storage/${encodeURIComponent(key)}`, {
      method: 'GET',
      cache: 'no-store',
    });

    if (superseded()) return latest();

    if (resp.ok) {
      const data = await resp.json();
      if (superseded()) return latest();
      if (st.baseSnapshot && Number.isFinite(data?._rev) && data._rev < st.lastConfirmedRev) return latest();
      st.baseSnapshot = safeClone(data);
      st.lastConfirmedRev = data && typeof data === 'object' && Number.isFinite(data._rev)
        ? data._rev
        : 0;
      // 仅当无其他离线标签页持有待同步草稿时回写共享缓存，防止覆盖其他标签的离线缓存显示
      if (!readSyncMeta(key)?.unsynced) {
        try {
          localStorage.setItem(lsKey(key), JSON.stringify(data));
        } catch (_) {}
      }
      return data;
    }
    if (resp.status === 404) {
      try {
        const raw = localStorage.getItem(lsKey(key));
        if (raw != null) {
          const parsed = JSON.parse(raw);
          st.baseSnapshot = safeClone(parsed);
          st.lastConfirmedRev = parsed && typeof parsed === 'object' && Number.isFinite(parsed._rev)
            ? parsed._rev
            : 0;
          return parsed;
        }
      } catch (_) {}
      return fallback;
    }
  } catch (_) {
    // 瞬时网络异常：不永久封禁接口，降级读 localStorage
  }

  if (superseded() || st.baseSnapshot != null) return latest();

  try {
    const raw = localStorage.getItem(lsKey(key));
    if (raw != null) {
      const parsed = JSON.parse(raw);
      if (!st.baseSnapshot) st.baseSnapshot = safeClone(parsed);
      if (parsed && typeof parsed === 'object' && Number.isFinite(parsed._rev)) {
        st.lastConfirmedRev = parsed._rev;
      }
      return parsed;
    }
  } catch (_) {}

  if (rejectUnreadable) throw new Error('暂时无法读取笔记，已保留原有内容。请检查 Studio 连接后重试。');
  return fallback;
}

export const loadStorage = getJSON;

function handleWriteFailure(key, st, targetSeq, detail, retry = true) {
  if (st.deleted || !st.hasPending) return;
  // setJSON 已同步保存后来编辑的草稿。失败的旧请求不得再用自己的快照覆盖它，
  // 也不改变新草稿的配额错误、保存状态和定时器。
  if (st.writeSeq !== targetSeq) return;
  if (!st.localPersistFailed) {
    const pending = st.pendingData;
    const result = persistLocalDraftAtomically(key, pending, {
      opSeq: st.writeSeq,
      baseRev: st.pendingBaseRev ?? st.lastConfirmedRev,
      localRev: pending?._rev,
      baseSnapshot: st.baseSnapshot,
    });
    st.localPersistFailed = !result.ok;
    st.localPersistError = result.error || null;
  }
  if (st.localPersistFailed) {
    notifySyncStatus(key, 'save-failed', '尚未保存：本地存储失败且服务端写入中断，请导出备份或重试');
  } else {
    notifySyncStatus(key, 'local-only', detail);
  }
  if (retry) scheduleRetryFlush(key, st);
}

export function flushKey(key) {
  const st = keyStates.get(key);
  if (!st) return Promise.resolve({ ok: true, skipped: true });

  if (st.timer) {
    clearTimeout(st.timer);
    st.timer = null;
  }
  if (st.retryTimer) {
    clearTimeout(st.retryTimer);
    st.retryTimer = null;
  }

  const task = st.inFlight.then(async () => {
    if (st.deleted || !st.hasPending) {
      return { ok: true, skipped: true };
    }

    let attempts = 0;
    const maxConflictRetries = 6;

    while (attempts < maxConflictRetries) {
      attempts += 1;
      if (st.deleted || !st.hasPending) {
        return { ok: true, skipped: true };
      }

      const targetSeq = st.writeSeq;
      const snapshot = safeClone(st.pendingData);
      const serialized = JSON.stringify(snapshot);
      const reqBaseRev = st.pendingBaseRev;

      const headers = { 'Content-Type': 'application/json' };
      if (reqBaseRev !== undefined && reqBaseRev !== null && Number.isFinite(Number(reqBaseRev))) {
        const effectiveBaseRev = Number.isFinite(st.lastConfirmedRev)
          ? Math.max(Number(reqBaseRev), st.lastConfirmedRev)
          : Number(reqBaseRev);
        headers['X-InkBridge-Base-Rev'] = String(effectiveBaseRev);
      }

      let resp;
      try {
        resp = await fetch(`/api/storage/${encodeURIComponent(key)}`, {
          method: 'PUT',
          headers,
          body: serialized,
        });
      } catch (err) {
        handleWriteFailure(key, st, targetSeq, String(err?.message || err));
        return {
          ok: false,
          networkError: true,
          localOnly: !st.localPersistFailed,
          saveFailed: Boolean(st.localPersistFailed),
          seq: targetSeq,
        };
      }

      // await 之后立刻重新校验删除标记（R12 / N1）
      if (st.deleted) {
        return { ok: true, skipped: true };
      }

      if (resp.status === 409) {
        const body = await resp.json().catch(() => ({}));
        if (st.deleted) return { ok: true, skipped: true };

        const serverData = body?.current ?? body?.data ?? (body && !('ok' in body) ? body : null);
        const serverRev = Number.isFinite(body?.currentRev)
          ? body.currentRev
          : (serverData && typeof serverData === 'object' && Number.isFinite(serverData._rev)
            ? serverData._rev
            : (st.lastConfirmedRev ?? 0));

        if (typeof st.mergeResolver === 'function' && serverData && typeof serverData === 'object') {
          let backupKey = null;
          let latestLocal = st.hasPending && st.pendingData ? safeClone(st.pendingData) : snapshot;
          const baseForMerge = st.baseSnapshot ? safeClone(st.baseSnapshot) : null;

          // N1 核心：每次 await 备份 PUT 之后都重新检查 st.deleted 与 st.writeSeq！
          // 若等待备份期间用户重开并补写了新内容（如 new），用最新 pendingData 刷新备份并重新计算三方合并！
          if (st.backupPrefix) {
            for (let bPass = 0; bPass < 3; bPass++) {
              const preBackupSeq = st.writeSeq;
              latestLocal = st.hasPending && st.pendingData ? safeClone(st.pendingData) : latestLocal;
              backupKey = await writeConflictBackupDirect(st.backupPrefix, latestLocal, backupKey);
              if (st.deleted) return { ok: true, skipped: true };
              if (st.writeSeq === preBackupSeq) break;
              // 备份等待期间产生了更新的本地写入 -> 下一轮把最新内容刷新写入同一份冲突备份！
            }
          }

          // 同步读取此刻最新 pendingData 执行三方合并（此后无 await 直到更新完 st.pendingData，彻底杜绝 N1 竞态）
          if (st.deleted) return { ok: true, skipped: true };
          latestLocal = st.hasPending && st.pendingData ? safeClone(st.pendingData) : latestLocal;
          const mergeOut = st.mergeResolver(baseForMerge, serverData, latestLocal);

          // N2：若发生真正同字段冲突（hadConflict === true），同步留存远端副本防止远端值无副本可恢复
          if (mergeOut?.hadConflict && st.backupPrefix) {
            const preRemoteBackupSeq = st.writeSeq;
            await writeConflictBackupDirect(`${st.backupPrefix}remote_`, serverData);
            if (st.deleted) return { ok: true, skipped: true };
            if (st.writeSeq !== preRemoteBackupSeq && st.hasPending && st.pendingData) {
              // 远端备份等待期间又来了新编辑 -> 再取最新数据重算
              latestLocal = safeClone(st.pendingData);
              if (backupKey) {
                await writeConflictBackupDirect(st.backupPrefix, latestLocal, backupKey);
                if (st.deleted) return { ok: true, skipped: true };
              }
            }
          }

          // 最终以最新本地数据同步产出最终合并结果
          latestLocal = st.hasPending && st.pendingData ? safeClone(st.pendingData) : latestLocal;
          const finalMergeOut = st.mergeResolver(baseForMerge, serverData, latestLocal);
          const mergedData = finalMergeOut?.merged || latestLocal;
          const nextRev = Math.max(
            serverRev + 1,
            Number.isFinite(mergedData?._rev) ? mergedData._rev : 0
          );
          if (mergedData && typeof mergedData === 'object') {
            mergedData._rev = nextRev;
          }

          st.baseSnapshot = safeClone(serverData);
          st.lastConfirmedRev = serverRev;
          st.pendingBaseRev = serverRev;
          st.writeSeq += 1;
          st.pendingData = safeClone(mergedData);
          st.hasPending = true;

          const pMerged = persistLocalDraftAtomically(key, mergedData, {
            opSeq: st.writeSeq,
            baseRev: serverRev,
            localRev: nextRev,
            baseSnapshot: st.baseSnapshot,
          });
          st.localPersistFailed = !pMerged.ok;
          st.localPersistError = pMerged.ok ? null : pMerged.error;

          const resolvedPayload = {
            mergedData: safeClone(mergedData),
            serverRev,
            committedRev: nextRev,
            remoteDelta: finalMergeOut?.remoteDelta || null,
            hadConflict: Boolean(finalMergeOut?.hadConflict),
            backupKey,
          };
          const liveListener = st.activeListener;
          if (liveListener && typeof liveListener.onResolved === 'function') {
            st.pendingResolvedDelivery = null;
            try {
              liveListener.onResolved(resolvedPayload);
            } catch (_) {}
          } else {
            // 暂存待编辑器/书架监听器就绪时立即投递（消除 N3/N11 窗口期丢失通知）
            st.pendingResolvedDelivery = resolvedPayload;
          }

          // 在同一串行队列内继续循环提交合并后的最新数据
          continue;
        }

        st.lastConfirmedRev = serverRev;
        if (st.writeSeq === targetSeq) {
          st.hasPending = false;
        }
        const liveListener = st.activeListener;
        if (liveListener && typeof liveListener.onConflict === 'function') {
          try {
            liveListener.onConflict(serverData, snapshot);
          } catch (_) {}
        }
        return { ok: false, status: 409, conflict: true, serverData };
      }

      if (!resp.ok) {
        handleWriteFailure(key, st, targetSeq, 'HTTP ' + resp.status, resp.status >= 500);
        return { ok: false, status: resp.status };
      }

      // PUT 成功（200 OK）
      const resJson = await resp.json().catch(() => ({ ok: true }));
      if (st.deleted) return { ok: true, skipped: true };

      const writtenRev = Number.isFinite(resJson?.rev)
        ? resJson.rev
        : (snapshot && typeof snapshot === 'object' && Number.isFinite(snapshot._rev)
          ? snapshot._rev
          : undefined);

      st.retryAttempt = 0;
      st.localPersistFailed = false;
      st.localPersistError = null;
      st.baseSnapshot = safeClone(snapshot);
      if (writtenRev !== undefined) {
        st.lastConfirmedRev = Number.isFinite(st.lastConfirmedRev)
          ? Math.max(st.lastConfirmedRev, writtenRev)
          : writtenRev;
      }

      if (!st.deleted && st.writeSeq === targetSeq) {
        st.hasPending = false;
        st.pendingBaseRev = undefined;
        st.confirmedSeq = Math.max(st.confirmedSeq, targetSeq);
        // N3：只清理本客户端（以及本次已代为恢复提交的旧客户端）的草稿，绝不清除其他离线标签页的待同步草稿！
        clearClientPendingEntry(key, STUDIO_CLIENT_ID, snapshot);
        if (st.recoveredFromClientId && st.recoveredFromClientId !== STUDIO_CLIENT_ID) {
          clearClientPendingEntry(key, st.recoveredFromClientId, snapshot);
        }
        st.recoveredFromClientId = null;
        notifySyncStatus(key, 'synced', { rev: writtenRev });
      } else if (!st.deleted && st.hasPending) {
        // 写入期间又有更新的本地修改到达：以刚落盘的新基准进入下一轮提交
        st.pendingBaseRev = st.lastConfirmedRev;
        const pNext = persistLocalDraftAtomically(key, st.pendingData, {
          opSeq: st.writeSeq,
          baseRev: st.lastConfirmedRev,
          localRev: st.pendingData && typeof st.pendingData === 'object' ? st.pendingData._rev : undefined,
          baseSnapshot: st.baseSnapshot,
        });
        st.localPersistFailed = !pNext.ok;
        st.localPersistError = pNext.ok ? null : pNext.error;
        continue;
      }

      const liveListener = st.activeListener;
      if (liveListener && typeof liveListener.onCommitted === 'function' && writtenRev !== undefined) {
        try {
          liveListener.onCommitted(writtenRev, safeClone(snapshot));
        } catch (_) {}
      }
      return { ok: true, seq: targetSeq, rev: writtenRev, ...resJson };
    }

    return { ok: false, status: 409, conflict: true };
  });

  st.inFlight = task.catch(() => ({ ok: false }));
  return task;
}

export function setJSON(
  key,
  value,
  { immediate = false, delayMs = 360, baseRev = undefined } = {}
) {
  const st = ensureKeyState(key);
  const snapshot = safeClone(value);
  const wasPending = st.hasPending;

  st.writeSeq += 1;
  st.deleted = false;
  st.hasPending = true;
  st.pendingData = snapshot;
  st.pendingResolvedDelivery = null;

  if (baseRev !== undefined && (!wasPending || st.pendingBaseRev === undefined)) {
    st.pendingBaseRev = baseRev;
  }

  const pRes = persistLocalDraftAtomically(key, snapshot, {
    opSeq: st.writeSeq,
    baseRev: st.pendingBaseRev ?? st.lastConfirmedRev ?? baseRev,
    localRev: snapshot && typeof snapshot === 'object' ? snapshot._rev : undefined,
    baseSnapshot: st.baseSnapshot,
  });
  st.localPersistFailed = !pRes.ok;
  st.localPersistError = pRes.ok ? null : pRes.error;

  if (st.timer) {
    clearTimeout(st.timer);
    st.timer = null;
  }
  if (st.retryTimer) {
    clearTimeout(st.retryTimer);
    st.retryTimer = null;
  }

  if (immediate) {
    return flushKey(key);
  }

  st.timer = setTimeout(() => {
    st.timer = null;
    flushKey(key);
  }, delayMs);

  return st.inFlight;
}

export function saveStorageImmediate(key, value, opts = {}) {
  return setJSON(key, value, { ...opts, immediate: true });
}

export function saveStorageDebounced(key, value, delayMs = 360, opts = {}) {
  return setJSON(key, value, { ...opts, immediate: false, delayMs });
}

export function flushAllPending() {
  const tasks = [];
  for (const [key, st] of keyStates.entries()) {
    if (st.hasPending && !st.deleted) {
      tasks.push(flushKey(key));
    }
  }
  return Promise.all(tasks);
}

export function deleteKey(key) {
  const st = ensureKeyState(key);
  if (st.timer) {
    clearTimeout(st.timer);
    st.timer = null;
  }
  if (st.retryTimer) {
    clearTimeout(st.retryTimer);
    st.retryTimer = null;
  }
  st.writeSeq += 1;
  st.deleted = true;
  st.hasPending = false;
  st.pendingData = null;
  st.baseSnapshot = null;
  st.pendingBaseRev = undefined;
  st.lastConfirmedRev = undefined;
  st.recoveredFromClientId = null;
  st.pendingResolvedDelivery = null;
  st.localPersistFailed = false;
  st.localPersistError = null;
  st.retryAttempt = 0;

  try {
    localStorage.removeItem(lsKey(key));
  } catch (_) {}
  clearAllPendingEntriesForKey(key);

  const delSeq = st.writeSeq;
  const task = st.inFlight.then(async () => {
    if (!st.deleted || st.writeSeq !== delSeq) {
      return { ok: true, skipped: true };
    }
    try {
      await fetch(`/api/storage/${encodeURIComponent(key)}`, { method: 'DELETE' });
      return { ok: true };
    } catch (_) {
      return { ok: false };
    }
  });
  st.inFlight = task.catch(() => ({ ok: false }));
  return task;
}

export const deleteStorage = deleteKey;

if (typeof window !== 'undefined' && typeof window.addEventListener === 'function') {
  window.addEventListener('online', () => {
    flushAllPending();
  });
}

// ---------- Studio HTTP API ----------

export async function fetchServerInfo() {
  try {
    const resp = await fetch('/api/info', { cache: 'no-store' });
    if (!resp.ok) return null;
    return await resp.json();
  } catch (_) {
    return null;
  }
}

export async function fetchScannedCourses({ query = '', refresh = false } = {}) {
  const params = new URLSearchParams();
  if (query) params.set('q', query);
  if (refresh) params.set('refresh', '1');
  const qs = params.toString();
  try {
    const resp = await fetch(`/api/courses${qs ? `?${qs}` : ''}`, { cache: 'no-store' });
    if (!resp.ok) return { ok: false, courses: [] };
    return await resp.json();
  } catch (err) {
    return { ok: false, courses: [], error: String(err) };
  }
}

export async function deleteServerCourse(courseId) {
  if (!courseId) return { ok: false };
  try {
    const resp = await fetch(`/api/courses/${encodeURIComponent(courseId)}`, {
      method: 'DELETE',
    });
    if (!resp.ok) return { ok: false, status: resp.status };
    return await resp.json().catch(() => ({ ok: true }));
  } catch (_) {
    return { ok: false };
  }
}

export async function uploadCourseFile(file, { title = '', subject = '' } = {}) {
  const form = new FormData();
  form.append('file', file, file.name);
  form.append('filename', file.name);
  if (title) form.append('title', title);
  if (subject) form.append('subject', subject);

  const resp = await fetch('/api/courses/upload', {
    method: 'POST',
    body: form,
  });
  const data = await resp.json().catch(() => ({ ok: false, error: `HTTP ${resp.status}` }));
  if (!resp.ok || !data.ok) {
    throw new Error(data.error || `上传失败（HTTP ${resp.status}）`);
  }
  return data;
}

export async function openLocalCoursePath(rawPath, { title = '', subject = '' } = {}) {
  const resp = await fetch('/api/courses/open-path', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ path: rawPath, title: title || undefined, subject }),
  });
  const data = await resp.json().catch(() => ({ ok: false, error: `HTTP ${resp.status}` }));
  if (!resp.ok || !data.ok) {
    throw new Error(data.error || `打开路径失败（HTTP ${resp.status}）`);
  }
  return data;
}

export async function pushCourseToIPad(payload) {
  const resp = await fetch('/api/push-to-ipad', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(payload),
  });
  const data = await resp.json().catch(() => ({ ok: false, error: `HTTP ${resp.status}` }));
  if (!resp.ok || data.ok === false) {
    throw new Error(data.error || data.message || `推送失败（HTTP ${resp.status}）`);
  }
  return data;
}

export async function proxyAIRequest({ targetUrl, method = 'POST', headers = {}, body = null, timeout = 45 }) {
  const resp = await fetch('/api/ai-proxy', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ targetUrl, method, headers, body, timeout }),
  });
  const latencyHeader = resp.headers.get('X-InkBridge-Proxy-Latency-Ms');
  const upstreamStatusHeader = resp.headers.get('X-InkBridge-Upstream-Status');
  const text = await resp.text();
  let json = null;
  try {
    json = JSON.parse(text);
  } catch (_) {}
  return {
    ok: resp.ok,
    status: upstreamStatusHeader ? Number(upstreamStatusHeader) : resp.status,
    latencyMs: latencyHeader ? Math.round(Number(latencyHeader)) : null,
    text,
    json,
  };
}

export async function fetchLocalAIModels({ provider, baseUrl, apiKey }) {
  const resp = await fetch('/api/ai/models', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ provider, baseUrl, apiKey }),
  });
  const data = await resp.json().catch(() => ({ ok: false, error: `HTTP ${resp.status}` }));
  if (!resp.ok || data.ok === false) {
    throw new Error(data.error || `模型查询失败（HTTP ${resp.status}）`);
  }
  return data;
}
