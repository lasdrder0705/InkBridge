/*!
 * InkBridge IDE-style HTML Project Folder Tree & Sessions Drawer.
 * Ported from DSH Go 9a2c6fe1 sessions_drawer.dart and adapted for
 * 1 HTML = 1 Project Folder (each owning its dedicated multi-chat group).
 */
import { $, el, btn, icon } from '../ui.js';

export const HTML_SORT_STORAGE_KEY = 'inkbridge.htmlProjects.sort.v1';
export const HTML_SORT_OPTIONS = [
  { id: 'recentModified', label: '最近修改', shortLabel: '排序' },
  { id: 'recentActive', label: '最近对话活跃', shortLabel: '最近活跃' },
  { id: 'nameAsc', label: '名称 A → Z', shortLabel: '名称 A→Z' },
  { id: 'nameDesc', label: '名称 Z → A', shortLabel: '名称 Z→A' },
  { id: 'chatCountDesc', label: '对话数量', shortLabel: '对话数量' }
];

const zhNaturalCollator = typeof Intl !== 'undefined' && typeof Intl.Collator === 'function'
  ? new Intl.Collator('zh-Hans-CN', { numeric: true, sensitivity: 'base' })
  : null;

function toTimestamp(value) {
  const num = Number(value);
  return Number.isFinite(num) && num > 0 ? num : 0;
}

function compareNaturalTitle(a, b) {
  const ta = String(a?.title || '');
  const tb = String(b?.title || '');
  return zhNaturalCollator
    ? zhNaturalCollator.compare(ta, tb)
    : ta.localeCompare(tb, 'zh-Hans-CN', { numeric: true, sensitivity: 'base' });
}

export function normalizeHtmlSortMode(mode) {
  return HTML_SORT_OPTIONS.some(opt => opt.id === mode) ? mode : 'recentModified';
}

function readStoredHtmlSortMode() {
  try {
    return normalizeHtmlSortMode(globalThis.localStorage?.getItem(HTML_SORT_STORAGE_KEY));
  } catch {
    return 'recentModified';
  }
}

function writeStoredHtmlSortMode(mode) {
  try {
    globalThis.localStorage?.setItem(HTML_SORT_STORAGE_KEY, normalizeHtmlSortMode(mode));
  } catch {}
}

export function sortHtmlFolderNodes(nodes, mode = 'recentModified') {
  const activeMode = normalizeHtmlSortMode(mode);
  const indexed = nodes.map((node, index) => ({ node, index }));
  indexed.sort((a, b) => {
    const na = a.node, nb = b.node;
    let diff = 0;
    switch (activeMode) {
      case 'recentActive':
        diff = Number(!!nb.hasRunning) - Number(!!na.hasRunning);
        if (!diff) diff = (nb.latestChatAt || 0) - (na.latestChatAt || 0);
        if (!diff) diff = (nb.modifiedAt || 0) - (na.modifiedAt || 0);
        if (!diff) diff = compareNaturalTitle(na, nb);
        break;
      case 'nameAsc':
        diff = compareNaturalTitle(na, nb);
        if (!diff) diff = (nb.modifiedAt || 0) - (na.modifiedAt || 0);
        break;
      case 'nameDesc':
        diff = compareNaturalTitle(nb, na);
        if (!diff) diff = (nb.modifiedAt || 0) - (na.modifiedAt || 0);
        break;
      case 'chatCountDesc':
        diff = (nb.chatCount || 0) - (na.chatCount || 0);
        if (!diff) diff = (nb.latestChatAt || 0) - (na.latestChatAt || 0);
        if (!diff) diff = (nb.modifiedAt || 0) - (na.modifiedAt || 0);
        if (!diff) diff = compareNaturalTitle(na, nb);
        break;
      case 'recentModified':
      default:
        diff = (nb.modifiedAt || 0) - (na.modifiedAt || 0);
        if (!diff) diff = (nb.latestChatAt || 0) - (na.latestChatAt || 0);
        break;
    }
    return diff || (a.index - b.index);
  });
  return indexed.map(item => item.node);
}

function period(time) {
  const today = new Date();
  today.setHours(0, 0, 0, 0);
  const date = new Date(today);
  if (time >= today) return '今天';
  date.setDate(date.getDate() - 1);
  if (time >= date) return '昨天';
  today.setDate(today.getDate() - (today.getDay() + 6) % 7);
  return time >= today ? '本周' : '更早';
}

function isSubstantiveChat(chat, running) {
  if (running) return true;
  if (chat.items?.length) return true;
  return !!(chat.pinned || chat.archived || chat.customName || (chat.name && chat.name !== '新对话'));
}

function resolveFolderTitle(folder, owner) {
  const candidates = [
    folder?.title,
    folder?.entryFileName,
    owner?.name,
    folder?.projectName
  ];
  for (const raw of candidates) {
    const cleaned = String(raw ?? '').trim().replace(/\.html?$/i, '').trim();
    if (cleaned) return cleaned;
  }
  return '未命名课件';
}

export function sessionsDrawer({
  jump,
  manage,
  manageExternal,
  selectConversation,
  selectProject,
  listProjects,
  listConversations,
  listWorkspaceFolders = null,
  openShelfFolder = null,
  newChatInFolder = null,
  createDraft = null,
  hasLibraryFolders = () => false,
  isLinked = () => false,
  noteContext = () => null,
  unsavedOwners = new Map()
}) {
  let scope = 'all';
  let htmlSortMode = readStoredHtmlSortMode();
  let sortMenuOpen = false;
  let sortWrapEl = null;
  let snapshot, entries = [], diskChats = [], folderData = null;
  let serial = 0, projectID, signature = '', loaded = false;
  const linkedMap = new Map();
  const projectMetaMap = new Map();
  const expandedFolders = new Set();
  const collapsedByUser = new Set();
  const search = $('chat-filter'), chats = $('recent-chats'), list = $('recent-projects');
  const filters = [...document.querySelectorAll('.chat-filters button')];
  const refresh = () => render(true);

  function collectLiveOwners(book, jobs) {
    const liveOwners = new Map([[book.id, book]]);
    for (const job of jobs.values()) {
      if (job.owner && !liveOwners.has(job.owner.id)) liveOwners.set(job.owner.id, job.owner);
    }
    for (const owner of unsavedOwners.values()) {
      if (owner && !liveOwners.has(owner.id)) liveOwners.set(owner.id, owner);
    }
    return liveOwners;
  }

  function matchesChatScope(c, { running, pending, query }) {
    if (scope === 'archived') return !!c.archived;
    if (c.archived && !running && !query) return false;
    if (scope === 'running' && !running) return false;
    if (scope === 'pending' && !pending) return false;
    if (scope === 'unread' && !c.unread) return false;
    return true;
  }

  function matchesChatQuery(c, { kind, folderTitle, entryFileName, subjectName, query }) {
    if (!query) return true;
    const inTitle = (c.name || '').toLowerCase().includes(query);
    const inFolder = (folderTitle || '').toLowerCase().includes(query);
    const inFile = (entryFileName || '').toLowerCase().includes(query);
    const inSubject = (subjectName || '').toLowerCase().includes(query);
    const inBody = kind === 'live'
      ? !!c.items?.some(i => i.text?.toLowerCase().includes(query))
      : (c.snippet || '').toLowerCase().includes(query);
    return inTitle || inFolder || inFile || inSubject || inBody;
  }

  function buildChatRow({ kind, chat: c, owner, projectID: pid, projectName, linked, notebookID, canDeleteProject, showFileMeta, jobs, book }) {
    const running = jobs.has(c.id);
    const selected = owner === book && book.workspace.activeChat === c.id;
    const pending = kind === 'live'
      ? (!!owner.pending && (owner.pending.chatID === c.id || (!owner.pending.chatID && selected)))
      : !!c.pending;
    const row = el('div', 'drawer-row' + (selected ? ' selected' : ''));
    const openRow = () => {
      if (kind === 'live') {
        if (c.archived && owner === book) return manage(c);
        return jump(owner, c.id);
      }
      if (c.archived && manageExternal) {
        return manageExternal({ kind, chat: c, owner, projectID: pid, projectName, linked, notebook: notebookID, canDeleteProject });
      }
      if (notebookID && hasLibraryFolders() && openShelfFolder) return openShelfFolder(notebookID, c.id);
      return selectConversation ? selectConversation(pid, c.id) : selectProject(pid);
    };
    const keyBtn = btn('', openRow, 'sidebar-item chat-tag');
    keyBtn.append(el('span', 'chat-row-title', c.name || '新对话'));
    if (showFileMeta) {
      const meta = el('span', 'chat-row-meta');
      meta.append(el('span', 'chat-row-file', projectName));
      if (linked) meta.append(el('span', 'chat-linked-pill', '已放入笔记'));
      keyBtn.append(meta);
    } else if (c.archived || c.pinned) {
      const meta = el('span', 'chat-row-meta');
      if (c.pinned) meta.append(el('span', 'chat-linked-pill', '置顶'));
      if (c.archived) meta.append(el('span', 'chat-linked-pill', '已归档'));
      keyBtn.append(meta);
    }
    keyBtn.title = (c.name || '新对话') + ' · ' + projectName + (running ? ' · 运行中' : '');
    keyBtn.dataset.chat = c.id;
    keyBtn.dataset.project = pid || '';
    if (notebookID) keyBtn.dataset.notebook = notebookID;
    keyBtn.setAttribute('aria-current', String(selected));
    if (running || pending || c.unread) keyBtn.classList.add(running ? 'running' : pending ? 'pending' : 'unread');
    row.append(keyBtn);
    const externalItem = { kind, chat: c, owner, projectID: pid, projectName, linked, notebook: notebookID, canDeleteProject };
    const openMenu = owner === book ? () => manage(c) : manageExternal ? () => manageExternal(externalItem) : null;
    if (openMenu) {
      const more = btn('', openMenu, 'row-more', 'dots');
      more.setAttribute('aria-label', '管理「' + (c.name || '新对话') + '」');
      keyBtn.oncontextmenu = e => { e.preventDefault(); openMenu(); };
      row.append(more);
    }
    return row;
  }

  function renderFolderTree(book, jobs, query) {
    const liveOwners = collectLiveOwners(book, jobs);
    const ctx = noteContext();
    const activeNotebookID = ctx?.notebookID || book.notebookID || null;
    const htmlFolders = Array.isArray(folderData?.htmlFolders) ? folderData.htmlFolders : [];
    const stagingFolders = Array.isArray(folderData?.stagingFolders) ? folderData.stagingFolders : [];
    const matchedLiveIDs = new Set();

    function findLiveOwner(folder) {
      if (folder.projectID && liveOwners.has(folder.projectID)) {
        matchedLiveIDs.add(folder.projectID);
        return liveOwners.get(folder.projectID);
      }
      if (folder.notebookID) {
        for (const owner of liveOwners.values()) {
          const ownerNb = owner.notebookID || (isLinked(owner) ? activeNotebookID : null);
          if (ownerNb && ownerNb === folder.notebookID) {
            matchedLiveIDs.add(owner.id);
            return owner;
          }
        }
      }
      return null;
    }

    function normalizeFolderNode(folder, kind) {
      const owner = findLiveOwner(folder);
      const isActive = kind === 'shelfHTML'
        ? !!(owner === book || (activeNotebookID && folder.notebookID === activeNotebookID && linkedToActiveBook(book, activeNotebookID)))
        : owner === book;
      const folderKey = kind === 'shelfHTML' ? 'html:' + folder.notebookID : 'staging:' + (folder.projectID || owner?.id || '');
      const title = resolveFolderTitle(folder, owner);
      const rawEntry = String(owner?.name || folder.entryFileName || '').trim();
      const projectName = rawEntry || (title + '.html');
      const rawChats = owner
        ? (owner.workspace?.chats || []).map(c => ({
            kind: 'live',
            chat: c,
            owner,
            projectID: owner.id,
            projectName,
            linked: kind === 'shelfHTML',
            notebookID: folder.notebookID || null,
            canDeleteProject: kind === 'staging' && owner !== book && !Array.from(jobs.values()).some(j => j.owner === owner)
          }))
        : (Array.isArray(folder.chats) ? folder.chats : []).map(c => ({
            kind: 'disk',
            chat: c,
            owner: null,
            projectID: folder.projectID,
            projectName,
            linked: kind === 'shelfHTML',
            notebookID: folder.notebookID || null,
            canDeleteProject: kind === 'staging' && folder.canDeleteProject !== false
          }));
      rawChats.sort((a, b) => Number(!!b.chat.pinned) - Number(!!a.chat.pinned) || (b.chat.updatedAt || 0) - (a.chat.updatedAt || 0));
      const hasRunning = rawChats.some(item => jobs.has(item.chat.id));
      const hasPending = owner ? (!!owner.pending || owner.buffer != null) : !!folder.hasPendingEdits;
      const latestChatAt = rawChats.reduce((max, item) => {
        const ts = toTimestamp(item.chat?.updatedAt);
        return ts > max ? ts : max;
      }, 0);
      const modifiedAt = Math.max(toTimestamp(folder.updatedAt), toTimestamp(folder.noteModifiedAt));
      const chatCount = rawChats.length > 0 ? rawChats.length : Math.max(0, Number(folder.chatCount) || 0);
      return {
        kind,
        key: folderKey,
        folder,
        owner,
        isActive,
        title,
        entryFileName: projectName,
        subjectName: folder.subjectName || '',
        notebookID: folder.notebookID || null,
        projectID: owner?.id || folder.projectID || null,
        materialized: !!(owner || folder.materialized),
        lockedByOtherWindow: !!folder.lockedByOtherWindow && !owner,
        hasRunning,
        hasPending,
        modifiedAt,
        latestChatAt,
        chatCount,
        allChats: rawChats
      };
    }

    function linkedToActiveBook(b, nbID) {
      return !!(nbID && (isLinked(b) || b.notebookID === nbID));
    }

    const htmlNodes = sortHtmlFolderNodes(
      htmlFolders.map(f => normalizeFolderNode(f, 'shelfHTML')),
      htmlSortMode
    );
    const stagingNodes = stagingFolders.map(f => normalizeFolderNode(f, 'staging'));

    // Ensure any live non-linked owner (e.g. untouched blank draft or unsaved draft) appears under staging
    for (const owner of liveOwners.values()) {
      if (matchedLiveIDs.has(owner.id)) continue;
      if (isLinked(owner) && activeNotebookID) continue;
      stagingNodes.unshift(normalizeFolderNode({
        kind: 'staging',
        projectID: owner.id,
        materialized: true,
        title: owner.name.replace(/\.html?$/i, ''),
        entryFileName: owner.name,
        updatedAt: Date.now(),
        hasPendingEdits: !!(owner.pending || owner.buffer != null),
        canDeleteProject: owner !== book,
        chats: []
      }, 'staging'));
    }

    const content = document.createDocumentFragment();
    let totalRendered = 0;
    sortWrapEl = null;

    function renderSection(headingText, nodes, sectionKind) {
      const section = el('section', 'folder-section');
      const head = el('div', 'folder-section-head');
      head.append(el('h3', '', headingText));
      if (sectionKind === 'html') {
        const currentOption = HTML_SORT_OPTIONS.find(opt => opt.id === htmlSortMode) || HTML_SORT_OPTIONS[0];
        const wrap = el('div', 'folder-sort-wrap' + (sortMenuOpen ? ' open' : ''));
        const sortBtn = btn(
          currentOption.shortLabel,
          () => {
            sortMenuOpen = !sortMenuOpen;
            render(true);
          },
          'folder-section-action folder-sort-btn' + (htmlSortMode !== 'recentModified' ? ' custom' : ''),
          'sort'
        );
        const caret = el('span', 'folder-sort-caret');
        caret.append(icon('down'));
        sortBtn.append(caret);
        sortBtn.dataset.sortMode = htmlSortMode;
        sortBtn.setAttribute('aria-haspopup', 'menu');
        sortBtn.setAttribute('aria-expanded', String(sortMenuOpen));
        sortBtn.setAttribute('aria-label', '排序方式：' + currentOption.label);
        sortBtn.title = '排序方式：' + currentOption.label;
        wrap.append(sortBtn);

        if (sortMenuOpen) {
          const menu = el('div', 'folder-sort-menu');
          menu.setAttribute('role', 'menu');
          menu.setAttribute('aria-label', 'HTML 项目排序方式');
          for (const opt of HTML_SORT_OPTIONS) {
            const selected = opt.id === htmlSortMode;
            const optBtn = btn(
              '',
              () => {
                htmlSortMode = opt.id;
                writeStoredHtmlSortMode(htmlSortMode);
                sortMenuOpen = false;
                render(true);
              },
              'folder-sort-option' + (selected ? ' selected' : '')
            );
            optBtn.dataset.sortOption = opt.id;
            optBtn.setAttribute('role', 'menuitemradio');
            optBtn.setAttribute('aria-checked', String(selected));
            optBtn.append(el('span', 'folder-sort-option-label', opt.label));
            const mark = el('span', 'folder-sort-check');
            if (selected) mark.append(icon('tick'));
            optBtn.append(mark);
            menu.append(optBtn);
          }
          wrap.append(menu);
        }
        sortWrapEl = wrap;
        head.append(wrap);
      } else if (sectionKind === 'staging' && createDraft) {
        const addBtn = btn('新建草稿', () => createDraft(), 'folder-section-action', 'plus');
        head.append(addBtn);
      }
      section.append(head);

      let visibleFolders = 0;
      for (const node of nodes) {
        const folderMatchedQuery = !query ||
          node.title.toLowerCase().includes(query) ||
          node.entryFileName.toLowerCase().includes(query) ||
          node.subjectName.toLowerCase().includes(query);

        const filteredChats = node.allChats.filter(item => {
          const running = jobs.has(item.chat.id);
          const selected = item.owner === book && book.workspace.activeChat === item.chat.id;
          const pending = item.kind === 'live'
            ? (!!item.owner.pending && (item.owner.pending.chatID === item.chat.id || (!item.owner.pending.chatID && selected)))
            : !!item.chat.pending;
          if (!matchesChatScope(item.chat, { running, pending, query })) return false;
          if (!query) return true;
          return folderMatchedQuery || matchesChatQuery(item.chat, {
            kind: item.kind,
            folderTitle: node.title,
            entryFileName: node.entryFileName,
            subjectName: node.subjectName,
            query
          });
        });

        const hasStrictFilter = scope !== 'all' || !!query;
        if (hasStrictFilter && !filteredChats.length && !(query && folderMatchedQuery && scope === 'all')) {
          continue;
        }

        visibleFolders++;
        totalRendered++;
        if (node.isActive && !collapsedByUser.has(node.key)) expandedFolders.add(node.key);
        const isOpen = !!query || scope !== 'all' || expandedFolders.has(node.key);

        const group = el('div', 'folder-group' + (node.isActive ? ' active' : '') + (isOpen ? ' open' : '') + (sectionKind === 'staging' ? ' staging' : ''));
        group.dataset.folderKey = node.key;
        if (node.notebookID) group.dataset.notebook = node.notebookID;
        if (node.projectID) group.dataset.project = node.projectID;

        const row = el('div', 'folder-row');
        const toggleBtn = btn('', () => {
          if (expandedFolders.has(node.key)) {
            expandedFolders.delete(node.key);
            collapsedByUser.add(node.key);
          } else {
            expandedFolders.add(node.key);
            collapsedByUser.delete(node.key);
          }
          render(true);
        }, 'folder-chevron', 'down');
        toggleBtn.setAttribute('aria-expanded', String(isOpen));
        toggleBtn.setAttribute('aria-label', (isOpen ? '收起' : '展开') + '「' + node.title + '」');

        const openFolderAction = () => {
          expandedFolders.add(node.key);
          collapsedByUser.delete(node.key);
          if (node.kind === 'shelfHTML' && openShelfFolder) {
            return openShelfFolder(node.notebookID, null);
          }
          if (node.owner) return jump(node.owner, node.owner.workspace.activeChat);
          if (node.projectID) return selectProject(node.projectID);
        };
        const folderBtn = btn('', openFolderAction, 'folder-open-btn');
        const glyph = el('span', 'folder-icon');
        glyph.append(icon(node.kind === 'shelfHTML' ? 'folder' : 'document'));
        folderBtn.append(glyph, el('span', 'folder-title', node.title));
        if (node.hasRunning) folderBtn.append(el('span', 'folder-dot running'));
        else if (node.hasPending) folderBtn.append(el('span', 'folder-pill warn', '待同步'));
        if (node.lockedByOtherWindow) folderBtn.append(el('span', 'folder-pill', '他窗'));
        else if (node.allChats.length > 0) folderBtn.append(el('span', 'folder-count', String(node.allChats.length)));
        folderBtn.title = node.title + (node.subjectName ? ' · ' + node.subjectName : '') +
          (node.allChats.length ? ' · ' + node.allChats.length + ' 个对话' : ' · 尚未建对话');

        const addChatAction = () => {
          expandedFolders.add(node.key);
          collapsedByUser.delete(node.key);
          if (newChatInFolder) return newChatInFolder(node);
          return openFolderAction();
        };
        const plusBtn = btn('', addChatAction, 'folder-new-chat', 'plus');
        plusBtn.title = '在「' + node.title + '」中新建对话';
        plusBtn.setAttribute('aria-label', plusBtn.title);

        row.append(toggleBtn, folderBtn, plusBtn);
        group.append(row);

        if (isOpen) {
          const children = el('div', 'folder-children');
          for (const item of filteredChats) {
            children.append(buildChatRow({ ...item, showFileMeta: false, jobs, book }));
          }
          if (!filteredChats.length) {
            if (scope === 'all' && !query) {
              const quickNew = btn('在此文件夹新建对话', addChatAction, 'folder-add-chat', 'plus');
              children.append(quickNew);
            } else {
              children.append(el('div', 'folder-empty-hint', '无匹配对话'));
            }
          }
          group.append(children);
        }
        section.append(group);
      }

      if (visibleFolders > 0 || (sectionKind === 'html' && !query && scope === 'all')) {
        if (!visibleFolders) {
          section.append(el('p', 'drawer-hint', sectionKind === 'html' ? '书架中还没有导入 HTML 课件' : '没有暂存草稿'));
        }
        content.append(section);
      }
    }

    renderSection('我的 HTML 项目', htmlNodes, 'html');
    renderSection('AI 课件暂存', stagingNodes, 'staging');
    if (!totalRendered && (query || scope !== 'all')) {
      content.append(el('p', 'drawer-hint', query ? '没有匹配的 HTML 项目或对话' : '当前筛选下没有对话'));
    }
    chats.replaceChildren(content);
    list.replaceChildren();
  }

  function collectFlatRows(book, jobs) {
    const liveOwners = collectLiveOwners(book, jobs);
    const rows = [];
    for (const owner of liveOwners.values()) {
      const meta = projectMetaMap.get(owner.id) || {};
      const linked = isLinked(owner) || linkedMap.get(owner.id) === true || !!meta.linked;
      const ownerBusy = Array.from(jobs.values()).some(j => j.owner === owner);
      for (const chat of owner.workspace?.chats || []) {
        const running = jobs.has(chat.id);
        if (owner !== book && !isSubstantiveChat(chat, running)) continue;
        rows.push({
          kind: 'live',
          chat,
          owner,
          projectID: owner.id,
          projectName: owner.name,
          linked,
          notebookID: owner.notebookID || meta.notebook || null,
          canDeleteProject: !linked && owner !== book && !ownerBusy
        });
      }
    }
    for (const entry of diskChats) {
      if (!entry?.id || !entry.projectID || liveOwners.has(entry.projectID)) continue;
      const meta = projectMetaMap.get(entry.projectID) || {};
      const linked = !!entry.linked || linkedMap.get(entry.projectID) === true;
      rows.push({
        kind: 'disk',
        chat: entry,
        owner: null,
        projectID: entry.projectID,
        projectName: entry.projectName || '未命名课件.html',
        linked,
        notebookID: entry.notebook || meta.notebook || null,
        canDeleteProject: entry.canDeleteProject !== false && !linked
      });
    }
    return rows;
  }

  function renderFlatList(book, jobs, query) {
    const rows = collectFlatRows(book, jobs);
    rows.sort((a, b) => Number(!!b.chat.pinned) - Number(!!a.chat.pinned) || (b.chat.updatedAt || 0) - (a.chat.updatedAt || 0));
    const content = document.createDocumentFragment();
    let last = '', count = 0;
    for (const item of rows) {
      const { kind, chat: c, owner, projectName } = item;
      const running = jobs.has(c.id);
      const selected = owner === book && book.workspace.activeChat === c.id;
      const pending = kind === 'live'
        ? (!!owner.pending && (owner.pending.chatID === c.id || (!owner.pending.chatID && selected)))
        : !!c.pending;
      if (!matchesChatScope(c, { running, pending, query })) continue;
      if (!matchesChatQuery(c, { kind, folderTitle: projectName, entryFileName: projectName, subjectName: '', query })) continue;
      const heading = c.pinned ? '置顶' : period(c.updatedAt || 0);
      if (heading !== last) content.append(el('h3', 'side-title', heading));
      last = heading; count++;
      content.append(buildChatRow({ ...item, showFileMeta: true, jobs, book }));
    }
    if (!count) content.append(el('p', 'drawer-hint', query ? '没有匹配的对话' : '这里还没有对话'));
    chats.replaceChildren(content);
    list.replaceChildren();
    if (query) {
      for (const r of entries) {
        if (r.id === book.id || !r.name.toLowerCase().includes(query)) continue;
        if (!list.childElementCount) list.append(el('h3', 'side-title', '课件'));
        const item = btn(r.name, () => selectProject(r.id), 'sidebar-item', 'document');
        if (r.linked) item.append(el('span', 'chat-linked-pill', '已放入笔记'));
        list.append(item);
      }
    }
  }

  function render(force = false) {
    if (!snapshot) return;
    const { book, jobs } = snapshot;
    const query = search.value.trim().toLowerCase();
    const useFolderTree = !!(hasLibraryFolders() && listWorkspaceFolders && folderData);
    $('app')?.classList?.toggle('folder-tree-mode', useFolderTree);

    const ctx = noteContext();
    const liveOwners = collectLiveOwners(book, jobs);
    const liveDigest = [...liveOwners.values()].map(o => [
      o.id, o.name, o.notebookID || '', !!o.pending, o.buffer != null,
      (o.workspace?.chats || []).map(c => [c.id, c.name, c.updatedAt, c.items?.length || 0, !!c.pinned, !!c.archived, !!c.unread])
    ]);
    const key = JSON.stringify([
      useFolderTree, liveDigest, book.id, book.workspace.activeChat,
      Array.from(jobs.keys()), query, scope,
      htmlSortMode, sortMenuOpen,
      ctx?.notebookID || '', [...expandedFolders],
      useFolderTree
        ? [(folderData.htmlFolders || []).map(f => [f.notebookID, f.projectID, f.title, f.chatCount, f.hasPendingEdits, f.updatedAt, f.noteModifiedAt]),
           (folderData.stagingFolders || []).map(f => [f.projectID, f.title, f.chatCount, f.hasPendingEdits, f.updatedAt])]
        : [diskChats.map(c => [c.id, c.projectID, c.name, c.updatedAt, !!c.pinned, !!c.archived, !!c.unread]),
           query ? entries.map(e => [e.id, e.name, !!e.linked]) : []]
    ]);
    if (!force && key === signature) return;
    signature = key;

    if (useFolderTree) renderFolderTree(book, jobs, query);
    else renderFlatList(book, jobs, query);
  }

  async function reload() {
    const id = ++serial;
    if (hasLibraryFolders() && listWorkspaceFolders) {
      try {
        const res = await listWorkspaceFolders();
        if (serial !== id) return;
        loaded = true;
        if (res && (Array.isArray(res.htmlFolders) || Array.isArray(res.stagingFolders))) {
          folderData = res;
          render(true);
          return;
        }
      } catch {}
    }
    const [convResult, projResult] = await Promise.allSettled([
      listConversations ? listConversations() : Promise.resolve([]),
      listProjects ? listProjects() : Promise.resolve([])
    ]);
    if (serial !== id) return;
    loaded = true;
    if (projResult.status === 'fulfilled' && Array.isArray(projResult.value)) {
      entries = projResult.value;
      linkedMap.clear();
      projectMetaMap.clear();
      for (const r of entries) {
        linkedMap.set(r.id, !!r.linked);
        projectMetaMap.set(r.id, r);
      }
    }
    if (convResult.status === 'fulfilled' && Array.isArray(convResult.value)) {
      diskChats = convResult.value;
      for (const c of diskChats) {
        if (c.projectID && !linkedMap.has(c.projectID)) linkedMap.set(c.projectID, !!c.linked);
      }
    }
    render(true);
  }

  function seedFolders(initial) {
    if (initial && (Array.isArray(initial.htmlFolders) || Array.isArray(initial.stagingFolders))) {
      folderData = initial;
      loaded = true;
      render(true);
    }
  }

  function reset() {
    search.value = '';
    scope = 'all';
    sortMenuOpen = false;
    for (const b of filters) b.setAttribute('aria-pressed', String(b.dataset.scope === scope));
    refresh();
  }

  function setHtmlSortMode(mode) {
    htmlSortMode = normalizeHtmlSortMode(mode);
    writeStoredHtmlSortMode(htmlSortMode);
    sortMenuOpen = false;
    render(true);
  }

  if (typeof document.addEventListener === 'function') {
    document.addEventListener('pointerdown', e => {
      if (!sortMenuOpen) return;
      if (sortWrapEl && typeof sortWrapEl.contains === 'function' && sortWrapEl.contains(e.target)) return;
      sortMenuOpen = false;
      render(true);
    });
    document.addEventListener('keydown', e => {
      if (!sortMenuOpen || e.key !== 'Escape') return;
      sortMenuOpen = false;
      render(true);
    });
  }

  function update(book, jobs) {
    snapshot = { book, jobs };
    const id = book.id + '/' + book.git.current;
    if (id !== projectID) {
      projectID = id;
      reset();
      reload().catch(() => {});
    } else if (!loaded) {
      render();
      reload().catch(() => {});
    } else render();
  }

  for (const button of filters) button.onclick = () => {
    scope = button.dataset.scope;
    for (const b of filters) b.setAttribute('aria-pressed', String(b === button));
    refresh();
  };
  search.oninput = refresh;
  search.onfocus = () => { reload().catch(() => {}); };
  return {
    update,
    refresh,
    reset,
    reload,
    seedFolders,
    getHtmlSortMode: () => htmlSortMode,
    setHtmlSortMode,
    allFolders: () => []
  };
}
