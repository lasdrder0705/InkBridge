import {
  PDFDocument,
  StandardFonts,
  rgb,
  degrees,
  PDFName,
  PDFRawStream,
  PDFArray,
  PDFRef,
  decodePDFRawStream
} from 'pdf-lib';
import { zlibSync } from 'fflate';
import { z } from 'zod';
import { injectOfflineAutoMath } from './compiler.js';
import {
  addPDF,
  listPDFs,
  resolveProjectAsset,
  decodeDataURLBytes,
  encodeBytesBase64,
  decodeBase64Bytes,
  hasPDFHeader
} from './project.js';
import { limit } from './edits.js';

export const PAGE_PRESETS = {
  A4: [595.28, 841.89],
  Letter: [612, 792],
  A5: [419.53, 595.28],
  A3: [841.89, 1190.55],
  Slide16x9: [960, 540],
  iPad: [834, 595.28]
};

const NAMED_COLORS = {
  ink: [29, 34, 43],
  black: [20, 22, 26],
  white: [255, 255, 255],
  blue: [15, 103, 212],
  accent: [39, 88, 168],
  red: [185, 58, 46],
  crimson: [168, 36, 36],
  gold: [148, 80, 10],
  amber: [217, 119, 6],
  yellow: [253, 224, 71],
  green: [22, 128, 74],
  gray: [107, 110, 120],
  muted: [92, 101, 115],
  paper: [250, 249, 245],
  border: [215, 216, 222]
};

// Standard WinAnsi (CP1252) printable check — anything outside uses high-DPI PNG overlay so zero mojibake/crash.
const WIN_ANSI_EXTRA = new Set([
  0x20ac, 0x201a, 0x0192, 0x201e, 0x2026, 0x2020, 0x2021, 0x02c6,
  0x2030, 0x0160, 0x2039, 0x0152, 0x017d, 0x2018, 0x2019, 0x201c,
  0x201d, 0x2022, 0x2013, 0x2014, 0x02dc, 0x2122, 0x0161, 0x203a,
  0x0153, 0x017e, 0x0178
]);

export function hasNonWinAnsi(text) {
  const s = String(text || '');
  for (let i = 0; i < s.length; i++) {
    const code = s.charCodeAt(i);
    if (code === 0x09 || code === 0x0a || code === 0x0d) continue;
    if (code >= 0x20 && code <= 0x7e) continue;
    if (code >= 0xa0 && code <= 0xff) continue;
    if (WIN_ANSI_EXTRA.has(code)) continue;
    return true;
  }
  return false;
}

export function isPDFBytes(bytes) {
  return hasPDFHeader(bytes);
}

function parseRGBTuple(input, fallback = [29, 34, 43]) {
  if (!input || typeof input !== 'string') return fallback;
  const key = input.trim().toLowerCase();
  if (Object.hasOwn(NAMED_COLORS, key)) return NAMED_COLORS[key];
  const hex = key.startsWith('#') ? key.slice(1) : key;
  if (/^[0-9a-f]{3}$/.test(hex)) {
    return [
      parseInt(hex[0] + hex[0], 16),
      parseInt(hex[1] + hex[1], 16),
      parseInt(hex[2] + hex[2], 16)
    ];
  }
  if (/^[0-9a-f]{6}$/.test(hex)) {
    return [
      parseInt(hex.slice(0, 2), 16),
      parseInt(hex.slice(2, 4), 16),
      parseInt(hex.slice(4, 6), 16)
    ];
  }
  return fallback;
}

function toPdfRgb(input, fallback = [29, 34, 43]) {
  const [r, g, b] = parseRGBTuple(input, fallback);
  return rgb(r / 255, g / 255, b / 255);
}

function toCssColor(input, fallback = '#1d222b', alpha = 1) {
  const [r, g, b] = parseRGBTuple(input, parseRGBTuple(fallback));
  if (alpha < 1) return `rgba(${r},${g},${b},${Math.max(0, Math.min(1, alpha))})`;
  return `rgb(${r},${g},${b})`;
}

export function resolvePageSize({ pageSize, page_size, width, height, landscape } = {}) {
  const presetKey = pageSize || page_size || 'A4';
  const matched = Object.keys(PAGE_PRESETS).find(k => k.toLowerCase() === String(presetKey).toLowerCase());
  let [w, h] = matched ? PAGE_PRESETS[matched] : PAGE_PRESETS.A4;
  if (typeof width === 'number' && Number.isFinite(width) && width >= 144 && width <= 3600) w = width;
  if (typeof height === 'number' && Number.isFinite(height) && height >= 144 && height <= 3600) h = height;
  if (landscape && w < h) return [h, w];
  return [w, h];
}

// 解析 1-based 页码选择（支持 'all' / 'odd' / 'even' / '1-3,5' / [1,3,5] / 2），严格越界校验防崩。
export function parsePageSelection(spec, pageCount, { keepOrder = false, allowEmpty = false } = {}) {
  if (!Number.isInteger(pageCount) || pageCount <= 0) {
    throw new Error('目标 PDF 没有有效页面。');
  }
  if (spec == null || spec === '' || spec === 'all') {
    return Array.from({ length: pageCount }, (_, i) => i);
  }
  const indices = [];
  const pushOne = raw => {
    const n = Number(raw);
    if (!Number.isInteger(n) || n < 1 || n > pageCount) {
      throw new Error(`页码 ${raw} 超出范围（有效页码为 1 至 ${pageCount}）。`);
    }
    indices.push(n - 1);
  };

  if (typeof spec === 'number') {
    pushOne(spec);
  } else if (Array.isArray(spec)) {
    for (const item of spec) pushOne(item);
  } else if (typeof spec === 'string') {
    const trimmed = spec.trim().toLowerCase();
    if (trimmed === 'all') return Array.from({ length: pageCount }, (_, i) => i);
    if (trimmed === 'odd') {
      for (let i = 0; i < pageCount; i += 2) indices.push(i);
    } else if (trimmed === 'even') {
      for (let i = 1; i < pageCount; i += 2) indices.push(i);
    } else {
      for (const token of trimmed.split(/[,，\s]+/).filter(Boolean)) {
        const range = /^(\d+)\s*[-–—~]\s*(\d+)$/.exec(token);
        if (range) {
          const from = Number(range[1]);
          const to = Number(range[2]);
          if (from < 1 || to < 1 || from > pageCount || to > pageCount) {
            throw new Error(`页码范围 "${token}" 超出范围（有效页码为 1 至 ${pageCount}）。`);
          }
          const step = from <= to ? 1 : -1;
          for (let p = from; step > 0 ? p <= to : p >= to; p += step) indices.push(p - 1);
        } else if (/^\d+$/.test(token)) {
          pushOne(Number(token));
        } else {
          throw new Error(`无法解析页码格式 "${token}"，请使用如 "1-3,5" 或页码数组。`);
        }
      }
    }
  } else {
    throw new Error('页码参数格式无效，请传入页码数组或范围字符串（如 "1-3,5"）。');
  }

  if (!indices.length && !allowEmpty) {
    throw new Error('未选择任何有效页面。');
  }
  if (keepOrder) return indices;
  return [...new Set(indices)].sort((a, b) => a - b);
}

// ───────── 纯 JS 合法 PNG 合成器（无 DOM 环境兜底，确保 Node 端中文/印章 PNG 叠加零异常） ─────────

const PNG_CRC_TABLE = Uint32Array.from({ length: 256 }, (_, idx) => {
  let c = idx;
  for (let k = 0; k < 8; k++) c = (c & 1) ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1);
  return c >>> 0;
});

function pngCrc32(bytes) {
  let c = 0xffffffff;
  for (let i = 0; i < bytes.length; i++) c = PNG_CRC_TABLE[(c ^ bytes[i]) & 0xff] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
}

function pngChunk(type, data) {
  const out = new Uint8Array(12 + data.length);
  const view = new DataView(out.buffer);
  view.setUint32(0, data.length, false);
  out[4] = type.charCodeAt(0);
  out[5] = type.charCodeAt(1);
  out[6] = type.charCodeAt(2);
  out[7] = type.charCodeAt(3);
  out.set(data, 8);
  const crc = pngCrc32(out.subarray(4, 8 + data.length));
  view.setUint32(8 + data.length, crc, false);
  return out;
}

export function encodeMinimalBadgePng({
  widthPx = 160,
  heightPx = 40,
  color = '#1d222b',
  bgColor = null,
  borderColor = null,
  stamp = false,
  lines = 1
} = {}) {
  const w = Math.max(16, Math.min(800, Math.round(widthPx)));
  const h = Math.max(12, Math.min(400, Math.round(heightPx)));
  const fg = parseRGBTuple(color, [29, 34, 43]);
  const bg = bgColor ? parseRGBTuple(bgColor, [250, 249, 245]) : null;
  const bd = borderColor ? parseRGBTuple(borderColor, fg) : (stamp ? fg : null);
  const stride = 1 + w * 4;
  const raw = new Uint8Array(h * stride);
  const padX = Math.max(6, Math.round(w * 0.08));
  const padY = Math.max(4, Math.round(h * 0.18));
  const lineCount = Math.max(1, Math.min(6, lines));
  const barH = Math.max(2, Math.min(6, Math.floor((h - padY * 2) / (lineCount * 2))));

  for (let y = 0; y < h; y++) {
    const rowStart = y * stride;
    raw[rowStart] = 0;
    for (let x = 0; x < w; x++) {
      const idx = rowStart + 1 + x * 4;
      const isOuterBorder = bd && (x < 2 || x >= w - 2 || y < 2 || y >= h - 2);
      const isInnerStamp = stamp && bd && (x === 4 || x === w - 5 || y === 4 || y === h - 5) && x >= 4 && x <= w - 5 && y >= 4 && y <= h - 5;
      if (isOuterBorder || isInnerStamp) {
        raw[idx] = bd[0];
        raw[idx + 1] = bd[1];
        raw[idx + 2] = bd[2];
        raw[idx + 3] = 230;
        continue;
      }
      let onStroke = false;
      if (x >= padX && x < w - padX && y >= padY && y < h - padY) {
        const relY = y - padY;
        const slot = Math.max(barH * 2, Math.floor((h - padY * 2) / lineCount));
        if (relY % slot < barH && ((x - padX) % 7) < 5) onStroke = true;
      }
      if (onStroke) {
        raw[idx] = fg[0];
        raw[idx + 1] = fg[1];
        raw[idx + 2] = fg[2];
        raw[idx + 3] = 225;
      } else if (bg) {
        raw[idx] = bg[0];
        raw[idx + 1] = bg[1];
        raw[idx + 2] = bg[2];
        raw[idx + 3] = 235;
      } else {
        raw[idx] = 0;
        raw[idx + 1] = 0;
        raw[idx + 2] = 0;
        raw[idx + 3] = 0;
      }
    }
  }

  const ihdr = new Uint8Array(13);
  const ihdrView = new DataView(ihdr.buffer);
  ihdrView.setUint32(0, w, false);
  ihdrView.setUint32(4, h, false);
  ihdr[8] = 8; // bit depth
  ihdr[9] = 6; // RGBA
  ihdr[10] = 0;
  ihdr[11] = 0;
  ihdr[12] = 0;

  const compressed = zlibSync(raw, { level: 6 });
  const sig = new Uint8Array([137, 80, 78, 71, 13, 10, 26, 10]);
  const c1 = pngChunk('IHDR', ihdr);
  const c2 = pngChunk('IDAT', compressed);
  const c3 = pngChunk('IEND', new Uint8Array(0));
  const out = new Uint8Array(sig.length + c1.length + c2.length + c3.length);
  out.set(sig, 0);
  out.set(c1, sig.length);
  out.set(c2, sig.length + c1.length);
  out.set(c3, sig.length + c1.length + c2.length);
  return out;
}

function wrapCanvasText(ctx, text, maxWidth) {
  const paragraphs = String(text || '').replace(/\r\n?/g, '\n').split('\n');
  const lines = [];
  for (const para of paragraphs) {
    if (!para) {
      lines.push('');
      continue;
    }
    let current = '';
    for (const ch of Array.from(para)) {
      const candidate = current + ch;
      if (current && ctx.measureText(candidate).width > maxWidth) {
        lines.push(current);
        current = ch === ' ' ? '' : ch;
      } else {
        current = candidate;
      }
    }
    if (current) lines.push(current);
  }
  return lines.length ? lines : [''];
}

function wrapAsciiText(font, text, fontSize, maxWidth) {
  const paragraphs = String(text || '').replace(/\r\n?/g, '\n').split('\n');
  const lines = [];
  for (const para of paragraphs) {
    if (!para) {
      lines.push('');
      continue;
    }
    const words = para.split(/(\s+)/);
    let current = '';
    for (const word of words) {
      const candidate = current + word;
      if (current && font.widthOfTextAtSize(candidate, fontSize) > maxWidth) {
        lines.push(current.trimEnd());
        current = word.trimStart();
      } else {
        current = candidate;
      }
    }
    if (current) lines.push(current.trimEnd());
  }
  return lines.length ? lines : [''];
}

// 3 层中文/数学富文本叠加光栅化：优先调用自定义渲染器 -> 浏览器高分 Canvas（PingFang SC 3x）-> 纯 JS 合法 PNG 兜底。
export async function renderRichTextToPng(spec, customRenderer = null) {
  if (typeof customRenderer === 'function') {
    const custom = await customRenderer(spec);
    if (custom?.pngBytes instanceof Uint8Array && custom.widthPt > 0 && custom.heightPt > 0) {
      return custom;
    }
  }
  const text = String(spec.text || '');
  const fontSize = Math.max(7, Math.min(96, Number(spec.fontSize) || 14));
  const bold = !!spec.bold;
  const maxWidthPt = Math.max(40, Math.min(1200, Number(spec.maxWidth) || 460));
  const padX = spec.paddingX ?? (spec.bgColor || spec.borderColor || spec.stamp ? Math.round(fontSize * 0.75) : 2);
  const padY = spec.paddingY ?? (spec.bgColor || spec.borderColor || spec.stamp ? Math.round(fontSize * 0.5) : 2);
  const lineHeight = Math.round(fontSize * 1.48 * 10) / 10;

  if (typeof document !== 'undefined' && typeof document.createElement === 'function') {
    try {
      const dpr = 3;
      const canvas = document.createElement('canvas');
      const ctx = canvas.getContext('2d');
      if (ctx) {
        const fontFamily = '"PingFang SC","Hiragino Sans GB",-apple-system,BlinkMacSystemFont,"Noto Sans CJK SC",sans-serif';
        const fontSpec = `${bold ? '600 ' : '400 '}${fontSize}px ${fontFamily}`;
        ctx.font = fontSpec;
        const innerMax = Math.max(24, maxWidthPt - padX * 2);
        const lines = wrapCanvasText(ctx, text, innerMax);
        let maxLineW = 0;
        for (const ln of lines) maxLineW = Math.max(maxLineW, ctx.measureText(ln).width);
        const widthPt = Math.min(maxWidthPt, Math.max(24, Math.ceil(maxLineW + padX * 2 + 2)));
        const heightPt = Math.max(fontSize + padY * 2, Math.ceil(lines.length * lineHeight + padY * 2));

        canvas.width = Math.max(1, Math.ceil(widthPt * dpr));
        canvas.height = Math.max(1, Math.ceil(heightPt * dpr));
        ctx.scale(dpr, dpr);
        ctx.clearRect(0, 0, widthPt, heightPt);

        const radius = spec.stamp ? 6 : 8;
        const drawRounded = (x, y, w, h, r) => {
          const rr = Math.min(r, w / 2, h / 2);
          ctx.beginPath();
          ctx.moveTo(x + rr, y);
          ctx.lineTo(x + w - rr, y);
          ctx.quadraticCurveTo(x + w, y, x + w, y + rr);
          ctx.lineTo(x + w, y + h - rr);
          ctx.quadraticCurveTo(x + w, y + h, x + w - rr, y + h);
          ctx.lineTo(x + rr, y + h);
          ctx.quadraticCurveTo(x, y + h, x, y + h - rr);
          ctx.lineTo(x, y + rr);
          ctx.quadraticCurveTo(x, y, x + rr, y);
          ctx.closePath();
        };

        if (spec.bgColor) {
          drawRounded(0.5, 0.5, widthPt - 1, heightPt - 1, radius);
          ctx.fillStyle = toCssColor(spec.bgColor, '#faf9f5', spec.bgOpacity ?? 0.96);
          ctx.fill();
        }
        if (spec.borderColor || spec.stamp) {
          const bdColor = toCssColor(spec.borderColor || spec.color, '#b93a2e', 0.92);
          ctx.strokeStyle = bdColor;
          ctx.lineWidth = spec.stamp ? 2 : 1.2;
          drawRounded(1, 1, widthPt - 2, heightPt - 2, radius);
          ctx.stroke();
          if (spec.stamp && widthPt > 20 && heightPt > 16) {
            ctx.lineWidth = 0.8;
            drawRounded(4, 4, widthPt - 8, heightPt - 8, Math.max(2, radius - 2));
            ctx.stroke();
          }
        }

        ctx.font = fontSpec;
        ctx.fillStyle = toCssColor(spec.color, '#1d222b', 1);
        ctx.textBaseline = 'top';
        ctx.textAlign = spec.align === 'center' ? 'center' : spec.align === 'right' ? 'right' : 'left';
        const textX = spec.align === 'center' ? widthPt / 2 : spec.align === 'right' ? widthPt - padX : padX;
        for (let i = 0; i < lines.length; i++) {
          ctx.fillText(lines[i], textX, padY + i * lineHeight + (lineHeight - fontSize) * 0.25);
        }

        const dataUrl = canvas.toDataURL('image/png');
        const pngBytes = decodeDataURLBytes(dataUrl);
        return { pngBytes, widthPt, heightPt };
      }
    } catch {
      /* 降级到纯 JS PNG 合成器 */
    }
  }

  // Headless Node 兜底：按字符估算尺寸并生成 100% 合法 RGBA PNG，供 pdf-lib embedPng 嵌入
  const rawLines = text.replace(/\r\n?/g, '\n').split('\n');
  let longestUnits = 0;
  let totalLines = 0;
  const maxUnitsPerLine = Math.max(6, Math.floor((maxWidthPt - padX * 2) / (fontSize * 0.58)));
  for (const ln of rawLines) {
    let units = 0;
    for (const ch of Array.from(ln)) units += ch.charCodeAt(0) > 127 ? 1.8 : 1;
    const wrapped = Math.max(1, Math.ceil(units / maxUnitsPerLine));
    totalLines += wrapped;
    longestUnits = Math.max(longestUnits, Math.min(units, maxUnitsPerLine));
  }
  const widthPt = Math.min(maxWidthPt, Math.max(36, Math.ceil(longestUnits * fontSize * 0.58 + padX * 2)));
  const heightPt = Math.max(fontSize + padY * 2, Math.ceil(totalLines * lineHeight + padY * 2));
  const pngBytes = encodeMinimalBadgePng({
    widthPx: Math.round(widthPt * 2),
    heightPx: Math.round(heightPt * 2),
    color: spec.color || '#1d222b',
    bgColor: spec.bgColor || null,
    borderColor: spec.borderColor || (spec.stamp ? (spec.color || '#b93a2e') : null),
    stamp: !!spec.stamp,
    lines: totalLines
  });
  return { pngBytes, widthPt, heightPt };
}

async function drawFlexibleText(pdfDoc, page, fonts, opts, renderTextImage) {
  const text = String(opts.text || '');
  if (!text) return { width: 0, height: 0 };
  const fontSize = Math.max(6, Math.min(120, Number(opts.fontSize) || 12));
  const maxWidth = opts.maxWidth || (page.getWidth() - 72);
  const needsRaster = !!opts.forceRaster || !!opts.stamp || !!opts.bgColor || !!opts.borderColor || hasNonWinAnsi(text);

  if (!needsRaster) {
    const font = opts.bold ? fonts.bold : (opts.mono ? fonts.mono : fonts.regular);
    const lines = opts.noWrap ? [text] : wrapAsciiText(font, text, fontSize, maxWidth);
    const lineHeight = fontSize * 1.45;
    const color = toPdfRgb(opts.color, [29, 34, 43]);
    const opacity = typeof opts.opacity === 'number' ? Math.max(0.05, Math.min(1, opts.opacity)) : 1;
    const rotate = typeof opts.angle === 'number' && opts.angle !== 0 ? degrees(opts.angle) : undefined;
    let maxW = 0;
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i];
      const w = font.widthOfTextAtSize(line, fontSize);
      maxW = Math.max(maxW, w);
      let drawX = opts.x;
      if (opts.align === 'center') drawX = opts.x - w / 2;
      else if (opts.align === 'right') drawX = opts.x - w;
      const drawY = opts.y - i * lineHeight;
      page.drawText(line, { x: drawX, y: drawY, size: fontSize, font, color, opacity, ...(rotate ? { rotate } : {}) });
    }
    return { width: maxW, height: lines.length * lineHeight };
  }

  const rendered = await renderRichTextToPng({
    text,
    fontSize,
    bold: !!opts.bold,
    color: opts.color || '#1d222b',
    bgColor: opts.bgColor || null,
    bgOpacity: opts.bgOpacity,
    borderColor: opts.borderColor || null,
    stamp: !!opts.stamp,
    align: opts.align || 'left',
    maxWidth
  }, renderTextImage);
  const img = await pdfDoc.embedPng(rendered.pngBytes);
  let drawX = opts.x;
  if (opts.align === 'center') drawX = opts.x - rendered.widthPt / 2;
  else if (opts.align === 'right') drawX = opts.x - rendered.widthPt;
  const drawY = opts.anchorTop ? opts.y - rendered.heightPt : opts.y - (rendered.heightPt - fontSize);
  const opacity = typeof opts.opacity === 'number' ? Math.max(0.05, Math.min(1, opts.opacity)) : 1;
  const rotate = typeof opts.angle === 'number' && opts.angle !== 0 ? degrees(opts.angle) : undefined;
  page.drawImage(img, {
    x: drawX,
    y: drawY,
    width: rendered.widthPt,
    height: rendered.heightPt,
    opacity,
    ...(rotate ? { rotate } : {})
  });
  return { width: rendered.widthPt, height: rendered.heightPt };
}

function drawPageTemplate(page, template, background) {
  const w = page.getWidth();
  const h = page.getHeight();
  if (background) {
    page.drawRectangle({ x: 0, y: 0, width: w, height: h, color: toPdfRgb(background, [250, 249, 245]) });
  }
  const tpl = String(template || 'blank').toLowerCase();
  if (tpl === 'blank' || tpl === 'document') return;
  const lineColor = rgb(0.84, 0.85, 0.88);
  const accentColor = rgb(0.76, 0.82, 0.92);
  if (tpl === 'lined') {
    const step = 24;
    for (let y = h - 72; y >= 48; y -= step) {
      page.drawLine({ start: { x: 42, y }, end: { x: w - 42, y }, thickness: 0.6, color: lineColor });
    }
    page.drawLine({ start: { x: 64, y: 42 }, end: { x: 64, y: h - 48 }, thickness: 0.8, color: accentColor });
  } else if (tpl === 'grid') {
    const step = 20;
    for (let x = 36; x <= w - 36; x += step) {
      page.drawLine({ start: { x, y: 36 }, end: { x, y: h - 36 }, thickness: 0.45, color: lineColor });
    }
    for (let y = 36; y <= h - 36; y += step) {
      page.drawLine({ start: { x: 36, y }, end: { x: w - 36, y }, thickness: 0.45, color: lineColor });
    }
  } else if (tpl === 'cornell') {
    const topBar = h - 84;
    const bottomBar = 108;
    const cueX = Math.round(w * 0.28);
    page.drawLine({ start: { x: 36, y: topBar }, end: { x: w - 36, y: topBar }, thickness: 1, color: accentColor });
    page.drawLine({ start: { x: 36, y: bottomBar }, end: { x: w - 36, y: bottomBar }, thickness: 1, color: accentColor });
    page.drawLine({ start: { x: cueX, y: bottomBar }, end: { x: cueX, y: topBar }, thickness: 0.9, color: accentColor });
    for (let y = topBar - 24; y >= bottomBar + 16; y -= 24) {
      page.drawLine({ start: { x: cueX + 8, y }, end: { x: w - 36, y }, thickness: 0.5, color: lineColor });
    }
  }
}

// ───────── 纯 JS PDF 内容流文本提取（供无原生 PDFKit 的 Node/浏览器环境兜底） ─────────

function decodePdfLiteralString(raw) {
  let out = '';
  for (let i = 0; i < raw.length; i++) {
    const ch = raw[i];
    if (ch !== '\\') {
      out += ch;
      continue;
    }
    const next = raw[++i];
    if (next == null) break;
    if (next === 'n') out += '\n';
    else if (next === 'r') out += '\r';
    else if (next === 't') out += '\t';
    else if (next === 'b') out += '\b';
    else if (next === 'f') out += '\f';
    else if (next === '(' || next === ')' || next === '\\') out += next;
    else if (next >= '0' && next <= '7') {
      let oct = next;
      if (raw[i + 1] >= '0' && raw[i + 1] <= '7') oct += raw[++i];
      if (raw[i + 1] >= '0' && raw[i + 1] <= '7') oct += raw[++i];
      out += String.fromCharCode(parseInt(oct, 8) & 0xff);
    } else if (next === '\r' || next === '\n') {
      if (next === '\r' && raw[i + 1] === '\n') i++;
    } else {
      out += next;
    }
  }
  return out;
}

function decodePdfHexString(hexRaw) {
  const clean = hexRaw.replace(/\s+/g, '');
  const padded = clean.length % 2 === 1 ? clean + '0' : clean;
  if (padded.length >= 4 && padded.slice(0, 4).toUpperCase() === 'FEFF') {
    let out = '';
    for (let i = 4; i + 3 < padded.length; i += 4) {
      out += String.fromCharCode(parseInt(padded.slice(i, i + 4), 16));
    }
    return out;
  }
  let out = '';
  for (let i = 0; i + 1 < padded.length; i += 2) {
    const code = parseInt(padded.slice(i, i + 2), 16);
    if (code >= 32 || code === 9 || code === 10) out += String.fromCharCode(code);
  }
  return out;
}

function extractTextFromContentStream(streamText) {
  const chunks = [];
  let i = 0;
  const len = streamText.length;
  const readLiteral = () => {
    i++; // skip '('
    let depth = 1;
    let buf = '';
    while (i < len && depth > 0) {
      const c = streamText[i++];
      if (c === '\\' && i < len) {
        buf += c + streamText[i++];
      } else if (c === '(') {
        depth++;
        buf += c;
      } else if (c === ')') {
        depth--;
        if (depth > 0) buf += c;
      } else {
        buf += c;
      }
    }
    return decodePdfLiteralString(buf);
  };
  const readHex = () => {
    i++; // skip '<'
    const start = i;
    while (i < len && streamText[i] !== '>') i++;
    const hex = streamText.slice(start, i);
    if (streamText[i] === '>') i++;
    return decodePdfHexString(hex);
  };
  while (i < len) {
    const ch = streamText[i];
    if (ch === '(') {
      const text = readLiteral();
      let j = i;
      while (j < len && /\s/.test(streamText[j])) j++;
      if (streamText.slice(j, j + 2) === 'Tj' || streamText[j] === "'" || streamText[j] === '"') {
        if (text) chunks.push(text);
      }
    } else if (ch === '<' && streamText[i + 1] !== '<') {
      const text = readHex();
      let j = i;
      while (j < len && /\s/.test(streamText[j])) j++;
      if (streamText.slice(j, j + 2) === 'Tj') {
        if (text) chunks.push(text);
      }
    } else if (ch === '[') {
      i++;
      const parts = [];
      while (i < len && streamText[i] !== ']') {
        if (streamText[i] === '(') parts.push(readLiteral());
        else if (streamText[i] === '<' && streamText[i + 1] !== '<') parts.push(readHex());
        else i++;
      }
      if (streamText[i] === ']') i++;
      let j = i;
      while (j < len && /\s/.test(streamText[j])) j++;
      if (streamText.slice(j, j + 2) === 'TJ' && parts.length) {
        chunks.push(parts.join(''));
      }
    } else {
      i++;
    }
  }
  return chunks.join(' ').replace(/[ \t]+/g, ' ').trim();
}

function extractPageTextFallback(pdfDoc, pageIndex) {
  try {
    const page = pdfDoc.getPage(pageIndex);
    const contents = page.node.get(PDFName.of('Contents'));
    if (!contents) return '';
    const streams = [];
    const resolveStream = obj => {
      const resolved = obj instanceof PDFRef ? pdfDoc.context.lookup(obj) : obj;
      if (resolved instanceof PDFRawStream) streams.push(resolved);
      else if (resolved instanceof PDFArray) {
        for (let k = 0; k < resolved.size(); k++) resolveStream(resolved.get(k));
      }
    };
    resolveStream(contents);
    const decoder = new TextDecoder('latin1');
    const pieces = [];
    for (const st of streams) {
      try {
        const decoded = decodePDFRawStream(st).decode();
        const text = extractTextFromContentStream(decoder.decode(decoded));
        if (text) pieces.push(text);
      } catch {}
    }
    return pieces.join('\n').trim();
  } catch {
    return '';
  }
}

// ───────── HTML / Markdown → 印刷级离线 HTML（供原生 WebKit→PDF 高保真中文字体与 KaTeX 渲染） ─────────

function escapeHTML(str) {
  return String(str || '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

function markdownToSimpleHTML(md) {
  const lines = String(md || '').replace(/\r\n?/g, '\n').split('\n');
  const out = [];
  let inList = false;
  let inCode = false;
  let codeLines = [];
  const closeList = () => { if (inList) { out.push('</ul>'); inList = false; } };
  const inlineFmt = raw => {
    const escaped = escapeHTML(raw);
    return escaped
      .replace(/`([^`]+)`/g, (_, c) => `<code>${c}</code>`)
      .replace(/\*\*([^*]+)\*\*/g, (_, b) => `<strong>${b}</strong>`)
      .replace(/\*([^*]+)\*/g, (_, em) => `<em>${em}</em>`);
  };
  for (const line of lines) {
    if (line.trim().startsWith('```')) {
      closeList();
      if (inCode) {
        out.push(`<pre><code>${escapeHTML(codeLines.join('\n'))}</code></pre>`);
        codeLines = [];
        inCode = false;
      } else {
        inCode = true;
      }
      continue;
    }
    if (inCode) {
      codeLines.push(line);
      continue;
    }
    const trimmed = line.trim();
    if (!trimmed) {
      closeList();
      continue;
    }
    if (/^---+$/.test(trimmed)) {
      closeList();
      out.push('<hr>');
      continue;
    }
    const hMatch = /^(#{1,4})\s+(.+)$/.exec(trimmed);
    if (hMatch) {
      closeList();
      const lvl = hMatch[1].length;
      out.push(`<h${lvl}>${inlineFmt(hMatch[2])}</h${lvl}>`);
      continue;
    }
    const liMatch = /^[-*+]\s+(.+)$/.exec(trimmed);
    if (liMatch) {
      if (!inList) { out.push('<ul>'); inList = true; }
      out.push(`<li>${inlineFmt(liMatch[1])}</li>`);
      continue;
    }
    const bqMatch = /^>\s*(.+)$/.exec(trimmed);
    if (bqMatch) {
      closeList();
      out.push(`<blockquote>${inlineFmt(bqMatch[1])}</blockquote>`);
      continue;
    }
    closeList();
    out.push(`<p>${inlineFmt(trimmed)}</p>`);
  }
  closeList();
  if (inCode && codeLines.length) {
    out.push(`<pre><code>${escapeHTML(codeLines.join('\n'))}</code></pre>`);
  }
  return out.join('\n');
}

function stripHtmlToBlocks(html) {
  const cleaned = String(html || '')
    .replace(/<style\b[^>]*>[\s\S]*?<\/style>/gi, ' ')
    .replace(/<script\b[^>]*>[\s\S]*?<\/script>/gi, ' ');
  const blocks = [];
  const tokenRe = /<(h[1-3]|p|li|blockquote|pre|tr)\b[^>]*>([\s\S]*?)<\/\1>/gi;
  for (const m of cleaned.matchAll(tokenRe)) {
    const tag = m[1].toLowerCase();
    const text = m[2].replace(/<[^>]+>/g, ' ').replace(/&nbsp;/g, ' ').replace(/&amp;/g, '&').replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/\s+/g, ' ').trim();
    if (!text) continue;
    if (tag === 'h1' || tag === 'h2' || tag === 'h3') {
      blocks.push({ type: 'heading', level: Number(tag[1]), text });
    } else if (tag === 'li') {
      const prev = blocks.at(-1);
      if (prev && prev.type === 'bullets') prev.items.push(text);
      else blocks.push({ type: 'bullets', items: [text] });
    } else if (tag === 'blockquote') {
      blocks.push({ type: 'callout', text });
    } else {
      blocks.push({ type: 'paragraph', text });
    }
  }
  if (!blocks.length) {
    const plain = cleaned.replace(/<[^>]+>/g, '\n').replace(/\n{2,}/g, '\n').trim();
    if (plain) {
      for (const para of plain.split('\n').map(s => s.trim()).filter(Boolean)) {
        blocks.push({ type: 'paragraph', text: para });
      }
    }
  }
  return blocks;
}

export function buildHTMLDocumentForPDF(spec = {}) {
  const [wPt, hPt] = resolvePageSize(spec);
  const title = escapeHTML(spec.title || '文档');
  const subtitle = spec.subtitle ? `<p class="pdf-subtitle">${escapeHTML(spec.subtitle)}</p>` : '';
  const author = spec.author ? `<span class="pdf-meta-item">${escapeHTML(spec.author)}</span>` : '';
  const printCSS = `<style data-ink-pdf-print="1">
@page { size: ${wPt}pt ${hPt}pt; margin: ${spec.margins?.top ?? 36}pt ${spec.margins?.right ?? 36}pt ${spec.margins?.bottom ?? 36}pt ${spec.margins?.left ?? 36}pt; }
* { box-sizing: border-box; }
html, body { margin: 0; padding: 0; background: #ffffff; color: #1d222b; font: 11pt/1.75 "PingFang SC", "Hiragino Sans GB", -apple-system, BlinkMacSystemFont, sans-serif; -webkit-font-smoothing: antialiased; }
body { padding: 8pt 4pt; }
h1 { font-size: 20pt; line-height: 1.3; margin: 0 0 8pt; font-weight: 600; color: #14171f; letter-spacing: -0.01em; }
h2 { font-size: 14.5pt; line-height: 1.4; margin: 18pt 0 7pt; padding-bottom: 4pt; border-bottom: 0.75pt solid #e5e2d9; color: #1d222b; break-after: avoid; }
h3 { font-size: 12pt; line-height: 1.45; margin: 13pt 0 5pt; color: #2758a8; break-after: avoid; }
p { margin: 0 0 8pt; text-align: justify; }
ul, ol { margin: 4pt 0 10pt; padding-left: 18pt; }
li { margin: 3pt 0; }
blockquote, .pdf-callout { margin: 10pt 0; padding: 9pt 12pt; border-left: 2.5pt solid #2758a8; background: #f7f8fb; border-radius: 0 6pt 6pt 0; break-inside: avoid; }
pre { margin: 8pt 0; padding: 9pt 11pt; background: #f5f5f7; border: 0.6pt solid #e2e3e8; border-radius: 6pt; font: 9.5pt/1.55 ui-monospace, "SF Mono", Menlo, monospace; white-space: pre-wrap; break-inside: avoid; }
code { font: 9.5pt/1.4 ui-monospace, "SF Mono", Menlo, monospace; background: #f2f3f6; padding: 1pt 3.5pt; border-radius: 3pt; }
pre code { background: transparent; padding: 0; }
hr { border: 0; border-top: 0.75pt solid #e5e2d9; margin: 14pt 0; }
table { width: 100%; border-collapse: collapse; margin: 10pt 0; font-size: 10pt; break-inside: avoid; }
th, td { border: 0.6pt solid #d8dadf; padding: 6pt 8pt; text-align: left; }
th { background: #f5f6f9; font-weight: 600; }
.pdf-header-block { margin-bottom: 16pt; padding-bottom: 10pt; border-bottom: 1.2pt solid #1d222b; }
.pdf-subtitle { margin: 2pt 0 0; color: #5c6573; font-size: 10.5pt; }
.pdf-meta-item { display: inline-block; margin-top: 4pt; color: #6b6e78; font-size: 9.5pt; }
.pdf-page-break { page-break-before: always; break-before: page; }
.katex-display { margin: 10pt 0; overflow-x: visible; break-inside: avoid; }
</style>`;

  if (typeof spec.html === 'string' && spec.html.trim()) {
    const rawHtml = spec.html.trim();
    const isFullDoc = /<html[\s>]/i.test(rawHtml) && /<body[\s>]/i.test(rawHtml);
    const wrapped = isFullDoc
      ? rawHtml
      : `<!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><title>${title}</title>${printCSS}</head><body>${rawHtml}</body></html>`;
    return injectOfflineAutoMath(wrapped, { onlyIfNeeded: true });
  }

  let bodyHtml = '';
  if (spec.title || spec.subtitle || spec.author) {
    bodyHtml += `<header class="pdf-header-block"><h1>${title}</h1>${subtitle}${author}</header>`;
  }
  if (typeof spec.markdown === 'string' && spec.markdown.trim()) {
    bodyHtml += markdownToSimpleHTML(spec.markdown);
  } else if (Array.isArray(spec.pages) && spec.pages.length) {
    bodyHtml += spec.pages.map((p, idx) => {
      const parts = [];
      if (p.title) parts.push(`<h2>${escapeHTML(p.title)}</h2>`);
      if (p.subtitle) parts.push(`<p class="pdf-subtitle">${escapeHTML(p.subtitle)}</p>`);
      if (p.text) parts.push(markdownToSimpleHTML(p.text));
      if (Array.isArray(p.blocks)) {
        for (const blk of p.blocks) {
          if (blk.type === 'heading') {
            const lvl = Math.max(1, Math.min(3, blk.level || 2));
            parts.push(`<h${lvl}>${escapeHTML(blk.text || '')}</h${lvl}>`);
          } else if (blk.type === 'paragraph') {
            parts.push(`<p>${escapeHTML(blk.text || '')}</p>`);
          } else if (blk.type === 'bullets' && Array.isArray(blk.items)) {
            parts.push('<ul>' + blk.items.map(it => `<li>${escapeHTML(it)}</li>`).join('') + '</ul>');
          } else if (blk.type === 'callout') {
            parts.push(`<div class="pdf-callout">${blk.title ? `<strong>${escapeHTML(blk.title)}</strong><br>` : ''}${escapeHTML(blk.text || '')}</div>`);
          } else if (blk.type === 'divider') {
            parts.push('<hr>');
          } else if (blk.type === 'table' && Array.isArray(blk.rows)) {
            const head = Array.isArray(blk.headers)
              ? '<thead><tr>' + blk.headers.map(h => `<th>${escapeHTML(h)}</th>`).join('') + '</tr></thead>'
              : '';
            const rows = '<tbody>' + blk.rows.map(r => '<tr>' + r.map(c => `<td>${escapeHTML(c)}</td>`).join('') + '</tr>').join('') + '</tbody>';
            parts.push(`<table>${head}${rows}</table>`);
          }
        }
      }
      return `<section class="${idx > 0 ? 'pdf-page-break' : ''}">${parts.join('\n')}</section>`;
    }).join('\n');
  }
  const doc = `<!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><title>${title}</title>${printCSS}</head><body>${bodyHtml}</body></html>`;
  return injectOfflineAutoMath(doc, { onlyIfNeeded: true });
}

// ───────── 1. inspectPDFBytes：读取 PDF 结构、页面尺寸/旋转、表单、大纲与文本 ─────────

export async function inspectPDFBytes(bytes, options = {}) {
  if (!(bytes instanceof Uint8Array) || !isPDFBytes(bytes)) {
    throw new Error('输入数据不是有效的 PDF 文件。');
  }
  const includeText = options.includeText !== false;
  const maxPages = Math.max(1, Math.min(80, Number(options.maxPages) || 30));
  const maxCharsPerPage = Math.max(120, Math.min(6000, Number(options.maxCharsPerPage) || 2000));

  const pdfDoc = await PDFDocument.load(bytes, { ignoreEncryption: true });
  const pageCount = pdfDoc.getPageCount();
  const metadata = {};
  const setIf = (k, v) => {
    if (typeof v === 'string' && v.trim()) metadata[k] = limit(v.trim(), 300);
  };
  setIf('title', pdfDoc.getTitle());
  setIf('author', pdfDoc.getAuthor());
  setIf('subject', pdfDoc.getSubject());
  setIf('creator', pdfDoc.getCreator());
  setIf('producer', pdfDoc.getProducer());
  const kw = pdfDoc.getKeywords();
  if (typeof kw === 'string' && kw.trim()) metadata.keywords = limit(kw.trim(), 300);

  let formFields = [];
  try {
    const form = pdfDoc.getForm();
    formFields = form.getFields().slice(0, 60).map(f => ({
      name: f.getName(),
      type: f.constructor?.name || 'PDFField'
    }));
  } catch {}

  let nativeInfo = null;
  if (typeof options.nativeBridge?.inspect === 'function') {
    try {
      nativeInfo = await options.nativeBridge.inspect(bytes, { includeText, maxPages, maxCharsPerPage });
    } catch {
      nativeInfo = null;
    }
  }

  const pages = [];
  for (let i = 0; i < pageCount; i++) {
    const page = pdfDoc.getPage(i);
    const { width, height } = page.getSize();
    const rot = ((page.getRotation()?.angle || 0) % 360 + 360) % 360;
    const nativePage = Array.isArray(nativeInfo?.pages) ? nativeInfo.pages[i] : null;
    const row = {
      page: i + 1,
      width: Math.round(width * 100) / 100,
      height: Math.round(height * 100) / 100,
      rotation: nativePage?.rotation ?? rot
    };
    if (includeText && i < maxPages) {
      const text = typeof nativePage?.text === 'string'
        ? nativePage.text
        : extractPageTextFallback(pdfDoc, i);
      row.charCount = nativePage?.charCount ?? text.length;
      row.text = text.length > maxCharsPerPage ? text.slice(0, maxCharsPerPage) + '…' : text;
    }
    pages.push(row);
  }

  return {
    ok: true,
    engine: nativeInfo ? 'pdf-lib+pdfkit' : 'pdf-lib',
    pageCount,
    byteLength: bytes.length,
    isEncrypted: Boolean(pdfDoc.isEncrypted || nativeInfo?.isEncrypted),
    metadata: { ...(nativeInfo?.metadata || {}), ...metadata },
    outline: Array.isArray(nativeInfo?.outline) ? nativeInfo.outline : [],
    formFields,
    pages
  };
}

// ───────── 2. createPDFBytes：混合黄金架构（HTML/KaTeX→原生矢量 PDF + pdf-lib 结构化多页制作与兜底） ─────────

async function embedImageFromRef(pdfDoc, ref, resolveAssetBytes) {
  let bytes = null;
  if (ref instanceof Uint8Array) {
    bytes = ref;
  } else if (typeof ref === 'string') {
    const trimmed = ref.trim();
    if (trimmed.startsWith('data:image/')) {
      bytes = decodeDataURLBytes(trimmed);
    } else if (typeof resolveAssetBytes === 'function') {
      const found = resolveAssetBytes(trimmed);
      if (found?.bytes) bytes = found.bytes;
    }
    if (!bytes && /^[A-Za-z0-9+/=\s]{64,}$/.test(trimmed)) {
      bytes = decodeBase64Bytes(trimmed);
    }
  }
  if (!bytes || bytes.length < 8) {
    throw new Error('找不到有效的图片资源，请传入工程内的 inkasset:// 编号或 PNG/JPEG 数据。');
  }
  if (bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4e && bytes[3] === 0x47) {
    return pdfDoc.embedPng(bytes);
  }
  if (bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) {
    return pdfDoc.embedJpg(bytes);
  }
  throw new Error('PDF 仅支持嵌入 PNG 或 JPEG 格式图片。');
}

async function renderBlocksIntoPdfLib(pdfDoc, fonts, pageSpecs, globalOpts, { resolveAssetBytes, renderTextImage }) {
  const [defaultW, defaultH] = resolvePageSize(globalOpts);
  const marginX = globalOpts.margins?.left ?? 44;
  const marginRight = globalOpts.margins?.right ?? 44;
  const marginTop = globalOpts.margins?.top ?? 48;
  const marginBottom = globalOpts.margins?.bottom ?? 48;

  for (const spec of pageSpecs) {
    const hasCustomPageSize = Boolean(spec.pageSize || spec.page_size);
    const [w, h] = resolvePageSize({
      pageSize: spec.pageSize || spec.page_size || globalOpts.pageSize || globalOpts.page_size,
      width: spec.width ?? (hasCustomPageSize ? undefined : defaultW),
      height: spec.height ?? (hasCustomPageSize ? undefined : defaultH),
      landscape: spec.landscape ?? globalOpts.landscape
    });
    let page = pdfDoc.addPage([w, h]);
    const bg = spec.background || globalOpts.background || null;
    const tpl = spec.template || globalOpts.template || 'blank';
    drawPageTemplate(page, tpl, bg);

    const contentW = Math.max(80, w - marginX - marginRight);
    let cursorY = h - marginTop;

    const ensureSpace = needed => {
      if (cursorY - needed < marginBottom) {
        page = pdfDoc.addPage([w, h]);
        drawPageTemplate(page, tpl, bg);
        cursorY = h - marginTop;
      }
    };

    if (spec.title) {
      const sz = 20;
      ensureSpace(34);
      const res = await drawFlexibleText(pdfDoc, page, fonts, {
        text: spec.title,
        x: marginX,
        y: cursorY - sz,
        fontSize: sz,
        bold: true,
        color: spec.titleColor || '#14171f',
        maxWidth: contentW
      }, renderTextImage);
      cursorY -= Math.max(28, res.height + 8);
    }
    if (spec.subtitle) {
      const sz = 12;
      ensureSpace(22);
      const res = await drawFlexibleText(pdfDoc, page, fonts, {
        text: spec.subtitle,
        x: marginX,
        y: cursorY - sz,
        fontSize: sz,
        color: '#5c6573',
        maxWidth: contentW
      }, renderTextImage);
      cursorY -= Math.max(20, res.height + 10);
    }
    if (spec.title || spec.subtitle) {
      page.drawLine({
        start: { x: marginX, y: cursorY + 4 },
        end: { x: w - marginRight, y: cursorY + 4 },
        thickness: 0.8,
        color: toPdfRgb('#d7d8de')
      });
      cursorY -= 12;
    }

    const blocks = [];
    if (typeof spec.text === 'string' && spec.text.trim()) {
      for (const para of spec.text.replace(/\r\n?/g, '\n').split(/\n{2,}/)) {
        const clean = para.trim();
        if (clean) blocks.push({ type: 'paragraph', text: clean });
      }
    }
    if (Array.isArray(spec.blocks)) blocks.push(...spec.blocks);

    for (const blk of blocks) {
      if (!blk || typeof blk !== 'object') continue;
      if (blk.type === 'divider') {
        ensureSpace(14);
        page.drawLine({
          start: { x: marginX, y: cursorY - 6 },
          end: { x: w - marginRight, y: cursorY - 6 },
          thickness: 0.7,
          color: toPdfRgb(blk.color || '#d7d8de')
        });
        cursorY -= 16;
      } else if (blk.type === 'heading') {
        const lvl = Math.max(1, Math.min(3, Number(blk.level) || 2));
        const sz = lvl === 1 ? 18 : lvl === 2 ? 14.5 : 12.5;
        ensureSpace(sz * 2.2);
        const res = await drawFlexibleText(pdfDoc, page, fonts, {
          text: blk.text || '',
          x: marginX,
          y: cursorY - sz,
          fontSize: sz,
          bold: true,
          color: blk.color || (lvl === 3 ? '#2758a8' : '#1d222b'),
          maxWidth: contentW
        }, renderTextImage);
        cursorY -= Math.max(sz + 8, res.height + 8);
      } else if (blk.type === 'paragraph') {
        const sz = Number(blk.fontSize) || 11.5;
        ensureSpace(sz * 2.4);
        const res = await drawFlexibleText(pdfDoc, page, fonts, {
          text: blk.text || '',
          x: marginX,
          y: cursorY - sz,
          fontSize: sz,
          color: blk.color || '#1d222b',
          maxWidth: contentW
        }, renderTextImage);
        cursorY -= Math.max(sz * 1.6, res.height + 8);
      } else if (blk.type === 'bullets' && Array.isArray(blk.items)) {
        const sz = Number(blk.fontSize) || 11;
        for (const item of blk.items) {
          ensureSpace(sz * 2);
          const res = await drawFlexibleText(pdfDoc, page, fonts, {
            text: '• ' + String(item || ''),
            x: marginX + 8,
            y: cursorY - sz,
            fontSize: sz,
            color: blk.color || '#1d222b',
            maxWidth: contentW - 8
          }, renderTextImage);
          cursorY -= Math.max(sz * 1.5, res.height + 4);
        }
        cursorY -= 4;
      } else if (blk.type === 'callout') {
        const sz = Number(blk.fontSize) || 11;
        const calloutText = blk.title ? `${blk.title}\n${blk.text || ''}` : String(blk.text || '');
        ensureSpace(56);
        const res = await drawFlexibleText(pdfDoc, page, fonts, {
          text: calloutText,
          x: marginX,
          y: cursorY - sz,
          fontSize: sz,
          color: blk.color || '#1d222b',
          bgColor: blk.bgColor || '#f4f6fa',
          borderColor: blk.borderColor || '#2758a8',
          maxWidth: contentW,
          forceRaster: true,
          anchorTop: true
        }, renderTextImage);
        cursorY -= Math.max(36, res.height + 12);
      } else if (blk.type === 'image' && blk.asset) {
        const img = await embedImageFromRef(pdfDoc, blk.asset, resolveAssetBytes);
        const maxImgW = Math.min(contentW, Number(blk.width) || contentW);
        const aspect = img.height / Math.max(1, img.width);
        let drawW = maxImgW;
        let drawH = Number(blk.height) || drawW * aspect;
        const maxH = h - marginTop - marginBottom - 20;
        if (drawH > maxH) {
          drawH = maxH;
          drawW = drawH / Math.max(0.01, aspect);
        }
        ensureSpace(drawH + 12);
        const imgX = blk.align === 'center' ? marginX + (contentW - drawW) / 2 : marginX;
        page.drawImage(img, { x: imgX, y: cursorY - drawH, width: drawW, height: drawH });
        cursorY -= drawH + 12;
      } else if (blk.type === 'table' && Array.isArray(blk.rows)) {
        const headers = Array.isArray(blk.headers) ? blk.headers : [];
        const allRows = headers.length ? [headers, ...blk.rows] : blk.rows;
        const colCount = Math.max(1, ...allRows.map(r => (Array.isArray(r) ? r.length : 1)));
        const colW = contentW / colCount;
        const rowH = 24;
        for (let rIdx = 0; rIdx < allRows.length; rIdx++) {
          ensureSpace(rowH + 4);
          const isHead = headers.length > 0 && rIdx === 0;
          const row = Array.isArray(allRows[rIdx]) ? allRows[rIdx] : [String(allRows[rIdx])];
          const rowBottom = cursorY - rowH;
          if (isHead) {
            page.drawRectangle({ x: marginX, y: rowBottom, width: contentW, height: rowH, color: toPdfRgb('#f4f5f8') });
          }
          page.drawRectangle({
            x: marginX, y: rowBottom, width: contentW, height: rowH,
            borderColor: toPdfRgb('#d7d8de'), borderWidth: 0.6
          });
          for (let cIdx = 0; cIdx < colCount; cIdx++) {
            const cellX = marginX + cIdx * colW;
            if (cIdx > 0) {
              page.drawLine({
                start: { x: cellX, y: rowBottom },
                end: { x: cellX, y: cursorY },
                thickness: 0.5,
                color: toPdfRgb('#d7d8de')
              });
            }
            const cellText = String(row[cIdx] ?? '');
            if (cellText) {
              await drawFlexibleText(pdfDoc, page, fonts, {
                text: limit(cellText, 120),
                x: cellX + 6,
                y: rowBottom + 7,
                fontSize: 9.5,
                bold: isHead,
                color: '#1d222b',
                maxWidth: Math.max(20, colW - 12),
                noWrap: true
              }, renderTextImage);
            }
          }
          cursorY = rowBottom;
        }
        cursorY -= 10;
      }
    }
  }
}

export async function createPDFBytes(spec = {}, options = {}) {
  const { nativeBridge = null, resolveAssetBytes = null, renderTextImage = null } = options;
  const hasRichHTMLInput = (typeof spec.html === 'string' && spec.html.trim().length > 0) ||
    (typeof spec.markdown === 'string' && spec.markdown.trim().length > 0);
  let fallbackReason = null;

  // 路径 A：优先使用原生离线 WebKit→PDF 渲染 HTML/KaTeX/Markdown（完美中文字体与矢量数学公式）
  if (hasRichHTMLInput && typeof nativeBridge?.fromHTML === 'function') {
    try {
      const fullHTML = buildHTMLDocumentForPDF(spec);
      const nativeRes = await nativeBridge.fromHTML(fullHTML, {
        pageSize: spec.pageSize || spec.page_size || 'A4',
        width: spec.width,
        height: spec.height,
        landscape: !!spec.landscape,
        margins: spec.margins,
        paginate: spec.paginate !== false
      });
      const bytes = nativeRes?.bytes instanceof Uint8Array
        ? nativeRes.bytes
        : typeof nativeRes?.data === 'string'
          ? decodeBase64Bytes(nativeRes.data)
          : null;
      if (bytes && isPDFBytes(bytes)) {
        let finalBytes = bytes;
        const postOps = [];
        if (spec.title || spec.author || spec.subject || spec.keywords) {
          postOps.push({
            op: 'set_metadata',
            title: spec.title,
            author: spec.author,
            subject: spec.subject,
            keywords: spec.keywords
          });
        }
        if (spec.header || spec.footer || spec.pageNumbers || spec.page_numbers) {
          postOps.push({
            op: 'add_header_footer',
            header: spec.header,
            footer: spec.footer,
            pageNumbers: spec.pageNumbers ?? spec.page_numbers,
            pageNumberFormat: spec.pageNumberFormat ?? spec.page_number_format
          });
        }
        if (spec.watermark) {
          postOps.push({ op: 'add_watermark', text: spec.watermark });
        }
        if (postOps.length) {
          const post = await editPDFBytes(finalBytes, postOps, options);
          finalBytes = post.bytes;
        }
        const inspected = await inspectPDFBytes(finalBytes, { includeText: false });
        return {
          bytes: finalBytes,
          pageCount: inspected.pageCount,
          byteLength: finalBytes.length,
          engine: 'native-webkit-pdf',
          pages: inspected.pages
        };
      }
    } catch (err) {
      fallbackReason = err?.message || '原生 HTML 转 PDF 不可用，已切换至离线 pdf-lib 引擎。';
    }
  }

  // 路径 B：离线开源 pdf-lib 结构化多页制作（含 Node/无原生环境兜底）
  const pdfDoc = await PDFDocument.create();
  if (spec.title) pdfDoc.setTitle(String(spec.title).slice(0, 200));
  if (spec.author) pdfDoc.setAuthor(String(spec.author).slice(0, 120));
  if (spec.subject) pdfDoc.setSubject(String(spec.subject).slice(0, 240));
  if (Array.isArray(spec.keywords)) pdfDoc.setKeywords(spec.keywords.map(String));
  else if (typeof spec.keywords === 'string' && spec.keywords.trim()) {
    pdfDoc.setKeywords(spec.keywords.split(/[,，\s]+/).filter(Boolean));
  }
  pdfDoc.setCreator('InkBridge Harness (pdf-lib)');
  pdfDoc.setProducer('pdf-lib (MIT)');

  const fonts = {
    regular: await pdfDoc.embedFont(StandardFonts.Helvetica),
    bold: await pdfDoc.embedFont(StandardFonts.HelveticaBold),
    mono: await pdfDoc.embedFont(StandardFonts.Courier)
  };

  let pageSpecs = [];
  if (Array.isArray(spec.pages) && spec.pages.length) {
    pageSpecs = spec.pages;
  } else if (typeof spec.html === 'string' && spec.html.trim()) {
    const blocks = stripHtmlToBlocks(spec.html);
    pageSpecs = [{ title: spec.title, subtitle: spec.subtitle, blocks }];
  } else if (typeof spec.markdown === 'string' && spec.markdown.trim()) {
    const blocks = stripHtmlToBlocks(markdownToSimpleHTML(spec.markdown));
    pageSpecs = [{ title: spec.title, subtitle: spec.subtitle, blocks }];
  } else {
    const count = Math.max(1, Math.min(80, Number(spec.pageCount ?? spec.page_count) || 1));
    for (let i = 0; i < count; i++) {
      pageSpecs.push({
        title: i === 0 ? spec.title : undefined,
        subtitle: i === 0 ? spec.subtitle : undefined,
        text: i === 0 ? spec.text : undefined,
        template: spec.template || 'blank'
      });
    }
  }

  await renderBlocksIntoPdfLib(pdfDoc, fonts, pageSpecs, spec, { resolveAssetBytes, renderTextImage });
  let bytes = new Uint8Array(await pdfDoc.save());

  const postOps = [];
  if (spec.header || spec.footer || spec.pageNumbers || spec.page_numbers) {
    postOps.push({
      op: 'add_header_footer',
      header: spec.header,
      footer: spec.footer,
      pageNumbers: spec.pageNumbers ?? spec.page_numbers,
      pageNumberFormat: spec.pageNumberFormat ?? spec.page_number_format
    });
  }
  if (spec.watermark) {
    postOps.push({ op: 'add_watermark', text: spec.watermark });
  }
  if (postOps.length) {
    const edited = await editPDFBytes(bytes, postOps, options);
    bytes = edited.bytes;
  }

  const verified = await inspectPDFBytes(bytes, { includeText: false });
  return {
    bytes,
    pageCount: verified.pageCount,
    byteLength: bytes.length,
    engine: hasRichHTMLInput ? 'pdf-lib-fallback' : 'pdf-lib',
    ...(fallbackReason ? { fallbackReason } : {}),
    pages: verified.pages
  };
}

// ───────── 3. editPDFBytes：基于开源 pdf-lib 的完整组合编辑管线 ─────────

function resolveOverlayCoord(page, op) {
  const w = page.getWidth();
  const h = page.getHeight();
  const normalized = (op.coord_mode || op.coordMode) === 'normalized';
  const toX = val => {
    const n = Number(val);
    if (!Number.isFinite(n)) return 48;
    return normalized ? Math.max(0, Math.min(1, n)) * w : n;
  };
  const toW = (val, fallbackPt) => {
    const n = Number(val);
    if (!Number.isFinite(n) || n <= 0) return fallbackPt;
    return normalized ? Math.max(0.01, Math.min(1, n)) * w : n;
  };
  const toH = (val, fallbackPt) => {
    const n = Number(val);
    if (!Number.isFinite(n) || n <= 0) return fallbackPt;
    return normalized ? Math.max(0.01, Math.min(1, n)) * h : n;
  };
  // normalized 模式 y=0 在页面顶部；pt 模式沿用 PDF 左下角原点
  const toY = (val, boxH = 0) => {
    const n = Number(val);
    if (!Number.isFinite(n)) return h - 72 - boxH;
    return normalized ? h - Math.max(0, Math.min(1, n)) * h - boxH : n;
  };
  return { w, h, normalized, toX, toY, toW, toH };
}

export async function editPDFBytes(sourceBytes, operations, options = {}) {
  if (!(sourceBytes instanceof Uint8Array) || !isPDFBytes(sourceBytes)) {
    throw new Error('待编辑的源数据不是有效的 PDF 文件。');
  }
  if (!Array.isArray(operations) || !operations.length) {
    throw new Error('请至少提供一项 PDF 编辑操作（operations）。');
  }
  const { resolveAssetBytes = null, nativeBridge = null, renderTextImage = null } = options;

  let pdfDoc = await PDFDocument.load(sourceBytes, { ignoreEncryption: true });
  if (pdfDoc.isEncrypted) {
    throw new Error('该 PDF 已受加密保护，暂不支持直接编辑或改写，请先解密后再编辑。');
  }
  const loadFonts = async doc => ({
    regular: await doc.embedFont(StandardFonts.Helvetica),
    bold: await doc.embedFont(StandardFonts.HelveticaBold),
    mono: await doc.embedFont(StandardFonts.Courier)
  });
  let fonts = await loadFonts(pdfDoc);
  const appliedOps = [];

  for (let stepIdx = 0; stepIdx < operations.length; stepIdx++) {
    const op = operations[stepIdx];
    if (!op || typeof op !== 'object' || typeof op.op !== 'string') {
      throw new Error(`第 ${stepIdx + 1} 项操作缺少有效的 op 类型。`);
    }
    const kind = op.op.trim();
    const count = pdfDoc.getPageCount();

    if (kind === 'add_page') {
      const refPage = count > 0 ? pdfDoc.getPage(Math.min(count - 1, Math.max(0, (op.at ? op.at - 2 : count - 1)))) : null;
      const defaultW = refPage ? refPage.getWidth() : PAGE_PRESETS.A4[0];
      const defaultH = refPage ? refPage.getHeight() : PAGE_PRESETS.A4[1];
      const insertIdx = op.at == null ? count : Math.max(0, Math.min(count, Number(op.at) - 1));
      if (op.at != null && (!Number.isInteger(op.at) || op.at < 1 || op.at > count + 1)) {
        throw new Error(`add_page 的插入位置 at=${op.at} 超出范围（应为 1 至 ${count + 1}）。`);
      }

      if (typeof op.html === 'string' && op.html.trim() && typeof nativeBridge?.fromHTML === 'function') {
        const created = await createPDFBytes({
          html: op.html,
          pageSize: op.page_size || op.pageSize,
          width: op.width ?? defaultW,
          height: op.height ?? defaultH,
          landscape: op.landscape
        }, options);
        const srcDoc = await PDFDocument.load(created.bytes);
        const copied = await pdfDoc.copyPages(srcDoc, srcDoc.getPageIndices());
        let pos = insertIdx;
        for (const p of copied) pdfDoc.insertPage(pos++, p);
        appliedOps.push(`add_page(html, ${copied.length}页 @${insertIdx + 1})`);
      } else {
        const [w, h] = resolvePageSize({
          pageSize: op.page_size || op.pageSize,
          width: op.width ?? (op.page_size || op.pageSize ? undefined : defaultW),
          height: op.height ?? (op.page_size || op.pageSize ? undefined : defaultH),
          landscape: op.landscape
        });
        const newPage = pdfDoc.insertPage(insertIdx, [w, h]);
        drawPageTemplate(newPage, op.template || 'blank', op.background || null);
        let curY = h - 54;
        if (op.title) {
          const r = await drawFlexibleText(pdfDoc, newPage, fonts, {
            text: op.title, x: 44, y: curY - 18, fontSize: 18, bold: true, color: '#14171f', maxWidth: w - 88
          }, renderTextImage);
          curY -= Math.max(26, r.height + 10);
        }
        if (op.text) {
          const r = await drawFlexibleText(pdfDoc, newPage, fonts, {
            text: op.text, x: 44, y: curY - 12, fontSize: 12, color: '#1d222b', maxWidth: w - 88
          }, renderTextImage);
          curY -= Math.max(20, r.height + 10);
        }
        if (op.image) {
          const img = await embedImageFromRef(pdfDoc, op.image, resolveAssetBytes);
          const maxW = w - 88;
          const aspect = img.height / Math.max(1, img.width);
          let imgW = Math.min(maxW, Number(op.image_width) || maxW);
          let imgH = imgW * aspect;
          const availH = Math.max(80, curY - 48);
          if (imgH > availH) {
            imgH = availH;
            imgW = imgH / Math.max(0.01, aspect);
          }
          newPage.drawImage(img, { x: (w - imgW) / 2, y: Math.max(48, curY - imgH), width: imgW, height: imgH });
        }
        appliedOps.push(`add_page(${op.template || 'blank'} @${insertIdx + 1})`);
      }
    } else if (kind === 'delete_pages') {
      const targetSpec = op.pages ?? op.page_range;
      const toDelete = parsePageSelection(targetSpec, count);
      if (toDelete.length >= count) {
        throw new Error(`不能删除全部 ${count} 页，PDF 至少须保留 1 页。`);
      }
      for (let i = toDelete.length - 1; i >= 0; i--) {
        pdfDoc.removePage(toDelete[i]);
      }
      appliedOps.push(`delete_pages(${toDelete.map(i => i + 1).join(',')})`);
    } else if (kind === 'reorder_pages') {
      const orderSpec = op.order ?? op.pages;
      const indices = parsePageSelection(orderSpec, count, { keepOrder: true });
      const reordered = await PDFDocument.create();
      const copied = await reordered.copyPages(pdfDoc, indices);
      for (const p of copied) reordered.addPage(p);
      // 保留文档元数据
      if (pdfDoc.getTitle()) reordered.setTitle(pdfDoc.getTitle());
      if (pdfDoc.getAuthor()) reordered.setAuthor(pdfDoc.getAuthor());
      if (pdfDoc.getSubject()) reordered.setSubject(pdfDoc.getSubject());
      pdfDoc = reordered;
      fonts = await loadFonts(pdfDoc);
      appliedOps.push(`reorder_pages([${indices.map(i => i + 1).join(',')}])`);
    } else if (kind === 'extract_pages' || kind === 'split_pdf') {
      const extractSpec = op.pages ?? op.page_range;
      const indices = parsePageSelection(extractSpec, count, { keepOrder: true });
      const extracted = await PDFDocument.create();
      const copied = await extracted.copyPages(pdfDoc, indices);
      for (const p of copied) extracted.addPage(p);
      if (pdfDoc.getTitle()) extracted.setTitle(pdfDoc.getTitle());
      if (pdfDoc.getAuthor()) extracted.setAuthor(pdfDoc.getAuthor());
      pdfDoc = extracted;
      fonts = await loadFonts(pdfDoc);
      appliedOps.push(`extract_pages([${indices.map(i => i + 1).join(',')}])`);
    } else if (kind === 'rotate_pages') {
      const targetSpec = op.pages ?? op.page_range ?? 'all';
      const indices = parsePageSelection(targetSpec, count);
      const rawAngle = Number(op.angle ?? 90);
      if (!Number.isFinite(rawAngle) || rawAngle % 90 !== 0) {
        throw new Error('旋转角度 angle 必须为 90 的整数倍（如 90、180、270、-90）。');
      }
      const mode = op.mode === 'absolute' ? 'absolute' : 'relative';
      for (const idx of indices) {
        const page = pdfDoc.getPage(idx);
        const cur = page.getRotation()?.angle || 0;
        const nextAngle = mode === 'absolute' ? ((rawAngle % 360) + 360) % 360 : (((cur + rawAngle) % 360) + 360) % 360;
        page.setRotation(degrees(nextAngle));
      }
      appliedOps.push(`rotate_pages(${indices.length}页, ${rawAngle}°)`);
    } else if (kind === 'crop_or_scale') {
      const targetSpec = op.pages ?? op.page_range ?? 'all';
      const indices = parsePageSelection(targetSpec, count);
      for (const idx of indices) {
        const page = pdfDoc.getPage(idx);
        const { width, height } = page.getSize();
        if (typeof op.scale === 'number' && Number.isFinite(op.scale) && op.scale >= 0.2 && op.scale <= 3.0) {
          page.scale(op.scale, op.scale);
        }
        if (op.crop && typeof op.crop === 'object') {
          const cx = Math.max(0, Number(op.crop.x) || 0);
          const cy = Math.max(0, Number(op.crop.y) || 0);
          const cw = Math.max(36, Math.min(width - cx, Number(op.crop.width) || width - cx));
          const ch = Math.max(36, Math.min(height - cy, Number(op.crop.height) || height - cy));
          page.setCropBox(cx, cy, cw, ch);
        } else if (op.margins && typeof op.margins === 'object') {
          const left = Math.max(0, Number(op.margins.left) || 0);
          const right = Math.max(0, Number(op.margins.right) || 0);
          const bottom = Math.max(0, Number(op.margins.bottom) || 0);
          const top = Math.max(0, Number(op.margins.top) || 0);
          const cw = Math.max(36, width - left - right);
          const ch = Math.max(36, height - top - bottom);
          page.setCropBox(left, bottom, cw, ch);
        }
        const resizeTarget = op.resize_to || op.resizeTo;
        if (resizeTarget) {
          const [tw, th] = resolvePageSize({ pageSize: resizeTarget, landscape: op.landscape });
          page.setSize(tw, th);
        }
      }
      appliedOps.push(`crop_or_scale(${indices.length}页)`);
    } else if (kind === 'add_header_footer') {
      const targetSpec = op.pages ?? op.page_range ?? 'all';
      const indices = parsePageSelection(targetSpec, count);
      const skipFirst = !!(op.skip_first_page ?? op.skipFirstPage);
      const fontSize = Math.max(7, Math.min(20, Number(op.font_size ?? op.fontSize) || 9.5));
      const color = op.color || '#5c6573';
      const marginY = Math.max(12, Math.min(72, Number(op.margin_y ?? op.marginY) || 22));
      const pageNumbersRaw = op.page_numbers ?? op.pageNumbers;
      const numFormat = typeof pageNumbersRaw === 'string'
        ? pageNumbersRaw
        : (op.page_number_format || op.pageNumberFormat || '{page} / {total}');
      const showPageNumbers = Boolean(pageNumbersRaw);

      for (const idx of indices) {
        if (skipFirst && idx === 0) continue;
        const page = pdfDoc.getPage(idx);
        const w = page.getWidth();
        const h = page.getHeight();
        const pageNum = idx + 1;
        const expand = str => String(str)
          .replace(/\{page\}/gi, () => String(pageNum))
          .replace(/\{total\}/gi, () => String(count));

        if (op.header) {
          await drawFlexibleText(pdfDoc, page, fonts, {
            text: expand(op.header),
            x: w / 2,
            y: h - marginY,
            fontSize,
            color,
            align: 'center',
            maxWidth: w - 72,
            noWrap: true
          }, renderTextImage);
        }
        const footerLeft = op.footer ? expand(op.footer) : '';
        const numText = showPageNumbers ? expand(numFormat) : '';
        if (footerLeft && numText) {
          await drawFlexibleText(pdfDoc, page, fonts, {
            text: footerLeft,
            x: 36,
            y: marginY,
            fontSize,
            color,
            align: 'left',
            maxWidth: w * 0.65,
            noWrap: true
          }, renderTextImage);
          await drawFlexibleText(pdfDoc, page, fonts, {
            text: numText,
            x: w - 36,
            y: marginY,
            fontSize,
            color,
            align: 'right',
            maxWidth: w * 0.3,
            noWrap: true
          }, renderTextImage);
        } else if (footerLeft || numText) {
          await drawFlexibleText(pdfDoc, page, fonts, {
            text: footerLeft || numText,
            x: w / 2,
            y: marginY,
            fontSize,
            color,
            align: 'center',
            maxWidth: w - 72,
            noWrap: true
          }, renderTextImage);
        }
      }
      appliedOps.push(`add_header_footer(${indices.length}页)`);
    } else if (kind === 'add_watermark') {
      const text = String(op.text || '').trim();
      if (!text) throw new Error('add_watermark 需要非空的 text 水印文字。');
      const targetSpec = op.pages ?? op.page_range ?? 'all';
      const indices = parsePageSelection(targetSpec, count);
      const opacity = typeof op.opacity === 'number' ? Math.max(0.05, Math.min(0.85, op.opacity)) : 0.18;
      const style = op.style || 'diagonal';
      const fontSize = Math.max(12, Math.min(96, Number(op.font_size ?? op.fontSize) || (style === 'stamp' ? 22 : 42)));
      const angle = typeof op.angle === 'number' ? op.angle : (style === 'banner' ? 0 : (style === 'stamp' ? -15 : 35));
      const color = op.color || (style === 'stamp' ? '#b93a2e' : '#5c6573');

      for (const idx of indices) {
        const page = pdfDoc.getPage(idx);
        const w = page.getWidth();
        const h = page.getHeight();
        const cx = style === 'stamp' ? w - 120 : w / 2;
        const cy = style === 'banner' ? h - 40 : (style === 'stamp' ? h - 84 : h / 2);
        await drawFlexibleText(pdfDoc, page, fonts, {
          text,
          x: cx,
          y: cy,
          fontSize,
          bold: true,
          color,
          opacity,
          angle,
          align: 'center',
          stamp: style === 'stamp',
          borderColor: style === 'stamp' ? color : null,
          maxWidth: w * 0.85
        }, renderTextImage);
      }
      appliedOps.push(`add_watermark(${style}, ${indices.length}页)`);
    } else if (kind === 'add_overlay') {
      const pageTarget = op.page != null ? [op.page] : (op.pages ?? op.page_range ?? [1]);
      const indices = parsePageSelection(pageTarget, count);
      const overlayKind = op.kind || 'text';

      for (const idx of indices) {
        const page = pdfDoc.getPage(idx);
        const coord = resolveOverlayCoord(page, op);
        if (overlayKind === 'highlight') {
          const bw = coord.toW(op.width, 180);
          const bh = coord.toH(op.height, 22);
          const bx = coord.toX(op.x ?? (coord.normalized ? 0.1 : 48));
          const by = coord.toY(op.y ?? (coord.normalized ? 0.2 : 680), bh);
          page.drawRectangle({
            x: bx, y: by, width: bw, height: bh,
            color: toPdfRgb(op.color || '#fde047'),
            opacity: typeof op.opacity === 'number' ? Math.max(0.05, Math.min(0.85, op.opacity)) : 0.35
          });
        } else if (overlayKind === 'rect' || overlayKind === 'box') {
          const bw = coord.toW(op.width, 200);
          const bh = coord.toH(op.height, 80);
          const bx = coord.toX(op.x ?? (coord.normalized ? 0.1 : 48));
          const by = coord.toY(op.y ?? (coord.normalized ? 0.2 : 620), bh);
          page.drawRectangle({
            x: bx, y: by, width: bw, height: bh,
            ...(op.fill_color || op.fillColor ? { color: toPdfRgb(op.fill_color || op.fillColor) } : {}),
            borderColor: toPdfRgb(op.border_color || op.borderColor || op.color || '#2758a8'),
            borderWidth: Number(op.border_width ?? op.borderWidth) || 1.2,
            opacity: typeof op.opacity === 'number' ? Math.max(0.05, Math.min(1, op.opacity)) : 1
          });
        } else if (overlayKind === 'line') {
          const x1 = coord.toX(op.x1 ?? op.x ?? 48);
          const y1 = coord.toY(op.y1 ?? op.y ?? 700, 0);
          const x2 = coord.toX(op.x2 ?? (coord.normalized ? 0.9 : coord.w - 48));
          const y2 = coord.toY(op.y2 ?? op.y ?? 700, 0);
          page.drawLine({
            start: { x: x1, y: y1 },
            end: { x: x2, y: y2 },
            thickness: Number(op.thickness) || 1.5,
            color: toPdfRgb(op.color || '#2758a8'),
            opacity: typeof op.opacity === 'number' ? Math.max(0.05, Math.min(1, op.opacity)) : 1
          });
        } else if (overlayKind === 'image') {
          const img = await embedImageFromRef(pdfDoc, op.asset || op.image, resolveAssetBytes);
          const aspect = img.height / Math.max(1, img.width);
          const bw = coord.toW(op.width, Math.min(240, coord.w * 0.45));
          const bh = op.height != null ? coord.toH(op.height, bw * aspect) : bw * aspect;
          const bx = coord.toX(op.x ?? (coord.normalized ? 0.1 : 48));
          const by = coord.toY(op.y ?? (coord.normalized ? 0.2 : 520), bh);
          page.drawImage(img, {
            x: bx, y: by, width: bw, height: bh,
            opacity: typeof op.opacity === 'number' ? Math.max(0.05, Math.min(1, op.opacity)) : 1
          });
        } else if (overlayKind === 'callout') {
          const bw = coord.toW(op.width, Math.min(340, coord.w - 96));
          const bx = coord.toX(op.x ?? (coord.normalized ? 0.08 : 48));
          const by = coord.toY(op.y ?? (coord.normalized ? 0.15 : 680), 0);
          await drawFlexibleText(pdfDoc, page, fonts, {
            text: op.text || '',
            x: bx,
            y: by,
            fontSize: Number(op.font_size ?? op.fontSize) || 11.5,
            bold: !!op.bold,
            color: op.color || '#1d222b',
            bgColor: op.bg_color || op.bgColor || '#f4f7fc',
            borderColor: op.border_color || op.borderColor || '#2758a8',
            maxWidth: bw,
            opacity: op.opacity ?? 0.96,
            forceRaster: true,
            anchorTop: coord.normalized
          }, renderTextImage);
        } else if (overlayKind === 'stamp') {
          const bx = coord.toX(op.x ?? (coord.normalized ? 0.72 : coord.w - 140));
          const by = coord.toY(op.y ?? (coord.normalized ? 0.1 : coord.h - 90), 0);
          await drawFlexibleText(pdfDoc, page, fonts, {
            text: op.text || '已审阅',
            x: bx,
            y: by,
            fontSize: Number(op.font_size ?? op.fontSize) || 16,
            bold: true,
            color: op.color || '#b93a2e',
            borderColor: op.border_color || op.borderColor || op.color || '#b93a2e',
            stamp: true,
            angle: typeof op.angle === 'number' ? op.angle : -12,
            opacity: op.opacity ?? 0.88,
            maxWidth: coord.toW(op.width, 220),
            anchorTop: coord.normalized
          }, renderTextImage);
        } else {
          // text
          const bx = coord.toX(op.x ?? (coord.normalized ? 0.08 : 48));
          const by = coord.toY(op.y ?? (coord.normalized ? 0.12 : coord.h - 72), 0);
          await drawFlexibleText(pdfDoc, page, fonts, {
            text: op.text || '',
            x: bx,
            y: by,
            fontSize: Number(op.font_size ?? op.fontSize) || 12,
            bold: !!op.bold,
            color: op.color || '#1d222b',
            angle: op.angle,
            opacity: op.opacity ?? 1,
            maxWidth: coord.toW(op.width, coord.w - 96),
            anchorTop: coord.normalized
          }, renderTextImage);
        }
      }
      appliedOps.push(`add_overlay(${overlayKind}, ${indices.length}页)`);
    } else if (kind === 'merge_pdfs') {
      if (!Array.isArray(op.sources) || !op.sources.length) {
        throw new Error('merge_pdfs 需要提供 sources 列表。');
      }
      let insertPos = op.position === 'prepend'
        ? 0
        : (Number.isInteger(op.at) ? Math.max(0, Math.min(count, op.at - 1)) : pdfDoc.getPageCount());
      let mergedCount = 0;
      for (const srcItem of op.sources) {
        let srcBytes = null;
        let srcPagesSpec = null;
        if (srcItem instanceof Uint8Array) {
          srcBytes = srcItem;
        } else if (typeof srcItem === 'string') {
          srcBytes = resolveAssetBytes?.(srcItem)?.bytes;
        } else if (srcItem && typeof srcItem === 'object') {
          srcPagesSpec = srcItem.pages ?? srcItem.page_range ?? null;
          if (srcItem.bytes instanceof Uint8Array) srcBytes = srcItem.bytes;
          else if (srcItem.asset) srcBytes = resolveAssetBytes?.(srcItem.asset)?.bytes;
        }
        if (!srcBytes || !isPDFBytes(srcBytes)) {
          throw new Error(`merge_pdfs 无法加载来源 PDF：${typeof srcItem === 'string' ? srcItem : (srcItem?.asset || '未知来源')}`);
        }
        const otherDoc = await PDFDocument.load(srcBytes, { ignoreEncryption: true });
        if (otherDoc.isEncrypted) {
          throw new Error(`合并来源 PDF 已受加密保护，暂不支持直接合并：${typeof srcItem === 'string' ? srcItem : (srcItem?.asset || '未知来源')}`);
        }
        const otherIndices = parsePageSelection(srcPagesSpec, otherDoc.getPageCount(), { keepOrder: true });
        const copied = await pdfDoc.copyPages(otherDoc, otherIndices);
        for (const p of copied) {
          pdfDoc.insertPage(insertPos++, p);
          mergedCount++;
        }
      }
      appliedOps.push(`merge_pdfs(+${mergedCount}页)`);
    } else if (kind === 'set_metadata') {
      if (op.title != null) pdfDoc.setTitle(String(op.title).slice(0, 200));
      if (op.author != null) pdfDoc.setAuthor(String(op.author).slice(0, 120));
      if (op.subject != null) pdfDoc.setSubject(String(op.subject).slice(0, 240));
      if (op.creator != null) pdfDoc.setCreator(String(op.creator).slice(0, 120));
      if (Array.isArray(op.keywords)) pdfDoc.setKeywords(op.keywords.map(String));
      else if (typeof op.keywords === 'string') pdfDoc.setKeywords(op.keywords.split(/[,，\s]+/).filter(Boolean));
      appliedOps.push('set_metadata');
    } else if (kind === 'fill_form') {
      if (!Array.isArray(op.fields) || !op.fields.length) {
        throw new Error('fill_form 需要提供 fields 数组。');
      }
      const form = pdfDoc.getForm();
      let filled = 0;
      for (const item of op.fields) {
        if (!item?.name) continue;
        if (typeof item.checked === 'boolean') {
          const cb = form.getCheckBox(item.name);
          if (item.checked) cb.check();
          else cb.uncheck();
          filled++;
        } else if (item.value != null) {
          const tf = form.getTextField(item.name);
          tf.setText(String(item.value));
          filled++;
        }
      }
      if (op.flatten) form.flatten();
      appliedOps.push(`fill_form(${filled}项)`);
    } else {
      throw new Error(`不支持的 PDF 编辑操作：${kind}`);
    }
  }

  const outBytes = new Uint8Array(await pdfDoc.save());
  const verified = await inspectPDFBytes(outBytes, { includeText: false });
  return {
    bytes: outBytes,
    pageCount: verified.pageCount,
    byteLength: outBytes.length,
    appliedOps,
    pages: verified.pages
  };
}

// ───────── 4. AI 工具集注册（inspect_pdf / create_pdf / edit_pdf / export_pdf） ─────────

export function pdfTools({
  draft,
  define,
  commitDraft,
  readOnly = false,
  pdfBridge = null,
  queueVisual = null,
  renderTextImage = null
}) {
  const resolveAssetBytes = ref => {
    const asset = resolveProjectAsset(draft(), ref);
    if (!asset) return null;
    return { asset, bytes: decodeDataURLBytes(asset.url) };
  };

  const resolvePDF = target => {
    const asset = resolveProjectAsset(draft(), target, { mimePrefix: 'application/pdf' });
    if (!asset) {
      const available = listPDFs(draft());
      if (!available.length) throw new Error('当前工作区没有 PDF 文档，请先导入 PDF 或用 create_pdf 制作。');
      throw new Error(`找不到目标 PDF "${target}"。可用 PDF：${available.map(p => `${p.name}(${p.token})`).join('、')}`);
    }
    return { asset, bytes: decodeDataURLBytes(asset.url) };
  };

  const tools = {};
  const includeInspect = !readOnly || listPDFs(draft()).length > 0 || Boolean(pdfBridge);

  if (includeInspect) {
    tools.inspect_pdf = define(
      'inspect_pdf',
      '查 PDF 页数、尺寸、文本与大纲（可选 render_page 附图）。',
      z.looseObject({
        target: z.string().max(160).optional(),
        render_page: z.number().int().min(1).max(2000).optional()
      }),
      async ({ target, include_text = true, max_pages = 30, render_page }) => {
        const all = listPDFs(draft());
        if (!all.length) {
          return { ok: true, pdfCount: 0, pdfs: [], note: '当前工作区还没有 PDF，可提示用户导入本地 PDF 或调用 create_pdf 制作。' };
        }
        const { asset, bytes } = resolvePDF(target);
        const info = await inspectPDFBytes(bytes, {
          nativeBridge: pdfBridge,
          includeText: include_text,
          maxPages: max_pages
        });
        let pageImageAttached = false;
        if (render_page != null && typeof pdfBridge?.renderPage === 'function') {
          if (render_page > info.pageCount) {
            throw new Error(`render_page=${render_page} 超出范围（共 ${info.pageCount} 页）。`);
          }
          const snap = await pdfBridge.renderPage(bytes, render_page - 1);
          if (snap?.dataURL && typeof queueVisual === 'function') {
            queueVisual(`PDF 预览 · ${asset.name} 第 ${render_page}/${info.pageCount} 页`, snap.dataURL, false);
            pageImageAttached = true;
          }
        }
        return {
          ...info,
          id: asset.id,
          token: 'inkasset://' + asset.id,
          name: asset.name,
          pageImageAttached,
          pdfs: all
        };
      }
    );
  }

  if (readOnly) return tools;

  tools.create_pdf = define(
    'create_pdf',
    '制作离线 PDF（html/markdown 生成中文与 KaTeX 矢量 PDF；或 pages/template/page_size/header/footer/page_numbers/watermark）。',
    z.looseObject({
      name: z.string().max(120).optional(),
      title: z.string().max(200).optional(),
      html: z.string().max(240000).optional(),
      markdown: z.string().max(120000).optional(),
      pages: z.array(z.looseObject({})).max(80).optional()
    }),
    async args => {
      const created = await createPDFBytes(args, {
        nativeBridge: pdfBridge,
        resolveAssetBytes,
        renderTextImage
      });
      const replaceAsset = args.replace_target
        ? resolveProjectAsset(draft(), args.replace_target, { mimePrefix: 'application/pdf' })
        : null;
      const pdfName = args.name || (args.title ? args.title + '.pdf' : '新建文档.pdf');
      const added = addPDF(draft(), pdfName, created.bytes, replaceAsset?.id ?? null);
      const committed = commitDraft(added.project);
      return {
        ok: true,
        ...committed,
        id: added.id,
        token: added.token,
        name: added.name,
        pageCount: created.pageCount,
        byteLength: created.byteLength,
        engine: created.engine,
        ...(created.fallbackReason ? { fallbackReason: created.fallbackReason } : {}),
        pages: created.pages
      };
    }
  );

  tools.edit_pdf = define(
    'edit_pdf',
    '用 pdf-lib 编辑 PDF（op: add_page/delete_pages/reorder_pages/rotate_pages/crop_or_scale/add_header_footer/add_watermark/add_overlay/merge_pdfs/extract_pages/split_pdf/set_metadata/fill_form）。',
    z.object({
      target: z.string().max(160).optional(),
      save_as: z.string().max(120).optional(),
      operations: z.array(z.looseObject({ op: z.string().min(1).max(40) })).min(1).max(40)
    }),
    async ({ target, save_as, operations }) => {
      const { asset, bytes } = resolvePDF(target);
      const edited = await editPDFBytes(bytes, operations, {
        resolveAssetBytes,
        nativeBridge: pdfBridge,
        renderTextImage
      });
      const replaceId = save_as ? null : asset.id;
      const nextName = save_as || asset.name;
      const added = addPDF(draft(), nextName, edited.bytes, replaceId);
      const committed = commitDraft(added.project);
      return {
        ok: true,
        ...committed,
        id: added.id,
        token: added.token,
        name: added.name,
        pageCount: edited.pageCount,
        byteLength: edited.byteLength,
        appliedOps: edited.appliedOps,
        pages: edited.pages
      };
    }
  );

  tools.export_pdf = define(
    'export_pdf',
    '导出 PDF（destination: workspace/export/shelf）。',
    z.looseObject({
      target: z.string().max(160).optional(),
      destination: z.enum(['workspace', 'export', 'shelf']).optional()
    }),
    async ({ target, destination = 'workspace', name }) => {
      const { asset, bytes } = resolvePDF(target);
      const exportName = name || asset.name;
      const info = await inspectPDFBytes(bytes, { includeText: false });
      if (destination === 'export') {
        if (typeof pdfBridge?.exportPDF !== 'function') {
          return {
            ok: true,
            exported: false,
            destination,
            id: asset.id,
            token: 'inkasset://' + asset.id,
            name: exportName,
            pageCount: info.pageCount,
            byteLength: bytes.length,
            note: 'PDF 已保存在工作区，请在 PDF 面板点击「导出 PDF」。'
          };
        }
        const saved = await pdfBridge.exportPDF(bytes, exportName);
        return {
          ok: true,
          exported: !!saved,
          destination,
          id: asset.id,
          token: 'inkasset://' + asset.id,
          name: exportName,
          pageCount: info.pageCount,
          byteLength: bytes.length
        };
      }
      if (destination === 'shelf') {
        if (typeof pdfBridge?.saveToShelf !== 'function') {
          return {
            ok: true,
            savedToShelf: false,
            destination,
            id: asset.id,
            token: 'inkasset://' + asset.id,
            name: exportName,
            pageCount: info.pageCount,
            byteLength: bytes.length,
            note: 'PDF 已保存在工作区，请在 PDF 面板点击「放入书架」。'
          };
        }
        const shelfRes = await pdfBridge.saveToShelf(bytes, exportName);
        return {
          ok: true,
          savedToShelf: !!shelfRes?.saved,
          mode: shelfRes?.mode || 'shelf',
          notebookID: shelfRes?.notebookID || null,
          destination,
          id: asset.id,
          token: 'inkasset://' + asset.id,
          name: exportName,
          pageCount: info.pageCount,
          byteLength: bytes.length
        };
      }
      return {
        ok: true,
        destination: 'workspace',
        id: asset.id,
        token: 'inkasset://' + asset.id,
        name: exportName,
        pageCount: info.pageCount,
        byteLength: bytes.length,
        note: 'PDF 已就绪并可在工作区「PDF」标签页预览、导出或放入书架。'
      };
    }
  );

  return tools;
}

export { encodeBytesBase64, decodeBase64Bytes };
