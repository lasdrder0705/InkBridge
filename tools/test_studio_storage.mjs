#!/usr/bin/env node
// 使用内存账本、可控请求和新的模块实例模拟刷新。不连接 Studio 或读写用户笔记。
import assert from 'node:assert/strict';
import fs from 'node:fs';

const source = fs.readFileSync(new URL('../web-preview/js/storage.js', import.meta.url), 'utf8');
let generation = 0;
const loadStore = () => import('data:text/javascript;base64,' + Buffer.from(source).toString('base64') + '#' + ++generation);

class MemoryStorage {
  data = new Map();
  getItem(key) { return this.data.get(key) ?? null; }
  setItem(key, value) {
    if (this.blocked === key) throw new Error('QuotaExceededError');
    this.data.set(key, String(value));
  }
  removeItem(key) { this.data.delete(key); }
}
for (const key of ['localStorage', 'sessionStorage']) {
  Object.defineProperty(globalThis, key, { value: new MemoryStorage(), configurable: true });
}

function gate() {
  let resolve;
  const wait = new Promise((resume) => { resolve = resume; });
  return { wait, resolve };
}
const response = (data) => ({ ok: true, status: 200, json: async () => data });
const store = await loadStore();
const oldNote = { _rev: 1, strokes: ['A'] };
const note = { _rev: 2, strokes: ['A', 'B'] };

// 旧 GET 在新 PUT 确认之后才返回，分别覆盖等待响应头和等待解析 JSON 两个时机。
for (const phase of ['headers', 'body']) {
  const key = 'note_read_' + phase;
  const ready = gate();
  const resume = gate();
  globalThis.fetch = async (_, options) => {
    if (options.method === 'PUT') return response({ ok: true, rev: 2 });
    if (phase === 'headers') {
      ready.resolve();
      await resume.wait;
    }
    return { ok: true, json: async () => {
      ready.resolve();
      await resume.wait;
      return oldNote;
    } };
  };
  const read = store.getJSON(key);
  await ready.wait;
  await store.setJSON(key, note, { immediate: true });
  resume.resolve();
  assert.deepEqual(await read, note);
  assert.equal(store.getKeyConfirmedRev(key), 2);
  assert.deepEqual(store.getKeyBaseSnapshot(key), note);
}

// 在旧 PUT 期间追加第二笔。无论网络中断还是服务返回错误，刷新都要恢复两笔。
for (const phase of ['network', 'http500']) {
  const key = 'note_draft_' + phase;
  const ready = gate();
  const resume = gate();
  globalThis.fetch = async () => {
    ready.resolve();
    await resume.wait;
    if (phase === 'network') throw new Error('offline');
    return { ok: false, status: 500 };
  };
  const write = store.setJSON(key, oldNote, { immediate: true, baseRev: 0 });
  await ready.wait;
  store.setJSON(key, note, { delayMs: 30000, baseRev: 0 });
  resume.resolve();
  assert.equal((await write).ok, false);
  const recovered = await loadStore();
  const writes = [];
  globalThis.fetch = async (_, options) => {
    assert.equal(options.method, 'PUT');
    writes.push(JSON.parse(options.body));
    return response({ ok: true, rev: 2 });
  };
  assert.deepEqual(await recovered.getJSON(key), note);
  await recovered.flushAllPending();
  assert.deepEqual(writes, [note]);
  await store.flushKey(key);
}

// 第三步写同步索引失败必须回滚正文和本客户端草稿，不能配上旧的同步序列号。
const key = 'note_quota';
globalThis.fetch = async () => response(oldNote);
await store.getJSON(key);
localStorage.blocked = 'inkbridge.studio.sync.v1.' + key;
store.setJSON(key, note, { delayMs: 30000 });
assert.deepEqual(JSON.parse(localStorage.getItem('inkbridge.studio.v1.' + key)), oldNote);
assert.equal(localStorage.getItem('inkbridge.studio.pending.v1.' + key + '.' + store.STUDIO_CLIENT_ID), null);
localStorage.blocked = null;
globalThis.fetch = async () => response({ ok: true, rev: 2 });
await store.flushKey(key);

globalThis.fetch = async () => { throw new Error('offline'); };
await assert.rejects(store.getJSON('note_unknown', null, { rejectUnreadable: true }), /无法读取笔记/);
globalThis.fetch = async () => ({ ok: false, status: 404 });
assert.equal(await store.getJSON('note_new', null, { rejectUnreadable: true }), null);
console.log('通过：旧读取、迟到的网络与 HTTP 错误、刷新恢复、配额回滚、断线与新笔记区分。');
