// =====================================================================
// 墨页 InkBridge Browser Studio · 主应用控制器
// 负责：加载 /design/icons.svg、持久化同步、扫描本机课件、书架与编辑器切换
// =====================================================================

import {
  DEFAULT_FAVORITES,
  DEFAULT_LIBRARY_DATA,
  DEFAULT_SETTINGS,
  deepClone,
  formatBytes,
  migrateLegacyAISettings,
  uid,
} from './constants.js';
import {
  deleteServerCourse,
  deleteStorage,
  fetchScannedCourses,
  fetchServerInfo,
  flushAllPending,
  flushKey,
  getKeyConfirmedRev,
  loadStorage,
  onSyncStatusChange,
  registerKeySyncConfig,
  saveStorageDebounced,
  saveStorageImmediate,
  setJSON,
  setKeyActiveListener,
} from './storage.js';
import {
  ensureStableNoteIds,
  threeWayMergeLibrary,
  threeWayMergeNoteData,
} from './sync-merge.js';
import { LibraryView } from './library-view.js';
import { EditorView, createDefaultNoteData } from './editor-view.js';
import {
  openCategoryModal,
  openImportModal,
  openNewPaperNoteModal,
  openPushToIPadModal,
  openSettingsModal,
} from './modals.js';
import { ProjectionBroadcaster } from './projection.js';

function deepMerge(defaults, stored) {
  if (!stored || typeof stored !== 'object') return deepClone(defaults);
  const out = deepClone(defaults);
  for (const [k, v] of Object.entries(stored)) {
    if (v !== null && typeof v === 'object' && !Array.isArray(v) && out[k] && typeof out[k] === 'object') {
      out[k] = deepMerge(out[k], v);
    } else if (v !== undefined) {
      out[k] = v;
    }
  }
  return out;
}

class InkBridgeStudioApp {
  constructor() {
    this.appEl = document.getElementById('app');
    this.toastRoot = document.getElementById('toast-root');

    this.settings = deepClone(DEFAULT_SETTINGS);
    this.library = deepClone(DEFAULT_LIBRARY_DATA);
    this.favorites = deepClone(DEFAULT_FAVORITES);
    this.serverInfo = null;

    this.mode = 'library'; // 'library' | 'editor'
    this.activeNoteId = null;
    this.libraryView = null;
    this.editorView = null;
    this.editorSessionSeq = 0;
    this.pendingOpen = null;
    this.libraryLoadedRev = 0;
    this.shelfEpoch = 0;
    this.appliedShelfRev = -1;
    this.broadcaster = new ProjectionBroadcaster();

    this.broadcaster.onWindowStateChange = () => {
      this.editorView?.updateToolbarActiveStates();
    };

    // 注册书架 library 队列级三方合并策略（R2 / N10 / N11）与网络离线/配额同步状态提示（R3 / N4）
    registerKeySyncConfig('library', {
      mergeResolver: threeWayMergeLibrary,
      backupPrefix: null,
    });
    setKeyActiveListener('library', {
      sessionId: 'app-library',
      onCommitted: (rev) => {
        if (typeof rev === 'number' && rev > this.libraryLoadedRev) {
          this.libraryLoadedRev = rev;
          this.appliedShelfRev = Math.max(this.appliedShelfRev, rev);
        }
      },
      onResolved: ({ mergedData, committedRev }) => {
        if (mergedData && Array.isArray(mergedData.notes)) {
          this._applyLibrarySnapshotAtomic(mergedData, committedRev, { force: true });
          if (this.mode === 'library' && this.libraryView) {
            this.libraryView.render();
          }
        }
      },
    });

    onSyncStatusChange(({ key, status }) => {
      if (status === 'save-failed' && (key.startsWith('note_') || key === 'library')) {
        this.showToast('尚未保存：本地存储空间不足，请立即导出备份或恢复连接后重试', 'error');
      } else if (status === 'local-only' && (key.startsWith('note_') || key === 'library')) {
        this.showToast('连接暂不可用，更改已仅保存到本机，恢复后将自动同步');
      }
    });
  }

  _normalizeLibraryObject(raw, revOverride = undefined) {
    const rev = Number.isFinite(revOverride)
      ? revOverride
      : (Number.isFinite(raw?._rev) ? raw._rev : 0);
    return {
      dividers: Array.isArray(raw?.dividers) && raw.dividers.length
        ? raw.dividers
        : deepClone(DEFAULT_LIBRARY_DATA.dividers),
      subjects: Array.isArray(raw?.subjects)
        ? raw.subjects
        : deepClone(DEFAULT_LIBRARY_DATA.subjects),
      notes: Array.isArray(raw?.notes) ? raw.notes : [],
      deletedNoteIds: Array.isArray(raw?.deletedNoteIds) ? raw.deletedNoteIds : [],
      purgedCourseIds: Array.isArray(raw?.purgedCourseIds) ? raw.purgedCourseIds : [],
      purgedCourseUrls: Array.isArray(raw?.purgedCourseUrls) ? raw.purgedCourseUrls : [],
      tombstoneMeta: raw?.tombstoneMeta && typeof raw.tombstoneMeta === 'object' ? raw.tombstoneMeta : {},
      _rev: rev,
    };
  }

  /**
   * N11 核心：原子绑定书架数据快照与版本号，并推进单调代次 shelfEpoch。
   * 杜绝启动期间较早的旧快照配上后台合并后的新版本号覆盖服务端！
   */
  _applyLibrarySnapshotAtomic(raw, revOverride = undefined, { force = false } = {}) {
    const nextRev = Number.isFinite(revOverride)
      ? revOverride
      : (Number.isFinite(raw?._rev) ? raw._rev : 0);
    if (!force && nextRev < this.appliedShelfRev) {
      return false;
    }
    this.library = this._normalizeLibraryObject(raw, nextRev);
    this.libraryLoadedRev = nextRev;
    this.appliedShelfRev = Math.max(this.appliedShelfRev, nextRev);
    this.shelfEpoch += 1;
    return true;
  }

  showToast(message, type = 'info') {
    // 最多保留最近 1 条，防止连续操作时 Toast 堆叠遮挡画布
    while (this.toastRoot.children.length >= 1) {
      this.toastRoot.firstElementChild.remove();
    }
    const el = document.createElement('div');
    el.className = `studio-toast ${type === 'error' ? 'studio-toast--error' : type === 'success' ? 'studio-toast--success' : ''}`;
    el.textContent = message;
    this.toastRoot.appendChild(el);
    setTimeout(() => {
      el.style.opacity = '0';
      el.style.transition = 'opacity 200ms ease';
      setTimeout(() => el.remove(), 220);
    }, 2400);
  }

  applyTheme() {
    document.documentElement.setAttribute('data-theme', this.settings.theme || 'light');
  }

  async loadIconSprite() {
    const extraSymbols = `
      <svg xmlns="http://www.w3.org/2000/svg" style="display:none" aria-hidden="true">
        <symbol id="fullscreen" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round">
          <path d="M4.75 9.25V6a1.25 1.25 0 0 1 1.25-1.25h3.25"/>
          <path d="M14.75 4.75H18A1.25 1.25 0 0 1 19.25 6v3.25"/>
          <path d="M19.25 14.75V18A1.25 1.25 0 0 1 18 19.25h-3.25"/>
          <path d="M9.25 19.25H6A1.25 1.25 0 0 1 4.75 18v-3.25"/>
        </symbol>
        <symbol id="exit-fullscreen" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round">
          <path d="M9.25 4.75V8A1.25 1.25 0 0 1 8 9.25H4.75"/>
          <path d="M14.75 4.75V8A1.25 1.25 0 0 0 16 9.25h3.25"/>
          <path d="M19.25 14.75H16A1.25 1.25 0 0 0 14.75 16v3.25"/>
          <path d="M4.75 14.75H8A1.25 1.25 0 0 1 9.25 16v3.25"/>
        </symbol>
        <symbol id="browser-fullscreen" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round">
          <path d="M4.75 6.5A1.75 1.75 0 0 1 6.5 4.75h11a1.75 1.75 0 0 1 1.75 1.75v8.5a1.75 1.75 0 0 1-1.75 1.75h-11A1.75 1.75 0 0 1 4.75 15z"/>
          <path d="M9 19.25h6"/>
          <path d="M12 16.75v2.5"/>
        </symbol>
        <symbol id="hand-control" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round">
          <path d="M8.75 13V5.75a1.25 1.25 0 0 1 2.5 0V11"/>
          <path d="M11.25 10.5V8.75a1.25 1.25 0 0 1 2.5 0V11"/>
          <path d="M13.75 10.75V9.5a1.25 1.25 0 0 1 2.5 0v2"/>
          <path d="M16.25 11.5v-.5a1.25 1.25 0 0 1 2.5 0v3.5a5.5 5.5 0 0 1-5.5 5.5h-1.2a5 5 0 0 1-4.1-2.15l-2.3-3.3a1.3 1.3 0 0 1 2.05-1.6l1.05 1.05"/>
        </symbol>
        <symbol id="lock" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round">
          <rect x="5" y="10.5" width="14" height="9.5" rx="2"/>
          <path d="M8.25 10.5V7.75a3.75 3.75 0 0 1 7.5 0v2.75"/>
        </symbol>
        <symbol id="unlock" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round">
          <rect x="5" y="10.5" width="14" height="9.5" rx="2"/>
          <path d="M8.25 10.5V7.75a3.75 3.75 0 0 1 7.1-1.65"/>
        </symbol>
        <symbol id="sliders" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round">
          <path d="M4.5 7h4.5M13 7h6.5M9 7a2 2 0 1 0 4 0 2 2 0 1 0-4 0"/>
          <path d="M4.5 17h9.5M18 17h1.5M14 17a2 2 0 1 0 4 0 2 2 0 1 0-4 0"/>
        </symbol>
        <symbol id="play" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round">
          <path d="M7.5 5.5l11 6.5-11 6.5z"/>
        </symbol>
        <symbol id="pause" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round">
          <path d="M8 5.75v12.5M16 5.75v12.5"/>
        </symbol>
        <symbol id="reset-ccw" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round">
          <path d="M4.75 10.5a7.5 7.5 0 1 1 2 6.2"/>
          <path d="M4.75 5.75v4.75h4.75"/>
        </symbol>
        <symbol id="x-circle" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round">
          <circle cx="12" cy="12" r="8.25"/>
          <path d="M9.25 9.25l5.5 5.5M14.75 9.25l-5.5 5.5"/>
        </symbol>
        <symbol id="alert-circle" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round">
          <circle cx="12" cy="12" r="8.25"/>
          <path d="M12 8v4.5M12 16h.01"/>
        </symbol>
        <symbol id="drag-handle" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round">
          <path d="M9.5 7h.01M14.5 7h.01M9.5 12h.01M14.5 12h.01M9.5 17h.01M14.5 17h.01"/>
        </symbol>
      </svg>`;
    const host = document.getElementById('ib-icon-sprite-host');
    try {
      const resp = await fetch('/design/icons.svg', { cache: 'no-cache' });
      if (resp.ok) {
        const svgText = await resp.text();
        if (host) host.innerHTML = svgText + extraSymbols;
        return;
      }
    } catch (_) {
      // 容错：无网络时保持静默
    }
    if (host) host.innerHTML = extraSymbols;
  }

  async boot() {
    await this.loadIconSprite();

    // N11：记录启动前书架代次；若启动并行等待 /api/info 期间后台离线补传已完成更高版本的合并，丢弃旧快照！
    const bootStartEpoch = this.shelfEpoch;

    // 并行拉取持久化数据与 Studio 后端服务元信息
    const [storedSettings, storedLib, storedFavs, info] = await Promise.all([
      loadStorage('settings', null),
      loadStorage('library', null),
      loadStorage('favorites', null),
      fetchServerInfo(),
    ]);

    this.settings = deepMerge(DEFAULT_SETTINGS, storedSettings);
    if (migrateLegacyAISettings(this.settings.ai) && storedSettings) {
      saveStorageDebounced('settings', this.settings, 600);
    }
    if (storedLib && Array.isArray(storedLib.notes)) {
      if (this.shelfEpoch === bootStartEpoch) {
        // 严格将快照数据与其自身的版本号原子绑定，绝不跨代次取更新的 confirmedRev 配旧快照
        const snapRev = Number.isFinite(storedLib._rev) ? storedLib._rev : 0;
        this._applyLibrarySnapshotAtomic(storedLib, snapRev, { force: false });
      }
    }
    if (Array.isArray(storedFavs) && storedFavs.length > 0) {
      this.favorites = storedFavs.slice(0, 12);
    }
    this.serverInfo = info;
    this.applyTheme();

    // 首次自动扫描本机 scratch 教学课件并融合至书架
    await this.scanAndMergeCourses(false, { silent: true });

    this.bindGlobalShortcuts();
    this.showLibrary();

    // 若 URL 查询参数带 ?open=<noteId> 则直接打开
    const params = new URLSearchParams(window.location.search);
    const openId = params.get('open');
    if (openId && this.library.notes.some((n) => n.id === openId)) {
      this.openNote(openId);
    }
  }

  bindGlobalShortcuts() {
    window.addEventListener('keydown', (e) => {
      if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'f' && this.mode === 'library') {
        e.preventDefault();
        const inp = document.getElementById('lib-search-input');
        inp?.focus();
        inp?.select();
      }
    });
    window.addEventListener('pagehide', () => {
      flushAllPending();
    });
  }

  saveLibrary({ immediate = false } = {}) {
    // R2：书架持久化递增 _rev 并携带乐观锁基准版本，防止旧标签页覆盖其他窗口的新建或删除操作
    const curRev = Number.isFinite(this.library._rev) ? this.library._rev : this.libraryLoadedRev;
    this.library._rev = Math.max(curRev, this.libraryLoadedRev) + 1;
    return setJSON('library', this.library, {
      immediate,
      delayMs: 240,
      baseRev: this.libraryLoadedRev,
    });
  }

  saveSettings() {
    this.applyTheme();
    saveStorageDebounced('settings', this.settings, 200);
  }

  saveFavorites() {
    saveStorageDebounced('favorites', this.favorites, 200);
  }

  async scanAndMergeCourses(forceRefresh = false, { silent = false } = {}) {
    if (this.libraryView) this.libraryView.setScanning(true);
    try {
      const res = await fetchScannedCourses({ refresh: forceRefresh });
      if (!res.ok || !Array.isArray(res.courses)) {
        if (!silent) this.showToast('未能连接本地 Studio 扫描服务', 'error');
        return;
      }

      let addedCount = 0;
      const existingById = new Map(this.library.notes.map((n) => [n.id, n]));
      const existingByUrl = new Map(this.library.notes.filter((n) => n.courseUrl).map((n) => [n.courseUrl, n]));
      const purgedIds = new Set(Array.isArray(this.library.purgedCourseIds) ? this.library.purgedCourseIds : []);
      const purgedUrls = new Set(Array.isArray(this.library.purgedCourseUrls) ? this.library.purgedCourseUrls : []);

      for (const c of res.courses) {
        const noteId = `course_${c.id.replace(/[^a-zA-Z0-9_-]/g, '_')}`;
        // 跳过已被用户永久删除的课件来源，防止刷新后复活（P2-11）
        if (purgedIds.has(c.id) || purgedIds.has(noteId) || (c.url && purgedUrls.has(c.url))) {
          continue;
        }
        const existing = existingById.get(noteId) || existingByUrl.get(c.url);
        const isMath = /math|数学|平行线|函数|q18|q19|几何/i.test(`${c.title} ${c.relPath}`);
        const defaultSubId = isMath ? 'sub-math' : 'sub-course';

        if (existing) {
          existing.title = existing.userRenamed ? existing.title : (c.title || existing.title);
          existing.courseId = c.id;
          existing.courseUrl = c.url;
          existing.entryRel = c.entryRel || existing.entryRel || '';
          existing.relPath = c.relPath;
          existing.absPath = c.absPath;
          existing.pinned = Boolean(c.pinned);
          existing.size = c.size;
          existing.sizeLabel = formatBytes(c.size);
        } else {
          const noteRecord = {
            id: noteId,
            courseId: c.id,
            title: c.title || c.relPath,
            type: c.type === 'pdf' ? 'pdf' : 'html',
            subjectId: this.library.subjects.some((s) => s.id === defaultSubId) ? defaultSubId : '',
            starred: Boolean(c.pinned),
            trashed: false,
            pinned: Boolean(c.pinned),
            courseUrl: c.url,
            entryRel: c.entryRel || '',
            relPath: c.relPath,
            absPath: c.absPath,
            source: c.source || 'scratch',
            size: c.size || 0,
            sizeLabel: formatBytes(c.size),
            createdAt: (c.mtime || Math.floor(Date.now() / 1000)) * 1000,
            updatedAt: (c.mtime || Math.floor(Date.now() / 1000)) * 1000,
          };
          this.library.notes.push(noteRecord);
          addedCount++;
        }
      }

      if (addedCount > 0 || forceRefresh) {
        this.saveLibrary();
      }
      if (!silent) {
        this.showToast(`扫描完成：共索引 ${res.courses.length} 份本机课件（新增 ${addedCount} 份）`, 'success');
      }
    } finally {
      if (this.libraryView) this.libraryView.setScanning(false);
    }
  }

  // ---------- 书架与编辑器视图切换 ----------

  showLibrary() {
    this.pendingOpen = null;
    if (this.editorView) {
      this.editorView.destroy();
      this.editorView = null;
    }
    this.mode = 'library';
    this.activeNoteId = null;

    this.libraryView = new LibraryView(this.appEl, {
      getData: () => ({
        library: this.library,
        settings: this.settings,
        serverInfo: this.serverInfo,
      }),
      onOpenNote: (noteId) => this.openNote(noteId),
      onToggleStar: (noteId) => {
        const note = this.library.notes.find((n) => n.id === noteId);
        if (!note) return;
        note.starred = !note.starred;
        this.saveLibrary();
        this.libraryView.render();
      },
      onTrashNote: (noteId, trashed) => {
        const note = this.library.notes.find((n) => n.id === noteId);
        if (!note) return;
        note.trashed = trashed;
        this.saveLibrary();
        this.libraryView.render();
        this.showToast(trashed ? `已将「${note.title}」移入废纸篓` : `已还原「${note.title}」`);
      },
      onPurgeNote: (noteId) => {
        const target = this.library.notes.find((n) => n.id === noteId);
        const nowTs = Date.now();
        if (!Array.isArray(this.library.deletedNoteIds)) this.library.deletedNoteIds = [];
        if (!this.library.tombstoneMeta || typeof this.library.tombstoneMeta !== 'object') this.library.tombstoneMeta = {};
        if (!this.library.deletedNoteIds.includes(noteId)) {
          this.library.deletedNoteIds.push(noteId);
        }
        this.library.tombstoneMeta[noteId] = { ...(this.library.tombstoneMeta[noteId] || {}), deletedAt: nowTs };
        if (target) this._recordPurgedCourse(target, nowTs);
        this.library.notes = this.library.notes.filter((n) => n.id !== noteId);
        deleteStorage(`note_${noteId}`);
        this.saveLibrary({ immediate: true });
        this.libraryView.render();
        this.showToast('已永久删除该笔记');
      },
      onEmptyTrash: () => {
        const trashed = this.library.notes.filter((n) => n.trashed);
        const nowTs = Date.now();
        if (!Array.isArray(this.library.deletedNoteIds)) this.library.deletedNoteIds = [];
        if (!this.library.tombstoneMeta || typeof this.library.tombstoneMeta !== 'object') this.library.tombstoneMeta = {};
        for (const n of trashed) {
          if (!this.library.deletedNoteIds.includes(n.id)) {
            this.library.deletedNoteIds.push(n.id);
          }
          this.library.tombstoneMeta[n.id] = { ...(this.library.tombstoneMeta[n.id] || {}), deletedAt: nowTs };
          this._recordPurgedCourse(n, nowTs);
          deleteStorage(`note_${n.id}`);
        }
        this.library.notes = this.library.notes.filter((n) => !n.trashed);
        this.saveLibrary({ immediate: true });
        this.libraryView.render();
        this.showToast('已清空废纸篓');
      },
      onToggleDivider: (dividerId) => {
        const div = this.library.dividers.find((d) => d.id === dividerId);
        if (!div) return;
        div.collapsed = !div.collapsed;
        this.saveLibrary();
        this.libraryView.render();
      },
      onAddDivider: () => {
        openCategoryModal({
          mode: 'divider',
          onSave: ({ name }) => {
            this.library.dividers.push({ id: uid('div'), name, collapsed: false });
            this.saveLibrary();
            this.libraryView.render();
            this.showToast(`已新建分隔线「${name}」`, 'success');
          },
        });
      },
      onEditDivider: (dividerId) => {
        const div = this.library.dividers.find((d) => d.id === dividerId);
        if (!div) return;
        openCategoryModal({
          mode: 'divider',
          item: div,
          onSave: ({ name }) => {
            div.name = name;
            this.saveLibrary();
            this.libraryView.render();
          },
          onDelete: () => {
            this.library.dividers = this.library.dividers.filter((d) => d.id !== dividerId);
            const fallbackDiv = this.library.dividers[0]?.id || '';
            for (const s of this.library.subjects) {
              if (s.dividerId === dividerId) s.dividerId = fallbackDiv;
            }
            this.saveLibrary();
            this.libraryView.render();
            this.showToast('已删除分隔线');
          },
        });
      },
      onAddSubject: (dividerId) => {
        openCategoryModal({
          mode: 'subject',
          item: { dividerId, name: '', color: '#1E78FF' },
          dividers: this.library.dividers,
          onSave: ({ name, color, dividerId: dId }) => {
            this.library.subjects.push({ id: uid('sub'), dividerId: dId || dividerId, name, color });
            this.saveLibrary();
            this.libraryView.render();
            this.showToast(`已新建主题「${name}」`, 'success');
          },
        });
      },
      onEditSubject: (subjectId) => {
        const sub = this.library.subjects.find((s) => s.id === subjectId);
        if (!sub) return;
        openCategoryModal({
          mode: 'subject',
          item: sub,
          dividers: this.library.dividers,
          onSave: ({ name, color, dividerId }) => {
            sub.name = name;
            sub.color = color;
            sub.dividerId = dividerId;
            this.saveLibrary();
            this.libraryView.render();
          },
          onDelete: () => {
            this.library.subjects = this.library.subjects.filter((s) => s.id !== subjectId);
            for (const n of this.library.notes) {
              if (n.subjectId === subjectId) n.subjectId = '';
            }
            this.saveLibrary();
            this.libraryView.render();
            this.showToast('已删除主题（原笔记移至未分类）');
          },
        });
      },
      onScanCourses: (force) => this.scanAndMergeCourses(force, { silent: false }),
      onOpenNewPaper: (defaultSubjectId) => this.handleOpenNewPaper(defaultSubjectId),
      onOpenImport: () => this.handleOpenImport(),
      onPushNote: (note) => this.handlePushToIPad(note),
      onToggleTheme: () => {
        this.settings.theme = this.settings.theme === 'dark' ? 'light' : 'dark';
        this.saveSettings();
        this.libraryView.render();
      },
      onOpenSettings: () => this.handleOpenSettings({}),
    });

    this.libraryView.render();
  }

  async openNote(noteId) {
    if (this.pendingOpen?.noteId === noteId) return this.pendingOpen.promise;
    const request = { noteId };
    this.pendingOpen = request;
    try {
      request.promise = this.loadAndOpenNote(request);
      return await request.promise;
    } finally {
      if (this.pendingOpen === request) this.pendingOpen = null;
    }
  }

  async loadAndOpenNote(request) {
    const { noteId } = request;
    let note = this.library.notes.find((n) => n.id === noteId);
    if (!note) return;
    if (note.trashed) {
      this.showToast('请先从废纸篓还原后再打开');
      return;
    }

    note.updatedAt = Date.now();
    this.saveLibrary();

    const noteKey = `note_${note.id}`;
    // 先注册该笔记键的队列级三方合并策略，再加载（确保离线恢复补传也能走三方合并）
    registerKeySyncConfig(noteKey, {
      mergeResolver: threeWayMergeNoteData,
      backupPrefix: `conflict_note_${note.id}_`,
    });

    let storedData;
    try {
      storedData = await loadStorage(noteKey, null, { rejectUnreadable: true });
    } catch (error) {
      if (this.pendingOpen === request) this.showToast(error.message, 'error');
      return;
    }
    // 连点、换笔记、返回书架和删除都可能发生在读取过程中。只有最后一次打开能挂载编辑器。
    if (this.pendingOpen !== request) return;
    note = this.library.notes.find((n) => n.id === noteId);
    if (!note || note.trashed) return;
    const noteData = ensureStableNoteIds(storedData || createDefaultNoteData(note));
    const confirmedRev = getKeyConfirmedRev(noteKey);

    if (this.editorView) {
      this.editorView.destroy();
      this.editorView = null;
    }
    this.libraryView = null;
    this.mode = 'editor';
    this.activeNoteId = note.id;
    this.editorSessionSeq += 1;
    const sessionId = `ed_${this.editorSessionSeq}_${note.id}`;

    this.editorView = new EditorView(this.appEl, {
      sessionId,
      note,
      noteData,
      confirmedRev,
      settings: this.settings,
      favorites: this.favorites,
      projectionBroadcaster: this.broadcaster,
      callbacks: {
        onBackToLibrary: () => this.showLibrary(),
        onRenameNote: (id, newTitle) => {
          const target = this.library.notes.find((n) => n.id === id);
          if (target) {
            target.title = newTitle;
            target.userRenamed = true;
            target.updatedAt = Date.now();
            this.saveLibrary();
          }
        },
        onSaveNoteData: (id, data, opts = {}) => {
          const target = this.library.notes.find((n) => n.id === id);
          if (target) {
            target.updatedAt = Date.now();
            if (data.docType === 'paper') target.pageCount = data.pages.length;
            this.saveLibrary();
          }
          return setJSON(`note_${id}`, data, {
            immediate: Boolean(opts.immediate),
            delayMs: opts.delayMs ?? 420,
            baseRev: opts.baseRev,
          });
        },
        onFlushNoteData: (id) => flushKey(`note_${id}`),
        onUpdateSettings: (nextSettings, { toolsOnly = false } = {}) => {
          this.settings = nextSettings;
          if (toolsOnly) {
            saveStorageDebounced('settings', this.settings, 200);
            return;
          }
          this.saveSettings();
          this.editorView?.updateProjectionFrame();
          this.editorView?.broadcastProjectionState();
        },
        onUpdateFavorites: (nextFavs) => {
          this.favorites = nextFavs;
          this.saveFavorites();
        },
        onOpenSettings: (opts) => this.handleOpenSettings(opts),
        onOpenImport: () => this.handleOpenImport(),
        onPushNote: (n) => this.handlePushToIPad(n),
        showToast: (msg, type) => this.showToast(msg, type),
      },
    });
  }

  _recordPurgedCourse(note, ts = Date.now()) {
    if (!note || (note.type !== 'html' && note.type !== 'pdf')) return;
    if (!Array.isArray(this.library.purgedCourseIds)) this.library.purgedCourseIds = [];
    if (!Array.isArray(this.library.purgedCourseUrls)) this.library.purgedCourseUrls = [];
    if (!this.library.tombstoneMeta || typeof this.library.tombstoneMeta !== 'object') {
      this.library.tombstoneMeta = {};
    }

    const rawCourseId = note.courseId || (note.id.startsWith('course_') ? note.id.slice(7) : '');
    if (rawCourseId && !this.library.purgedCourseIds.includes(rawCourseId)) {
      this.library.purgedCourseIds.push(rawCourseId);
    }
    if (rawCourseId) {
      this.library.tombstoneMeta[rawCourseId] = { ...(this.library.tombstoneMeta[rawCourseId] || {}), deletedAt: ts };
    }
    if (!this.library.purgedCourseIds.includes(note.id)) {
      this.library.purgedCourseIds.push(note.id);
    }
    this.library.tombstoneMeta[note.id] = { ...(this.library.tombstoneMeta[note.id] || {}), deletedAt: ts };
    if (note.courseUrl && !this.library.purgedCourseUrls.includes(note.courseUrl)) {
      this.library.purgedCourseUrls.push(note.courseUrl);
    }
    if (note.courseUrl) {
      this.library.tombstoneMeta[note.courseUrl] = { ...(this.library.tombstoneMeta[note.courseUrl] || {}), deletedAt: ts };
    }
    if (rawCourseId) {
      deleteServerCourse(rawCourseId);
    }
  }

  // ---------- 各类业务弹窗调度 ----------

  handleOpenNewPaper(defaultSubjectId = '') {
    openNewPaperNoteModal({
      subjects: this.library.subjects,
      defaultSubjectId,
      defaultTemplate: this.settings.defaultPaperTemplate,
      defaultColor: this.settings.defaultPaperColor,
      onCreate: async ({ title, subjectId, paperTemplate, paperColor }) => {
        const note = {
          id: uid('paper'),
          title,
          type: 'paper',
          subjectId,
          starred: false,
          trashed: false,
          paperTemplate,
          paperColor,
          pageCount: 1,
          sizeLabel: '新笔记',
          createdAt: Date.now(),
          updatedAt: Date.now(),
        };
        this.library.notes.unshift(note);
        this.saveLibrary();
        const data = createDefaultNoteData(note);
        await saveStorageImmediate(`note_${note.id}`, data);
        this.openNote(note.id);
      },
    });
  }

  handleOpenImport() {
    openImportModal({
      subjects: this.library.subjects,
      defaultSubjectId: this.library.subjects.find((s) => s.id === 'sub-course')?.id || '',
      showToast: (m, t) => this.showToast(m, t),
      onImported: (course, subjectId) => {
        const noteId = `course_${course.id.replace(/[^a-zA-Z0-9_-]/g, '_')}`;
        // N10：用户显式重新导入时，解除历史永久删除屏蔽记录与墓碑，并写入 restoredAt 时间戳防止旧窗口复活旧墓碑
        const restoreTs = Date.now();
        if (!this.library.tombstoneMeta || typeof this.library.tombstoneMeta !== 'object') {
          this.library.tombstoneMeta = {};
        }
        for (const key of [noteId, course.id, course.url].filter(Boolean)) {
          this.library.tombstoneMeta[key] = { ...(this.library.tombstoneMeta[key] || {}), restoredAt: restoreTs };
        }
        if (Array.isArray(this.library.deletedNoteIds)) {
          this.library.deletedNoteIds = this.library.deletedNoteIds.filter((x) => x !== noteId);
        }
        if (Array.isArray(this.library.purgedCourseIds)) {
          this.library.purgedCourseIds = this.library.purgedCourseIds.filter(
            (x) => x !== course.id && x !== noteId
          );
        }
        if (Array.isArray(this.library.purgedCourseUrls) && course.url) {
          this.library.purgedCourseUrls = this.library.purgedCourseUrls.filter((x) => x !== course.url);
        }
        let existing = this.library.notes.find((n) => n.id === noteId);
        if (!existing) {
          existing = {
            id: noteId,
            courseId: course.id,
            title: course.title || course.relPath,
            type: course.type === 'pdf' ? 'pdf' : 'html',
            subjectId,
            starred: false,
            trashed: false,
            pinned: false,
            courseUrl: course.url,
            entryRel: course.entryRel || '',
            relPath: course.relPath,
            absPath: course.absPath,
            source: course.source || 'uploaded',
            size: course.size || 0,
            sizeLabel: formatBytes(course.size),
            createdAt: Date.now(),
            updatedAt: Date.now(),
          };
          this.library.notes.unshift(existing);
        } else {
          existing.courseId = course.id;
          existing.courseUrl = course.url;
          existing.entryRel = course.entryRel || existing.entryRel || '';
          existing.updatedAt = Date.now();
        }
        this.saveLibrary({ immediate: true });
        this.showToast(`已成功导入「${existing.title}」`, 'success');
        this.openNote(existing.id);
      },
      onOpenUrl: ({ url, title, subjectId }) => {
        const note = {
          id: uid('lanurl'),
          title,
          type: 'html',
          subjectId,
          starred: false,
          trashed: false,
          pinned: false,
          courseUrl: url,
          relPath: url,
          source: 'lan-url',
          sizeLabel: '局域网 URL',
          createdAt: Date.now(),
          updatedAt: Date.now(),
        };
        this.library.notes.unshift(note);
        this.saveLibrary();
        this.showToast(`正在打开局域网课件：${title}`, 'success');
        this.openNote(note.id);
      },
    });
  }

  handlePushToIPad(note) {
    const subName = this.library.subjects.find((s) => s.id === note?.subjectId)?.name || this.settings.lan.lastPushSubject || '数学';
    openPushToIPadModal({
      note,
      defaultTarget: this.settings.lan.ipadTarget,
      defaultSubject: subName,
      onSaveTarget: (target) => {
        this.settings.lan.ipadTarget = target;
        this.saveSettings();
      },
      showToast: (m, t) => this.showToast(m, t),
    });
  }

  handleOpenSettings({ activeNote = null, onOpenProjector = null, onRunMockAI = null, initialTab = 'ai' } = {}) {
    openSettingsModal({
      settings: this.settings,
      initialTab,
      serverInfo: this.serverInfo,
      activeNote,
      onUpdateSettings: (next) => {
        this.settings = next;
        this.saveSettings();
        if (this.mode === 'library' && this.libraryView) {
          this.libraryView.render();
        } else if (this.editorView) {
          if (next?.ai?.taskMode) {
            this.editorView.aiTaskMode = next.ai.taskMode;
          }
          this.editorView.applyInputModeVisual();
          this.editorView.updateProjectionFrame();
          this.editorView.renderPaperBackground();
          this.editorView.renderInk();
          this.editorView.renderLiveOverlay();
          this.editorView.renderAIMockBar();
          this.editorView.renderAICards();
          this.editorView.broadcastProjectionState();
        }
      },
      onOpenProjector,
      onRunMockAI,
      showToast: (m, t) => this.showToast(m, t),
    });
  }
}

const studio = new InkBridgeStudioApp();
window.__INKBRIDGE_STUDIO__ = studio;
studio.boot();
