import { unzipSync } from 'fflate';
import { ALLOWED_EXTENSIONS, normalizeVirtualPath, fileExt } from './compiler.js';
import { publicLink } from './sources.js';

const PACKAGE_NAME_RE = /^(?:@[a-z0-9][a-z0-9._-]{0,60}\/)?[a-z0-9][a-z0-9._-]{0,80}$/i;
const VERSION_RE = /^[a-zA-Z0-9._+-]{1,40}$/;
const REPO_RE = /^([a-zA-Z0-9_.-]{1,64})\/([a-zA-Z0-9_.-]{1,100})$/;
const BRANCH_RE = /^[a-zA-Z0-9._/-]{1,80}$/;

const IMAGE_EXTS = new Set(['png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp']);
const MAX_IMPORTED_FILES = 160;
const MAX_IMPORTED_TOTAL_BYTES = 12 * 1024 * 1024;
const MAX_SINGLE_TEXT_BYTES = 1.5 * 1024 * 1024;

const utf8 = new TextDecoder('utf-8', { fatal: false });

function sanitizeSlug(name) {
  return String(name || '')
    .replace(/^@/, '')
    .replace(/[^a-zA-Z0-9._-]+/g, '-')
    .replace(/^-+|-+$/g, '')
    .slice(0, 64) || 'pkg';
}

export function buildPackageURLs({ name, version = '', url = '', css = false }) {
  if (url) {
    const clean = publicLink(url);
    return [clean];
  }
  const pkg = String(name || '').trim();
  if (!PACKAGE_NAME_RE.test(pkg)) {
    throw new Error('包名格式不正确，例如 dayjs、chart.js 或 @scope/pkg。');
  }
  const ver = String(version || '').trim();
  if (ver && !VERSION_RE.test(ver)) {
    throw new Error('版本号格式不正确。');
  }
  const spec = ver ? `${pkg}@${ver}` : pkg;
  if (css) {
    return [
      `https://cdn.jsdelivr.net/npm/${spec}/dist/${sanitizeSlug(pkg)}.min.css`,
      `https://unpkg.com/${spec}/dist/${sanitizeSlug(pkg)}.min.css`
    ];
  }
  return [
    `https://cdn.jsdelivr.net/npm/${spec}/+esm`,
    `https://esm.sh/${spec}?bundle`,
    `https://unpkg.com/${spec}`
  ];
}

export async function installPackageIntoFiles({
  files,
  name,
  version = '',
  url = '',
  cssUrl = '',
  globalName = '',
  fetcher
}) {
  if (typeof fetcher !== 'function') throw new Error('当前环境不支持下载依赖包。');
  const pkgName = String(name || '').trim();
  if (!PACKAGE_NAME_RE.test(pkgName)) {
    throw new Error('请提供合法的 npm 包名（例如 dayjs、chart.js、marked）。');
  }
  const urls = buildPackageURLs({ name: pkgName, version, url });
  let downloaded = null;
  let lastError = null;
  for (const candidate of urls) {
    try {
      downloaded = await fetcher(candidate);
      if (downloaded?.body) break;
    } catch (err) {
      lastError = err;
    }
  }
  if (!downloaded?.body) {
    throw new Error(`无法下载依赖包 ${pkgName}：${lastError?.message || '请检查包名或网络权限'}`);
  }
  const slug = sanitizeSlug(pkgName);
  const entryPath = `vendor/${slug}.js`;
  const nextFiles = { ...files, [entryPath]: downloaded.body };

  let cssPath = '';
  if (cssUrl) {
    const safeCssURL = publicLink(cssUrl);
    const cssReply = await fetcher(safeCssURL);
    if (cssReply?.body) {
      cssPath = `vendor/${slug}.css`;
      nextFiles[cssPath] = cssReply.body;
    }
  }

  let manifest = {};
  if (nextFiles['vendor/packages.json']) {
    try { manifest = JSON.parse(nextFiles['vendor/packages.json']) || {}; } catch {}
  }
  manifest[pkgName] = {
    version: version || 'latest',
    entry: entryPath,
    ...(cssPath ? { css: cssPath } : {}),
    ...(globalName ? { global: globalName } : {}),
    source: downloaded.url || urls[0]
  };
  nextFiles['vendor/packages.json'] = JSON.stringify(manifest, null, 2);

  return {
    files: nextFiles,
    package: pkgName,
    entry: entryPath,
    css: cssPath || null,
    bytes: downloaded.bytes || downloaded.body.length,
    source: downloaded.url || urls[0]
  };
}

export function resolveRepoArchiveURLs({ repo, branch = '' }) {
  const raw = String(repo || '').trim();
  if (!raw) throw new Error('请填写 GitHub 仓库（如 owner/repo）或公开 HTTPS ZIP 网址。');
  if (/^https?:\/\//i.test(raw)) {
    const ghMatch = raw.match(/^https?:\/\/github\.com\/([a-zA-Z0-9_.-]+)\/([a-zA-Z0-9_.-]+?)(?:\.git)?(?:\/(?:tree\/([^/?#]+))?)?\/?$/i);
    if (ghMatch) {
      const owner = ghMatch[1], name = ghMatch[2], b = branch || ghMatch[3] || '';
      return resolveRepoArchiveURLs({ repo: `${owner}/${name}`, branch: b });
    }
    return [publicLink(raw)];
  }
  const match = raw.match(REPO_RE);
  if (!match) {
    throw new Error('请使用 GitHub "owner/repo" 格式或公开 HTTPS .zip 网址。');
  }
  const owner = match[1], name = match[2];
  if (branch) {
    if (!BRANCH_RE.test(branch) || branch.includes('..')) throw new Error('分支名格式无效。');
    return [`https://codeload.github.com/${owner}/${name}/zip/refs/heads/${encodeURIComponent(branch)}`];
  }
  return [
    `https://codeload.github.com/${owner}/${name}/zip/refs/heads/main`,
    `https://codeload.github.com/${owner}/${name}/zip/refs/heads/master`
  ];
}

function decodeBase64Bytes(b64) {
  if (typeof Buffer !== 'undefined') return new Uint8Array(Buffer.from(b64, 'base64'));
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

// 安全解压公开开源项目 ZIP 并导入当前虚拟多文件工作区（防 Zip-Slip、限制体积与文件数）。
export function extractProjectZipToVirtualFiles(zipBytes, { subdir = '' } = {}) {
  if (!(zipBytes instanceof Uint8Array) || zipBytes.length < 22) {
    throw new Error('无效的 ZIP 归档数据。');
  }
  if (zipBytes.length > 16 * 1024 * 1024) {
    throw new Error('压缩包超过 16 MiB 上限。');
  }
  const unpacked = unzipSync(zipBytes);
  const rawNames = Object.keys(unpacked).filter(name => !name.endsWith('/') && !name.startsWith('__MACOSX/'));
  if (!rawNames.length) throw new Error('压缩包中没有可导入的文件。');

  // 如果所有文件共享同一个顶层目录（GitHub codeload 归档标准结构），自动剥离该顶层前缀
  const firstSegments = new Set(rawNames.map(n => n.split('/')[0]));
  const stripPrefix = firstSegments.size === 1 && rawNames.every(n => n.includes('/'))
    ? [...firstSegments][0] + '/'
    : '';
  const sub = String(subdir || '').trim().replace(/^\/+|\/+$/g, '');
  const subPrefix = sub ? sub + '/' : '';

  const files = {};
  const images = [];
  const skipped = [];
  let totalBytes = 0;
  let fileCount = 0;

  for (const rawName of rawNames) {
    if (rawName.includes('..') || rawName.startsWith('/') || rawName.includes('\\')) {
      throw new Error('压缩包包含不安全的路径，已拒绝导入。');
    }
    let rel = stripPrefix && rawName.startsWith(stripPrefix) ? rawName.slice(stripPrefix.length) : rawName;
    if (subPrefix) {
      if (!rel.startsWith(subPrefix)) continue;
      rel = rel.slice(subPrefix.length);
    }
    if (!rel || rel.startsWith('.git/') || rel.includes('/.git/') || rel.startsWith('node_modules/') || rel.includes('/node_modules/')) {
      continue;
    }
    const bytes = unpacked[rawName];
    if (!bytes || !bytes.length) continue;
    const ext = fileExt(rel);
    if (ALLOWED_EXTENSIONS.has(ext)) {
      const normalized = normalizeVirtualPath(rel);
      if (!normalized) { skipped.push(rel); continue; }
      if (bytes.length > MAX_SINGLE_TEXT_BYTES) { skipped.push(normalized + ' (过大)'); continue; }
      if (++fileCount > MAX_IMPORTED_FILES) { skipped.push(normalized + ' (超出数量上限)'); continue; }
      totalBytes += bytes.length;
      if (totalBytes > MAX_IMPORTED_TOTAL_BYTES) {
        throw new Error('项目前端源码体积超过 12 MiB 上限，请指定 subdir 导入子目录。');
      }
      files[normalized] = utf8.decode(bytes);
    } else if (IMAGE_EXTS.has(ext) && bytes.length <= 2 * 1024 * 1024 && images.length < 24) {
      totalBytes += bytes.length;
      if (totalBytes <= MAX_IMPORTED_TOTAL_BYTES) {
        images.push({ name: rel.split('/').pop(), path: rel, bytes });
      }
    } else {
      skipped.push(rel);
    }
  }

  if (!Object.keys(files).length) {
    throw new Error('压缩包中没有可导入的前端源码文件（HTML/CSS/JS/TS/TSX/JSX/Vue/JSON/SVG）。');
  }
  // 如果没有根目录 index.html 但存在 public/index.html 或单一 html，自动提升或生成引导 index.html
  if (!files['index.html']) {
    if (files['public/index.html']) {
      files['index.html'] = files['public/index.html'];
    } else {
      const firstHTML = Object.keys(files).find(k => /\.html?$/i.test(k));
      if (firstHTML) {
        files['index.html'] = files[firstHTML];
      } else {
        const entry = ['src/main.tsx', 'src/main.ts', 'src/main.jsx', 'src/main.js', 'src/index.tsx', 'src/index.js']
          .find(k => Object.hasOwn(files, k));
        if (entry) {
          files['index.html'] = `<!doctype html><html lang="zh-CN"><head><meta charset="UTF-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>导入的开源项目</title></head><body><div id="root"></div><div id="app"></div><script type="module" src="./${entry}"></script></body></html>`;
        }
      }
    }
  }
  return { files, images, skipped: skipped.slice(0, 20), totalBytes };
}

export async function downloadOpenSourceProject({ repo, branch = '', subdir = '', fetcher }) {
  if (typeof fetcher !== 'function') throw new Error('当前环境不支持下载开源项目。');
  const urls = resolveRepoArchiveURLs({ repo, branch });
  let downloaded = null;
  let lastError = null;
  for (const candidate of urls) {
    try {
      downloaded = await fetcher(candidate);
      if (downloaded?.data) break;
    } catch (err) {
      lastError = err;
    }
  }
  if (!downloaded?.data) {
    throw new Error(`无法下载开源项目：${lastError?.message || '请确认仓库公开且分支名正确'}`);
  }
  const bytes = downloaded.data instanceof Uint8Array ? downloaded.data : decodeBase64Bytes(downloaded.data);
  const extracted = extractProjectZipToVirtualFiles(bytes, { subdir });
  return {
    ...extracted,
    source: downloaded.url || urls[0],
    fileList: Object.keys(extracted.files).sort()
  };
}
