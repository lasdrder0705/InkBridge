// =====================================================================
// 墨页 InkBridge · 经典 Notability 书架视图（Library）
// 左侧 256px 书架栏 + 右侧搜索/排序/网格列表切换/新建纸张/导入/扫描本机课件/推 iPad
// =====================================================================

import { formatBytes, formatRelativeTime } from './constants.js';
import { escapeHTML } from './math-format.js';

function icon(id, cls = '') {
  return `<svg class="ib-icon ${cls}"><use href="#${id}"/></svg>`;
}

/**
 * 为不同类型的笔记生成精致的 3:4 矢量缩略图预览（无 Emoji，纯矢量语义图形）
 */
function buildNoteThumbSVG(note) {
  if (note.type === 'html') {
    const isMath = /数学|函数|平行|压轴|q18|q19|几何/i.test(`${note.title} ${note.relPath || ''}`);
    if (isMath) {
      return `<svg viewBox="0 0 120 160" aria-hidden="true">
        <rect x="0" y="0" width="120" height="22" style="fill:var(--ib-accent-soft)"/>
        <rect x="10" y="9" width="48" height="4" rx="1" style="fill:var(--ib-accent)"/>
        <rect x="10" y="32" width="76" height="5" rx="1" style="fill:var(--ib-text-primary)"/>
        <g style="fill:var(--ib-line-strong)"><rect x="10" y="44" width="98" height="2" rx="1"/><rect x="10" y="50" width="92" height="2" rx="1"/><rect x="10" y="56" width="66" height="2" rx="1"/></g>
        <rect x="10" y="66" width="100" height="26" rx="3" style="fill:none;stroke:var(--ib-line-strong)"/>
        <g style="stroke:var(--ib-line-strong);stroke-width:.8"><path d="M18 138h84M42 100v48"/></g>
        <path d="M24 106Q42 174 60 106" style="fill:none;stroke:#1E4FB8;stroke-width:1.6;stroke-linecap:round"/>
        <path d="M64 70c16-4 40-3 42 5s-28 12-42 9-12-10 0-14z" style="fill:none;stroke:#E0453A;stroke-width:1.2"/>
      </svg>`;
    }
    return `<svg viewBox="0 0 120 160" aria-hidden="true">
      <rect x="0" y="0" width="120" height="22" style="fill:var(--ib-accent-soft)"/>
      <rect x="10" y="9" width="44" height="4" rx="1" style="fill:var(--ib-accent)"/>
      <g style="fill:var(--ib-line-strong)">
        <rect x="10" y="34" width="100" height="2.2" rx="1"/><rect x="10" y="44" width="94" height="2.2" rx="1"/>
        <rect x="10" y="54" width="100" height="2.2" rx="1"/><rect x="10" y="64" width="82" height="2.2" rx="1"/>
        <rect x="10" y="82" width="100" height="40" rx="4" style="fill:none;stroke:var(--ib-line-strong)"/>
      </g>
      <path d="M26 45h42M18 65h36" style="stroke:rgba(255,222,70,.65);stroke-width:6;stroke-linecap:round"/>
    </svg>`;
  }

  if (note.type === 'pdf') {
    return `<svg viewBox="0 0 120 160" aria-hidden="true">
      <rect x="10" y="14" width="58" height="4.5" rx="1" style="fill:var(--ib-text-secondary)"/>
      <g style="fill:var(--ib-line-strong)">
        <rect x="10" y="26" width="46" height="2"/><rect x="10" y="32" width="44" height="2"/><rect x="10" y="38" width="46" height="2"/>
        <rect x="64" y="26" width="46" height="2"/><rect x="64" y="32" width="42" height="2"/><rect x="64" y="38" width="46" height="2"/>
        <rect x="10" y="106" width="100" height="2"/><rect x="10" y="112" width="94" height="2"/><rect x="10" y="118" width="84" height="2"/>
      </g>
      <rect x="26" y="54" width="68" height="38" rx="3" style="fill:none;stroke:var(--ib-line-strong)"/>
      <path d="M20 98c24 2 48-2 68 1" style="fill:none;stroke:#E0453A;stroke-width:1.3;stroke-linecap:round"/>
    </svg>`;
  }

  // 纸张模板缩略图
  if (note.paperTemplate === 'grid' || note.paperTemplate === 'dot') {
    return `<svg viewBox="0 0 120 160" aria-hidden="true">
      <g style="stroke:var(--ib-paper-grid);stroke-width:.7">
        <path d="M0 16h120M0 32h120M0 48h120M0 64h120M0 80h120M0 96h120M0 112h120M0 128h120M0 144h120M16 0v160M32 0v160M48 0v160M64 0v160M80 0v160M96 0v160M112 0v160"/>
      </g>
      <path d="M22 96L94 64" style="stroke:var(--ib-text-primary);stroke-width:1.3;stroke-linecap:round"/>
      <ellipse cx="58" cy="64" rx="28" ry="18" style="fill:rgba(30,120,255,.07);stroke:#1E78FF;stroke-width:1.4"/>
      <path d="M20 122c10-3 18 2 28 0s14-2 22 1" style="fill:none;stroke:#1E4FB8;stroke-width:1.3;stroke-linecap:round"/>
    </svg>`;
  }

  return `<svg viewBox="0 0 120 160" aria-hidden="true">
    <g style="stroke:var(--ib-paper-rule);stroke-width:.8">
      <path d="M0 24h120M0 36h120M0 48h120M0 60h120M0 72h120M0 84h120M0 96h120M0 108h120M0 120h120M0 132h120M0 144h120"/>
    </g>
    <path d="M16 0v160" style="stroke:var(--ib-paper-margin);stroke-width:.8"/>
    <path d="M26 56c10-4 18 3 28-1s16 2 26-1" style="fill:none;stroke:#1E4FB8;stroke-width:1.4;stroke-linecap:round"/>
    <path d="M26 78h66" style="stroke:rgba(255,222,70,.68);stroke-width:7;stroke-linecap:round"/>
    <path d="M26 78c12-3 22 2 34 0s14-2 24 1" style="fill:none;stroke:var(--ib-text-primary);stroke-width:1.3;stroke-linecap:round"/>
    <path d="M26 106c10-2 16 2 26 0" style="fill:none;stroke:var(--ib-text-primary);stroke-width:1.2;stroke-linecap:round"/>
  </svg>`;
}

export class LibraryView {
  constructor(hostEl, callbacks) {
    this.hostEl = hostEl;
    this.cb = callbacks;
    this.state = {
      filter: 'all',        // 'all' | 'recent' | 'unfiled' | 'starred' | 'trash' | 'subject:<id>'
      searchQuery: '',
      sortBy: 'updatedAt',  // 'updatedAt' | 'createdAt' | 'title'
      viewMode: 'grid',     // 'grid' | 'list'
      selectedNoteId: null,
      scanning: false,
    };
  }

  setScanning(flag) {
    this.state.scanning = flag;
    this.render();
  }

  getFilteredNotes() {
    const { library } = this.cb.getData();
    const { filter, searchQuery, sortBy } = this.state;
    const q = searchQuery.trim().toLowerCase();

    let notes = library.notes.slice();
    if (filter === 'trash') {
      notes = notes.filter((n) => n.trashed);
    } else {
      notes = notes.filter((n) => !n.trashed);
      if (filter === 'recent') {
        const weekAgo = Date.now() - 7 * 86400 * 1000;
        notes = notes.filter((n) => (n.updatedAt || 0) >= weekAgo || n.pinned);
      } else if (filter === 'unfiled') {
        notes = notes.filter((n) => !n.subjectId);
      } else if (filter === 'starred') {
        notes = notes.filter((n) => n.starred);
      } else if (filter.startsWith('subject:')) {
        const sid = filter.slice('subject:'.length);
        notes = notes.filter((n) => n.subjectId === sid);
      }
    }

    if (q) {
      notes = notes.filter((n) =>
        `${n.title} ${n.relPath || ''} ${n.courseUrl || ''}`.toLowerCase().includes(q)
      );
    }

    notes.sort((a, b) => {
      // 置顶的 scratch 交互课件始终优先排前（非搜索非名称排序时）
      if (sortBy === 'updatedAt' && Boolean(a.pinned) !== Boolean(b.pinned)) {
        return a.pinned ? -1 : 1;
      }
      if (sortBy === 'title') {
        return String(a.title || '').localeCompare(String(b.title || ''), 'zh-CN');
      }
      if (sortBy === 'createdAt') {
        return (b.createdAt || 0) - (a.createdAt || 0);
      }
      return (b.updatedAt || 0) - (a.updatedAt || 0);
    });

    return notes;
  }

  render() {
    const { library, settings, serverInfo } = this.cb.getData();
    const activeNotes = library.notes.filter((n) => !n.trashed);
    const trashCount = library.notes.filter((n) => n.trashed).length;
    const weekAgo = Date.now() - 7 * 86400 * 1000;
    const recentCount = activeNotes.filter((n) => (n.updatedAt || 0) >= weekAgo || n.pinned).length;
    const unfiledCount = activeNotes.filter((n) => !n.subjectId).length;
    const starredCount = activeNotes.filter((n) => n.starred).length;

    const subjectMap = new Map(library.subjects.map((s) => [s.id, s]));
    const filtered = this.getFilteredNotes();

    const headingTitle = (() => {
      switch (this.state.filter) {
        case 'all': return '全部笔记与课件';
        case 'recent': return '最近使用';
        case 'unfiled': return '未分类';
        case 'starred': return '收藏夹';
        case 'trash': return '废纸篓';
        default: {
          if (this.state.filter.startsWith('subject:')) {
            const sub = subjectMap.get(this.state.filter.slice(8));
            return sub ? sub.name : '主题';
          }
          return '全部笔记';
        }
      }
    })();

    const sortLabels = { updatedAt: '修改日期', createdAt: '创建日期', title: '名称排序' };

    const dividersHTML = library.dividers.map((div) => {
      const subs = library.subjects.filter((s) => s.dividerId === div.id);
      return `
        <div class="ib-divider-head ${div.collapsed ? 'is-collapsed' : ''}" data-divider-toggle="${escapeHTML(div.id)}">
          ${icon('chevron-down')}
          <span style="overflow:hidden;text-overflow:ellipsis;white-space:nowrap">${escapeHTML(div.name)}</span>
          <span class="studio-divider-actions">
            <button type="button" class="studio-mini-btn" data-add-subject="${escapeHTML(div.id)}" title="新建主题">${icon('plus')}</button>
            <button type="button" class="studio-mini-btn" data-edit-divider="${escapeHTML(div.id)}" title="重命名/删除分隔线">${icon('more')}</button>
          </span>
        </div>
        ${div.collapsed ? '' : subs.map((sub) => {
          const count = activeNotes.filter((n) => n.subjectId === sub.id).length;
          const isAct = this.state.filter === `subject:${sub.id}`;
          return `
            <div class="ib-nav-item ${isAct ? 'is-active' : ''}" data-filter="subject:${escapeHTML(sub.id)}">
              <i class="ib-subject__dot" style="--c:${escapeHTML(sub.color)}"></i>
              <span style="overflow:hidden;text-overflow:ellipsis;white-space:nowrap">${escapeHTML(sub.name)}</span>
              <span class="ib-nav-item__count">${count}</span>
              <span class="studio-subject-actions">
                <button type="button" class="studio-mini-btn" data-edit-subject="${escapeHTML(sub.id)}" title="编辑主题">${icon('more')}</button>
              </span>
            </div>
          `;
        }).join('')}
      `;
    }).join('');

    const badgeInfo = (type) => {
      if (type === 'html') return { cls: 'ib-type-badge--html', text: 'HTML' };
      if (type === 'pdf') return { cls: 'ib-type-badge--pdf', text: 'PDF' };
      return { cls: 'ib-type-badge--paper', text: '纸张' };
    };

    const renderNoteGrid = (list) => `
      <div class="ib-note-grid">
        ${list.map((note) => {
          const sub = subjectMap.get(note.subjectId);
          const badge = badgeInfo(note.type);
          const isSelected = note.id === this.state.selectedNoteId;
          const isPushable = note.type === 'html' || note.type === 'pdf';
          return `
            <div class="ib-note-card ${isSelected ? 'is-selected' : ''}" data-open-note="${escapeHTML(note.id)}">
              <div class="ib-note-card__thumb">
                ${buildNoteThumbSVG(note)}
                ${note.pinned ? '<span class="studio-note-card-pin">推荐课件</span>' : ''}
                <span class="ib-type-badge ${badge.cls}">${badge.text}</span>
                <div class="studio-note-card-actions">
                  <span></span>
                  <button type="button" class="studio-card-btn ${note.starred ? 'is-starred' : ''}" data-star-note="${escapeHTML(note.id)}" title="${note.starred ? '取消收藏' : '加入收藏'}">
                    ${icon('star')}
                  </button>
                </div>
                <div class="studio-card-quickbar">
                  ${!note.trashed && isPushable ? `
                    <button type="button" class="studio-card-btn is-pinned-visible" data-push-note="${escapeHTML(note.id)}" title="一键推送到 iPad">
                      ${icon('lan-push')}
                    </button>` : ''}
                  ${note.trashed ? `
                    <button type="button" class="studio-card-btn is-pinned-visible" data-restore-note="${escapeHTML(note.id)}" title="还原笔记">
                      ${icon('undo')}
                    </button>
                    <button type="button" class="studio-card-btn is-pinned-visible" data-purge-note="${escapeHTML(note.id)}" title="永久删除">
                      ${icon('trash')}
                    </button>` : `
                    <button type="button" class="studio-card-btn is-pinned-visible" data-trash-note="${escapeHTML(note.id)}" title="移入废纸篓">
                      ${icon('trash')}
                    </button>`}
                </div>
              </div>
              <div class="ib-note-card__title" title="${escapeHTML(note.title)}">${escapeHTML(note.title)}</div>
              <div class="ib-note-card__meta">
                <i class="ib-subject__dot" style="--c:${escapeHTML(sub?.color || '#9AA3AE')}"></i>
                <span>${escapeHTML(sub?.name || '未分类')} · ${formatRelativeTime(note.updatedAt)}</span>
              </div>
            </div>
          `;
        }).join('')}
      </div>
    `;

    const renderNoteList = (list) => `
      <div class="ib-note-list">
        <div class="ib-note-row ib-note-row--head studio-list-row">
          <span></span><span>名称</span><span>主题</span><span>类型</span><span>修改日期</span><span style="text-align:right">操作 / 大小</span>
        </div>
        ${list.map((note) => {
          const sub = subjectMap.get(note.subjectId);
          const badge = badgeInfo(note.type);
          const isPushable = note.type === 'html' || note.type === 'pdf';
          return `
            <div class="ib-note-row studio-list-row ${note.id === this.state.selectedNoteId ? 'is-selected' : ''}" data-open-note="${escapeHTML(note.id)}">
              <span class="ib-note-row__thumb">${buildNoteThumbSVG(note)}</span>
              <span class="ib-note-row__title" title="${escapeHTML(note.title)}">${escapeHTML(note.title)}</span>
              <span class="ib-note-row__subject"><i class="ib-subject__dot" style="--c:${escapeHTML(sub?.color || '#9AA3AE')}"></i>${escapeHTML(sub?.name || '未分类')}</span>
              <span><span class="ib-type-badge ib-type-badge--inline ${badge.cls}">${badge.text}</span></span>
              <span class="ib-note-row__muted">${formatRelativeTime(note.updatedAt)}</span>
              <span class="studio-list-ops">
                <span class="ib-note-row__muted" style="font-size:11px;margin-right:4px">${note.sizeLabel || formatBytes(note.size)}</span>
                <button type="button" class="studio-mini-btn" data-star-note="${escapeHTML(note.id)}" title="收藏" style="${note.starred ? 'color:var(--ib-warning)' : ''}">${icon('star')}</button>
                ${!note.trashed && isPushable ? `<button type="button" class="studio-mini-btn" data-push-note="${escapeHTML(note.id)}" title="推送到 iPad">${icon('lan-push')}</button>` : ''}
                ${note.trashed
                  ? `<button type="button" class="studio-mini-btn" data-restore-note="${escapeHTML(note.id)}" title="还原">${icon('undo')}</button>`
                  : `<button type="button" class="studio-mini-btn" data-trash-note="${escapeHTML(note.id)}" title="删除">${icon('trash')}</button>`}
              </span>
            </div>
          `;
        }).join('')}
      </div>
    `;

    // 分组展示（仅全部/最近且按修改时间排序时分组：推荐与本机交互课件 / 纸张与其它笔记）
    let contentMarkup = '';
    if (filtered.length === 0) {
      contentMarkup = `
        <div class="studio-empty-state">
          <h3>${this.state.filter === 'trash' ? '废纸篓为空' : '未找到匹配的笔记或课件'}</h3>
          <p>${this.state.searchQuery ? '尝试更换搜索关键词，或清空搜索框。' : '你可以新建纸张笔记、导入本地 HTML / PDF / ZIP 课件，或一键扫描本机 scratch 教学课件。'}</p>
          <div class="studio-empty-actions">
            <button type="button" class="ib-btn ib-btn--primary" id="empty-new-paper">${icon('plus', 'ib-icon--xs')}新建纸张笔记</button>
            <button type="button" class="ib-btn" id="empty-scan-btn">${icon('folder-divider', 'ib-icon--xs')}扫描本机课件</button>
            <button type="button" class="ib-btn" id="empty-import-btn">${icon('import', 'ib-icon--xs')}导入 / 打开 URL</button>
          </div>
        </div>
      `;
    } else if (this.state.viewMode === 'list') {
      contentMarkup = renderNoteList(filtered);
    } else if (this.state.filter === 'all' && !this.state.searchQuery && this.state.sortBy === 'updatedAt') {
      const courseNotes = filtered.filter((n) => n.type === 'html' || n.type === 'pdf');
      const paperNotes = filtered.filter((n) => n.type === 'paper');
      if (courseNotes.length > 0) {
        contentMarkup += `<div class="ib-lib-sub">互动 HTML / PDF 课件（${courseNotes.length} 份）</div>${renderNoteGrid(courseNotes)}`;
      }
      if (paperNotes.length > 0) {
        contentMarkup += `<div class="ib-lib-sub">手写纸张笔记（${paperNotes.length} 份）</div>${renderNoteGrid(paperNotes)}`;
      }
    } else {
      contentMarkup = renderNoteGrid(filtered);
    }

    this.hostEl.innerHTML = `
      <div class="ib-library">
        <aside class="ib-sidebar" aria-label="书架侧栏">
          <div class="ib-sidebar__brand">
            <b>墨页 Studio</b>
            <button type="button" class="ib-icon-btn" id="lib-theme-btn" title="切换深浅色主题" style="margin-left:auto;width:30px;height:30px">
              ${icon(settings.theme === 'dark' ? 'ai-spark' : 'hover', 'ib-icon--sm')}
            </button>
            <button type="button" class="ib-icon-btn" id="lib-settings-btn" title="设置" style="width:30px;height:30px">
              ${icon('settings', 'ib-icon--sm')}
            </button>
          </div>

          <button type="button" class="ib-nav-item ${this.state.filter === 'all' ? 'is-active' : ''}" data-filter="all">${icon('note')}<span>全部笔记</span><span class="ib-nav-item__count">${activeNotes.length}</span></button>
          <button type="button" class="ib-nav-item ${this.state.filter === 'recent' ? 'is-active' : ''}" data-filter="recent">${icon('clock')}<span>最近</span><span class="ib-nav-item__count">${recentCount}</span></button>
          <button type="button" class="ib-nav-item ${this.state.filter === 'unfiled' ? 'is-active' : ''}" data-filter="unfiled">${icon('tray')}<span>未分类</span><span class="ib-nav-item__count">${unfiledCount}</span></button>
          <button type="button" class="ib-nav-item ${this.state.filter === 'starred' ? 'is-active' : ''}" data-filter="starred">${icon('star')}<span>收藏</span><span class="ib-nav-item__count">${starredCount}</span></button>
          <button type="button" class="ib-nav-item ${this.state.filter === 'trash' ? 'is-active' : ''}" data-filter="trash">${icon('trash')}<span>废纸篓</span><span class="ib-nav-item__count">${trashCount}</span></button>

          ${dividersHTML}

          <button type="button" class="ib-btn ib-btn--ghost ib-btn--sm" id="lib-new-divider" style="margin-top:10px;justify-content:flex-start">
            ${icon('plus', 'ib-icon--xs')}新建分隔线
          </button>

          <div class="studio-sidebar-footer">
            <div class="studio-sidebar-lan-row">
              <span class="ib-lan-chip">Studio 就绪</span>
              <span class="ib-mono" style="font-size:10.5px;overflow:hidden;text-overflow:ellipsis">${serverInfo ? `${serverInfo.host}:${serverInfo.port}` : '本地模式'}</span>
            </div>
          </div>
        </aside>

        <main class="ib-lib-main">
          <div class="ib-lib-topbar">
            <div class="ib-search">
              ${icon('search')}
              <input type="search" id="lib-search-input" value="${escapeHTML(this.state.searchQuery)}" placeholder="搜索笔记与课件" />
              <kbd>⌘ F</kbd>
            </div>
            <span class="ib-spacer"></span>

            <button type="button" class="ib-btn ib-btn--ghost" id="lib-sort-btn" title="切换排序方式">
              ${icon('sort')}<span>${sortLabels[this.state.sortBy]}</span>
            </button>

            <div class="ib-seg" role="group" aria-label="视图切换">
              <button type="button" class="ib-seg__item ${this.state.viewMode === 'grid' ? 'is-active' : ''}" data-view="grid" style="padding:0 8px" title="网格视图">${icon('grid-view')}</button>
              <button type="button" class="ib-seg__item ${this.state.viewMode === 'list' ? 'is-active' : ''}" data-view="list" style="padding:0 8px" title="列表视图">${icon('list-view')}</button>
            </div>

            <span class="ib-tsep"></span>

            <button type="button" class="ib-btn" id="lib-scan-btn" ${this.state.scanning ? 'disabled' : ''}>
              ${icon('folder-divider')}<span>${this.state.scanning ? '扫描中…' : '扫描本机课件'}</span>
            </button>
            <button type="button" class="ib-btn" id="lib-push-btn" title="推送课件到 iPad">
              ${icon('lan-push')}<span>推送到 iPad</span>
            </button>
            <button type="button" class="ib-btn" id="lib-import-btn">
              ${icon('import')}<span>导入 / URL</span>
            </button>
            <button type="button" class="ib-btn ib-btn--primary" id="lib-new-note-btn">
              ${icon('plus')}<span>新建纸张笔记</span>
            </button>
          </div>

          <div class="studio-lib-scroll">
            <div class="ib-lib-head">
              <h1>${escapeHTML(headingTitle)}</h1>
              <span>${filtered.length} 份</span>
              ${this.state.filter === 'trash' && trashCount > 0 ? `<button type="button" class="ib-btn ib-btn--sm" id="lib-empty-trash" style="margin-left:auto;color:var(--ib-danger)">清空废纸篓</button>` : ''}
            </div>
            ${contentMarkup}
          </div>
        </main>
      </div>
    `;

    this.bindEvents();
  }

  bindEvents() {
    const root = this.hostEl;

    // 侧栏导航筛选
    root.querySelectorAll('[data-filter]').forEach((el) => {
      el.addEventListener('click', (e) => {
        if (e.target.closest('.studio-subject-actions')) return;
        this.state.filter = el.dataset.filter;
        this.render();
      });
    });

    // 分隔线折叠与编辑
    root.querySelectorAll('[data-divider-toggle]').forEach((el) => {
      el.addEventListener('click', (e) => {
        if (e.target.closest('.studio-divider-actions')) return;
        this.cb.onToggleDivider(el.dataset.dividerToggle);
      });
    });
    root.querySelectorAll('[data-add-subject]').forEach((btn) => {
      btn.addEventListener('click', (e) => {
        e.stopPropagation();
        this.cb.onAddSubject(btn.dataset.addSubject);
      });
    });
    root.querySelectorAll('[data-edit-divider]').forEach((btn) => {
      btn.addEventListener('click', (e) => {
        e.stopPropagation();
        this.cb.onEditDivider(btn.dataset.editDivider);
      });
    });
    root.querySelectorAll('[data-edit-subject]').forEach((btn) => {
      btn.addEventListener('click', (e) => {
        e.stopPropagation();
        this.cb.onEditSubject(btn.dataset.editSubject);
      });
    });
    root.querySelector('#lib-new-divider')?.addEventListener('click', () => this.cb.onAddDivider());

    // 主题与设置
    root.querySelector('#lib-theme-btn')?.addEventListener('click', () => this.cb.onToggleTheme());
    root.querySelector('#lib-settings-btn')?.addEventListener('click', () => this.cb.onOpenSettings());

    // 搜索（保持输入焦点）
    const searchInput = root.querySelector('#lib-search-input');
    searchInput?.addEventListener('input', (e) => {
      const pos = e.target.selectionStart;
      this.state.searchQuery = e.target.value;
      this.render();
      const fresh = this.hostEl.querySelector('#lib-search-input');
      if (fresh) {
        fresh.focus();
        fresh.setSelectionRange(pos, pos);
      }
    });

    // 排序循环切换
    root.querySelector('#lib-sort-btn')?.addEventListener('click', () => {
      const order = ['updatedAt', 'createdAt', 'title'];
      const nextIdx = (order.indexOf(this.state.sortBy) + 1) % order.length;
      this.state.sortBy = order[nextIdx];
      this.render();
    });

    // 网格 / 列表切换
    root.querySelectorAll('[data-view]').forEach((btn) => {
      btn.addEventListener('click', () => {
        this.state.viewMode = btn.dataset.view;
        this.render();
      });
    });

    // 顶栏主操作按钮
    root.querySelector('#lib-scan-btn')?.addEventListener('click', () => this.cb.onScanCourses(true));
    root.querySelector('#lib-import-btn')?.addEventListener('click', () => this.cb.onOpenImport());
    root.querySelector('#lib-new-note-btn')?.addEventListener('click', () => {
      const defaultSub = this.state.filter.startsWith('subject:') ? this.state.filter.slice(8) : '';
      this.cb.onOpenNewPaper(defaultSub);
    });
    root.querySelector('#lib-push-btn')?.addEventListener('click', () => {
      const { library } = this.cb.getData();
      const targetNote =
        library.notes.find((n) => n.id === this.state.selectedNoteId && (n.type === 'html' || n.type === 'pdf')) ||
        library.notes.find((n) => !n.trashed && (n.type === 'html' || n.type === 'pdf'));
      this.cb.onPushNote(targetNote || null);
    });

    // 空状态快捷入口
    root.querySelector('#empty-new-paper')?.addEventListener('click', () => this.cb.onOpenNewPaper(''));
    root.querySelector('#empty-scan-btn')?.addEventListener('click', () => this.cb.onScanCourses(true));
    root.querySelector('#empty-import-btn')?.addEventListener('click', () => this.cb.onOpenImport());
    root.querySelector('#lib-empty-trash')?.addEventListener('click', () => this.cb.onEmptyTrash());

    // 笔记卡片/行交互
    root.querySelectorAll('[data-open-note]').forEach((el) => {
      el.addEventListener('click', (e) => {
        if (e.target.closest('button')) return;
        const noteId = el.dataset.openNote;
        this.state.selectedNoteId = noteId;
        this.cb.onOpenNote(noteId);
      });
    });
    root.querySelectorAll('[data-star-note]').forEach((btn) => {
      btn.addEventListener('click', (e) => {
        e.stopPropagation();
        this.cb.onToggleStar(btn.dataset.starNote);
      });
    });
    root.querySelectorAll('[data-push-note]').forEach((btn) => {
      btn.addEventListener('click', (e) => {
        e.stopPropagation();
        const { library } = this.cb.getData();
        const note = library.notes.find((n) => n.id === btn.dataset.pushNote);
        if (note) this.cb.onPushNote(note);
      });
    });
    root.querySelectorAll('[data-trash-note]').forEach((btn) => {
      btn.addEventListener('click', (e) => {
        e.stopPropagation();
        this.cb.onTrashNote(btn.dataset.trashNote, true);
      });
    });
    root.querySelectorAll('[data-restore-note]').forEach((btn) => {
      btn.addEventListener('click', (e) => {
        e.stopPropagation();
        this.cb.onTrashNote(btn.dataset.restoreNote, false);
      });
    });
    root.querySelectorAll('[data-purge-note]').forEach((btn) => {
      btn.addEventListener('click', (e) => {
        e.stopPropagation();
        this.cb.onPurgeNote(btn.dataset.purgeNote);
      });
    });
  }
}
