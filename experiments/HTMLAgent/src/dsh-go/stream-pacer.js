/*!
 * Port of DSH Go app/lib/ui/chat/widgets/stream_pacer.dart (AGPL-3.0, see LICENSE).
 * Smooths bursty SSE/relay deltas into frame-paced character reveals using
 * requestAnimationFrame, bounded lag and a rolling arrival-rate estimator.
 */

export const STREAM_PACER_DEFAULTS = Object.freeze({
  maxLag: 0.35,
  minRate: 24.0,
  rateSeconds: 0.8
});

function defaultNowSec() {
  return (typeof performance !== 'undefined' && typeof performance.now === 'function'
    ? performance.now()
    : Date.now()) / 1000;
}

function defaultSchedule(cb) {
  if (typeof requestAnimationFrame === 'function') return requestAnimationFrame(cb);
  return setTimeout(() => cb(defaultNowSec() * 1000), 16);
}

function defaultCancel(id) {
  if (typeof cancelAnimationFrame === 'function') cancelAnimationFrame(id);
  else clearTimeout(id);
}

export class StreamPacer {
  constructor(onUpdate, options = {}) {
    this.onUpdate = typeof onUpdate === 'function' ? onUpdate : () => {};
    this.onDone = typeof options.onDone === 'function' ? options.onDone : null;
    this.maxLag = Number.isFinite(options.maxLag) && options.maxLag > 0 ? options.maxLag : STREAM_PACER_DEFAULTS.maxLag;
    this.minRate = Number.isFinite(options.minRate) && options.minRate > 0 ? options.minRate : STREAM_PACER_DEFAULTS.minRate;
    this.rateSeconds = Number.isFinite(options.rateSeconds) && options.rateSeconds > 0 ? options.rateSeconds : STREAM_PACER_DEFAULTS.rateSeconds;
    this._nowSec = typeof options.now === 'function' ? options.now : defaultNowSec;
    this._schedule = typeof options.scheduleFrame === 'function' ? options.scheduleFrame : defaultSchedule;
    this._cancel = typeof options.cancelFrame === 'function' ? options.cancelFrame : defaultCancel;

    this._target = '';
    this._shown = 0;
    this._carry = 0;
    this._arrivals = [];
    this._rafId = null;
    this._lastTickSec = null;
    this._disposed = false;
  }

  /** 从头以高帧率丝滑逐字流式揭示已有完整文本（用于点击展开思考步骤等场景）。 */
  reveal(fullText) {
    if (this._disposed) return;
    this._stop();
    const next = typeof fullText === 'string' ? fullText : '';
    this._target = next;
    this._shown = 0;
    this._carry = 0;
    this._arrivals.length = 0;
    this._lastTickSec = null;
    if (!next.length) {
      this.onUpdate('', false);
      this.onDone?.('');
      return;
    }
    this._arrivals.push({ t: this._nowSec(), count: next.length });
    this._start();
  }

  get target() { return this._target; }
  get shown() { return this._shown; }
  get displayed() { return this._target.slice(0, this._shown); }
  get pending() { return Math.max(0, this._target.length - this._shown); }
  get active() { return this._rafId !== null; }

  update(fullText) {
    if (this._disposed) return;
    const next = typeof fullText === 'string' ? fullText : '';
    if (next === this._target) {
      if (this._shown < this._target.length && this._rafId === null) this._start();
      return;
    }
    const prev = this._target;
    const isAppend = next.length >= prev.length && next.startsWith(prev);
    const now = this._nowSec();

    if (!isAppend) {
      // Non-monotonic replacement (e.g. reset or shortened string)
      this._target = next;
      this._shown = Math.min(this._shown, next.length);
      this._carry = 0;
      this._arrivals.length = 0;
      if (this._shown < next.length) {
        this._arrivals.push({ t: now, count: next.length - this._shown });
        this._start();
      } else {
        this._stop();
        this.onUpdate(this.displayed, false);
      }
      return;
    }

    const added = next.length - prev.length;
    this._target = next;
    if (added > 0) {
      this._arrivals.push({ t: now, count: added });
      this._pruneArrivals(now);
      if (this._rafId === null) this._start();
    }
  }

  push(chunk) {
    if (typeof chunk === 'string' && chunk.length) this.update(this._target + chunk);
  }

  flush() {
    if (this._disposed) return this.displayed;
    this._stop();
    this._carry = 0;
    if (this._shown !== this._target.length) {
      this._shown = this._target.length;
      this.onUpdate(this._target, false);
      this.onDone?.(this._target);
    }
    return this._target;
  }

  reset(initialText = '') {
    this._stop();
    this._target = typeof initialText === 'string' ? initialText : '';
    this._shown = this._target.length;
    this._carry = 0;
    this._arrivals.length = 0;
    this._lastTickSec = null;
  }

  dispose() {
    this._stop();
    this._disposed = true;
    this._arrivals.length = 0;
  }

  _pruneArrivals(now) {
    const cutoff = now - this.rateSeconds;
    let drop = 0;
    while (drop < this._arrivals.length && this._arrivals[drop].t < cutoff) drop++;
    if (drop > 0) this._arrivals.splice(0, drop);
  }

  _estimateArrivalRate(now) {
    this._pruneArrivals(now);
    if (!this._arrivals.length) return 0;
    let sum = 0;
    for (let i = 0; i < this._arrivals.length; i++) sum += this._arrivals[i].count;
    const span = this._arrivals.length >= 2
      ? Math.min(this.rateSeconds, Math.max(0.08, now - this._arrivals[0].t))
      : this.rateSeconds;
    return sum / span;
  }

  _start() {
    if (this._disposed || this._rafId !== null) return;
    this._lastTickSec = this._nowSec();
    this._rafId = this._schedule(ts => this._onFrame(ts));
  }

  _stop() {
    if (this._rafId !== null) {
      this._cancel(this._rafId);
      this._rafId = null;
    }
    this._lastTickSec = null;
  }

  _onFrame(frameTimestampMs) {
    this._rafId = null;
    if (this._disposed) return;

    const now = Number.isFinite(frameTimestampMs) && this._nowSec === defaultNowSec
      ? frameTimestampMs / 1000
      : this._nowSec();
    const prev = this._lastTickSec ?? now;
    this._lastTickSec = now;
    const dt = Math.min(0.1, Math.max(0.001, now - prev));

    const backlog = this._target.length - this._shown;
    if (backlog <= 0) {
      this._carry = 0;
      return;
    }

    const arrivalRate = this._estimateArrivalRate(now);
    const catchUpRate = backlog / this.maxLag;
    const rate = Math.max(this.minRate, arrivalRate, catchUpRate);

    this._carry += rate * dt;
    const step = Math.floor(this._carry);
    if (step > 0) {
      this._carry -= step;
      let nextShown = Math.min(this._target.length, this._shown + step);
      // Do not slice between a UTF-16 surrogate pair.
      if (nextShown < this._target.length) {
        const code = this._target.charCodeAt(nextShown - 1);
        if (code >= 0xD800 && code <= 0xDBFF) nextShown += 1;
      }
      this._shown = nextShown;
      this.onUpdate(this._target.slice(0, this._shown), this._shown < this._target.length);
    }

    if (this._shown < this._target.length) {
      this._rafId = this._schedule(ts => this._onFrame(ts));
    } else {
      this._carry = 0;
      this._lastTickSec = null;
      this.onDone?.(this._target);
    }
  }
}
