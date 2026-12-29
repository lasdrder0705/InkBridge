/*!
 * Port of DSH Go chat_list_follow scroll state machine (AGPL-3.0, see LICENSE).
 * Protects native iOS/iPadOS touch inertia, persists per-chat scroll positions
 * across display:none / split-pane resize transitions, guards against DOM-mutation
 * layout/clamp jumps, and batches auto-follow into a single requestAnimationFrame.
 */

export const SCROLL_FOLLOW_DEFAULTS = Object.freeze({
  bottomEpsilon: 64,
  jumpThreshold: 240,
  touchReleaseDelayMs: 180,
  upwardBreakawayPx: 24,
  mutationGuardMs: 140
});

export function createScrollFollow(element, options = {}) {
  const bottomEpsilon = options.bottomEpsilon ?? SCROLL_FOLLOW_DEFAULTS.bottomEpsilon;
  const jumpThreshold = options.jumpThreshold ?? SCROLL_FOLLOW_DEFAULTS.jumpThreshold;
  const touchReleaseDelayMs = options.touchReleaseDelayMs ?? SCROLL_FOLLOW_DEFAULTS.touchReleaseDelayMs;
  const upwardBreakawayPx = options.upwardBreakawayPx ?? SCROLL_FOLLOW_DEFAULTS.upwardBreakawayPx;
  const mutationGuardMs = options.mutationGuardMs ?? SCROLL_FOLLOW_DEFAULTS.mutationGuardMs;
  const observeMutations = options.observeMutations !== false;
  const onJumpVisibility = typeof options.onJumpVisibility === 'function' ? options.onJumpVisibility : () => {};
  const isWelcome = typeof options.isWelcome === 'function' ? options.isWelcome : () => false;
  const scheduleFrame = typeof options.scheduleFrame === 'function'
    ? options.scheduleFrame
    : (cb => (typeof requestAnimationFrame === 'function' ? requestAnimationFrame(cb) : setTimeout(cb, 16)));
  const cancelFrame = typeof options.cancelFrame === 'function'
    ? options.cancelFrame
    : (id => (typeof cancelAnimationFrame === 'function' ? cancelAnimationFrame(id) : clearTimeout(id)));

  const positions = new Map();
  let currentID = null;
  let activeTouch = false;
  let activePointer = false;
  let userTouching = false;
  let touchStartTop = 0;
  let touchDidScroll = false;
  let userDraggedUpDuringTouch = false;
  let touchTimer = null;
  let pinnedToBottom = true;
  let lastScrollTop = 0;
  let lastScrollHeight = 0;
  let lastClientHeight = 0;
  let lastMaxScrollTop = 0;
  let programmatic = false;
  let programmaticTarget = 0;
  let programmaticTimer = null;
  let mutationGuard = false;
  let mutationGuardTimer = null;
  let smoothLock = false;
  let smoothTimer = null;
  let wasVisible = false;
  let followRaf = null;
  let restoreRaf = null;
  let jumpRaf = null;
  let lastJumpShown = false;
  let observer = null;

  const isVisible = () => !!element && element.clientHeight > 0 && element.scrollHeight > 0;
  const maxScrollTop = () => Math.max(0, element.scrollHeight - element.clientHeight);
  const distanceFromBottom = () => Math.max(0, element.scrollHeight - element.scrollTop - element.clientHeight);

  function syncGeometry(
    top = element.scrollTop,
    height = element.scrollHeight,
    clientH = element.clientHeight
  ) {
    lastScrollTop = top;
    lastScrollHeight = height;
    lastClientHeight = clientH;
    lastMaxScrollTop = Math.max(0, height - clientH);
  }

  function clearProgrammatic() {
    programmatic = false;
    if (programmaticTimer !== null) {
      clearTimeout(programmaticTimer);
      programmaticTimer = null;
    }
  }

  function clearMutationGuard() {
    mutationGuard = false;
    if (mutationGuardTimer !== null) {
      clearTimeout(mutationGuardTimer);
      mutationGuardTimer = null;
    }
  }

  function armMutationGuard() {
    mutationGuard = true;
    clearTimeout(mutationGuardTimer);
    mutationGuardTimer = setTimeout(() => {
      mutationGuardTimer = null;
      mutationGuard = false;
    }, mutationGuardMs);
  }

  function clearSmoothLock() {
    smoothLock = false;
    if (smoothTimer !== null) {
      clearTimeout(smoothTimer);
      smoothTimer = null;
    }
  }

  function armProgrammatic(targetTop) {
    programmatic = true;
    programmaticTarget = targetTop;
    clearTimeout(programmaticTimer);
    programmaticTimer = setTimeout(() => {
      programmaticTimer = null;
      programmatic = false;
    }, 120);
  }

  function emitJump(force = false, knownDist = null) {
    const visible = isVisible();
    const dist = knownDist !== null ? knownDist : (visible ? distanceFromBottom() : 0);
    const show = visible && !isWelcome() && dist > jumpThreshold;
    if (force || show !== lastJumpShown) {
      lastJumpShown = show;
      onJumpVisibility(show);
    }
  }

  function scheduleJumpCheck() {
    if (jumpRaf !== null) return;
    jumpRaf = scheduleFrame(() => {
      jumpRaf = null;
      emitJump();
    });
  }

  function cancelFollow() {
    if (followRaf !== null) {
      cancelFrame(followRaf);
      followRaf = null;
    }
  }

  function cancelRestore() {
    if (restoreRaf !== null) {
      cancelFrame(restoreRaf);
      restoreRaf = null;
    }
  }

  function cancelJump() {
    if (jumpRaf !== null) {
      cancelFrame(jumpRaf);
      jumpRaf = null;
    }
  }

  function writeBottom() {
    clearMutationGuard();
    const targetTop = maxScrollTop();
    if (Math.abs(element.scrollTop - targetTop) > 0.5) {
      armProgrammatic(targetTop);
      element.scrollTop = targetTop;
    }
    syncGeometry();
    return element.scrollTop;
  }

  function capture(id = currentID) {
    if (!id || !isVisible()) return;
    const dist = distanceFromBottom();
    // 若当前意图已是贴底跟进（例如刚插入新内容、下一帧 rAF 尚未执行），绝不因 dist 暂时增大而误存为未贴底。
    const pinned = pinnedToBottom
      ? !(userTouching && userDraggedUpDuringTouch && dist > bottomEpsilon)
      : dist <= bottomEpsilon;
    positions.set(id, { scrollTop: element.scrollTop, pinned });
  }

  function setChat(id, { pinIfNew = true } = {}) {
    if (currentID && currentID !== id) capture(currentID);
    currentID = id;
    clearSmoothLock();
    clearMutationGuard();
    const saved = id ? positions.get(id) : null;
    if (saved) {
      pinnedToBottom = saved.pinned;
      lastScrollTop = saved.scrollTop;
    } else {
      pinnedToBottom = pinIfNew;
      lastScrollTop = 0;
    }
  }

  function applyPosition(id = currentID, { forceBottom = false } = {}) {
    if (!isVisible()) return;
    if (userTouching && !forceBottom) return;
    clearSmoothLock();
    clearMutationGuard();
    const saved = id ? positions.get(id) : null;
    const shouldPin = forceBottom || !saved || saved.pinned;
    if (shouldPin) {
      const top = writeBottom();
      pinnedToBottom = true;
      userDraggedUpDuringTouch = false;
      if (id) positions.set(id, { scrollTop: top, pinned: true });
    } else {
      const targetTop = Math.min(saved.scrollTop, maxScrollTop());
      if (Math.abs(element.scrollTop - targetTop) > 0.5) {
        armProgrammatic(targetTop);
        element.scrollTop = targetTop;
      }
      syncGeometry();
      pinnedToBottom = false;
      if (id) positions.set(id, { scrollTop: element.scrollTop, pinned: false });
    }
    queueMicrotask(() => {
      emitJump(true);
    });
  }

  function restore(id = currentID) {
    if (id) currentID = id;
    cancelRestore();
    cancelFollow();
    restoreRaf = scheduleFrame(() => {
      restoreRaf = null;
      applyPosition(currentID);
    });
  }

  function scheduleFollow() {
    if (smoothLock) return;
    if (userTouching || !pinnedToBottom || !isVisible()) {
      if (!userTouching) scheduleJumpCheck();
      return;
    }
    if (followRaf !== null) return;
    followRaf = scheduleFrame(() => {
      followRaf = null;
      if (smoothLock || userTouching || !pinnedToBottom || !isVisible()) {
        clearMutationGuard();
        emitJump();
        return;
      }
      const top = writeBottom();
      if (currentID) positions.set(currentID, { scrollTop: top, pinned: true });
      emitJump(false, 0);
    });
  }

  function runMutation(fn) {
    const shouldKeepBottom = pinnedToBottom && !userTouching && isVisible();
    if (shouldKeepBottom && !smoothLock) {
      armMutationGuard();
    }
    try {
      return typeof fn === 'function' ? fn() : undefined;
    } finally {
      if (shouldKeepBottom) {
        scheduleFollow();
      } else if (!userTouching && isVisible()) {
        scheduleJumpCheck();
      }
    }
  }

  function pinToBottom({ smooth = false } = {}) {
    clearTimeout(touchTimer);
    touchTimer = null;
    activeTouch = false;
    activePointer = false;
    userTouching = false;
    touchDidScroll = false;
    userDraggedUpDuringTouch = false;
    pinnedToBottom = true;
    clearMutationGuard();
    cancelFollow();
    cancelRestore();
    if (!isVisible()) {
      if (currentID) positions.set(currentID, { scrollTop: 0, pinned: true });
      return;
    }
    const targetTop = maxScrollTop();
    if (smooth && typeof element.scrollTo === 'function') {
      clearProgrammatic();
      smoothLock = true;
      clearTimeout(smoothTimer);
      smoothTimer = setTimeout(() => {
        smoothTimer = null;
        smoothLock = false;
        if (pinnedToBottom && !userTouching && isVisible()) {
          const top = writeBottom();
          if (currentID) positions.set(currentID, { scrollTop: top, pinned: true });
          emitJump(true, 0);
        }
      }, 900);
      syncGeometry();
      element.scrollTo({ top: targetTop, behavior: 'smooth' });
      if (currentID) positions.set(currentID, { scrollTop: targetTop, pinned: true });
    } else {
      clearSmoothLock();
      const top = writeBottom();
      if (currentID) positions.set(currentID, { scrollTop: top, pinned: true });
    }
    queueMicrotask(() => {
      emitJump(true);
    });
  }

  function beginUserInteraction(isTouch) {
    clearTimeout(touchTimer);
    touchTimer = null;
    clearProgrammatic();
    clearSmoothLock();
    clearMutationGuard();
    if (isTouch) activeTouch = true;
    else activePointer = true;
    const wasTouching = userTouching;
    userTouching = true;
    if (!wasTouching) {
      touchDidScroll = false;
      userDraggedUpDuringTouch = false;
      touchStartTop = isVisible() ? element.scrollTop : 0;
    }
    cancelFollow();
    cancelRestore();
  }

  function endUserInteraction(isTouch) {
    if (isTouch) activeTouch = false;
    else activePointer = false;
    if (activeTouch || activePointer) return;
    clearTimeout(touchTimer);
    touchTimer = setTimeout(() => {
      touchTimer = null;
      if (activeTouch || activePointer) return;
      userTouching = false;
      if (!isVisible()) return;
      const top = element.scrollTop;
      const height = element.scrollHeight;
      const clientH = element.clientHeight;
      const dist = Math.max(0, height - top - clientH);
      if (dist <= bottomEpsilon) {
        if (!(userDraggedUpDuringTouch && dist > upwardBreakawayPx)) {
          pinnedToBottom = true;
          userDraggedUpDuringTouch = false;
        }
      } else if (userDraggedUpDuringTouch || !pinnedToBottom) {
        pinnedToBottom = false;
      }
      // 若只是轻点（如点开思考或缩略图）或向下滑到底部期间新内容增长，保留贴底意图并在抬手后平滑补齐新内容。
      syncGeometry(top, height, clientH);
      if (currentID) positions.set(currentID, { scrollTop: top, pinned: pinnedToBottom });
      emitJump(false, dist);
      if (pinnedToBottom) scheduleFollow();
    }, touchReleaseDelayMs);
  }

  function onTouchStart() {
    beginUserInteraction(true);
  }

  function onTouchEnd(e) {
    if (e && e.touches && e.touches.length > 0) return;
    endUserInteraction(true);
  }

  function onPointerDown(e) {
    // iOS/iPadOS WKWebView 在原生滑动接管时会立刻派发 pointercancel，
    // 触摸手势必须仅由 touchstart/touchend/touchcancel 跟踪，严禁让 touch 的 pointercancel 提前结束 userTouching。
    if (e && e.pointerType === 'touch') return;
    beginUserInteraction(false);
  }

  function onPointerUp(e) {
    if (e && e.pointerType === 'touch') return;
    endUserInteraction(false);
  }

  function onWheel(e) {
    clearProgrammatic();
    clearSmoothLock();
    clearMutationGuard();
    if (e && e.deltaY < 0) {
      pinnedToBottom = false;
      userDraggedUpDuringTouch = true;
      cancelFollow();
      cancelRestore();
    } else if (e && e.deltaY > 0 && isVisible() && distanceFromBottom() <= bottomEpsilon) {
      pinnedToBottom = true;
      userDraggedUpDuringTouch = false;
      scheduleFollow();
    }
  }

  function onKeyDown(e) {
    if (!e) return;
    if (e.key === 'PageUp' || e.key === 'Home' || (e.key === 'ArrowUp' && !e.altKey) || (e.key === ' ' && e.shiftKey)) {
      clearProgrammatic();
      clearSmoothLock();
      clearMutationGuard();
      pinnedToBottom = false;
      userDraggedUpDuringTouch = true;
      cancelFollow();
      cancelRestore();
    } else if (e.key === 'End') {
      pinToBottom();
    }
  }

  function onScroll() {
    // WebKit resets scrollTop to 0 when an ancestor becomes display:none; ignore hidden geometry.
    if (!isVisible()) return;
    const top = element.scrollTop;
    const height = element.scrollHeight;
    const clientH = element.clientHeight;
    const maxTop = Math.max(0, height - clientH);
    const dist = Math.max(0, maxTop - top);

    if (programmatic) {
      const matchedTarget = Math.abs(top - programmaticTarget) <= 4;
      clearProgrammatic();
      if (matchedTarget || (pinnedToBottom && dist <= bottomEpsilon)) {
        syncGeometry(top, height, clientH);
        if (currentID) positions.set(currentID, { scrollTop: top, pinned: pinnedToBottom });
        emitJump(false, dist);
        return;
      }
    }

    if (smoothLock) {
      syncGeometry(top, height, clientH);
      if (dist <= bottomEpsilon) {
        clearSmoothLock();
        pinnedToBottom = true;
        if (dist > 1) scheduleFollow();
      }
      if (currentID) positions.set(currentID, { scrollTop: top, pinned: pinnedToBottom });
      emitJump(false, dist);
      return;
    }

    if (userTouching && Math.abs(top - touchStartTop) > 4) {
      touchDidScroll = true;
    }

    const heightShrank = lastScrollHeight > 0 && height < lastScrollHeight - 1;
    const maxShrank = lastMaxScrollTop > 0 && maxTop < lastMaxScrollTop - 1;
    const layoutShrank = heightShrank || maxShrank;
    const wasOverscrolled = lastScrollTop > lastMaxScrollTop + 1 || top > maxTop + 1;
    const movedUp = top < lastScrollTop - 2;

    // 0) 贴底状态下由自身 DOM 变更（折叠步骤/移除旧图/收起思考/重排 Markdown）引起的浏览器位置钳制或回跳，
    //    绝不得误判为用户主动上滑；立即维持贴底并在下一帧补齐到底部。
    if (mutationGuard && pinnedToBottom && !userTouching) {
      syncGeometry(top, height, clientH);
      if (currentID) positions.set(currentID, { scrollTop: top, pinned: true });
      scheduleFollow();
      emitJump(false, dist);
      return;
    }

    // 1) 在底部阈值内：
    //    - 向下滑/静止到接近底部、底部橡皮筋回弹（wasOverscrolled）或高度/视口收缩（layoutShrank）-> 保持/恢复贴底锁定；
    //    - 若用户从底部明确向上滑离（movedUp && dist > upwardBreakawayPx 且非收缩/回弹）-> 立即解除贴底，不粘手。
    if (dist <= bottomEpsilon) {
      if (movedUp && dist > upwardBreakawayPx && !wasOverscrolled && !layoutShrank) {
        pinnedToBottom = false;
        if (userTouching) userDraggedUpDuringTouch = true;
        cancelFollow();
      } else if (!movedUp || layoutShrank || wasOverscrolled) {
        const wasPinned = pinnedToBottom;
        pinnedToBottom = true;
        userDraggedUpDuringTouch = false;
        if (!wasPinned && !userTouching && !movedUp) scheduleFollow();
      }
    } else if (movedUp && !layoutShrank && !wasOverscrolled) {
      // 2) 真正向上离开底部：立刻交出控制权给用户，绝不回弹抢滚。
      pinnedToBottom = false;
      if (userTouching) userDraggedUpDuringTouch = true;
      cancelFollow();
    } else if (userTouching && userDraggedUpDuringTouch) {
      pinnedToBottom = false;
      cancelFollow();
    }

    syncGeometry(top, height, clientH);
    if (currentID) positions.set(currentID, { scrollTop: top, pinned: pinnedToBottom });
    emitJump(false, dist);
  }

  function onContentChange() {
    if (!isVisible()) return;
    if (pinnedToBottom && !userTouching) {
      if (!smoothLock) armMutationGuard();
      scheduleFollow();
    } else if (!userTouching) {
      scheduleJumpCheck();
    }
  }

  function onResize() {
    const visibleNow = isVisible();
    if (!visibleNow) {
      wasVisible = false;
      return;
    }
    if (!wasVisible) {
      wasVisible = true;
      restore(currentID);
      return;
    }
    // 容器可见状态下发生尺寸变化（如输入区增高、键盘弹出/收起、分屏拖拽）：
    // - 贴底态仅顺滑跟到底部；
    // - 非贴底态绝不重写 scrollTop（避免打断 iOS 惯性滑动或回跳到旧位置）。
    if (pinnedToBottom && !userTouching) {
      scheduleFollow();
    } else {
      emitJump();
    }
  }

  function attach() {
    if (!element?.addEventListener) return;
    element.addEventListener('touchstart', onTouchStart, { passive: true });
    element.addEventListener('touchend', onTouchEnd, { passive: true });
    element.addEventListener('touchcancel', onTouchEnd, { passive: true });
    element.addEventListener('pointerdown', onPointerDown, { passive: true });
    element.addEventListener('pointerup', onPointerUp, { passive: true });
    element.addEventListener('pointercancel', onPointerUp, { passive: true });
    element.addEventListener('wheel', onWheel, { passive: true });
    element.addEventListener('keydown', onKeyDown, { passive: true });
    element.addEventListener('scroll', onScroll, { passive: true });
    if (observeMutations && typeof MutationObserver === 'function' && element instanceof Node) {
      observer?.disconnect();
      observer = new MutationObserver(() => onContentChange());
      observer.observe(element, { childList: true, subtree: true, characterData: true });
    }
    wasVisible = isVisible();
    if (wasVisible) {
      syncGeometry();
    }
  }

  function detach() {
    clearTimeout(touchTimer);
    touchTimer = null;
    activeTouch = false;
    activePointer = false;
    userTouching = false;
    clearProgrammatic();
    clearMutationGuard();
    clearSmoothLock();
    cancelFollow();
    cancelRestore();
    cancelJump();
    observer?.disconnect();
    observer = null;
    if (!element?.removeEventListener) return;
    element.removeEventListener('touchstart', onTouchStart);
    element.removeEventListener('touchend', onTouchEnd);
    element.removeEventListener('touchcancel', onTouchEnd);
    element.removeEventListener('pointerdown', onPointerDown);
    element.removeEventListener('pointerup', onPointerUp);
    element.removeEventListener('pointercancel', onPointerUp);
    element.removeEventListener('wheel', onWheel);
    element.removeEventListener('keydown', onKeyDown);
    element.removeEventListener('scroll', onScroll);
  }

  return {
    attach,
    detach,
    capture,
    setChat,
    applyPosition,
    restore,
    scheduleFollow,
    runMutation,
    pinToBottom,
    onContentChange,
    onResize,
    emitJump,
    get userTouching() { return userTouching; },
    get pinnedToBottom() { return pinnedToBottom; },
    get currentID() { return currentID; },
    getPosition: id => positions.get(id ?? currentID) || null,
    // Test hooks for direct event simulation in headless environments
    _onTouchStart: onTouchStart,
    _onTouchEnd: onTouchEnd,
    _onPointerDown: onPointerDown,
    _onPointerUp: onPointerUp,
    _onWheel: onWheel,
    _onKeyDown: onKeyDown,
    _onScroll: onScroll
  };
}
