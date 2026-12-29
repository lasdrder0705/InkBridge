// 主世界保持文档坐标。局部批注保存落笔时内容原点，滚动和重排只变换显示与命中，
// 避免滚动改写笔记、历史快照或同步版本。
const BOUNDARY_TOLERANCE = 6;
const MAX_VOTE_SAMPLES = 32;

function contains(rect, pt) {
  return pt.x >= rect.x && pt.x < rect.x + rect.width &&
    pt.y >= rect.y && pt.y < rect.y + rect.height;
}

function rectArea(rect) {
  return Math.max(0, rect.width || 0) * Math.max(0, rect.height || 0);
}

function rectContainsRect(outer, inner) {
  return inner.x >= outer.x - 1 && inner.y >= outer.y - 1 &&
    inner.x + inner.width <= outer.x + outer.width + 1 &&
    inner.y + inner.height <= outer.y + outer.height + 1;
}

function distanceToRect(rect, pt) {
  let dx = 0;
  if (pt.x < rect.x) dx = rect.x - pt.x;
  else if (pt.x > rect.x + rect.width) dx = pt.x - (rect.x + rect.width);
  let dy = 0;
  if (pt.y < rect.y) dy = rect.y - pt.y;
  else if (pt.y > rect.y + rect.height) dy = pt.y - (rect.y + rect.height);
  return Math.hypot(dx, dy);
}

// 最内层优先：剔除严格包裹另一已命中子栏的外层容器，保留桥接按 z-index/DOM 深度排好的优先序。
function selectInnermost(matches) {
  if (!matches || matches.length === 0) return null;
  if (matches.length === 1) return matches[0];
  const innermost = matches.filter((outer) => {
    const outerArea = rectArea(outer.containerRect);
    return !matches.some((inner) => (
      inner.containerId !== outer.containerId &&
      rectArea(inner.containerRect) < outerArea - 1 &&
      rectContainsRect(outer.containerRect, inner.containerRect)
    ));
  });
  return innermost[0] || matches[0];
}

export function regionAt(regions, pt, tolerance = 0) {
  if (!regions?.length || !pt) return null;
  const exact = regions.filter((r) => contains(r.containerRect, pt));
  if (exact.length > 0) return selectInnermost(exact);
  if (tolerance <= 0) return null;
  let bestDist = Infinity;
  let near = [];
  for (const r of regions) {
    const d = distanceToRect(r.containerRect, pt);
    if (d > tolerance) continue;
    if (d < bestDist - 0.5) {
      bestDist = d;
      near = [r];
    } else if (Math.abs(d - bestDist) <= 0.5) {
      near.push(r);
    }
  }
  return selectInnermost(near);
}

function samplePoints(points) {
  if (!points?.length) return [];
  if (points.length <= MAX_VOTE_SAMPLES) return points;
  const out = [];
  const last = points.length - 1;
  const denom = Math.max(1, MAX_VOTE_SAMPLES - 1);
  for (let i = 0; i < MAX_VOTE_SAMPLES; i++) {
    out.push(points[Math.floor((i * last) / denom)]);
  }
  return out;
}

export function majorityRegionForPoints(regions, points, tieBreakerPoint = null, tolerance = BOUNDARY_TOLERANCE) {
  if (!regions?.length || !points?.length) return null;
  const sampled = samplePoints(points);
  const counts = new Map();
  const exactCounts = new Map();
  const byId = new Map();
  let outsideCount = 0;

  for (const pt of sampled) {
    const exact = regionAt(regions, pt, 0);
    if (exact) {
      counts.set(exact.containerId, (counts.get(exact.containerId) || 0) + 1);
      exactCounts.set(exact.containerId, (exactCounts.get(exact.containerId) || 0) + 1);
      byId.set(exact.containerId, exact);
      continue;
    }
    const near = regionAt(regions, pt, tolerance);
    if (near) {
      counts.set(near.containerId, (counts.get(near.containerId) || 0) + 1);
      byId.set(near.containerId, near);
    } else {
      outsideCount++;
    }
  }

  let maxVotes = 0;
  for (const v of counts.values()) {
    if (v > maxVotes) maxVotes = v;
  }
  if (maxVotes === 0) return null;

  const startRegion = regionAt(regions, tieBreakerPoint || sampled[0], tolerance);
  if (outsideCount > maxVotes) return null;
  if (outsideCount === maxVotes && !startRegion) return null;

  const tiedIds = [...counts.entries()].filter(([, v]) => v === maxVotes).map(([id]) => id);
  if (tiedIds.length === 1) return byId.get(tiedIds[0]) || null;

  let maxExact = 0;
  for (const id of tiedIds) {
    const ex = exactCounts.get(id) || 0;
    if (ex > maxExact) maxExact = ex;
  }
  const bestExactIds = tiedIds.filter((id) => (exactCounts.get(id) || 0) === maxExact);
  if (bestExactIds.length === 1) return byId.get(bestExactIds[0]) || null;
  if (startRegion && bestExactIds.includes(startRegion.containerId)) return startRegion;

  const tiedRegions = regions.filter((r) => bestExactIds.includes(r.containerId));
  return selectInnermost(tiedRegions) || byId.get(bestExactIds[0]) || null;
}

export function anchorItem(item, regions, pt = null) {
  let region = null;
  if (pt) {
    region = regionAt(regions, pt, BOUNDARY_TOLERANCE);
  } else if (Array.isArray(item.points) && item.points.length > 0) {
    region = majorityRegionForPoints(regions, item.points, item.points[0], BOUNDARY_TOLERANCE);
  } else if (item.x1 != null) {
    const x2 = item.x2 != null ? item.x2 : item.x1;
    const y2 = item.y2 != null ? item.y2 : item.y1;
    const mid = { x: (item.x1 + x2) / 2, y: (item.y1 + y2) / 2 };
    region = majorityRegionForPoints(regions, [{ x: item.x1, y: item.y1 }, mid, { x: x2, y: y2 }], mid, BOUNDARY_TOLERANCE);
  } else {
    const w = item.width || 0;
    const h = item.height || 0;
    const center = { x: item.x + w / 2, y: item.y + h / 2 };
    if (w > 2 && h > 2) {
      const dx = w * 0.35;
      const dy = h * 0.35;
      region = majorityRegionForPoints(regions, [
        center,
        { x: center.x - dx, y: center.y - dy },
        { x: center.x + dx, y: center.y - dy },
        { x: center.x - dx, y: center.y + dy },
        { x: center.x + dx, y: center.y + dy },
      ], center, BOUNDARY_TOLERANCE);
    } else {
      region = regionAt(regions, center, BOUNDARY_TOLERANCE);
    }
  }
  if (region) {
    item.scrollAnchor = {
      containerId: region.containerId,
      x: region.containerRect.x - region.scrollX,
      y: region.containerRect.y - region.scrollY,
    };
  } else {
    delete item.scrollAnchor;
  }
  return item;
}

const fixed = { dx: 0, dy: 0, rect: null };

// 返回 null 表示该区域当前不可见，不能将其内容绘制或擦除在其他栏内。
export function itemPlacement(item, regions) {
  const a = item.scrollAnchor;
  if (!a) return fixed;
  const r = regions?.find((entry) => entry.containerId === a.containerId);
  if (!r) return null;
  return {
    dx: r.containerRect.x - r.scrollX - a.x, dy: r.containerRect.y - r.scrollY - a.y,
    rect: r.containerRect,
  };
}

export function itemHitPoint(item, regions, pt) {
  const pos = itemPlacement(item, regions);
  if (!pos || (pos.rect && !contains(pos.rect, pt))) return null;
  return pos === fixed ? pt : { x: pt.x - pos.dx, y: pt.y - pos.dy };
}

export function displayStroke(stroke, regions) {
  const pos = itemPlacement(stroke, regions);
  if (!pos) return null;
  if (!pos.dx && !pos.dy) return stroke;
  const shift = (p) => ({ ...p, x: p.x + pos.dx, y: p.y + pos.dy });
  return { ...stroke, points: stroke.points.map(shift), arrowHead: stroke.arrowHead?.map(shift) };
}

export function drawRegionItem(ctx, item, regions, draw, options) {
  const pos = itemPlacement(item, regions);
  if (!pos) return;
  if (!pos.rect) return draw(ctx, item, options);
  const { x, y, width, height } = pos.rect;
  ctx.save();
  ctx.beginPath();
  ctx.rect(x, y, width, height);
  ctx.clip();
  ctx.translate(pos.dx, pos.dy);
  draw(ctx, item, options);
  ctx.restore();
}

export function positionRegionOverlay(el, item, regions) {
  const pos = itemPlacement(item, regions);
  const style = el.style;
  style.visibility = pos ? '' : 'hidden';
  if (!pos) return;
  const left = item.x + pos.dx;
  const top = item.y + pos.dy;
  style.left = left + 'px';
  style.top = top + 'px';
  if (!pos.rect) {
    style.clipPath = '';
    return;
  }
  const { x, y, width, height } = pos.rect;
  style.clipPath = 'inset(' + (y - top) + 'px calc(100% - ' + (x + width - left) +
    'px) calc(100% - ' + (y + height - top) + 'px) ' + (x - left) + 'px)';
}
