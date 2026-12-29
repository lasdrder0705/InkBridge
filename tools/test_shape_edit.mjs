#!/usr/bin/env node
// Studio 几何单元测试只用内存构造的笔画。
import assert from 'node:assert/strict';
import { editableGeometry, findEditableStroke, hitHandle, manualLassoSelection, reshapeStroke } from '../web-preview/js/shape-edit.js';
import { eraseStrokesPartial, recognizeSnapShape } from '../web-preview/js/ink-engine.js';
import { anchorItem, displayStroke } from '../web-preview/js/scroll-regions.js';

const style = { id: 'original', brush: 'fountain', pressure: true, width: 4.5, opacity: 0.62, color: '#c45e32', dash: 'dash' };
const xy = (x, y) => ({ x, y });
const stroke = (points, extra = {}) => ({
  ...style, ...extra, points: points.map((p, i) => ({ ...p, t: i * 7, p: 0.28 + 0.1 * (i % 6), tw: 74, tx: 18, ty: 22 })),
});
function changed(s, at, to) {
  const original = structuredClone(s);
  const g = editableGeometry(s);
  assert.ok(g, 'expected editable geometry');
  const i = hitHandle(g, at, 1);
  assert.notEqual(i, -1);
  const result = reshapeStroke(s, g, i, to);
  assert.ok(result);
  assert.deepEqual(s, original, 'a preview must not mutate the original');
  for (const key of Object.keys(style)) assert.equal(result[key], s[key]);
  result.points.forEach((p, j) => {
    for (const key of ['t', 'p', 'tw', 'tx', 'ty']) assert.equal(p[key], s.points[j][key]);
  });
  const reopened = JSON.parse(JSON.stringify(result));
  assert.ok(editableGeometry(reopened));
  return reopened;
}
function polygon(vertices) {
  const points = [];
  vertices.forEach((a, i) => {
    const b = vertices[(i + 1) % vertices.length];
    for (let k = 0; k < 12; k++) points.push(xy(a.x + (b.x - a.x) * k / 12, a.y + (b.y - a.y) * k / 12));
  });
  return [...points, points[0]];
}
function oval(rx, ry, angle = 0) {
  return Array.from({ length: 65 }, (_, i) => {
    const x = rx * Math.cos(i * Math.PI / 32), y = ry * Math.sin(i * Math.PI / 32);
    return xy(220 + x * Math.cos(angle) - y * Math.sin(angle), 175 + x * Math.sin(angle) + y * Math.cos(angle));
  });
}

const free = stroke([xy(30, 40), xy(70, 42), xy(157, 39), xy(206, 40)]);
const line = changed(free, xy(30, 40), xy(180, 196));
assert.deepEqual(editableGeometry(line).handles, [xy(180, 196), xy(206, 40)]);
assert.equal(line.snappedShape, undefined, 'retain the freehand renderer');
const arrow = stroke([xy(0, 0), xy(100, 0)], {
  snappedShape: 'arrow', arrowHead: [xy(90, 5), xy(100, 0), xy(90, -5)],
});
const rotated = changed(arrow, xy(100, 0), xy(0, 100));
assert.deepEqual(rotated.arrowHead, [xy(-5, 90), xy(0, 100), xy(5, 90)]);

const tri = [xy(60, 50), xy(150, 220), xy(15, 220)];
const quad = [xy(60, 40), xy(200, 55), xy(140, 195), xy(25, 160)];
for (const vertices of [tri, quad]) {
  const shape = stroke(polygon(vertices));
  assert.equal(editableGeometry(shape).kind, vertices === tri ? 'triangle' : 'quadrilateral');
  const adjusted = changed(shape, vertices[1], xy(255, 118));
  assert.deepEqual(editableGeometry(adjusted).handles, [vertices[0], xy(255, 118), ...vertices.slice(2)]);
  assert.equal(adjusted.points[0].x, adjusted.points.at(-1).x);
  const moved = { ...adjusted, points: adjusted.points.map(p => ({ ...p, x: p.x + 15, y: p.y - 12 })) };
  assert.deepEqual(editableGeometry(moved).handles[1], xy(270, 106));
}

const rectangle = recognizeSnapShape(polygon([xy(10, 30), xy(240, 30), xy(240, 130), xy(10, 130)]));
const rect = changed(stroke(rectangle.points, { snappedShape: rectangle.kind }), xy(10, 30), xy(40, 80));
assert.deepEqual(editableGeometry(rect).handles, [xy(40, 80), xy(240, 80), xy(240, 130), xy(40, 130)]);
const circle = changed(stroke(oval(85, 85)), xy(305, 175), xy(320, 175));
const g = editableGeometry(circle);
assert.deepEqual(g.center, xy(220, 175));
assert.equal(g.rx, 100); assert.equal(g.ry, 100);
const ellipse = changed(stroke(oval(110, 45), { snappedShape: 'ellipse' }), xy(220, 220), xy(270, 250));
assert.equal(editableGeometry(ellipse).rx, 110); assert.equal(editableGeometry(ellipse).ry, 75);
assert.equal(editableGeometry(stroke(oval(130, 45, 0.6))).kind, 'ellipse');
const erased = eraseStrokesPartial([circle], xy(320, 175), 10, () => 'part');
assert.ok(erased.changed && erased.strokes.every(s => !s.editShape && !s.snappedShape));
assert.equal(editableGeometry(stroke([xy(0, 0), xy(45, 79), xy(110, 8), xy(166, 95)])), null);

const panel = { containerId: 'pane', scrollX: 0, scrollY: 0, containerRect: { x: 10, y: 20, width: 450, height: 300 } };
const anchored = anchorItem(stroke([xy(60, 190), xy(160, 190)]), [panel]);
panel.scrollY = 90;
assert.equal(findEditableStroke([anchored], [panel], xy(130, 190), 2), null);
const picked = findEditableStroke([anchored], [panel], xy(130, 100), 2);
assert.deepEqual(picked.local, xy(130, 190));
assert.equal(hitHandle(picked.geometry, xy(168, 190), 2), -1, 'hit radius is in screen points');
const anchoredEdit = changed(anchored, xy(160, 190), xy(205, 220));
assert.deepEqual(displayStroke(anchoredEdit, [panel]).points.map(p => xy(p.x, p.y)), [xy(60, 100), xy(205, 130)]);
panel.scrollY = 180;
assert.equal(findEditableStroke([anchored], [panel], xy(130, 10), 1), null, 'clipped strokes cannot be picked');

// 右上角的小圈只覆盖少数采样点。大圈集选与已有的普通笔迹命中优先。
const inverted = [xy(100, 110), xy(360, 120), xy(230, 200)];
const triangle = stroke(polygon(inverted), { id: 'triangle', snappedShape: 'triangle' });
const round = stroke(oval(34, 34).map(p => xy(p.x + 8, p.y - 20)), { id: 'circle', snappedShape: 'circle' });
const loopAt = (x, y, rx = 24, ry = 27) => oval(rx, ry, 0.3).map(p => xy(x + p.x - 220, y + p.y - 175));
const corner = loopAt(348, 128);
const pick = (items, loop = corner, regions = [], tr) => manualLassoSelection(items, regions, loop, tr).map(s => s.id);
assert.deepEqual(pick([triangle, round]), ['triangle']);
assert.deepEqual(pick([triangle, round], loopAt(294, 118)), [], 'edge without the vertex');
assert.deepEqual(pick([triangle, round], loopAt(228, 155, 36, 36)), ['circle']);
assert.deepEqual(pick([triangle, round], loopAt(230, 156, 180, 132)), ['triangle', 'circle']);
const written = stroke([xy(352, 126), xy(357, 130)], { id: 'hand' });
assert.deepEqual(pick([triangle, written]), ['hand'], 'do not extend an ordinary selection');
assert.deepEqual(pick([{ ...triangle, snappedShape: null }]), [], 'unmarked handwriting');
assert.deepEqual(pick([{ ...triangle, points: triangle.points.slice(0, -4) }]), [], 'open polygon');
assert.deepEqual(pick([triangle], corner.slice(0, 42)), [], 'open lasso');
assert.deepEqual(pick([triangle], polygon([xy(327, 104), xy(375, 104), xy(375, 152), xy(327, 152)])), [], 'ordinary box');
assert.deepEqual(pick([triangle, { ...triangle, id: 'overlap' }]), [], 'overlapping polygon corners');
assert.deepEqual(pick([triangle], loopAt(380, 120, 58, 60)), [], 'large partial lasso');
assert.deepEqual(pick([triangle], corner, [], {
  scale: 2, offsetX: 180, offsetY: 10, clipRect: { x: 0, y: 0, width: 352, height: 300 },
}), [], 'clipped vertex');

// 分笔绘制时，只有同一分区内唯一闭合的三根明确直线才能组成一组三角形。
const sides = inverted.map((p, i) => {
  const q = inverted[(i + 1) % 3];
  return stroke(Array.from({ length: 25 }, (_, k) => xy(p.x + (q.x - p.x) * k / 24, p.y + (q.y - p.y) * k / 24)),
    { id: 'side' + i, snappedShape: 'line' });
});
assert.deepEqual(pick([...sides, round]), ['side0', 'side1', 'side2']);
assert.deepEqual(pick(sides.slice(0, 2)), []);
assert.deepEqual(pick([...sides, { ...sides[2], id: 'another' }]), [], 'ambiguous closing edge');
assert.deepEqual(pick([...sides, triangle]), [], 'ambiguous single and joined triangles');
assert.deepEqual(pick(sides.map(s => ({ ...s, snappedShape: null }))), [], 'ordinary handwriting');
assert.deepEqual(pick([sides[0], sides[1], { ...sides[2], points: sides[2].points.map(p => xy(p.x + 6, p.y)) }]), [], 'gap between endpoints');
assert.deepEqual(pick([sides[0], sides[1], anchorItem(structuredClone(sides[2]), [panel])], corner, [panel]), [], 'different scroll regions');

for (const angle of [0.35, 1.16, 2.3, -1.9]) {
  const spin = ({ x, y }) => xy(x * Math.cos(angle) - y * Math.sin(angle), x * Math.sin(angle) + y * Math.cos(angle));
  const rect = stroke(polygon([xy(100, 120), xy(360, 120), xy(360, 280), xy(100, 280)]), { id: 'quad', shapeType: 'rectangle' });
  for (const s of [triangle, rect]) {
    const turned = { ...s, points: s.points.map(spin) };
    assert.deepEqual(pick([turned], corner.map(spin)), [s.id]);
  }
}
panel.scrollY = 0;
const anchoredTriangle = anchorItem(structuredClone(triangle), [panel]);
panel.scrollY = 64;
assert.deepEqual(pick([anchoredTriangle], corner, [panel]), [], 'old location after scroll');
assert.deepEqual(pick([anchoredTriangle], loopAt(348, 64), [panel]), ['triangle']);
panel.scrollY = 108;
assert.deepEqual(pick([anchoredTriangle], loopAt(348, 20), [panel]), [], 'vertex clipped by scrolled pane');
console.log('通过图形编辑、笔风、局部擦除、套索角点、集选、旋转及滚动分区测试。');
