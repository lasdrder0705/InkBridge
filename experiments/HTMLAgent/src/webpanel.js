import { $, el, btn, box, toast, showError } from './ui.js';
import { native } from './bridge.js';
import { makeSources, publicLink, readableText } from './sources.js';
import { installPackageIntoFiles, downloadOpenSourceProject } from './packages.js';

export function createWebPanel(api) {
  let state = {}, open = false, override = null, counter = 0, permission = null;
  const address = $('web-address'), area = $('web-paper');
  const allowed = () => override ?? api.access().online;

  function render(value = state) {
    const enabled = allowed();
    state = value || {};
    if (document.activeElement !== address && state.url) address.value = state.url;
    $('web-status').textContent = state.notice || (!open ? '浏览器和课件相互独立。输入网址或搜索词。' :
      state.loading ? '正在载入…' : state.title || '浏览器');
    for (const [action, active] of Object.entries({
      webBack: state.back,
      webForward: state.forward,
      webReload: open,
      attachPage: open && !state.loading && state.url && !state.notice
    })) {
      const b = document.querySelector('[data-do="' + action + '"]');
      if (b) {
        b.disabled = api.busy() === 'file' || !active;
        if (action === 'webReload') b.title = state.loading ? '停止载入' : '重新载入';
      }
    }
    for (const b of document.querySelectorAll('[data-do="webToggle"]')) {
      b.setAttribute('aria-pressed', String(enabled));
      b.title = enabled
        ? '已允许本轮联网搜索、浏览文档与下载开源依赖，再点关闭'
        : '允许本轮助手联网搜索、浏览文档或下载开源依赖包';
    }
  }

  function listen() {
    window.labWebState = data => { if (open) render(data); };
    address.maxLength = 3072;
    address.onkeydown = e => { if (e.key === 'Enter' && !e.isComposing) { e.preventDefault(); navigate('open').catch(showError); } };
    address.onfocus = () => address.select();
    const reset = btn('清除浏览', async () => { if (api.busy() !== 'file') await clear(); }, 'quiet mini');
    reset.id = 'web-clear';
    reset.title = '结束本次浏览，清除历史记录和网页数据';
    $('web-status').parentElement.append(reset);
    if (!area.childNodes.length) {
      area.append(box('web-welcome', el('strong', '', '查找开发文档与资料'),
        el('p', 'subtle', '在上方输入网址或关键词。打开网页后，可选择一段文字或引用整页摘要。'),
        btn('开始搜索', () => address.focus(), 'secondary', 'search')));
    }
    render();
  }

  async function navigate(action, value) {
    if (api.busy() === 'file') api.noBusy();
    if (action === 'open') {
      const target = (value ?? address.value).trim();
      if (!target) { address.focus(); return; }
      address.value = target;
      address.blur();
      api.show();
      value = target;
    }
    const serial = ++counter;
    const old = open;
    if (action === 'open') { open = true; render({ loading: true }); await api.layout(); }
    if (counter !== serial) return;
    try {
      const r = await native('web', { action, value: value || '' });
      if (counter !== serial) return;
      if (action === 'quote') { api.quote(r); return; }
      render(r);
    } catch (e) { open = old; await api.layout(); throw e; }
  }

  async function clear() {
    counter++;
    open = false;
    state = {};
    address.value = '';
    await native('web', { action: 'clear' });
    render();
    api.layout();
  }

  function toggle() {
    const enabled = override = !allowed();
    render();
    toast(enabled
      ? (api.access().automatic ? '本轮已允许免确认联网搜索与下载依赖。' : '本轮已开启联网搜索与依赖下载（执行前会询问确认）。')
      : '本轮已关闭联网工具。');
  }

  function askAction(title, detail, subtitle, confirmLabel, signal) {
    return new Promise(resolve => {
      if (signal.aborted) return resolve(false);
      const ended = () => { finish(false); api.close(); };
      function finish(answer) {
        if (permission !== finish) return;
        permission = null;
        signal.removeEventListener('abort', ended);
        resolve(answer);
      }
      api.modal(title, [
        el('p', 'dialog-text', detail),
        el('p', 'subtle', subtitle)
      ], [
        btn('跳过', () => { finish(false); api.close(); }),
        btn(confirmLabel, () => { finish(true); api.close(); }, 'primary', 'search')
      ]);
      permission = finish;
      signal.addEventListener('abort', ended, { once: true });
    });
  }

  function ask(query, signal) {
    return askAction(
      '允许这次联网搜索？',
      query,
      '只将上方关键词发送给公开搜索引擎，助手可阅读返回的公开网页，绝不附带任何密钥或笔记内容。',
      '搜索',
      signal
    );
  }

  function research(refs, signal, runID, isVisible = () => true) {
    const enabled = allowed();
    const access = api.access();
    const automatic = access.automatic;
    const downloadAllowed = automatic || !!api.webDownload?.();
    override = null;
    render();
    if (!enabled) return null;

    const links = refs.filter(r => r.url).map(r => ({ title: r.label, url: r.url, excerpt: r.excerpt }));
    const request = async (action, value) => {
      if (signal.aborted) throw new Error('已停止。');
      return native('research', { action, value, ...(runID ? { runID } : {}) });
    };
    const confirmOrQueue = async (title, detail, subtitle, buttonLabel) => {
      if (automatic) return true;
      if (!isVisible()) {
        throw new Error('该操作在后台对话中等待联网确认，请切换回此对话或在权限中开启免确认联网。');
      }
      return askAction(title, detail, subtitle, buttonLabel, signal);
    };

    const baseSources = makeSources(links, request, query =>
      automatic || (isVisible() && ask(query, signal))
    );

    return {
      ...baseSources,
      async browse(queryOrUrl) {
        if (signal.aborted) throw new Error('已停止。');
        const target = String(queryOrUrl || '').trim();
        if (!target) throw new Error('请提供要查阅的公开网址或搜索关键词。');
        const isURL = /^https?:\/\//i.test(target) || /^[\w.-]+\.[a-z]{2,}(?:[/?#]|$)/i.test(target);
        if (isURL) {
          const safe = publicLink(target);
          const ok = await confirmOrQueue(
            '允许打开并阅读该网页？',
            safe,
            '仅以无 Cookie、无密钥方式读取公开 HTTPS 文档页面，并同步到内置浏览器标签。',
            '打开阅读'
          );
          if (!ok) throw new Error('用户未同意打开该网页。');
          if (isVisible()) {
            open = true;
            native('web', { action: 'open', value: safe }).catch(() => {});
          }
          const page = await request('read', safe);
          const parsed = readableText(page);
          return { url: page.url || safe, title: parsed.title, excerpt: parsed.excerpt };
        }
        return baseSources.search(target);
      },
      async installPackage(params) {
        if (signal.aborted) throw new Error('已停止。');
        if (!downloadAllowed) {
          const ok = await confirmOrQueue(
            '允许下载前端离线依赖包？',
            `${params.name}${params.version ? '@' + params.version : ''}${params.url ? ' (' + params.url + ')' : ''}`,
            '仅从受信任的公开 HTTPS CDN 下载浏览器端库并缓存到当前工程 vendor/ 目录，绝不附带 API Key。',
            '允许下载'
          );
          if (!ok) throw new Error('用户未同意下载依赖包。');
        }
        return installPackageIntoFiles({
          ...params,
          fetcher: url => native('downloadPackage', { url, ...(runID ? { runID } : {}) })
        });
      },
      async downloadProject(params) {
        if (signal.aborted) throw new Error('已停止。');
        if (!downloadAllowed) {
          const ok = await confirmOrQueue(
            '允许下载公开开源项目？',
            `${params.repo}${params.branch ? ' @ ' + params.branch : ''}${params.subdir ? ' (' + params.subdir + ')' : ''}`,
            '仅从公开 HTTPS 地址下载 ZIP 归档并安全解压前端源码到当前多文件工作区，原笔记不受影响。',
            '允许导入'
          );
          if (!ok) throw new Error('用户未同意下载开源项目。');
        }
        return downloadOpenSourceProject({
          ...params,
          fetcher: url => native('downloadArchive', { url, ...(runID ? { runID } : {}) })
        });
      }
    };
  }

  return {
    get opened() { return open; },
    get enabled() { return allowed(); },
    listen,
    render,
    navigate,
    toggle,
    clear,
    research,
    browse: url => navigate('open', publicLink(url)),
    dismiss: () => permission?.(false),
    resetPermission: () => { override = null; render(); }
  };
}
