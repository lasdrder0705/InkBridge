// =====================================================================
// 墨页 InkBridge · High-DPI 2D 手写渲染、8 种笔刷、图形吸附、擦除与套索引擎
// =====================================================================

import { PAPER_COLORS, TAPE_STYLES } from './constants.js';

// ---------- 颜色与几何辅助 ----------

function hexToRgba(hex, alpha = 1) {
  const clean = String(hex || '#1C1E22').replace('#', '');
  let r = 28;
  let g = 30;
  let b = 34;
  if (clean.length === 3) {
    r = parseInt(clean[0] + clean[0], 16);
    g = parseInt(clean[1] + clean[1], 16);
    b = parseInt(clean[2] + clean[2], 16);
  } else if (clean.length >= 6) {
    r = parseInt(clean.slice(0, 2), 16);
    g = parseInt(clean.slice(2, 4), 16);
    b = parseInt(clean.slice(4, 6), 16);
  }
  return `rgba(${r}, ${g}, ${b}, ${Math.max(0, Math.min(1, alpha))})`;
}

// 按画布实际缩放柔化整笔轮廓，同一笔内部的采样点不会逐点叠深。
function softenInk(ctx, radius, color) {
  const transform = ctx.getTransform();
  const blur = Math.max(0.5, radius * Math.hypot(transform.a, transform.b));
  if ('filter' in ctx) {
    ctx.filter = 'blur(' + blur + 'px)';
  } else {
    ctx.shadowColor = color;
    ctx.shadowBlur = blur * 2;
  }
}

export function drawLaserSpot(ctx, x, y, color, radius = 16) {
  const glow = ctx.createRadialGradient(x, y, 0, x, y, radius);
  glow.addColorStop(0, '#FFFFFF');
  glow.addColorStop(0.12, '#FFFFFF');
  glow.addColorStop(0.23, color);
  glow.addColorStop(0.34, hexToRgba(color, 0.85));
  glow.addColorStop(0.51, hexToRgba(color, 0.40));
  glow.addColorStop(0.76, hexToRgba(color, 0.10));
  glow.addColorStop(1, hexToRgba(color, 0));
  ctx.save();
  ctx.fillStyle = glow;
  ctx.fillRect(x - radius, y - radius, radius * 2, radius * 2);
  ctx.restore();
}

export function drawLaserTrail(ctx, pts, color, alpha) {
  if (!pts.length) return;
  ctx.save();
  ctx.globalAlpha = alpha;
  if (pts.length === 1) {
    drawLaserSpot(ctx, pts[0].x, pts[0].y, color, 9);
  } else {
    ctx.lineCap = 'round';
    ctx.lineJoin = 'round';
    ctx.beginPath();
    drawSmoothPolyline(ctx, pts);
    ctx.save();
    ctx.lineWidth = 11;
    ctx.strokeStyle = color;
    softenInk(ctx, 3.55, color);
    ctx.stroke();
    ctx.restore();
    ctx.lineWidth = 2.4;
    ctx.strokeStyle = '#FFFFFF';
    ctx.globalAlpha = alpha * 0.94;
    ctx.stroke();
  }
  ctx.restore();
}

export function dist(a, b) {
  const dx = (b.x ?? 0) - (a.x ?? 0);
  const dy = (b.y ?? 0) - (a.y ?? 0);
  return Math.hypot(dx, dy);
}

export function pointToSegmentDist(p, a, b) {
  const dx = b.x - a.x;
  const dy = b.y - a.y;
  const lenSq = dx * dx + dy * dy;
  if (lenSq < 1e-6) return dist(p, a);
  let t = ((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq;
  t = Math.max(0, Math.min(1, t));
  return Math.hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy));
}

export function getStrokeBounds(stroke) {
  if (!stroke || !stroke.points || stroke.points.length === 0) {
    return { x: 0, y: 0, width: 0, height: 0, minX: 0, minY: 0, maxX: 0, maxY: 0 };
  }
  let minX = Infinity;
  let minY = Infinity;
  let maxX = -Infinity;
  let maxY = -Infinity;
  for (const pt of stroke.points) {
    if (pt.x < minX) minX = pt.x;
    if (pt.y < minY) minY = pt.y;
    if (pt.x > maxX) maxX = pt.x;
    if (pt.y > maxY) maxY = pt.y;
  }
  const pad = Math.max(4, (stroke.width || 2) * 0.8);
  minX -= pad;
  minY -= pad;
  maxX += pad;
  maxY += pad;
  return { x: minX, y: minY, width: maxX - minX, height: maxY - minY, minX, minY, maxX, maxY };
}

export function getMultiStrokeBounds(strokes) {
  if (!strokes || strokes.length === 0) return null;
  let minX = Infinity;
  let minY = Infinity;
  let maxX = -Infinity;
  let maxY = -Infinity;
  for (const s of strokes) {
    const b = getStrokeBounds(s);
    if (b.minX < minX) minX = b.minX;
    if (b.minY < minY) minY = b.minY;
    if (b.maxX > maxX) maxX = b.maxX;
    if (b.maxY > maxY) maxY = b.maxY;
  }
  if (!Number.isFinite(minX)) return null;
  return { x: minX, y: minY, width: Math.max(12, maxX - minX), height: Math.max(12, maxY - minY), minX, minY, maxX, maxY };
}

export function pointInPolygon(pt, polygon) {
  let inside = false;
  for (let i = 0, j = polygon.length - 1; i < polygon.length; j = i++) {
    const xi = polygon[i].x;
    const yi = polygon[i].y;
    const xj = polygon[j].x;
    const yj = polygon[j].y;
    const intersect = ((yi > pt.y) !== (yj > pt.y))
      && (pt.x < ((xj - xi) * (pt.y - yi)) / (yj - yi + 1e-9) + xi);
    if (intersect) inside = !inside;
  }
  return inside;
}

// ---------- 纸张底纹绘制 ----------

export function drawPaperBackground(ctx, width, height, template = 'lined', paperColorId = 'ivory') {
  const palette = PAPER_COLORS.find((p) => p.id === paperColorId) || PAPER_COLORS[0];
  ctx.save();
  ctx.fillStyle = palette.hex;
  ctx.fillRect(0, 0, width, height);

  if (template === 'lined') {
    ctx.strokeStyle = palette.rule;
    ctx.lineWidth = 1;
    const topPad = 76;
    const step = 32;
    ctx.beginPath();
    for (let y = topPad; y < height - 20; y += step) {
      ctx.moveTo(0, y + 0.5);
      ctx.lineTo(width, y + 0.5);
    }
    ctx.stroke();
    // 左侧留白红线
    ctx.strokeStyle = palette.margin;
    ctx.beginPath();
    ctx.moveTo(74.5, 0);
    ctx.lineTo(74.5, height);
    ctx.stroke();
  } else if (template === 'grid') {
    const step = 24;
    ctx.strokeStyle = palette.grid;
    ctx.lineWidth = 1;
    ctx.beginPath();
    for (let x = step; x < width; x += step) {
      ctx.moveTo(x + 0.5, 0);
      ctx.lineTo(x + 0.5, height);
    }
    for (let y = step; y < height; y += step) {
      ctx.moveTo(0, y + 0.5);
      ctx.lineTo(width, y + 0.5);
    }
    ctx.stroke();
  } else if (template === 'dot') {
    const step = 24;
    ctx.fillStyle = palette.isDark ? 'rgba(255,255,255,0.18)' : 'rgba(28,30,34,0.18)';
    for (let y = step; y < height; y += step) {
      for (let x = step; x < width; x += step) {
        ctx.beginPath();
        ctx.arc(x, y, 1.15, 0, Math.PI * 2);
        ctx.fill();
      }
    }
  } else if (template === 'cornell') {
    const headerY = 92;
    const cueX = Math.round(width * 0.27);
    const summaryY = height - 156;
    ctx.strokeStyle = palette.rule;
    ctx.lineWidth = 1;
    ctx.beginPath();
    for (let y = headerY + 32; y < summaryY; y += 32) {
      ctx.moveTo(cueX, y + 0.5);
      ctx.lineTo(width, y + 0.5);
    }
    for (let y = summaryY + 32; y < height - 16; y += 32) {
      ctx.moveTo(24, y + 0.5);
      ctx.lineTo(width - 24, y + 0.5);
    }
    ctx.stroke();

    ctx.strokeStyle = palette.margin;
    ctx.lineWidth = 1.4;
    ctx.beginPath();
    ctx.moveTo(0, headerY + 0.5);
    ctx.lineTo(width, headerY + 0.5);
    ctx.moveTo(cueX + 0.5, headerY);
    ctx.lineTo(cueX + 0.5, summaryY);
    ctx.moveTo(0, summaryY + 0.5);
    ctx.lineTo(width, summaryY + 0.5);
    ctx.stroke();
  }
  ctx.restore();
}

// ---------- 8 种差异化真实笔刷渲染 ----------

function seededRand(seed) {
  const x = Math.sin(seed * 12.9898 + 78.233) * 43758.5453;
  return x - Math.floor(x);
}

function getDashArray(dash, width) {
  const w = Math.max(1.2, width);
  if (dash === 'dashed') return [w * 3.4, w * 2.4];
  if (dash === 'dotted') return [0.01, w * 2.5];
  return [];
}

function drawSmoothPolyline(ctx, points) {
  if (points.length === 0) return;
  if (points.length === 1) {
    ctx.moveTo(points[0].x, points[0].y);
    ctx.lineTo(points[0].x + 0.1, points[0].y + 0.1);
    return;
  }
  ctx.moveTo(points[0].x, points[0].y);
  if (points.length === 2) {
    ctx.lineTo(points[1].x, points[1].y);
    return;
  }
  for (let i = 1; i < points.length - 1; i++) {
    const midX = (points[i].x + points[i + 1].x) * 0.5;
    const midY = (points[i].y + points[i + 1].y) * 0.5;
    ctx.quadraticCurveTo(points[i].x, points[i].y, midX, midY);
  }
  const last = points[points.length - 1];
  ctx.lineTo(last.x, last.y);
}

function effectiveWidth(baseWidth, pt, prevPt, pressureEnabled, brush) {
  if (!pressureEnabled) return baseWidth;
  const p = typeof pt.p === 'number' && pt.p > 0 ? pt.p : 0.5;
  let speedFactor = 1;
  if (prevPt && typeof pt.t === 'number' && typeof prevPt.t === 'number') {
    const dt = Math.max(1, pt.t - prevPt.t);
    const v = dist(prevPt, pt) / dt; // px / ms
    speedFactor = Math.max(0.65, Math.min(1.25, 1.12 - v * 0.28));
  }
  const tiltMag = Math.hypot(pt.tx || 0, pt.ty || 0) / 90;
  const tiltBoost = brush === 'pencil' || brush === 'crayon' ? 1 + tiltMag * 0.85 : 1 + tiltMag * 0.25;
  if (brush === 'fountain') {
    return Math.max(0.5, baseWidth * (0.42 + p * 1.15) * speedFactor);
  }
  if (brush === 'ballpoint') {
    return Math.max(0.5, baseWidth * (0.72 + p * 0.55));
  }
  if (brush === 'watercolor') {
    return Math.max(1.5, baseWidth * (0.65 + p * 0.85));
  }
  return Math.max(0.5, baseWidth * (0.6 + p * 0.8) * tiltBoost);
}

// 复用离屏画布，确保荧光笔/水彩单笔自身重叠不脏底
let scratchCanvas = null;
let scratchCtx = null;

function ensureScratch(w, h) {
  if (typeof document === 'undefined') return null;
  if (!scratchCanvas) {
    scratchCanvas = document.createElement('canvas');
    scratchCtx = scratchCanvas.getContext('2d');
  }
  const cw = Math.max(1, Math.ceil(w));
  const ch = Math.max(1, Math.ceil(h));
  if (scratchCanvas.width !== cw || scratchCanvas.height !== ch) {
    scratchCanvas.width = cw;
    scratchCanvas.height = ch;
  } else {
    scratchCtx.clearRect(0, 0, cw, ch);
  }
  return { canvas: scratchCanvas, ctx: scratchCtx };
}

export function drawStroke(ctx, stroke, { selected = false, offsetX = 0, offsetY = 0, scaleX = 1, scaleY = 1, barrelRollEnabled = true } = {}) {
  if (!stroke || !stroke.points || stroke.points.length === 0) return;

  const pts = stroke.points;
  const brush = stroke.brush || 'fountain';
  const color = stroke.color || '#1C1E22';
  const baseW = Math.max(0.4, Number(stroke.width || 2.4));
  const opacity = typeof stroke.opacity === 'number' ? stroke.opacity : 1;
  const dash = stroke.dash || 'solid';
  const usePressure = stroke.pressure !== false && !stroke.snappedShape;
  const useBarrelRoll = barrelRollEnabled && stroke.barrelRoll !== false;

  ctx.save();
  if (offsetX !== 0 || offsetY !== 0 || scaleX !== 1 || scaleY !== 1) {
    ctx.translate(offsetX, offsetY);
    ctx.scale(scaleX, scaleY);
  }

  // 若已选中，先绘制柔和外光晕
  if (selected) {
    ctx.save();
    ctx.strokeStyle = 'rgba(30, 120, 255, 0.28)';
    ctx.lineWidth = baseW + 7;
    ctx.lineCap = 'round';
    ctx.lineJoin = 'round';
    ctx.beginPath();
    drawSmoothPolyline(ctx, pts);
    ctx.stroke();
    ctx.restore();
  }

  if (brush === 'highlighter') softenInk(ctx, baseW * 0.115, color);

  // 虚线 / 点线 / 吸附矢量标准图形：清晰矢量化绘制
  if (dash !== 'solid' || brush === 'monoline' || (stroke.snappedShape && brush !== 'highlighter')) {
    ctx.globalAlpha = opacity;
    ctx.strokeStyle = color;
    ctx.lineWidth = baseW;
    ctx.lineCap = 'round';
    ctx.lineJoin = 'round';
    ctx.setLineDash(getDashArray(dash, baseW));
    ctx.beginPath();
    drawSmoothPolyline(ctx, pts);
    ctx.stroke();
    if (stroke.arrowHead && stroke.arrowHead.length === 3) {
      ctx.setLineDash([]);
      ctx.beginPath();
      ctx.moveTo(stroke.arrowHead[0].x, stroke.arrowHead[0].y);
      ctx.lineTo(stroke.arrowHead[1].x, stroke.arrowHead[1].y);
      ctx.lineTo(stroke.arrowHead[2].x, stroke.arrowHead[2].y);
      ctx.stroke();
    }
    ctx.restore();
    return;
  }

  // 1. 荧光笔（单笔不脏底，平斜笔头，叠加自然透亮，支持笔身滚转调节笔锋角度）
  if (brush === 'highlighter') {
    const bounds = getStrokeBounds(stroke);
    const pad = baseW + 8;
    const bx = Math.floor(bounds.minX - pad);
    const by = Math.floor(bounds.minY - pad);
    const bw = Math.ceil(bounds.width + pad * 2);
    const bh = Math.ceil(bounds.height + pad * 2);
    const hasTwist = useBarrelRoll && pts.some((p) => typeof p.tw === 'number' && p.tw !== 0);
    const sc = ensureScratch(bw, bh);
    if (sc && bw < 4096 && bh < 4096) {
      const sctx = sc.ctx;
      sctx.save();
      sctx.translate(-bx, -by);
      if (hasTwist) {
        sctx.fillStyle = color;
        for (let i = 0; i < pts.length; i++) {
          const cur = pts[i];
          const prev = i > 0 ? pts[i - 1] : cur;
          const d = dist(prev, cur);
          const steps = Math.max(1, Math.ceil(d / 1.5));
          const ang = ((cur.tw || 0) * Math.PI) / 180;
          const halfMajor = baseW * 0.55;
          const halfMinor = Math.max(2, baseW * 0.18);
          for (let s = 0; s < steps; s++) {
            const t = steps === 1 ? 1 : s / steps;
            const cx = prev.x + (cur.x - prev.x) * t;
            const cy = prev.y + (cur.y - prev.y) * t;
            sctx.save();
            sctx.translate(cx, cy);
            sctx.rotate(ang);
            sctx.fillRect(-halfMajor, -halfMinor, halfMajor * 2, halfMinor * 2);
            sctx.restore();
          }
        }
      } else {
        sctx.strokeStyle = color;
        sctx.lineWidth = baseW;
        sctx.lineCap = 'butt';
        sctx.lineJoin = 'round';
        sctx.beginPath();
        drawSmoothPolyline(sctx, pts);
        sctx.stroke();
      }
      sctx.restore();

      ctx.globalAlpha = Math.min(0.62, opacity);
      ctx.drawImage(sc.canvas, bx, by);
    } else {
      ctx.globalAlpha = Math.min(0.55, opacity);
      ctx.strokeStyle = color;
      ctx.lineWidth = baseW;
      ctx.lineCap = 'butt';
      ctx.lineJoin = 'round';
      ctx.beginPath();
      drawSmoothPolyline(ctx, pts);
      ctx.stroke();
    }
    ctx.restore();
    return;
  }

  // 2. 水彩笔（柔和双层晕染 + 边缘微深色收边）
  if (brush === 'watercolor') {
    const bounds = getStrokeBounds(stroke);
    const pad = baseW * 1.6 + 12;
    const bx = Math.floor(bounds.minX - pad);
    const by = Math.floor(bounds.minY - pad);
    const bw = Math.ceil(bounds.width + pad * 2);
    const bh = Math.ceil(bounds.height + pad * 2);
    const sc = ensureScratch(bw, bh);
    if (sc && bw < 4096 && bh < 4096) {
      const sctx = sc.ctx;
      sctx.save();
      sctx.translate(-bx, -by);
      sctx.lineCap = 'round';
      sctx.lineJoin = 'round';
      // 底层扩散水晕
      sctx.strokeStyle = hexToRgba(color, 0.36);
      sctx.lineWidth = baseW * 1.38;
      sctx.shadowColor = hexToRgba(color, 0.45);
      sctx.shadowBlur = baseW * 0.45;
      sctx.beginPath();
      drawSmoothPolyline(sctx, pts);
      sctx.stroke();
      // 主体颜料层
      sctx.shadowBlur = 0;
      sctx.strokeStyle = hexToRgba(color, 0.62);
      sctx.lineWidth = baseW * 0.92;
      sctx.beginPath();
      drawSmoothPolyline(sctx, pts);
      sctx.stroke();
      sctx.restore();

      ctx.globalAlpha = opacity;
      ctx.drawImage(sc.canvas, bx, by);
    }
    ctx.restore();
    return;
  }

  // 3. 铅笔（石墨细颗粒质感，响应倾角与压感）
  if (brush === 'pencil') {
    ctx.fillStyle = color;
    const seedBase = (stroke.id ? stroke.id.charCodeAt(stroke.id.length - 1) : 7) * 13;
    for (let i = 0; i < pts.length; i++) {
      const cur = pts[i];
      const prev = i > 0 ? pts[i - 1] : cur;
      const d = dist(prev, cur);
      const steps = Math.max(1, Math.ceil(d / 1.4));
      const w = effectiveWidth(baseW, cur, prev, usePressure, 'pencil');
      const r = Math.max(0.8, w * 0.55);
      for (let s = 0; s < steps; s++) {
        const t = steps === 1 ? 1 : s / steps;
        const cx = prev.x + (cur.x - prev.x) * t;
        const cy = prev.y + (cur.y - prev.y) * t;
        const grains = Math.max(3, Math.min(14, Math.round(r * 2.4)));
        for (let g = 0; g < grains; g++) {
          const idx = seedBase + i * 31 + s * 17 + g * 7;
          const a = seededRand(idx) * Math.PI * 2;
          const rad = Math.sqrt(seededRand(idx + 3)) * r;
          const gx = cx + Math.cos(a) * rad;
          const gy = cy + Math.sin(a) * rad;
          const alpha = opacity * (0.18 + seededRand(idx + 5) * 0.42);
          ctx.globalAlpha = alpha;
          ctx.fillRect(gx, gy, 1.25, 1.25);
        }
      }
    }
    ctx.restore();
    return;
  }

  // 4. 蜡笔（粗纤维干笔蜡质颗粒纹理）
  if (brush === 'crayon') {
    ctx.fillStyle = color;
    const seedBase = (stroke.id ? stroke.id.charCodeAt(0) : 11) * 19;
    for (let i = 0; i < pts.length; i++) {
      const cur = pts[i];
      const prev = i > 0 ? pts[i - 1] : cur;
      const d = dist(prev, cur);
      const steps = Math.max(1, Math.ceil(d / 2.2));
      const w = effectiveWidth(baseW, cur, prev, usePressure, 'crayon');
      const r = Math.max(1.6, w * 0.58);
      for (let s = 0; s < steps; s++) {
        const t = steps === 1 ? 1 : s / steps;
        const cx = prev.x + (cur.x - prev.x) * t;
        const cy = prev.y + (cur.y - prev.y) * t;
        const specks = Math.max(5, Math.min(18, Math.round(r * 2.2)));
        for (let g = 0; g < specks; g++) {
          const idx = seedBase + i * 29 + s * 13 + g * 5;
          // 留出纸纹空隙感
          if (seededRand(idx + 11) < 0.22) continue;
          const a = seededRand(idx) * Math.PI * 2;
          const rad = Math.pow(seededRand(idx + 2), 0.72) * r;
          const sz = 1.4 + seededRand(idx + 4) * 2.1;
          ctx.globalAlpha = opacity * (0.45 + seededRand(idx + 6) * 0.48);
          ctx.fillRect(cx + Math.cos(a) * rad - sz * 0.5, cy + Math.sin(a) * rad - sz * 0.5, sz, sz);
        }
      }
    }
    ctx.restore();
    return;
  }

  // 5. 芦苇笔（扁平斜角书法笔锋，受笔身滚转 twist / 倾角驱动）
  if (brush === 'reed') {
    ctx.fillStyle = color;
    ctx.globalAlpha = opacity;
    for (let i = 0; i < pts.length; i++) {
      const cur = pts[i];
      const prev = i > 0 ? pts[i - 1] : cur;
      const d = dist(prev, cur);
      const steps = Math.max(1, Math.ceil(d / 1.2));
      const w = effectiveWidth(baseW, cur, prev, usePressure, 'reed');
      const angleRad = useBarrelRoll && typeof cur.tw === 'number' && cur.tw !== 0
        ? (cur.tw * Math.PI) / 180
        : -Math.PI / 5;
      const halfMajor = w * 0.65;
      const halfMinor = Math.max(0.7, w * 0.16);
      for (let s = 0; s < steps; s++) {
        const t = steps === 1 ? 1 : s / steps;
        const cx = prev.x + (cur.x - prev.x) * t;
        const cy = prev.y + (cur.y - prev.y) * t;
        ctx.beginPath();
        ctx.ellipse(cx, cy, halfMajor, halfMinor, angleRad, 0, Math.PI * 2);
        ctx.fill();
      }
    }
    ctx.restore();
    return;
  }

  // 6. 钢笔 / 圆珠笔（压感与速度驱动的可变宽度平滑笔锋）
  ctx.fillStyle = color;
  ctx.strokeStyle = color;
  ctx.globalAlpha = opacity;
  ctx.lineCap = 'round';
  ctx.lineJoin = 'round';

  if (!usePressure || pts.length === 1) {
    ctx.lineWidth = baseW;
    ctx.beginPath();
    drawSmoothPolyline(ctx, pts);
    ctx.stroke();
    ctx.restore();
    return;
  }

  // 分段变宽圆端绘制，流畅无锯齿
  let prevW = effectiveWidth(baseW, pts[0], null, usePressure, brush);
  for (let i = 1; i < pts.length; i++) {
    const a = pts[i - 1];
    const b = pts[i];
    const nextW = effectiveWidth(baseW, b, a, usePressure, brush);
    // 轻微滤波防止粗细突变
    const smoothW = prevW * 0.45 + nextW * 0.55;
    ctx.lineWidth = smoothW;
    ctx.beginPath();
    ctx.moveTo(a.x, a.y);
    ctx.lineTo(b.x, b.y);
    ctx.stroke();
    prevW = smoothW;
  }

  ctx.restore();
}

// ---------- 记忆胶带渲染（覆盖态斜纹 / 揭晓态柔和虚线框） ----------

export function drawTape(ctx, tape, { hovered = false } = {}) {
  if (!tape) return;
  const style = TAPE_STYLES.find((t) => t.id === tape.styleId) || TAPE_STYLES[0];
  const { x1, y1, x2, y2 } = tape;
  const dx = x2 - x1;
  const dy = y2 - y1;
  const len = Math.max(24, Math.hypot(dx, dy));
  const angle = Math.atan2(dy, dx);
  const thick = Math.max(14, Number(tape.width || 28));

  ctx.save();
  ctx.translate(x1, y1);
  ctx.rotate(angle);

  const rx = 0;
  const ry = -thick / 2;
  const radius = 5;

  if (tape.revealed) {
    ctx.fillStyle = hexToRgba(style.bg, hovered ? 0.22 : 0.12);
    ctx.strokeStyle = hovered ? '#1E78FF' : style.ink;
    ctx.lineWidth = 1.3;
    ctx.setLineDash([5, 4]);
    roundRectPath(ctx, rx, ry, len, thick, radius);
    ctx.fill();
    ctx.stroke();
  } else {
    ctx.save();
    roundRectPath(ctx, rx, ry, len, thick, radius);
    ctx.clip();
    ctx.fillStyle = style.bg;
    ctx.fillRect(rx, ry, len, thick);

    // 柔和斜纹
    ctx.strokeStyle = style.stripe;
    ctx.lineWidth = 5;
    ctx.beginPath();
    for (let sx = -thick; sx < len + thick; sx += 14) {
      ctx.moveTo(sx, ry - 4);
      ctx.lineTo(sx + thick + 4, ry + thick + 4);
    }
    ctx.stroke();
    ctx.restore();

    ctx.strokeStyle = hovered ? '#1E78FF' : hexToRgba(style.ink, 0.35);
    ctx.lineWidth = hovered ? 1.8 : 1;
    roundRectPath(ctx, rx, ry, len, thick, radius);
    ctx.stroke();
  }

  ctx.restore();
}

function roundRectPath(ctx, x, y, w, h, r) {
  const rad = Math.min(r, w / 2, h / 2);
  ctx.beginPath();
  ctx.moveTo(x + rad, y);
  ctx.lineTo(x + w - rad, y);
  ctx.quadraticCurveTo(x + w, y, x + w, y + rad);
  ctx.lineTo(x + w, y + h - rad);
  ctx.quadraticCurveTo(x + w, y + h, x + w - rad, y + h);
  ctx.lineTo(x + rad, y + h);
  ctx.quadraticCurveTo(x, y + h, x, y + h - rad);
  ctx.lineTo(x, y + rad);
  ctx.quadraticCurveTo(x, y, x + rad, y);
  ctx.closePath();
}

export function hitTestTape(pt, tape) {
  if (!tape) return false;
  const d = pointToSegmentDist(pt, { x: tape.x1, y: tape.y1 }, { x: tape.x2, y: tape.y2 });
  return d <= Math.max(12, (tape.width || 28) * 0.55);
}

// ---------- 停顿自动吸附（Hold-to-Snap）几何图形识别 ----------

function rdpSimplify(points, epsilon) {
  if (points.length <= 2) return points.slice();
  let maxD = 0;
  let maxIdx = 0;
  const first = points[0];
  const last = points[points.length - 1];
  for (let i = 1; i < points.length - 1; i++) {
    const d = pointToSegmentDist(points[i], first, last);
    if (d > maxD) {
      maxD = d;
      maxIdx = i;
    }
  }
  if (maxD > epsilon) {
    const left = rdpSimplify(points.slice(0, maxIdx + 1), epsilon);
    const right = rdpSimplify(points.slice(maxIdx), epsilon);
    return left.slice(0, -1).concat(right);
  }
  return [first, last];
}

function sampleLine(a, b, steps = 24) {
  const pts = [];
  for (let i = 0; i <= steps; i++) {
    const t = i / steps;
    pts.push({ x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t, p: 0.5 });
  }
  return pts;
}

function samplePolygon(vertices, stepsPerEdge = 16) {
  const pts = [];
  for (let i = 0; i < vertices.length - 1; i++) {
    const seg = sampleLine(vertices[i], vertices[i + 1], stepsPerEdge);
    if (i > 0) seg.shift();
    pts.push(...seg);
  }
  return pts;
}

export function recognizeSnapShape(rawPoints) {
  if (!rawPoints || rawPoints.length < 5) return null;

  let pathLen = 0;
  let minX = Infinity;
  let minY = Infinity;
  let maxX = -Infinity;
  let maxY = -Infinity;
  for (let i = 0; i < rawPoints.length; i++) {
    const p = rawPoints[i];
    if (p.x < minX) minX = p.x;
    if (p.y < minY) minY = p.y;
    if (p.x > maxX) maxX = p.x;
    if (p.y > maxY) maxY = p.y;
    if (i > 0) pathLen += dist(rawPoints[i - 1], p);
  }
  const bw = maxX - minX;
  const bh = maxY - minY;
  const diag = Math.hypot(bw, bh);
  if (diag < 28 || pathLen < 30) return null;

  const first = rawPoints[0];
  const last = rawPoints[rawPoints.length - 1];
  const endDist = dist(first, last);

  // 1. 直线检测（带 0°/45°/90°/135° 吸附）
  let maxDevLine = 0;
  for (const p of rawPoints) {
    const d = pointToSegmentDist(p, first, last);
    if (d > maxDevLine) maxDevLine = d;
  }
  if (endDist > 26 && maxDevLine < Math.max(9, endDist * 0.085) && pathLen < endDist * 1.18) {
    let tx = last.x;
    let ty = last.y;
    const angle = Math.atan2(ty - first.y, tx - first.x);
    const snapStep = Math.PI / 4; // 45° 增量
    const nearest = Math.round(angle / snapStep) * snapStep;
    if (Math.abs(angle - nearest) < (8 * Math.PI) / 180) {
      tx = first.x + Math.cos(nearest) * endDist;
      ty = first.y + Math.sin(nearest) * endDist;
    }
    return {
      kind: 'line',
      label: '直线',
      points: sampleLine(first, { x: tx, y: ty }, 28),
    };
  }

  // 2. 箭头检测（前 72% 接近直线，末段折回形成箭头）
  const splitIdx = Math.floor(rawPoints.length * 0.72);
  if (splitIdx > 4 && rawPoints.length - splitIdx >= 3) {
    const tipCandidate = rawPoints[splitIdx];
    const shaftLen = dist(first, tipCandidate);
    if (shaftLen > 36) {
      let shaftDev = 0;
      for (let i = 0; i <= splitIdx; i++) {
        shaftDev = Math.max(shaftDev, pointToSegmentDist(rawPoints[i], first, tipCandidate));
      }
      const tailDistFromTip = dist(tipCandidate, last);
      const tailDistFromStart = dist(first, last);
      if (shaftDev < Math.max(9, shaftLen * 0.09) && tailDistFromTip > 10 && tailDistFromTip < shaftLen * 0.45 && tailDistFromStart < shaftLen) {
        const ang = Math.atan2(tipCandidate.y - first.y, tipCandidate.x - first.x);
        const headLen = Math.max(12, Math.min(24, shaftLen * 0.16));
        const spread = Math.PI / 6;
        const h1 = { x: tipCandidate.x - headLen * Math.cos(ang - spread), y: tipCandidate.y - headLen * Math.sin(ang - spread) };
        const h2 = { x: tipCandidate.x - headLen * Math.cos(ang + spread), y: tipCandidate.y - headLen * Math.sin(ang + spread) };
        return {
          kind: 'arrow',
          label: '箭头',
          points: sampleLine(first, tipCandidate, 24),
          arrowHead: [h1, tipCandidate, h2],
        };
      }
    }
  }

  // 3. 闭合图形检测（圆 / 椭圆 / 三角形 / 矩形 / 正方形）
  const isClosed = endDist < Math.max(36, diag * 0.34);
  if (isClosed) {
    const cx = (minX + maxX) * 0.5;
    const cy = (minY + maxY) * 0.5;
    const rx = Math.max(10, bw * 0.5);
    const ry = Math.max(10, bh * 0.5);

    // 椭圆拟合误差
    let ellipseErrSum = 0;
    for (const p of rawPoints) {
      const nx = (p.x - cx) / rx;
      const ny = (p.y - cy) / ry;
      ellipseErrSum += Math.abs(Math.hypot(nx, ny) - 1);
    }
    const ellipseErr = ellipseErrSum / rawPoints.length;

    // 简化多边形检测顶点数
    const simplified = rdpSimplify(rawPoints, Math.max(10, diag * 0.085));
    // 移除接近起点的末尾重复点
    const corners = simplified.slice();
    if (corners.length > 2 && dist(corners[0], corners[corners.length - 1]) < Math.max(24, diag * 0.25)) {
      corners.pop();
    }

    // 三角形（3 个显著角点且不圆）
    if (corners.length === 3 && ellipseErr > 0.11) {
      const closedVerts = [corners[0], corners[1], corners[2], corners[0]];
      return {
        kind: 'triangle',
        label: '三角形',
        points: samplePolygon(closedVerts, 18),
      };
    }

    // 矩形 / 正方形（4 个角点或非常贴近外接矩形边）
    let rectEdgeErr = 0;
    for (const p of rawPoints) {
      const dEdge = Math.min(
        Math.abs(p.x - minX),
        Math.abs(p.x - maxX),
        Math.abs(p.y - minY),
        Math.abs(p.y - maxY)
      );
      rectEdgeErr += dEdge;
    }
    const avgRectErr = rectEdgeErr / rawPoints.length;
    if ((corners.length === 4 || avgRectErr < Math.max(9, diag * 0.065)) && ellipseErr > 0.095) {
      let w = bw;
      let h = bh;
      let rx0 = minX;
      let ry0 = minY;
      // 接近正方形时吸附为正方形
      const ratio = w / Math.max(1, h);
      const isSquare = ratio > 0.84 && ratio < 1.18;
      if (isSquare) {
        const side = (w + h) * 0.5;
        rx0 = cx - side * 0.5;
        ry0 = cy - side * 0.5;
        w = side;
        h = side;
      }
      const verts = [
        { x: rx0, y: ry0 },
        { x: rx0 + w, y: ry0 },
        { x: rx0 + w, y: ry0 + h },
        { x: rx0, y: ry0 + h },
        { x: rx0, y: ry0 },
      ];
      return {
        kind: isSquare ? 'square' : 'rect',
        label: isSquare ? '正方形' : '矩形',
        points: samplePolygon(verts, 16),
      };
    }

    // 圆 / 椭圆
    if (ellipseErr < 0.22) {
      const aspect = rx / Math.max(1, ry);
      const isCircle = aspect > 0.82 && aspect < 1.22;
      const finalRx = isCircle ? (rx + ry) * 0.5 : rx;
      const finalRy = isCircle ? (rx + ry) * 0.5 : ry;
      const pts = [];
      const segs = 64;
      for (let i = 0; i <= segs; i++) {
        const th = (i / segs) * Math.PI * 2;
        pts.push({
          x: cx + Math.cos(th) * finalRx,
          y: cy + Math.sin(th) * finalRy,
          p: 0.5,
        });
      }
      return {
        kind: isCircle ? 'circle' : 'ellipse',
        label: isCircle ? '圆形' : '椭圆',
        points: pts,
      };
    }
  }

  return null;
}

// ---------- 橡皮擦引擎（整笔擦除 + 局部路径精准分段裁切） ----------

export function eraseStrokesWhole(strokes, centerPt, radius) {
  let changed = false;
  const kept = [];
  for (const stroke of strokes) {
    const b = getStrokeBounds(stroke);
    if (
      centerPt.x + radius < b.minX ||
      centerPt.x - radius > b.maxX ||
      centerPt.y + radius < b.minY ||
      centerPt.y - radius > b.maxY
    ) {
      kept.push(stroke);
      continue;
    }
    const hitR = radius + Math.max(2, (stroke.width || 2) * 0.5);
    let hit = false;
    const pts = stroke.points;
    if (pts.length === 1) {
      hit = dist(centerPt, pts[0]) <= hitR;
    } else {
      for (let i = 1; i < pts.length; i++) {
        if (pointToSegmentDist(centerPt, pts[i - 1], pts[i]) <= hitR) {
          hit = true;
          break;
        }
      }
    }
    if (hit) {
      changed = true;
    } else {
      kept.push(stroke);
    }
  }
  return { changed, strokes: kept };
}

export function eraseStrokesPartial(strokes, centerPt, radius, idGenerator) {
  let changed = false;
  const next = [];

  for (const stroke of strokes) {
    const b = getStrokeBounds(stroke);
    if (
      centerPt.x + radius < b.minX ||
      centerPt.x - radius > b.maxX ||
      centerPt.y + radius < b.minY ||
      centerPt.y - radius > b.maxY
    ) {
      next.push(stroke);
      continue;
    }

    const hitR = radius + Math.max(1.5, (stroke.width || 2) * 0.35);
    const pts = stroke.points;
    if (pts.length <= 1) {
      if (pts.length === 1 && dist(centerPt, pts[0]) <= hitR) {
        changed = true;
      } else {
        next.push(stroke);
      }
      continue;
    }

    // 先将较长线段按 4px 细分，保证吸附直线/矩形也可被局部精确擦开
    const dense = [];
    for (let i = 0; i < pts.length; i++) {
      if (i === 0) {
        dense.push(pts[0]);
      } else {
        const a = pts[i - 1];
        const c = pts[i];
        const segLen = dist(a, c);
        if (segLen > 5) {
          const steps = Math.ceil(segLen / 4);
          for (let s = 1; s <= steps; s++) {
            const t = s / steps;
            dense.push({
              x: a.x + (c.x - a.x) * t,
              y: a.y + (c.y - a.y) * t,
              p: (a.p ?? 0.5) + ((c.p ?? 0.5) - (a.p ?? 0.5)) * t,
              tx: c.tx || 0,
              ty: c.ty || 0,
              tw: c.tw || 0,
            });
          }
        } else {
          dense.push(c);
        }
      }
    }

    const segments = [];
    let current = [];
    let strokeTouched = false;

    for (let i = 0; i < dense.length; i++) {
      const pt = dense[i];
      const inside = dist(pt, centerPt) <= hitR;
      if (inside) {
        strokeTouched = true;
        if (current.length >= 2) {
          segments.push(current);
        }
        current = [];
      } else {
        current.push(pt);
      }
    }
    if (current.length >= 2) {
      segments.push(current);
    }

    if (!strokeTouched) {
      next.push(stroke);
    } else {
      changed = true;
      for (const segPts of segments) {
        next.push({
          ...stroke,
          id: idGenerator('st'),
          points: segPts,
          snappedShape: null,
          editShape: null,
          shapeKind: null,
          shapeType: null,
          rulerSnapped: false,
          arrowHead: null,
        });
      }
    }
  }

  return { changed, strokes: next };
}

// ---------- 直尺吸附计算（统一在舞台视口坐标系投影 + 锁定边防脱尺） ----------

export function snapPointToRuler(stagePt, ruler, lockedEdge = null) {
  if (!ruler || !ruler.visible) return { snapped: false, edge: null, stageX: stagePt.x, stageY: stagePt.y };
  const rad = (ruler.angleDeg * Math.PI) / 180;
  const cos = Math.cos(rad);
  const sin = Math.sin(rad);
  // 转到尺子局部坐标（与 ruler.x / ruler.y 严格同属 #ed-stage 坐标系）
  const dx = stagePt.x - ruler.x;
  const dy = stagePt.y - ruler.y;
  const localX = dx * cos + dy * sin;
  const localY = -dx * sin + dy * cos;

  const halfW = (ruler.width || 560) * 0.5 + 36;
  const halfH = (ruler.height || 64) * 0.5;
  const threshold = 26;

  // 若起笔时已吸附到某一条直尺边缘，则抬笔前始终锁死在该边缘直线上投影，防止偏移脱尺
  if (lockedEdge === 'top' || lockedEdge === 'bottom') {
    const edgeY = lockedEdge === 'top' ? -halfH - 2 : halfH + 2;
    const clampedX = Math.max(-halfW, Math.min(halfW, localX));
    const projX = ruler.x + clampedX * cos - edgeY * sin;
    const projY = ruler.y + clampedX * sin + edgeY * cos;
    return {
      snapped: true,
      edge: lockedEdge,
      stageX: projX,
      stageY: projY,
    };
  }

  if (Math.abs(localX) > halfW) {
    return { snapped: false, edge: null, stageX: stagePt.x, stageY: stagePt.y };
  }

  const distTop = Math.abs(localY - (-halfH));
  const distBottom = Math.abs(localY - halfH);
  if (distTop <= threshold || distBottom <= threshold) {
    const edge = distTop <= distBottom ? 'top' : 'bottom';
    const edgeY = edge === 'top' ? -halfH - 2 : halfH + 2;
    const projX = ruler.x + localX * cos - edgeY * sin;
    const projY = ruler.y + localX * sin + edgeY * cos;
    return {
      snapped: true,
      edge,
      stageX: projX,
      stageY: projY,
    };
  }
  return { snapped: false, edge: null, stageX: stagePt.x, stageY: stagePt.y };
}

// ---------- AI 圈选闭合路径判定 ----------

export function isEncirclingStroke(points) {
  if (!points || points.length < 14) return false;
  let minX = Infinity;
  let minY = Infinity;
  let maxX = -Infinity;
  let maxY = -Infinity;
  let totalLen = 0;
  for (let i = 0; i < points.length; i++) {
    const p = points[i];
    if (p.x < minX) minX = p.x;
    if (p.y < minY) minY = p.y;
    if (p.x > maxX) maxX = p.x;
    if (p.y > maxY) maxY = p.y;
    if (i > 0) totalLen += dist(points[i - 1], p);
  }
  const w = maxX - minX;
  const h = maxY - minY;
  const diag = Math.hypot(w, h);
  if (w < 68 || h < 42 || diag < 88) return false;
  const endGap = dist(points[0], points[points.length - 1]);
  const perimeterApprox = 2 * (w + h);
  return endGap < Math.max(58, diag * 0.36) && totalLen > perimeterApprox * 0.65 && totalLen < perimeterApprox * 1.65;
}
