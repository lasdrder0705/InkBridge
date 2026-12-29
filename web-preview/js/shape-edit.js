// 控制点由原始采样点计算。只存顶点下标，不另存一份坐标，避免套索移动、缩放或课件滚动后错位。
import { dist, pointInPolygon, pointToSegmentDist } from './ink-engine.js';
import { displayStroke, itemHitPoint } from './scroll-regions.js';

const sub = (a, b) => ({ x: a.x - b.x, y: a.y - b.y });
const dot = (a, b) => a.x * b.x + a.y * b.y;
const add = (p, u, t = 1) => ({ x: p.x + u.x * t, y: p.y + u.y * t });
const unit = (a) => {
  const d = Math.hypot(a.x, a.y) || 1;
  return { x: a.x / d, y: a.y / d };
};
const normal = (u) => ({ x: -u.y, y: u.x });
const point = (p) => ({ x: p.x, y: p.y });
const aliases = { rectangle: 'rect', square: 'rect', quad: 'quadrilateral', oval: 'ellipse' };
const polygonKinds = new Set(['triangle', 'quadrilateral', 'rect', 'polygon']);

function recordedKind(stroke) {
  const saved = stroke.editShape?.count === stroke.points.length ? stroke.editShape : null;
  const tag = saved?.kind || stroke.snappedShape || stroke.shapeKind || stroke.shapeType;
  return aliases[tag] || tag;
}

// 从相距较远的两点开始分割闭合笔画，允许从边线中间而非顶点起笔。第五个显著角出现即可停止。
function cornerIndices(pts, tolerance) {
  const farthest = (p) => pts.reduce((best, q, i) => dist(q, p) > dist(pts[best], p) ? i : best, 0);
  const a = farthest(pts[0]);
  const indices = [a, farthest(pts[a])].sort((i, j) => i - j);
  while (indices.length < 5) {
    let max = tolerance;
    let index = -1;
    for (let i = 0; i < indices.length; i++) {
      const start = indices[i], end = indices[i + 1] ?? indices[0] + pts.length;
      for (let j = start + 1; j < end; j++) {
        const d = pointToSegmentDist(pts[j % pts.length], pts[start], pts[end % pts.length]);
        if (d > max) {
          index = j % pts.length;
          max = d;
        }
      }
    }
    if (index < 0) break;
    indices.push(index);
    indices.sort((i, j) => i - j);
  }
  return indices;
}

function rectangular(vertices) {
  return vertices.length === 4 && vertices.every((p, i) => {
    const u = unit(sub(vertices[(i + 1) % 4], p));
    const v = unit(sub(vertices[(i + 3) % 4], p));
    return Math.abs(dot(u, v)) < 0.08;
  });
}

function oval(pts, kind, u) {
  const v = normal(u);
  let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
  for (const p of pts) {
    const x = dot(p, u), y = dot(p, v);
    x0 = Math.min(x0, x); x1 = Math.max(x1, x);
    y0 = Math.min(y0, y); y1 = Math.max(y1, y);
  }
  const rx = (x1 - x0) / 2, ry = (y1 - y0) / 2;
  if (Math.min(rx, ry) < 2) return null;
  const center = add(add({ x: 0, y: 0 }, u, x0 + rx), v, y0 + ry);
  let error = 0, turn = 0, travelled = 0, previous;
  for (const p of pts) {
    const offset = sub(p, center);
    const x = dot(offset, u) / rx, y = dot(offset, v) / ry;
    const deviation = Math.abs(Math.hypot(x, y) - 1);
    if (deviation > 0.32) return null;
    error += deviation;
    const angle = Math.atan2(y, x);
    if (previous != null) {
      const delta = Math.atan2(Math.sin(angle - previous), Math.cos(angle - previous));
      turn += delta;
      travelled += Math.abs(delta);
    }
    previous = angle;
  }
  if (error / pts.length > 0.095 || Math.abs(turn) < 5.35 || travelled > 7.8) return null;
  const round = Math.abs(rx - ry) / Math.max(rx, ry) <= (kind === 'circle' ? 0.035 : 0.09);
  return {
    kind: kind !== 'ellipse' && round ? 'circle' : 'ellipse', center, rx, ry, u, v,
    handles: [add(center, u, rx), add(center, v, ry), add(center, u, -rx), add(center, v, -ry)],
  };
}

export function editableGeometry(stroke) {
  const pts = stroke?.points;
  if (!Array.isArray(pts) || pts.length < 2 || !pts.every(p => Number.isFinite(p?.x) && Number.isFinite(p?.y))) return null;
  const saved = stroke.editShape?.count === pts.length ? stroke.editShape : null;
  const kind = recordedKind(stroke);
  const start = pts[0], end = pts.at(-1);
  let length = 0, deviation = 0, extent = 0;
  for (let i = 1; i < pts.length; i++) {
    length += dist(pts[i - 1], pts[i]);
    deviation = Math.max(deviation, pointToSegmentDist(pts[i], start, end));
    extent = Math.max(extent, dist(start, pts[i]));
  }
  const span = dist(start, end);
  const straight = kind === 'line' || kind === 'arrow' || stroke.rulerSnapped;
  if (span >= (straight ? 3 : 18) && length <= span * 1.15 && deviation <= Math.max(2.75, Math.min(9, span * 0.05))) {
    return { kind: kind === 'arrow' || stroke.arrowHead?.length === 3 ? 'arrow' : 'line', handles: [point(start), point(end)] };
  }
  const polygon = polygonKinds.has(kind);
  if (extent < (kind ? 3 : 20) || (!polygon && span > Math.min(30, Math.max(5, extent * 0.21)))) return null;
  if (kind !== 'circle' && kind !== 'ellipse') {
    const known = saved?.indices;
    const indices = Array.isArray(known) && known.every((j, i) => Number.isInteger(j) && j >= 0 && j < pts.length && (!i || j > known[i - 1]))
      ? known : cornerIndices(pts, polygon ? 0.8 : Math.max(2, Math.min(10, extent * 0.045)));
    if (indices.length === 3 || indices.length === 4) {
      const handles = indices.map(i => point(pts[i]));
      const perimeter = handles.reduce((sum, p, i) => sum + dist(p, handles[(i + 1) % handles.length]), 0);
      if (length <= perimeter * 1.18 && handles.every((p, i) => dist(p, handles[(i + 1) % handles.length]) >= 2)) {
        const type = indices.length === 3 ? 'triangle'
          : kind !== 'quadrilateral' && rectangular(handles) ? 'rect' : 'quadrilateral';
        return { kind: type, handles, indices };
      }
    }
    if (polygon) return null;
  }
  if (pts.length < 9) return null;
  const aligned = oval(pts, kind, { x: 1, y: 0 });
  if (aligned) return aligned;
  // 手绘斜椭圆的主轴由采样点协方差估计，两个半轴仍可独立调节。
  const mean = pts.reduce((a, p) => add(a, p, 1 / pts.length), { x: 0, y: 0 });
  let xx = 0, xy = 0, yy = 0;
  for (const p of pts) {
    const { x, y } = sub(p, mean);
    xx += x * x; xy += x * y; yy += y * y;
  }
  const angle = Math.atan2(2 * xy, xx - yy) / 2;
  return oval(pts, kind, { x: Math.cos(angle), y: Math.sin(angle) });
}

function extentOf(points) {
  let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
  for (const p of points) {
    x0 = Math.min(x0, p.x); y0 = Math.min(y0, p.y);
    x1 = Math.max(x1, p.x); y1 = Math.max(y1, p.y);
  }
  return { width: x1 - x0, height: y1 - y0, span: Math.max(x1 - x0, y1 - y0) };
}

// 排除划线、明显开口和矩形框；面积与尺寸比例均在当前文档坐标中判断。
function cornerLoopSize(loop) {
  if (loop.length < 6) return 0;
  const { width, height, span } = extentOf(loop);
  if (!span || Math.min(width, height) < span * 0.3 || dist(loop[0], loop.at(-1)) > span * 0.5) return 0;
  let area = 0;
  for (let i = 0; i < loop.length; i++) {
    const a = loop[i], b = loop[(i + 1) % loop.length];
    area += a.x * b.y - a.y * b.x;
  }
  const ratio = Math.abs(area) / (2 * width * height);
  return ratio >= 0.28 && ratio <= 0.94 ? span : 0;
}

// 单独的一条线或一个折角不扩选。三条明确的直线必须在同一分区唯一闭合。
function joinedTriangle(lines, contains, size) {
  const sides = [], others = [];
  for (const stroke of lines) {
    const shape = editableGeometry(stroke);
    if (shape?.kind !== 'line') continue;
    const [a, b] = shape.handles;
    const first = contains(stroke, a), last = contains(stroke, b);
    if (first !== last) sides.push({ stroke, near: first ? a : b, far: first ? b : a });
    else if (!first) others.push({ stroke, a, b });
  }
  if (sides.length !== 2) return [];
  const [a, b] = sides;
  const region = a.stroke.scrollAnchor?.containerId;
  if (b.stroke.scrollAnchor?.containerId !== region || size > extentOf([a.near, a.far, b.far]).span * 0.45) return [];
  const u = sub(a.far, a.near), v = sub(b.far, b.near);
  const lengths = [dist(a.near, a.far), dist(b.near, b.far), dist(a.far, b.far)];
  if (Math.abs(u.x * v.y - u.y * v.x) < 0.08 * Math.max(...lengths) ** 2) return [];
  const tolerance = Math.min(4, Math.max(0.75, Math.min(...lengths) * 0.015));
  if (dist(a.near, b.near) > tolerance) return [];
  const closes = (p, q) => dist(a.far, p) <= tolerance && dist(b.far, q) <= tolerance;
  const matches = others.filter(c => c.stroke.scrollAnchor?.containerId === region && (closes(c.a, c.b) || closes(c.b, c.a)));
  return matches.length === 1 ? [a.stroke, b.stroke, matches[0].stroke] : [];
}

// 只给手动套索补选角点。先按原覆盖率集选，普通笔迹与自动圈选不走角点识别。
export function manualLassoSelection(strokes, regions, loop, transform) {
  const hits = [], candidates = [], lines = [];
  for (const stroke of strokes) {
    const visible = displayStroke(stroke, regions);
    if (!visible) continue;
    let inside = 0;
    for (const p of visible.points) {
      if (itemHitPoint(stroke, regions, p) && pointInPolygon(p, loop)) inside++;
    }
    if (inside >= Math.max(1, visible.points.length * 0.35)) hits.push(visible);
    else if (!hits.length) {
      const kind = recordedKind(visible);
      if (inside && polygonKinds.has(kind)) candidates.push(visible);
      else if (kind === 'line' || visible.rulerSnapped) lines.push(visible);
    }
  }
  if (hits.length || (!candidates.length && lines.length < 3)) return hits;
  const size = cornerLoopSize(loop);
  if (!size) return hits;
  const contains = (stroke, vertex) => {
    if (!itemHitPoint(stroke, regions, vertex) || !pointInPolygon(vertex, loop)) return false;
    if (!transform?.clipRect) return true;
    const { clipRect: rect, scale, offsetX, offsetY } = transform;
    const x = (vertex.x - offsetX) * scale, y = (vertex.y - offsetY) * scale;
    return x >= rect.x && x < rect.x + rect.width && y >= rect.y && y < rect.y + rect.height;
  };
  for (const stroke of candidates) {
    const span = extentOf(stroke.points).span;
    if (size > span * 0.45 || dist(stroke.points[0], stroke.points.at(-1)) > span * 0.06) continue;
    const shape = editableGeometry(stroke);
    if (!polygonKinds.has(shape?.kind)) continue;
    if (shape.handles.filter(p => contains(stroke, p)).length === 1) hits.push(stroke);
  }
  if (hits.length > 1) return [];
  const joined = lines.length >= 3 ? joinedTriangle(lines, contains, size) : [];
  return joined.length ? (hits.length ? [] : joined) : hits;
}

export function findEditableStroke(strokes, regions, world, scale) {
  let best = null, closest = Infinity;
  for (let i = strokes.length - 1; i >= 0; i--) {
    const stroke = strokes[i], pts = stroke.points;
    const local = itemHitPoint(stroke, regions, world);
    if (!local || !pts || pts.length < 2) continue;
    const tolerance = 9 / scale + (stroke.width || 2) / 2;
    let gap = Infinity;
    for (const path of [pts, stroke.arrowHead || []]) {
      for (let j = 1; j < path.length; j++) gap = Math.min(gap, pointToSegmentDist(local, path[j - 1], path[j]));
    }
    if (gap > tolerance || gap >= closest) continue;
    const geometry = editableGeometry(stroke);
    if (geometry) {
      closest = gap;
      best = { stroke, geometry, local };
    }
  }
  return best;
}

export function hitHandle(geometry, local, scale) {
  if (!local) return -1;
  let best = -1, radius = 15 / scale;
  geometry.handles.forEach((handle, i) => {
    const gap = dist(handle, local);
    if (gap <= radius) { best = i; radius = gap; }
  });
  return best;
}

// Every preview starts from the unchanged stroke. Preserve pressure, tilt, barrel roll, time and pen style.
export function reshapeStroke(stroke, geometry, index, target) {
  const { kind, handles, indices, center, u, v, rx, ry } = geometry;
  const result = { ...stroke, editShape: { kind, count: stroke.points.length, indices } };
  if (stroke.snappedShape) result.snappedShape = kind;
  if (center) {
    const delta = sub(target, center);
    const r = Math.max(5, dist(target, center));
    const sx = kind === 'circle' ? r / rx : index % 2 === 0 ? Math.max(5, Math.abs(dot(delta, u))) / rx : 1;
    const sy = kind === 'circle' ? r / ry : index % 2 === 1 ? Math.max(5, Math.abs(dot(delta, v))) / ry : 1;
    result.points = stroke.points.map(p => {
      const offset = sub(p, center);
      return { ...p, ...add(add(center, u, dot(offset, u) * sx), v, dot(offset, v) * sy) };
    });
  } else if (handles.length === 2) {
    const still = handles[1 - index];
    if (dist(still, target) < 6) return null;
    const oldEdge = sub(handles[index], still), newEdge = sub(target, still);
    const magnitude = dot(oldEdge, oldEdge);
    const transform = (p) => {
      const delta = sub(p, still);
      return { ...p, ...add(add(still, newEdge, dot(delta, oldEdge) / magnitude), normal(newEdge), dot(delta, normal(oldEdge)) / magnitude) };
    };
    result.points = stroke.points.map(transform);
    if (stroke.arrowHead) result.arrowHead = stroke.arrowHead.map(transform);
  } else {
    const moved = handles.slice();
    moved[index] = target;
    if (kind === 'rect') {
      const fixed = handles[(index + 2) % 4], delta = sub(target, fixed);
      const axis = unit(sub(handles[(index + 1) % 4], fixed));
      moved[(index + 1) % 4] = add(fixed, axis, dot(delta, axis));
      moved[(index + 3) % 4] = add(fixed, normal(axis), dot(delta, normal(axis)));
    }
    if (moved.some((p, i) => dist(p, moved[(i + 1) % moved.length]) < 5)) return null;
    result.points = stroke.points.slice();
    for (let i = 0; i < handles.length; i++) {
      const j = (i + 1) % handles.length;
      const edge = sub(handles[j], handles[i]);
      const a = sub(moved[i], handles[i]), b = sub(moved[j], handles[j]);
      const last = indices[i + 1] ?? indices[0] + stroke.points.length;
      for (let k = indices[i]; k < last; k++) {
        const pos = k % stroke.points.length, p = stroke.points[pos];
        const t = Math.max(0, Math.min(1, dot(sub(p, handles[i]), edge) / dot(edge, edge)));
        result.points[pos] = { ...p, ...add(add(p, a, 1 - t), b, t) };
      }
    }
  }
  return result;
}

export function drawShapeHandles(ctx, _stroke, { geometry, scale, active }) {
  ctx.save();
  const dotAt = (p, radius, fill, outline, width) => {
    ctx.beginPath();
    ctx.arc(p.x, p.y, radius / scale, 0, 2 * Math.PI);
    ctx.fillStyle = fill;
    ctx.fill();
    ctx.lineWidth = width / scale;
    ctx.strokeStyle = outline;
    ctx.stroke();
  };
  const blue = '#176AE6';
  if (geometry.center) dotAt(geometry.center, 2.8, blue, '#fff', 1.3);
  geometry.handles.forEach((handle, i) => {
    dotAt(handle, 8, '#fff', 'rgba(0,45,115,.15)', 1.2);
    dotAt(handle, 6.2, active === i ? blue : '#fff', blue, 2.3);
  });
  ctx.restore();
}
