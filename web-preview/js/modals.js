// =====================================================================
// 墨页 InkBridge · 设置面板、新建笔记、导入/URL、推送 iPad、分隔线/主题弹窗
// 100% 沿用 design/notability-design-system.css 的 .ib-settings / .ib-form-* 组件
// =====================================================================

import {
  AI_PROTOCOL_DEFAULTS,
  DEFAULT_AI_SYSTEM_PROMPT,
  PAPER_COLORS,
  PAPER_TEMPLATES,
  PROJECTION_RATIOS,
  SUBJECT_COLOR_PRESETS,
} from './constants.js';
import { escapeHTML } from './math-format.js';
import { openLocalCoursePath, pushCourseToIPad, uploadCourseFile } from './storage.js';
import { fetchAvailableAIModels, testAIConnection } from './ai-assistant.js';

function icon(id, cls = '') {
  return `<svg class="ib-icon ${cls}"><use href="#${id}"/></svg>`;
}

export function closeModal() {
  const root = document.getElementById('modal-root');
  if (root) root.innerHTML = '';
}

function mountModal(html, { onClose } = {}) {
  const root = document.getElementById('modal-root');
  root.innerHTML = `<div class="studio-modal-backdrop" id="studio-modal-backdrop">${html}</div>`;
  const backdrop = document.getElementById('studio-modal-backdrop');
  const closeHandler = () => {
    closeModal();
    if (onClose) onClose();
  };
  backdrop.addEventListener('click', (e) => {
    if (e.target === backdrop) closeHandler();
  });
  backdrop.querySelectorAll('[data-modal-close]').forEach((btn) => {
    btn.addEventListener('click', closeHandler);
  });
  const esc = (e) => {
    if (e.key === 'Escape') {
      document.removeEventListener('keydown', esc);
      closeHandler();
    }
  };
  document.addEventListener('keydown', esc);
  return backdrop;
}

// ---------- 1. 新建纸张笔记弹窗 ----------

export function openNewPaperNoteModal({ subjects, defaultSubjectId, defaultTemplate, defaultColor, onCreate }) {
  let selectedTemplate = defaultTemplate || 'lined';
  let selectedColor = defaultColor || 'ivory';

  const subjectOpts = [
    `<option value="">未分类</option>`,
    ...subjects.map(
      (s) => `<option value="${escapeHTML(s.id)}" ${s.id === defaultSubjectId ? 'selected' : ''}>${escapeHTML(s.name)}</option>`
    ),
  ].join('');

  const html = `
    <div class="studio-modal" role="dialog" aria-modal="true" aria-label="新建纸张笔记">
      <div class="studio-modal__head">
        <h2>新建纸张笔记</h2>
        <button type="button" class="ib-icon-btn" data-modal-close title="关闭">${icon('close', 'ib-icon--sm')}</button>
      </div>
      <div class="studio-modal__body">
        <div class="ib-form-group">
          <div class="ib-form-row">
            <span class="ib-form-row__label">笔记标题</span>
            <div class="ib-input"><input type="text" id="np-title" value="未命名板书笔记" placeholder="输入笔记名称" /></div>
          </div>
          <div class="ib-form-row">
            <span class="ib-form-row__label">归属主题</span>
            <select class="ib-select" id="np-subject">${subjectOpts}</select>
          </div>
        </div>

        <div>
          <div class="ib-form-title">纸张模板</div>
          <div class="studio-tpl-grid" id="np-tpl-grid">
            ${PAPER_TEMPLATES.map(
              (t) => `
              <button type="button" class="studio-tpl-item ${t.id === selectedTemplate ? 'is-active' : ''}" data-tpl="${t.id}">
                <span class="studio-tpl-preview studio-tpl-preview--${t.id}"></span>
                <span>${t.label}</span>
              </button>`
            ).join('')}
          </div>
        </div>

        <div>
          <div class="ib-form-title">纸张底色</div>
          <div style="display:flex;gap:10px;flex-wrap:wrap" id="np-color-row">
            ${PAPER_COLORS.map(
              (c) => `
              <button type="button" class="ib-btn ib-btn--sm ${c.id === selectedColor ? 'ib-btn--primary' : ''}" data-pcolor="${c.id}">
                <span style="width:12px;height:12px;border-radius:50%;background:${c.hex};border:1px solid rgba(0,0,0,0.2)"></span>
                ${c.name}
              </button>`
            ).join('')}
          </div>
        </div>
      </div>
      <div class="studio-modal__foot">
        <button type="button" class="ib-btn" data-modal-close>取消</button>
        <button type="button" class="ib-btn ib-btn--primary" id="np-submit">${icon('plus', 'ib-icon--xs')}创建并打开</button>
      </div>
    </div>
  `;

  const backdrop = mountModal(html);
  backdrop.querySelectorAll('[data-tpl]').forEach((btn) => {
    btn.addEventListener('click', () => {
      selectedTemplate = btn.dataset.tpl;
      backdrop.querySelectorAll('[data-tpl]').forEach((b) => b.classList.toggle('is-active', b === btn));
    });
  });
  backdrop.querySelectorAll('[data-pcolor]').forEach((btn) => {
    btn.addEventListener('click', () => {
      selectedColor = btn.dataset.pcolor;
      backdrop.querySelectorAll('[data-pcolor]').forEach((b) => b.classList.toggle('ib-btn--primary', b === btn));
    });
  });

  const titleInput = backdrop.querySelector('#np-title');
  titleInput?.focus();
  titleInput?.select();

  backdrop.querySelector('#np-submit').addEventListener('click', () => {
    const title = (titleInput.value || '').trim() || '未命名板书笔记';
    const subjectId = backdrop.querySelector('#np-subject').value || '';
    closeModal();
    onCreate({ title, subjectId, paperTemplate: selectedTemplate, paperColor: selectedColor });
  });
}

// ---------- 2. 导入本机 HTML / PDF / ZIP 或打开路径 / 局域网 URL 弹窗 ----------

export function openImportModal({ subjects, defaultSubjectId, onImported, onOpenUrl, showToast }) {
  let activeTab = 'upload';
  let pickedFile = null;

  const subjectOpts = [
    `<option value="">未分类</option>`,
    ...subjects.map(
      (s) => `<option value="${escapeHTML(s.id)}" ${s.id === defaultSubjectId ? 'selected' : ''}>${escapeHTML(s.name)}</option>`
    ),
  ].join('');

  const html = `
    <div class="studio-modal" role="dialog" aria-modal="true" aria-label="导入课件或打开地址">
      <div class="studio-modal__head">
        <h2>导入课件 / 打开地址</h2>
        <button type="button" class="ib-icon-btn" data-modal-close title="关闭">${icon('close', 'ib-icon--sm')}</button>
      </div>
      <div class="studio-modal__body">
        <div class="ib-seg ib-seg--block" id="imp-tabs">
          <button type="button" class="ib-seg__item is-active" data-tab="upload">上传 HTML / PDF / ZIP</button>
          <button type="button" class="ib-seg__item" data-tab="path">打开本机路径</button>
          <button type="button" class="ib-seg__item" data-tab="url">打开局域网 URL</button>
        </div>

        <div id="imp-pane-upload">
          <div class="studio-dropzone" id="imp-dropzone">
            ${icon('import')}
            <b id="imp-drop-title">点击选择或拖入 .html / .zip / .pdf 文件</b>
            <span id="imp-drop-sub">ZIP 课件包将自动安全解压并注入 InkHTMLBridge.js，支持完整静态资源</span>
            <input type="file" id="imp-file-input" accept=".html,.htm,.pdf,.zip" style="display:none" />
          </div>
        </div>

        <div id="imp-pane-path" style="display:none">
          <div class="ib-form-group">
            <div class="ib-form-row">
              <span class="ib-form-row__label">本机路径</span>
              <div class="ib-input"><input type="text" id="imp-local-path" placeholder="/Users/.../lesson.html 或课件目录" /></div>
            </div>
          </div>
          <div style="margin-top:8px;font-size:12px;color:var(--ib-text-tertiary)">支持单文件 .html / .pdf / .zip 或包含 index.html 的完整目录，由本地服务同源代理并自动注入桥接脚本。</div>
        </div>

        <div id="imp-pane-url" style="display:none">
          <div class="ib-form-group">
            <div class="ib-form-row">
              <span class="ib-form-row__label">课件 URL</span>
              <div class="ib-input"><input type="url" id="imp-lan-url" placeholder="http://192.168.1.20:3000/lesson.html" /></div>
            </div>
          </div>
          <div style="margin-top:8px;font-size:12px;color:var(--ib-text-tertiary)">直接以 iframe 承载局域网开发服务器地址，可叠加自由手写、胶带、激光笔与投屏框预览。</div>
        </div>

        <div class="ib-form-group">
          <div class="ib-form-row">
            <span class="ib-form-row__label">显示标题</span>
            <div class="ib-input"><input type="text" id="imp-title" placeholder="留空自动读取 HTML 标题或文件名" /></div>
          </div>
          <div class="ib-form-row">
            <span class="ib-form-row__label">归属主题</span>
            <select class="ib-select" id="imp-subject">${subjectOpts}</select>
          </div>
        </div>
      </div>
      <div class="studio-modal__foot">
        <button type="button" class="ib-btn" data-modal-close>取消</button>
        <button type="button" class="ib-btn ib-btn--primary" id="imp-submit">导入并打开</button>
      </div>
    </div>
  `;

  const backdrop = mountModal(html);

  const switchTab = (tab) => {
    activeTab = tab;
    backdrop.querySelectorAll('#imp-tabs [data-tab]').forEach((b) => {
      b.classList.toggle('is-active', b.dataset.tab === tab);
    });
    backdrop.querySelector('#imp-pane-upload').style.display = tab === 'upload' ? '' : 'none';
    backdrop.querySelector('#imp-pane-path').style.display = tab === 'path' ? '' : 'none';
    backdrop.querySelector('#imp-pane-url').style.display = tab === 'url' ? '' : 'none';
  };
  backdrop.querySelectorAll('#imp-tabs [data-tab]').forEach((b) => {
    b.addEventListener('click', () => switchTab(b.dataset.tab));
  });

  const dropzone = backdrop.querySelector('#imp-dropzone');
  const fileInput = backdrop.querySelector('#imp-file-input');
  const setFile = (f) => {
    if (!f) return;
    pickedFile = f;
    backdrop.querySelector('#imp-drop-title').textContent = `已选择：${f.name}`;
    backdrop.querySelector('#imp-drop-sub').textContent = `文件大小：${(f.size / 1024).toFixed(1)} KB`;
  };

  dropzone.addEventListener('click', () => fileInput.click());
  fileInput.addEventListener('change', () => setFile(fileInput.files?.[0]));
  dropzone.addEventListener('dragover', (e) => {
    e.preventDefault();
    dropzone.classList.add('is-dragover');
  });
  dropzone.addEventListener('dragleave', () => dropzone.classList.remove('is-dragover'));
  dropzone.addEventListener('drop', (e) => {
    e.preventDefault();
    dropzone.classList.remove('is-dragover');
    setFile(e.dataTransfer?.files?.[0]);
  });

  const submitBtn = backdrop.querySelector('#imp-submit');
  submitBtn.addEventListener('click', async () => {
    const title = backdrop.querySelector('#imp-title').value.trim();
    const subjectId = backdrop.querySelector('#imp-subject').value;
    const subjectObj = subjects.find((s) => s.id === subjectId);
    const subjectName = subjectObj ? subjectObj.name : '';

    submitBtn.disabled = true;
    submitBtn.textContent = '处理中…';
    try {
      if (activeTab === 'upload') {
        if (!pickedFile) throw new Error('请先选择一个 .html / .zip / .pdf 文件。');
        const res = await uploadCourseFile(pickedFile, { title, subject: subjectName });
        closeModal();
        onImported(res.course, subjectId);
      } else if (activeTab === 'path') {
        const rawPath = backdrop.querySelector('#imp-local-path').value.trim();
        if (!rawPath) throw new Error('请输入本机文件或课件目录路径。');
        const res = await openLocalCoursePath(rawPath, { title, subject: subjectName });
        closeModal();
        onImported(res.course, subjectId);
      } else {
        const rawUrl = backdrop.querySelector('#imp-lan-url').value.trim();
        if (!/^https?:\/\/.+/.test(rawUrl)) throw new Error('请输入以 http:// 或 https:// 开头的局域网地址。');
        closeModal();
        onOpenUrl({ url: rawUrl, title: title || rawUrl.replace(/^https?:\/\//, ''), subjectId });
      }
    } catch (err) {
      showToast(err.message || '导入失败', 'error');
      submitBtn.disabled = false;
      submitBtn.textContent = '导入并打开';
    }
  });
}

// ---------- 3. 一键推送到 iPad 弹窗 ----------

export function openPushToIPadModal({ note, defaultTarget, defaultSubject, onSaveTarget, showToast }) {
  const targetVal = defaultTarget || 'http://192.168.1.24:8421';
  const noteTitle = note?.title || '';
  const hasPushableSource = Boolean(note && (note.absPath || note.relPath || note.courseUrl));
  const rawEntrySource = note?.entryRel || note?.relPath || note?.absPath || note?.courseUrl || '';
  const entryName = (() => {
    if (!rawEntrySource) return '';
    const cleaned = String(rawEntrySource).split('?')[0].split('#')[0];
    const parts = cleaned.split(/[\\/]/).filter(Boolean);
    return parts[parts.length - 1] || cleaned;
  })();
  const isHTMLCourse = note?.type !== 'pdf';

  const html = `
    <div class="studio-modal" role="dialog" aria-modal="true" aria-label="一键推送到 iPad">
      <div class="studio-modal__head">
        <h2>一键推送到 iPad</h2>
        <button type="button" class="ib-icon-btn" data-modal-close title="关闭">${icon('close', 'ib-icon--sm')}</button>
      </div>
      <div class="studio-modal__body">
        <div class="ib-form-group">
          <div class="ib-form-row">
            <span class="ib-form-row__label">iPad 接收地址</span>
            <div style="display:flex;gap:8px;align-items:center">
              <div class="ib-input" style="flex:1"><input type="url" id="push-target" value="${escapeHTML(targetVal)}" placeholder="http://192.168.x.x:8421" /></div>
              <button type="button" class="ib-btn ib-btn--sm" id="push-check-btn">检测连通</button>
            </div>
          </div>
          <div class="ib-form-row">
            <span class="ib-form-row__label">待推送课件</span>
            <div style="display:flex;flex-direction:column;gap:4px">
              <div style="font-size:13px;color:var(--ib-text-primary);font-weight:500">${escapeHTML(noteTitle || '请先在书架选择或打开一份 HTML/PDF 课件')}</div>
              ${entryName ? `<div style="font-size:11.5px;color:var(--ib-text-tertiary)">精确入口文件：<code id="push-entry" class="ib-mono" style="color:var(--ib-accent)">${escapeHTML((isHTMLCourse && note?.entryRel) || entryName)}</code></div>` : ''}
            </div>
          </div>
          <div class="ib-form-row">
            <span class="ib-form-row__label">iPad 归属主题</span>
            <div class="ib-input"><input type="text" id="push-subject" value="${escapeHTML(defaultSubject || '数学')}" placeholder="数学" /></div>
          </div>
          ${isHTMLCourse ? `
            <div class="ib-form-row">
              <span class="ib-form-row__label">打包范围</span>
              <div style="display:flex;flex-direction:column;gap:8px">
                <label style="display:flex;align-items:flex-start;gap:8px;font-size:12.5px;color:var(--ib-text-primary);cursor:pointer;line-height:1.45">
                  <input type="checkbox" id="push-bundle-dir" checked style="margin-top:2px" />
                  <span>仅打包当前入口 HTML 及其引用的本地 JS / CSS / 图片与视频（自动写入入口清单，不含同目录无关文件）</span>
                </label>
                <label style="display:flex;align-items:flex-start;gap:8px;font-size:12px;color:var(--ib-text-tertiary);cursor:pointer;line-height:1.45;padding-left:20px">
                  <input type="checkbox" id="push-include-all-dir" style="margin-top:2px" />
                  <span>改为打包所在目录全部文件（仅用于动态加载未静态引用的整目录课件）</span>
                </label>
              </div>
            </div>
          ` : ''}
        </div>
        <div id="push-status-box" style="font-size:12.5px;color:var(--ib-text-secondary);min-height:20px;"></div>
      </div>
      <div class="studio-modal__foot">
        <button type="button" class="ib-btn" data-modal-close>关闭</button>
        <button type="button" class="ib-btn ib-btn--primary" id="push-send-btn" ${hasPushableSource ? '' : 'disabled'}>${icon('lan-push', 'ib-icon--xs')}立即推送到 iPad</button>
      </div>
    </div>
  `;

  const backdrop = mountModal(html);
  const statusBox = backdrop.querySelector('#push-status-box');
  const targetInput = backdrop.querySelector('#push-target');
  const bundleDirCb = backdrop.querySelector('#push-bundle-dir');
  const includeAllCb = backdrop.querySelector('#push-include-all-dir');

  bundleDirCb?.addEventListener('change', () => {
    const entryLabel = backdrop.querySelector('#push-entry');
    if (entryLabel) entryLabel.textContent = (bundleDirCb.checked && note?.entryRel) || entryName;
    if (!bundleDirCb.checked && includeAllCb) {
      includeAllCb.checked = false;
      includeAllCb.disabled = true;
    } else if (includeAllCb) {
      includeAllCb.disabled = false;
    }
  });

  backdrop.querySelector('#push-check-btn').addEventListener('click', async () => {
    const target = targetInput.value.trim();
    if (!target) return;
    onSaveTarget(target);
    statusBox.style.color = 'var(--ib-text-secondary)';
    statusBox.textContent = '正在探测 iPad 局域网接收服务…';
    try {
      const res = await pushCourseToIPad({ target, checkOnly: true, timeout: 8 });
      const info = res.info || res;
      const deviceName = info.deviceName || info.appName || info.name || 'iPad 墨页';
      statusBox.style.color = 'var(--ib-success)';
      statusBox.textContent = `已连接：${deviceName}（延迟 ${res.latencyMs ?? '—'} ms）`;
    } catch (err) {
      statusBox.style.color = 'var(--ib-danger)';
      statusBox.textContent = `未连通：${err.message}`;
    }
  });

  backdrop.querySelector('#push-send-btn').addEventListener('click', async () => {
    const target = targetInput.value.trim();
    const subject = backdrop.querySelector('#push-subject').value.trim();
    const bundleDir = bundleDirCb ? bundleDirCb.checked : false;
    const includeAllDirFiles = includeAllCb ? (bundleDir && includeAllCb.checked) : false;
    if (!target) {
      showToast('请先填写 iPad 局域网接收地址', 'error');
      return;
    }
    onSaveTarget(target);
    const btn = backdrop.querySelector('#push-send-btn');
    btn.disabled = true;
    btn.textContent = '推送中…';
    statusBox.style.color = 'var(--ib-text-secondary)';
    statusBox.textContent = '正在打包并传输至 iPad…';
    try {
      const res = await pushCourseToIPad({
        target,
        courseId: note.courseId || undefined,
        coursePath: note.absPath || note.relPath || note.courseUrl,
        entry: (bundleDir && note.entryRel) || entryName || undefined,
        title: note.title,
        subject,
        bundleDir,
        includeAllDirFiles,
        timeout: 45,
      });
      statusBox.style.color = 'var(--ib-success)';
      statusBox.textContent = res.message || `已成功推送「${note.title}」到 iPad。`;
      showToast(`已成功推送「${note.title}」到 iPad`, 'success');
    } catch (err) {
      statusBox.style.color = 'var(--ib-danger)';
      statusBox.textContent = `推送失败：${err.message}`;
      showToast(err.message || '推送失败', 'error');
    } finally {
      btn.disabled = false;
      btn.innerHTML = `${icon('lan-push', 'ib-icon--xs')}立即推送到 iPad`;
    }
  });
}

// ---------- 4. 分隔线 / 主题 新建与编辑弹窗 ----------

export function openCategoryModal({ mode, item = null, dividers = [], onSave, onDelete }) {
  const isDivider = mode === 'divider';
  const isEdit = Boolean(item);
  let chosenColor = item?.color || SUBJECT_COLOR_PRESETS[0].hex;

  const heading = isDivider
    ? (isEdit ? '编辑分隔线' : '新建分隔线')
    : (isEdit ? '编辑主题' : '新建主题');

  const html = `
    <div class="studio-modal" role="dialog" aria-modal="true" aria-label="${heading}">
      <div class="studio-modal__head">
        <h2>${heading}</h2>
        <button type="button" class="ib-icon-btn" data-modal-close title="关闭">${icon('close', 'ib-icon--sm')}</button>
      </div>
      <div class="studio-modal__body">
        <div class="ib-form-group">
          <div class="ib-form-row">
            <span class="ib-form-row__label">名称</span>
            <div class="ib-input"><input type="text" id="cat-name" value="${escapeHTML(item?.name || '')}" placeholder="${isDivider ? '例如：高二 · 期末冲刺' : '例如：解析几何'}" /></div>
          </div>
          ${!isDivider ? `
          <div class="ib-form-row">
            <span class="ib-form-row__label">所属分隔线</span>
            <select class="ib-select" id="cat-divider">
              ${dividers.map((d) => `<option value="${escapeHTML(d.id)}" ${d.id === item?.dividerId ? 'selected' : ''}>${escapeHTML(d.name)}</option>`).join('')}
            </select>
          </div>
          <div class="ib-form-row">
            <span class="ib-form-row__label">主题色标</span>
            <div style="display:flex;align-items:center;gap:8px;flex-wrap:wrap" id="cat-colors">
              ${SUBJECT_COLOR_PRESETS.map(
                (c) => `<button type="button" class="ib-swatch ${c.hex === chosenColor ? 'is-active' : ''}" style="--c:${c.hex}" data-c="${c.hex}" title="${c.name}"></button>`
              ).join('')}
              <label class="studio-colorwheel-wrap" title="自定义颜色">
                <i class="ib-colorwheel"></i>
                <input type="color" id="cat-custom-color" value="${escapeHTML(chosenColor)}" />
              </label>
            </div>
          </div>` : ''}
        </div>
      </div>
      <div class="studio-modal__foot">
        ${isEdit && onDelete ? `<button type="button" class="ib-btn" style="margin-right:auto;color:var(--ib-danger)" id="cat-delete">删除</button>` : ''}
        <button type="button" class="ib-btn" data-modal-close>取消</button>
        <button type="button" class="ib-btn ib-btn--primary" id="cat-save">保存</button>
      </div>
    </div>
  `;

  const backdrop = mountModal(html);
  const nameInput = backdrop.querySelector('#cat-name');
  nameInput.focus();

  if (!isDivider) {
    const swatches = backdrop.querySelectorAll('#cat-colors [data-c]');
    swatches.forEach((sw) => {
      sw.addEventListener('click', () => {
        chosenColor = sw.dataset.c;
        swatches.forEach((x) => x.classList.toggle('is-active', x === sw));
        backdrop.querySelector('#cat-custom-color').value = chosenColor;
      });
    });
    backdrop.querySelector('#cat-custom-color').addEventListener('input', (e) => {
      chosenColor = e.target.value;
      swatches.forEach((x) => x.classList.remove('is-active'));
    });
  }

  backdrop.querySelector('#cat-save').addEventListener('click', () => {
    const name = nameInput.value.trim();
    if (!name) return;
    const dividerId = !isDivider ? backdrop.querySelector('#cat-divider').value : undefined;
    closeModal();
    onSave({ name, color: chosenColor, dividerId });
  });

  backdrop.querySelector('#cat-delete')?.addEventListener('click', () => {
    closeModal();
    onDelete();
  });
}

// ---------- 5. 完整设置面板（1:1 复刻 ui-reference.html 的 .ib-settings 双栏） ----------

export function openSettingsModal({
  settings,
  initialTab = 'ai',
  serverInfo = null,
  activeNote = null,
  onUpdateSettings,
  onOpenProjector,
  onRunMockAI,
  showToast,
}) {
  let currentTab = initialTab;
  let showApiKey = false;
  let aiConnStatus = null;
  let aiModelsState = {
    loading: false,
    models: [],
    error: '',
    filter: '',
    lastSignature: '',
  };
  let autoDiscoverTimer = null;

  function renderModelPickerHTML() {
    if (aiModelsState.loading) {
      return `
        <div class="studio-model-picker">
          <div class="studio-model-picker__head">
            <span>正在向服务商搜索可用模型…</span>
          </div>
        </div>
      `;
    }
    if (aiModelsState.error) {
      return `
        <div class="studio-model-picker">
          <div class="studio-model-picker__head">
            <span style="color:var(--ib-danger)">${escapeHTML(aiModelsState.error)}</span>
          </div>
        </div>
      `;
    }
    if (!aiModelsState.models || aiModelsState.models.length === 0) {
      return '';
    }
    const q = (aiModelsState.filter || '').trim().toLowerCase();
    const list = q
      ? aiModelsState.models.filter((m) =>
          String(m.id || '').toLowerCase().includes(q) ||
          String(m.displayName || '').toLowerCase().includes(q)
        )
      : aiModelsState.models;
    const shown = list.slice(0, 60);
    return `
      <div class="studio-model-picker">
        <div class="studio-model-picker__head">
          <span>已发现 ${aiModelsState.models.length} 个模型${q ? `（匹配 ${list.length}）` : ''}，点选即填入</span>
          ${aiModelsState.models.length > 8 ? `
            <input type="text" id="ai-model-filter" class="studio-model-picker__filter" value="${escapeHTML(aiModelsState.filter)}" placeholder="筛选模型…" />
          ` : ''}
        </div>
        <div class="studio-model-picker__list">
          ${shown.length > 0 ? shown.map((m) => {
            const active = settings.ai.model === m.id;
            const title = m.displayName && m.displayName !== m.id ? `${m.displayName} (${m.id})` : m.id;
            return `<button type="button" class="studio-model-chip ${active ? 'is-active' : ''}" data-pick-model="${escapeHTML(m.id)}" title="${escapeHTML(title)}">${escapeHTML(m.id)}</button>`;
          }).join('') : '<span style="font-size:11px;color:var(--ib-text-tertiary);padding:2px 4px">无匹配模型，可直接手动输入模型 ID</span>'}
        </div>
      </div>
    `;
  }

  function refreshModelPickerDOM(root) {
    if (!root) return;
    const host = root.querySelector('#ai-model-picker-host');
    if (!host) return;
    host.innerHTML = renderModelPickerHTML();
    const filterInp = host.querySelector('#ai-model-filter');
    if (filterInp) {
      filterInp.addEventListener('input', (e) => {
        const pos = e.target.selectionStart;
        aiModelsState.filter = e.target.value;
        refreshModelPickerDOM(root);
        const nextInp = root.querySelector('#ai-model-filter');
        if (nextInp) {
          nextInp.focus();
          if (typeof pos === 'number') nextInp.setSelectionRange(pos, pos);
        }
      });
    }
    host.querySelectorAll('[data-pick-model]').forEach((chip) => {
      chip.addEventListener('click', () => {
        const picked = chip.dataset.pickModel;
        settings.ai.model = picked;
        const modelInp = root.querySelector('#ai-model');
        if (modelInp) modelInp.value = picked;
        onUpdateSettings(settings);
        refreshModelPickerDOM(root);
        showToast(`已选用模型：${picked}`, 'success');
      });
    });
  }

  async function discoverModels(root, { silent = false } = {}) {
    const ai = settings.ai;
    const base = (ai.baseURL || '').trim();
    const key = (ai.apiKey || '').trim();
    if (!base) {
      if (!silent) {
        aiModelsState = { ...aiModelsState, loading: false, error: '请先填写 Base URL' };
        refreshModelPickerDOM(root);
      }
      return;
    }
    if (ai.protocol !== 'ollamaLocal' && !key) {
      if (!silent) {
        aiModelsState = { ...aiModelsState, loading: false, error: '请先填写 API Key 以查询可用模型' };
        refreshModelPickerDOM(root);
      }
      return;
    }
    const sig = `${ai.protocol}|${base}|${key}`;
    if (silent && sig === aiModelsState.lastSignature && aiModelsState.models.length > 0) {
      return;
    }
    aiModelsState = { ...aiModelsState, loading: true, error: '', lastSignature: sig };
    refreshModelPickerDOM(root);
    const discBtn = root?.querySelector('#ai-discover-btn');
    if (discBtn) {
      discBtn.disabled = true;
      discBtn.textContent = '搜索中…';
    }
    try {
      const res = await fetchAvailableAIModels(ai);
      if (sig !== `${settings.ai.protocol}|${(settings.ai.baseURL || '').trim()}|${(settings.ai.apiKey || '').trim()}`) {
        return;
      }
      aiModelsState = {
        ...aiModelsState,
        loading: false,
        models: res.models || [],
        error: (res.models && res.models.length > 0) ? '' : '服务端未返回模型列表，可手动填写模型名称',
      };
    } catch (err) {
      aiModelsState = {
        ...aiModelsState,
        loading: false,
        models: [],
        error: silent ? '' : (err?.message || '模型列表获取失败，请检查 Base URL 与 API Key'),
      };
    } finally {
      if (discBtn) {
        discBtn.disabled = false;
        discBtn.textContent = '搜索模型';
      }
      refreshModelPickerDOM(root);
    }
  }

  function scheduleAutoDiscover(root) {
    if (autoDiscoverTimer) clearTimeout(autoDiscoverTimer);
    const ai = settings.ai;
    const base = (ai.baseURL || '').trim();
    const key = (ai.apiKey || '').trim();
    if (!/^https?:\/\//i.test(base)) return;
    if (ai.protocol !== 'ollamaLocal' && key.length < 6) return;
    autoDiscoverTimer = setTimeout(() => {
      discoverModels(root, { silent: true });
    }, 550);
  }

  const tabs = [
    { id: 'general', label: '通用', icon: 'settings' },
    { id: 'writing', label: '书写', icon: 'pen' },
    { id: 'ai', label: 'AI 助手', icon: 'ai-spark' },
    { id: 'pencil', label: 'Apple Pencil', icon: 'squeeze' },
    { id: 'projection', label: '投屏', icon: 'projector' },
    { id: 'lan', label: '局域网传输', icon: 'lan-push' },
  ];

  function renderBody() {
    const s = settings;
    if (currentTab === 'general') {
      return `
        <div>
          <div class="ib-form-title">外观与主题</div>
          <div class="ib-form-group">
            <div class="ib-form-row">
              <span class="ib-form-row__label">界面主题</span>
              <div class="ib-seg ib-seg--block">
                <button type="button" class="ib-seg__item ${s.theme === 'light' ? 'is-active' : ''}" data-set-theme="light">浅色纸墨</button>
                <button type="button" class="ib-seg__item ${s.theme === 'dark' ? 'is-active' : ''}" data-set-theme="dark">深色护眼</button>
              </div>
            </div>
            <div class="ib-form-row">
              <span class="ib-form-row__label">Mac 鼠标分流</span>
              <div class="ib-seg ib-seg--block">
                <button type="button" class="ib-seg__item ${s.inputMode === 'pen' ? 'is-active' : ''}" data-set-input="pen">模拟 Apple Pencil 书写</button>
                <button type="button" class="ib-seg__item ${s.inputMode === 'web' ? 'is-active' : ''}" data-set-input="web">模拟手指操控网页</button>
              </div>
            </div>
          </div>
        </div>
        <div>
          <div class="ib-form-title">默认纸张</div>
          <div class="ib-form-group">
            <div class="ib-form-row">
              <span class="ib-form-row__label">默认纸张模板</span>
              <select class="ib-select" id="set-def-tpl">
                ${PAPER_TEMPLATES.map((t) => `<option value="${t.id}" ${s.defaultPaperTemplate === t.id ? 'selected' : ''}>${t.label}</option>`).join('')}
              </select>
            </div>
            <div class="ib-form-row">
              <span class="ib-form-row__label">默认纸张底色</span>
              <select class="ib-select" id="set-def-color">
                ${PAPER_COLORS.map((c) => `<option value="${c.id}" ${s.defaultPaperColor === c.id ? 'selected' : ''}>${c.name}</option>`).join('')}
              </select>
            </div>
          </div>
        </div>
      `;
    }

    if (currentTab === 'writing') {
      return `
        <div>
          <div class="ib-form-title">手写与图形识别</div>
          <div class="ib-form-group">
            <div class="ib-form-row">
              <span class="ib-form-row__label">停顿图形吸附</span>
              <div style="display:flex;align-items:center;justify-content:space-between;gap:12px">
                <span style="font-size:12px;color:var(--ib-text-tertiary)">画完停顿 0.45 s 自动吸附为直线、圆、矩形、三角形或箭头</span>
                <button type="button" class="ib-switch ${s.holdToSnap ? 'is-on' : ''}" id="set-snap-toggle" aria-pressed="${s.holdToSnap}"></button>
              </div>
            </div>
            <div class="ib-form-row">
              <span class="ib-form-row__label">悬停笔尖预览</span>
              <div style="display:flex;align-items:center;justify-content:space-between;gap:12px">
                <span style="font-size:12px;color:var(--ib-text-tertiary)">画布移动光标时显示实时笔宽与颜色圆环</span>
                <button type="button" class="ib-switch ${s.showHoverPreview ? 'is-on' : ''}" id="set-hover-toggle" aria-pressed="${s.showHoverPreview}"></button>
              </div>
            </div>
          </div>
        </div>
      `;
    }

    if (currentTab === 'ai') {
      const ai = s.ai;
      const pct = Math.round(((ai.pauseSeconds - 0.6) / (4.0 - 0.6)) * 100);
      return `
        <div>
          <div class="ib-form-title">AI 视觉模型服务（经 /api/ai-proxy 安全透传，零 CORS 限制）</div>
          <div class="ib-form-group">
            <div class="ib-form-row">
              <span class="ib-form-row__label">接入协议</span>
              <div class="ib-seg ib-seg--block">
                ${Object.entries(AI_PROTOCOL_DEFAULTS).map(
                  ([key, meta]) => `<button type="button" class="ib-seg__item ${ai.protocol === key ? 'is-active' : ''}" data-ai-proto="${key}">${meta.label}</button>`
                ).join('')}
              </div>
            </div>
            <div class="ib-form-row">
              <span class="ib-form-row__label">Base URL</span>
              <div class="ib-input">
                <input type="url" id="ai-base-url" value="${escapeHTML(ai.baseURL)}" placeholder="https://api.openai.com/v1" />
                ${aiConnStatus ? `<span class="${aiConnStatus.ok ? 'ib-status-ok' : ''}" style="${aiConnStatus.ok ? '' : 'color:var(--ib-danger);font-size:11px'}">${aiConnStatus.ok ? icon('check') : ''}${escapeHTML(aiConnStatus.badge)}</span>` : ''}
              </div>
            </div>
            <div class="ib-form-row">
              <span class="ib-form-row__label">API Key</span>
              <div class="ib-input">
                <input type="${showApiKey ? 'text' : 'password'}" id="ai-api-key" value="${escapeHTML(ai.apiKey)}" placeholder="sk-..." autocomplete="off" />
                <button type="button" class="ib-input__end" id="ai-key-vis" style="font-size:11.5px;cursor:pointer">${showApiKey ? '隐藏' : '显示'}</button>
              </div>
            </div>
            <div class="ib-form-row" style="align-items:start;padding-top:10px;padding-bottom:10px">
              <span class="ib-form-row__label" style="padding-top:7px">Model</span>
              <div style="display:flex;flex-direction:column;gap:6px;min-width:0">
                <div style="display:flex;gap:6px;align-items:center">
                  <div class="ib-input" style="flex:1"><input type="text" id="ai-model" value="${escapeHTML(ai.model)}" placeholder="gpt-4o / gemini-2.5-flash" /></div>
                  <button type="button" class="ib-btn ib-btn--sm" id="ai-discover-btn">搜索模型</button>
                  <button type="button" class="ib-btn ib-btn--sm" id="ai-test-btn">测试连接</button>
                </div>
                <div id="ai-model-picker-host">${renderModelPickerHTML()}</div>
              </div>
            </div>
            <div class="ib-form-row">
              <span class="ib-form-row__label">默认回复风格</span>
              <div class="ib-seg ib-seg--block">
                <button type="button" class="ib-seg__item ${(ai.taskMode || 'concise') === 'concise' ? 'is-active' : ''}" data-ai-taskmode="concise">极简直出</button>
                <button type="button" class="ib-seg__item ${ai.taskMode === 'plotOnly' ? 'is-active' : ''}" data-ai-taskmode="plotOnly">仅画图</button>
                <button type="button" class="ib-seg__item ${ai.taskMode === 'detailed' ? 'is-active' : ''}" data-ai-taskmode="detailed">分步详解</button>
              </div>
            </div>
            <div class="ib-form-row">
              <span class="ib-form-row__label">触发策略</span>
              <div class="ib-seg ib-seg--block">
                <button type="button" class="ib-seg__item ${ai.triggerMode === 'auto' ? 'is-active' : ''}" data-ai-trig="auto">停笔倒计时自动识别</button>
                <button type="button" class="ib-seg__item ${ai.triggerMode === 'manual' ? 'is-active' : ''}" data-ai-trig="manual">仅手动确认发送</button>
              </div>
            </div>
            <div class="ib-form-row">
              <span class="ib-form-row__label">停顿等待</span>
              <div style="display:flex;align-items:center">
                <div class="ib-slider" style="--v:${pct}%;margin-left:0">
                  <div class="ib-slider__track"><i class="ib-slider__fill"></i><i class="ib-slider__thumb"></i></div>
                  <input type="range" id="ai-pause-slider" min="0.6" max="4.0" step="0.1" value="${ai.pauseSeconds}" />
                </div>
                <span class="ib-slider__value" id="ai-pause-val">${ai.pauseSeconds.toFixed(1)} s</span>
              </div>
            </div>
            <div class="ib-form-row">
              <span class="ib-form-row__label">系统提示词</span>
              <div class="ib-input ib-input--textarea">
                <textarea id="ai-sys-prompt">${escapeHTML(ai.systemPrompt || DEFAULT_AI_SYSTEM_PROMPT)}</textarea>
              </div>
            </div>
          </div>
          <div style="display:flex;align-items:center;justify-content:space-between;margin-top:10px;gap:8px">
            <span id="ai-test-detail" style="font-size:12px;color:var(--ib-text-tertiary)">${aiConnStatus ? escapeHTML(aiConnStatus.detail) : '支持本地离线 KaTeX 与 function-plot 渲染，未填 Key 亦可运行离线演示。'}</span>
            <div style="display:flex;gap:6px;flex:none">
              <button type="button" class="ib-btn ib-btn--sm ib-btn--ghost" id="ai-reset-prompt">重置提示词</button>
              ${onRunMockAI ? `<button type="button" class="ib-btn ib-btn--sm ib-btn--primary" id="ai-mock-btn">${icon('ai-spark', 'ib-icon--xs')}离线演示测试</button>` : ''}
            </div>
          </div>
        </div>
      `;
    }

    if (currentTab === 'pencil') {
      const pg = s.pencilGestures;
      return `
        <div>
          <div class="ib-form-title">Apple Pencil Pro 键位映射（Mac 同步快捷键模拟）</div>
          <div class="ib-form-group">
            <div class="ib-keymap">
              <span class="ib-keymap__glyph">${icon('squeeze')}</span>
              <span><div class="ib-keymap__name">轻捏（Squeeze · Mac 快捷键 Q / 右键）</div><div class="ib-keymap__hint">在笔尖悬停坐标处弹出</div></span>
              <select class="ib-select" data-pg="squeeze">
                <option value="radial" ${pg.squeeze === 'radial' ? 'selected' : ''}>环形工具盘</option>
                <option value="eraser" ${pg.squeeze === 'eraser' ? 'selected' : ''}>切换橡皮</option>
                <option value="laser" ${pg.squeeze === 'laser' ? 'selected' : ''}>激光笔</option>
                <option value="ai" ${pg.squeeze === 'ai' ? 'selected' : ''}>开关 AI 助手</option>
                <option value="undo" ${pg.squeeze === 'undo' ? 'selected' : ''}>撤销上一笔</option>
              </select>
            </div>
            <div class="ib-keymap">
              <span class="ib-keymap__glyph">${icon('double-tap')}</span>
              <span><div class="ib-keymap__name">双击（Double-Tap · Mac 快捷键 E）</div><div class="ib-keymap__hint">笔身下端轻点两次</div></span>
              <select class="ib-select" data-pg="doubleTap">
                <option value="eraser" ${pg.doubleTap === 'eraser' ? 'selected' : ''}>切换橡皮</option>
                <option value="lastTool" ${pg.doubleTap === 'lastTool' ? 'selected' : ''}>切换上一工具</option>
                <option value="lasso" ${pg.doubleTap === 'lasso' ? 'selected' : ''}>切换套索</option>
                <option value="radial" ${pg.doubleTap === 'radial' ? 'selected' : ''}>弹出环形工具盘</option>
              </select>
            </div>
            <div class="ib-keymap">
              <span class="ib-keymap__glyph">${icon('barrel-roll')}</span>
              <span><div class="ib-keymap__name">笔身旋转（Barrel Roll）</div><div class="ib-keymap__hint">读取 PointerEvent.twist 控制芦苇/荧光笔尖角</div></span>
              <select class="ib-select" data-pg="barrelRoll">
                <option value="nibAngle" ${pg.barrelRoll === 'nibAngle' ? 'selected' : ''}>笔尖角度</option>
                <option value="off" ${pg.barrelRoll === 'off' ? 'selected' : ''}>关闭</option>
              </select>
            </div>
            <div class="ib-keymap">
              <span class="ib-keymap__glyph">${icon('hover')}</span>
              <span><div class="ib-keymap__name">悬停预览（Hover）</div><div class="ib-keymap__hint">笔尖靠近屏幕时实时预览笔触</div></span>
              <select class="ib-select" data-pg="hover">
                <option value="preview" ${pg.hover === 'preview' ? 'selected' : ''}>笔迹预览</option>
                <option value="off" ${pg.hover === 'off' ? 'selected' : ''}>关闭</option>
              </select>
            </div>
          </div>
        </div>
      `;
    }

    if (currentTab === 'projection') {
      const pr = s.projection;
      return `
        <div>
          <div class="ib-form-title">外接投屏比例对齐（Projection Aspect Alignment）</div>
          <div class="ib-form-group">
            <div class="ib-form-row">
              <span class="ib-form-row__label">目标投影比例</span>
              <select class="ib-select" id="proj-ratio-sel">
                ${PROJECTION_RATIOS.map((r) => `<option value="${r.id}" ${pr.ratioId === r.id ? 'selected' : ''}>${r.label}（${r.res}）</option>`).join('')}
              </select>
            </div>
            ${pr.ratioId === 'custom' ? `
            <div class="ib-form-row">
              <span class="ib-form-row__label">自定义宽高比</span>
              <div style="display:flex;gap:8px;align-items:center">
                <div class="ib-input" style="width:88px"><input type="number" id="proj-cw" min="1" max="50" value="${pr.customW}" /></div>
                <span>:</span>
                <div class="ib-input" style="width:88px"><input type="number" id="proj-ch" min="1" max="50" value="${pr.customH}" /></div>
              </div>
            </div>` : ''}
            <div class="ib-form-row">
              <span class="ib-form-row__label">画面对齐模式</span>
              <div class="ib-seg ib-seg--block">
                <button type="button" class="ib-seg__item ${pr.alignMode === 'fitToProjectorAspect' ? 'is-active' : ''}" data-proj-align="fitToProjectorAspect">贴合投影比例</button>
                <button type="button" class="ib-seg__item ${pr.alignMode === 'fullPage' ? 'is-active' : ''}" data-proj-align="fullPage">全页展示</button>
              </div>
            </div>
            <div class="ib-form-row">
              <span class="ib-form-row__label">显示对齐虚线框</span>
              <div style="display:flex;align-items:center;justify-content:space-between">
                <span style="font-size:12px;color:var(--ib-text-tertiary)">在主编辑画面上标注投影仪实际裁剪边界</span>
                <button type="button" class="ib-switch ${pr.showFrame ? 'is-on' : ''}" id="proj-frame-toggle"></button>
              </div>
            </div>
            <div class="ib-form-row">
              <span class="ib-form-row__label">框外柔和压暗</span>
              <div style="display:flex;align-items:center;justify-content:space-between">
                <span style="font-size:12px;color:var(--ib-text-tertiary)">高亮投屏可视区，区外仅微弱遮罩</span>
                <button type="button" class="ib-switch ${pr.dimOutside ? 'is-on' : ''}" id="proj-dim-toggle"></button>
              </div>
            </div>
          </div>
          ${onOpenProjector ? `
          <div style="margin-top:12px;display:flex;justify-content:flex-end">
            <button type="button" class="ib-btn ib-btn--primary" id="proj-open-win-btn">${icon('projector', 'ib-icon--xs')}打开独立纯净投屏预览窗口</button>
          </div>` : ''}
        </div>
      `;
    }

    // lan tab
    const lan = s.lan;
    return `
      <div>
        <div class="ib-form-title">iPad 局域网一键推送目标</div>
        <div class="ib-form-group">
          <div class="ib-form-row">
            <span class="ib-form-row__label">iPad 接收地址</span>
            <div style="display:flex;gap:8px;align-items:center">
              <div class="ib-input" style="flex:1"><input type="url" id="lan-ipad-url" value="${escapeHTML(lan.ipadTarget)}" placeholder="http://192.168.1.24:8421" /></div>
              <button type="button" class="ib-btn ib-btn--sm" id="lan-check-btn">测试连接</button>
            </div>
          </div>
          <div class="ib-form-row">
            <span class="ib-form-row__label">默认归属主题</span>
            <div class="ib-input"><input type="text" id="lan-subject" value="${escapeHTML(lan.lastPushSubject || '数学')}" /></div>
          </div>
        </div>
        <div id="lan-test-msg" style="margin-top:8px;font-size:12px;color:var(--ib-text-tertiary)">
          ${serverInfo ? `本机 Studio 服务：http://${serverInfo.host}:${serverInfo.port} · 已索引 ${serverInfo.coursesCount} 份课件` : '等待检测 iPad 墨页局域网接收服务（默认端口 8421）。'}
        </div>
        ${activeNote && (activeNote.absPath || activeNote.relPath) ? `
        <div style="margin-top:12px;display:flex;justify-content:flex-end">
          <button type="button" class="ib-btn ib-btn--primary" id="lan-push-now">${icon('lan-push', 'ib-icon--xs')}推送当前课件「${escapeHTML(activeNote.title)}」到 iPad</button>
        </div>` : ''}
      </div>
    `;
  }

  function renderFull() {
    const html = `
      <div class="ib-settings studio-settings-modal" role="dialog" aria-modal="true" aria-label="墨页设置">
        <nav class="ib-settings__nav">
          <div class="ib-settings__nav-title" style="display:flex;align-items:center;justify-content:space-between">
            <span>设置</span>
            <button type="button" class="ib-icon-btn" style="width:28px;height:28px" data-modal-close title="关闭">${icon('close', 'ib-icon--xs')}</button>
          </div>
          ${tabs.map((t) => `
            <button type="button" class="ib-nav-item ${t.id === currentTab ? 'is-active' : ''}" data-set-tab="${t.id}">
              ${icon(t.icon)}<span>${t.label}</span>
            </button>
          `).join('')}
        </nav>
        <div class="ib-settings__body" id="settings-body">
          ${renderBody()}
        </div>
      </div>
    `;

    const backdrop = mountModal(html, {
      onClose: () => {
        if (autoDiscoverTimer) {
          clearTimeout(autoDiscoverTimer);
          autoDiscoverTimer = null;
        }
      },
    });
    backdrop.querySelectorAll('[data-set-tab]').forEach((btn) => {
      btn.addEventListener('click', () => {
        currentTab = btn.dataset.setTab;
        renderFull();
      });
    });

    bindTabEvents(backdrop);
  }

  function bindTabEvents(root) {
    // 通用
    root.querySelectorAll('[data-set-theme]').forEach((b) => {
      b.addEventListener('click', () => {
        settings.theme = b.dataset.setTheme;
        onUpdateSettings(settings);
        renderFull();
      });
    });
    root.querySelectorAll('[data-set-input]').forEach((b) => {
      b.addEventListener('click', () => {
        settings.inputMode = b.dataset.setInput;
        onUpdateSettings(settings);
        renderFull();
      });
    });
    root.querySelector('#set-def-tpl')?.addEventListener('change', (e) => {
      settings.defaultPaperTemplate = e.target.value;
      onUpdateSettings(settings);
    });
    root.querySelector('#set-def-color')?.addEventListener('change', (e) => {
      settings.defaultPaperColor = e.target.value;
      onUpdateSettings(settings);
    });

    // 书写
    root.querySelector('#set-snap-toggle')?.addEventListener('click', () => {
      settings.holdToSnap = !settings.holdToSnap;
      onUpdateSettings(settings);
      renderFull();
    });
    root.querySelector('#set-hover-toggle')?.addEventListener('click', () => {
      settings.showHoverPreview = !settings.showHoverPreview;
      settings.pencilGestures.hover = settings.showHoverPreview ? 'preview' : 'off';
      onUpdateSettings(settings);
      renderFull();
    });

    // AI
    root.querySelectorAll('[data-ai-proto]').forEach((b) => {
      b.addEventListener('click', () => {
        const nextProto = b.dataset.aiProto;
        const prevMeta = AI_PROTOCOL_DEFAULTS[settings.ai.protocol];
        const nextMeta = AI_PROTOCOL_DEFAULTS[nextProto];
        settings.ai.protocol = nextProto;
        if (!settings.ai.baseURL || settings.ai.baseURL === prevMeta?.baseURL) {
          settings.ai.baseURL = nextMeta.baseURL;
        }
        if (!settings.ai.model || settings.ai.model === prevMeta?.model) {
          settings.ai.model = nextMeta.model;
        }
        aiConnStatus = null;
        aiModelsState = { loading: false, models: [], error: '', filter: '', lastSignature: '' };
        onUpdateSettings(settings);
        renderFull();
      });
    });
    root.querySelector('#ai-base-url')?.addEventListener('input', (e) => {
      settings.ai.baseURL = e.target.value.trim();
      onUpdateSettings(settings);
      scheduleAutoDiscover(root);
    });
    root.querySelector('#ai-api-key')?.addEventListener('input', (e) => {
      settings.ai.apiKey = e.target.value.trim();
      onUpdateSettings(settings);
      scheduleAutoDiscover(root);
    });
    root.querySelector('#ai-key-vis')?.addEventListener('click', () => {
      showApiKey = !showApiKey;
      renderFull();
    });
    root.querySelector('#ai-model')?.addEventListener('input', (e) => {
      settings.ai.model = e.target.value.trim();
      onUpdateSettings(settings);
      if (aiModelsState.models.length > 0) {
        refreshModelPickerDOM(root);
      }
    });
    root.querySelector('#ai-discover-btn')?.addEventListener('click', () => {
      discoverModels(root, { silent: false });
    });
    if (currentTab === 'ai') {
      refreshModelPickerDOM(root);
      if (
        aiModelsState.models.length === 0 &&
        !aiModelsState.loading &&
        !aiModelsState.error &&
        /^https?:\/\//i.test((settings.ai.baseURL || '').trim()) &&
        (settings.ai.protocol === 'ollamaLocal' || (settings.ai.apiKey || '').trim().length >= 6)
      ) {
        scheduleAutoDiscover(root);
      }
    }
    root.querySelectorAll('[data-ai-taskmode]').forEach((b) => {
      b.addEventListener('click', () => {
        settings.ai.taskMode = b.dataset.aiTaskmode;
        onUpdateSettings(settings);
        renderFull();
      });
    });
    root.querySelectorAll('[data-ai-trig]').forEach((b) => {
      b.addEventListener('click', () => {
        settings.ai.triggerMode = b.dataset.aiTrig;
        onUpdateSettings(settings);
        renderFull();
      });
    });
    root.querySelector('#ai-pause-slider')?.addEventListener('input', (e) => {
      const val = Number(e.target.value);
      settings.ai.pauseSeconds = val;
      const pct = Math.round(((val - 0.6) / (4.0 - 0.6)) * 100);
      e.target.closest('.ib-slider').style.setProperty('--v', `${pct}%`);
      root.querySelector('#ai-pause-val').textContent = `${val.toFixed(1)} s`;
      onUpdateSettings(settings);
    });
    root.querySelector('#ai-sys-prompt')?.addEventListener('input', (e) => {
      settings.ai.systemPrompt = e.target.value;
      onUpdateSettings(settings);
    });
    root.querySelector('#ai-reset-prompt')?.addEventListener('click', () => {
      settings.ai.systemPrompt = DEFAULT_AI_SYSTEM_PROMPT;
      onUpdateSettings(settings);
      renderFull();
      showToast('已恢复默认数学视觉系统提示词');
    });
    root.querySelector('#ai-test-btn')?.addEventListener('click', async () => {
      const btn = root.querySelector('#ai-test-btn');
      const detailEl = root.querySelector('#ai-test-detail');
      btn.disabled = true;
      btn.textContent = '检测中…';
      detailEl.textContent = '正在经由本地 /api/ai-proxy 探测模型服务…';
      const res = await testAIConnection(settings.ai);
      aiConnStatus = {
        ok: res.ok,
        badge: res.ok ? `${res.latencyMs} ms` : '异常',
        detail: res.message,
      };
      renderFull();
    });
    root.querySelector('#ai-mock-btn')?.addEventListener('click', () => {
      closeModal();
      if (onRunMockAI) onRunMockAI();
    });

    // Pencil
    root.querySelectorAll('[data-pg]').forEach((sel) => {
      sel.addEventListener('change', () => {
        settings.pencilGestures[sel.dataset.pg] = sel.value;
        if (sel.dataset.pg === 'hover') {
          settings.showHoverPreview = sel.value !== 'off';
        }
        onUpdateSettings(settings);
      });
    });

    // Projection
    root.querySelector('#proj-ratio-sel')?.addEventListener('change', (e) => {
      settings.projection.ratioId = e.target.value;
      onUpdateSettings(settings);
      renderFull();
    });
    root.querySelector('#proj-cw')?.addEventListener('input', (e) => {
      settings.projection.customW = Math.max(1, Number(e.target.value) || 16);
      onUpdateSettings(settings);
    });
    root.querySelector('#proj-ch')?.addEventListener('input', (e) => {
      settings.projection.customH = Math.max(1, Number(e.target.value) || 9);
      onUpdateSettings(settings);
    });
    root.querySelectorAll('[data-proj-align]').forEach((b) => {
      b.addEventListener('click', () => {
        settings.projection.alignMode = b.dataset.projAlign;
        onUpdateSettings(settings);
        renderFull();
      });
    });
    root.querySelector('#proj-frame-toggle')?.addEventListener('click', () => {
      settings.projection.showFrame = !settings.projection.showFrame;
      onUpdateSettings(settings);
      renderFull();
    });
    root.querySelector('#proj-dim-toggle')?.addEventListener('click', () => {
      settings.projection.dimOutside = !settings.projection.dimOutside;
      onUpdateSettings(settings);
      renderFull();
    });
    root.querySelector('#proj-open-win-btn')?.addEventListener('click', () => {
      closeModal();
      if (onOpenProjector) onOpenProjector();
    });

    // LAN
    root.querySelector('#lan-ipad-url')?.addEventListener('input', (e) => {
      settings.lan.ipadTarget = e.target.value.trim();
      onUpdateSettings(settings);
    });
    root.querySelector('#lan-subject')?.addEventListener('input', (e) => {
      settings.lan.lastPushSubject = e.target.value.trim();
      onUpdateSettings(settings);
    });
    root.querySelector('#lan-check-btn')?.addEventListener('click', async () => {
      const msgEl = root.querySelector('#lan-test-msg');
      msgEl.style.color = 'var(--ib-text-secondary)';
      msgEl.textContent = '正在探测 iPad 接收服务…';
      try {
        const res = await pushCourseToIPad({ target: settings.lan.ipadTarget, checkOnly: true, timeout: 8 });
        const info = res.info || res;
        const deviceName = info.deviceName || info.appName || info.name || 'iPad 墨页';
        msgEl.style.color = 'var(--ib-success)';
        msgEl.textContent = `连接成功：${deviceName}（${res.latencyMs ?? '—'} ms）`;
      } catch (err) {
        msgEl.style.color = 'var(--ib-danger)';
        msgEl.textContent = `无法连接：${err.message}`;
      }
    });
    root.querySelector('#lan-push-now')?.addEventListener('click', async () => {
      if (!activeNote) return;
      const msgEl = root.querySelector('#lan-test-msg');
      msgEl.style.color = 'var(--ib-text-secondary)';
      msgEl.textContent = '正在打包并推送至 iPad…';
      try {
        const res = await pushCourseToIPad({
          target: settings.lan.ipadTarget,
          coursePath: activeNote.absPath || activeNote.relPath,
          title: activeNote.title,
          subject: settings.lan.lastPushSubject || '数学',
          bundleDir: true,
        });
        msgEl.style.color = 'var(--ib-success)';
        msgEl.textContent = res.message || '推送成功';
        showToast(`已成功推送「${activeNote.title}」到 iPad`, 'success');
      } catch (err) {
        msgEl.style.color = 'var(--ib-danger)';
        msgEl.textContent = `推送失败：${err.message}`;
      }
    });
  }

  renderFull();
}
