// Per-chat follow-up queue used by busySendMode === 'queue' (and promote-to-steer).
export function createFollowUpQueue(makeID = () => Math.random().toString(36).slice(2)) {
  const queues = new Map();

  function list(chatID) {
    return chatID ? (queues.get(chatID) || []) : [];
  }

  function enqueue(chatID, text) {
    const clean = String(text || '').trim();
    if (!clean || !chatID) return null;
    const item = { id: makeID(), text: clean, createdAt: Date.now() };
    const bucket = queues.get(chatID) || [];
    bucket.push(item);
    queues.set(chatID, bucket);
    return { item, length: bucket.length };
  }

  function cancel(chatID, itemID) {
    const bucket = queues.get(chatID);
    if (!bucket) return false;
    const next = bucket.filter(item => item.id !== itemID);
    if (next.length === bucket.length) return false;
    if (next.length) queues.set(chatID, next);
    else queues.delete(chatID);
    return true;
  }

  function take(chatID, itemID) {
    const bucket = queues.get(chatID);
    if (!bucket) return null;
    const idx = bucket.findIndex(item => item.id === itemID);
    if (idx === -1) return null;
    const [item] = bucket.splice(idx, 1);
    if (!bucket.length) queues.delete(chatID);
    return item;
  }

  function shiftNext(chatID, { aborted = false, leaving = false, canSubmit = true } = {}) {
    if (aborted || leaving || !canSubmit || !chatID) return null;
    const bucket = queues.get(chatID);
    if (!bucket?.length) return null;
    const next = bucket.shift();
    if (!bucket.length) queues.delete(chatID);
    return next;
  }

  function clear(chatID) {
    if (chatID) queues.delete(chatID);
  }

  return { list, enqueue, cancel, take, shiftNext, clear };
}
