import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { PDFDocument } from 'pdf-lib';
import {
  PAGE_PRESETS,
  isPDFBytes,
  parsePageSelection,
  encodeMinimalBadgePng,
  buildHTMLDocumentForPDF,
  inspectPDFBytes,
  createPDFBytes,
  editPDFBytes
} from '../src/pdf-tools.js';
import {
  fromHTML,
  addImage,
  addPDF,
  listPDFs,
  resolveProjectAsset,
  decodeDataURLBytes,
  removeAsset
} from '../src/project.js';
import { newBook, snapshotBook, decodeBook, active } from '../src/revisions.js';
import { runAgent, toolTitles } from '../src/agent.js';
import { firstToolInputProblem } from '../src/tool-argument-diagnostics.js';
import { allSkills } from '../src/harness.js';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const PACKED_HTML = path.join(ROOT, 'native/Packed/editor.html');
const PACKED_LICENSES = path.join(ROOT, 'native/Packed/THIRD_PARTY.txt');

function assertPDFHeader(bytes, label = 'PDF') {
  assert.ok(bytes instanceof Uint8Array && bytes.length > 100, `${label}: 字节数组必须有效`);
  const head = new TextDecoder('ascii').decode(bytes.subarray(0, 5));
  assert.equal(head, '%PDF-', `${label}: 必须以 %PDF- 字节头开头`);
  assert.equal(isPDFBytes(bytes), true);
}

test('createPDFBytes：从零制作多页 PDF（A4/横向/模板/图文/表格/嵌入 PNG），经 pdf-lib 二次加载回读验证页数与尺寸', async () => {
  const samplePng = encodeMinimalBadgePng({ widthPx: 120, heightPx: 60, color: '#0f67d4', bgColor: '#ebf3fe', borderColor: '#0f67d4' });
  const doc = fromHTML('base.html', '<!doctype html><html><body><p>Base</p></body></html>');
  const withImg = addImage(doc, 'diagram.png', samplePng);
  const resolveAssetBytes = ref => {
    const asset = resolveProjectAsset(withImg.project, ref);
    return asset ? { asset, bytes: decodeDataURLBytes(asset.url) } : null;
  };

  const created = await createPDFBytes({
    title: 'Calculus Study Handout',
    subtitle: 'Offline Math PDF via pdf-lib',
    author: 'InkBridge Harness',
    subject: 'Mathematics',
    keywords: 'calculus,pdf,math',
    page_size: 'A4',
    pages: [
      {
        title: 'Chapter 1: Derivatives',
        subtitle: 'Core rules and examples',
        template: 'document',
        blocks: [
          { type: 'heading', level: 2, text: '1.1 Power Rule' },
          { type: 'paragraph', text: 'For any real n, d/dx (x^n) = n * x^(n-1).' },
          { type: 'bullets', items: ['Linearity of differentiation', 'Product and quotient rules', 'Chain rule for composite functions'] },
          { type: 'divider' },
          { type: 'table', headers: ['Function', 'Derivative'], rows: [['sin(x)', 'cos(x)'], ['exp(x)', 'exp(x)']] },
          { type: 'image', asset: withImg.token, width: 160, align: 'center' }
        ]
      },
      {
        title: '第 2 页：中文手写练习（网格）',
        template: 'grid',
        page_size: 'Slide16x9',
        blocks: [
          { type: 'callout', title: '重要提示', text: '若 f(x) 在区间 [a, b] 连续，且在 (a, b) 可导，则存在 ξ ∈ (a, b)。' }
        ]
      },
      {
        template: 'cornell',
        page_size: 'Letter',
        landscape: true
      }
    ],
    header: 'InkBridge Study Notes',
    footer: 'Offline Generated',
    page_numbers: true,
    page_number_format: 'Page {page} / {total}'
  }, { resolveAssetBytes });

  assertPDFHeader(created.bytes, 'createPDFBytes 多页');
  assert.equal(created.engine, 'pdf-lib');
  assert.equal(created.pageCount, 3);

  // 用 pdf-lib 独立二次加载回读验证
  const reloaded = await PDFDocument.load(created.bytes);
  assert.equal(reloaded.getPageCount(), 3);
  assert.equal(reloaded.getTitle(), 'Calculus Study Handout');
  assert.equal(reloaded.getAuthor(), 'InkBridge Harness');

  const p1 = reloaded.getPage(0).getSize();
  assert.ok(Math.abs(p1.width - PAGE_PRESETS.A4[0]) < 0.5);
  assert.ok(Math.abs(p1.height - PAGE_PRESETS.A4[1]) < 0.5);

  const p2 = reloaded.getPage(1).getSize();
  assert.ok(Math.abs(p2.width - PAGE_PRESETS.Slide16x9[0]) < 0.5);
  assert.ok(Math.abs(p2.height - PAGE_PRESETS.Slide16x9[1]) < 0.5);

  const p3 = reloaded.getPage(2).getSize();
  assert.ok(Math.abs(p3.width - PAGE_PRESETS.Letter[1]) < 0.5, 'Letter 横向宽应为 792pt');
  assert.ok(Math.abs(p3.height - PAGE_PRESETS.Letter[0]) < 0.5, 'Letter 横向高应为 612pt');

  // inspectPDFBytes 纯 JS 文本提取校验
  const inspected = await inspectPDFBytes(created.bytes);
  assert.equal(inspected.ok, true);
  assert.equal(inspected.pageCount, 3);
  assert.match(inspected.pages[0].text, /Derivatives/);
  assert.match(inspected.pages[0].text, /Power Rule/);
  assert.match(inspected.pages[0].text, /Page 1 \/ 3/);
});

test('editPDFBytes：插入页、删页、旋转 90°、重排页序、裁剪缩放、合并两份 PDF、拆分提取、英文与中文水印/印章/批注叠加及表单填写', async () => {
  // 创建基础 3 页 PDF（尺寸各异便于精准校验重排与拆分结果）
  const baseA = await createPDFBytes({
    title: 'Doc A',
    pages: [
      { title: 'Page One', page_size: 'A4' },
      { title: 'Page Two', page_size: 'Letter' },
      { title: 'Page Three', page_size: 'A5' }
    ]
  });
  const baseB = await createPDFBytes({
    title: 'Doc B',
    pages: [
      { title: 'Extra B1', page_size: 'Slide16x9' },
      { title: 'Extra B2', page_size: 'iPad' }
    ]
  });
  const samplePng = encodeMinimalBadgePng({ widthPx: 90, heightPx: 45, color: '#b93a2e', stamp: true });

  // 1. 组合编辑：插页 + 删页 + 旋转 90° + 重排 + 英文/中文水印 + 页眉页脚 + 多类型叠加层（含中文批注/印章/高亮/贴图）
  const edited = await editPDFBytes(baseA.bytes, [
    { op: 'add_page', at: 2, template: 'lined', title: '中文批注插页', text: '本页用于手写推导过程与错题订正。' },
    // 现在共 4 页：[A4, A4(lined), Letter, A5]
    { op: 'rotate_pages', pages: [1, 3], angle: 90 },
    { op: 'reorder_pages', order: [4, 1, 2, 3] },
    // 现在共 4 页：[A5, A4(rot90), A4(lined), Letter(rot90)]
    { op: 'delete_pages', pages: [3] },
    // 现在共 3 页：[A5, A4(rot90), Letter(rot90)]
    { op: 'crop_or_scale', pages: [1], scale: 1.0, margins: { top: 10, bottom: 10, left: 10, right: 10 } },
    { op: 'add_watermark', text: 'CONFIDENTIAL DRAFT', pages: [1], opacity: 0.2, style: 'diagonal' },
    { op: 'add_watermark', text: '墨页内部讲义 · 严禁外传', pages: [2, 3], opacity: 0.22, style: 'stamp', color: '#b93a2e' },
    { op: 'add_header_footer', header: '高等数学 · 期中复习', footer: 'InkBridge', page_numbers: true, page_number_format: '第 {page} / {total} 页', skip_first_page: false },
    { op: 'add_overlay', page: 1, kind: 'text', text: 'English Note', x: 50, y: 500, font_size: 13 },
    { op: 'add_overlay', page: 1, kind: 'callout', text: '中文公式重点：sin²x + cos²x = 1，请结合图像理解。', x: 0.1, y: 0.2, width: 0.7, coord_mode: 'normalized' },
    { op: 'add_overlay', page: 1, kind: 'stamp', text: '重点必考', x: 0.72, y: 0.08, coord_mode: 'normalized', color: '#b93a2e' },
    { op: 'add_overlay', page: 1, kind: 'highlight', x: 0.1, y: 0.45, width: 0.5, height: 0.04, coord_mode: 'normalized' },
    { op: 'add_overlay', page: 1, kind: 'rect', x: 40, y: 120, width: 120, height: 50, border_color: '#0f67d4' },
    { op: 'add_overlay', page: 1, kind: 'line', x1: 40, y1: 100, x2: 300, y2: 100, color: '#1d222b' },
    { op: 'add_overlay', page: 2, kind: 'image', asset: 'stamp.png', x: 0.65, y: 0.75, width: 0.2, coord_mode: 'normalized' },
    { op: 'set_metadata', title: 'Edited Handout', author: 'Math Dept', subject: 'Linear Algebra' }
  ], {
    resolveAssetBytes: ref => (ref === 'stamp.png' ? { bytes: samplePng } : null)
  });

  assertPDFHeader(edited.bytes, 'editPDFBytes 组合编辑');
  assert.equal(edited.pageCount, 3);
  const reloaded = await PDFDocument.load(edited.bytes);
  assert.equal(reloaded.getPageCount(), 3);
  assert.equal(reloaded.getTitle(), 'Edited Handout');
  assert.equal(reloaded.getAuthor(), 'Math Dept');
  // 第 1 页是原 A5，第 2 页是旋转 90° 的 A4，第 3 页是旋转 90° 的 Letter
  assert.ok(Math.abs(reloaded.getPage(0).getSize().width - PAGE_PRESETS.A5[0]) < 0.5);
  assert.equal(reloaded.getPage(0).getRotation().angle, 0);
  assert.ok(Math.abs(reloaded.getPage(1).getSize().width - PAGE_PRESETS.A4[0]) < 0.5);
  assert.equal(reloaded.getPage(1).getRotation().angle, 90);
  assert.ok(Math.abs(reloaded.getPage(2).getSize().width - PAGE_PRESETS.Letter[0]) < 0.5);
  assert.equal(reloaded.getPage(2).getRotation().angle, 90);

  // 2. 合并两份 PDF（按页范围合并）
  const merged = await editPDFBytes(baseA.bytes, [
    { op: 'merge_pdfs', sources: [{ asset: 'docB.pdf', page_range: '1-2' }] }
  ], {
    resolveAssetBytes: ref => (ref === 'docB.pdf' ? { bytes: baseB.bytes } : null)
  });
  assertPDFHeader(merged.bytes, 'merge_pdfs');
  assert.equal(merged.pageCount, 5);
  const mergedDoc = await PDFDocument.load(merged.bytes);
  assert.ok(Math.abs(mergedDoc.getPage(3).getSize().width - PAGE_PRESETS.Slide16x9[0]) < 0.5);
  assert.ok(Math.abs(mergedDoc.getPage(4).getSize().width - PAGE_PRESETS.iPad[0]) < 0.5);

  // 3. 拆分提取指定页范围（如 "2,4-5"）
  const split = await editPDFBytes(merged.bytes, [
    { op: 'split_pdf', page_range: '2,4-5' }
  ]);
  assertPDFHeader(split.bytes, 'split_pdf');
  assert.equal(split.pageCount, 3);
  const splitDoc = await PDFDocument.load(split.bytes);
  assert.ok(Math.abs(splitDoc.getPage(0).getSize().width - PAGE_PRESETS.Letter[0]) < 0.5);
  assert.ok(Math.abs(splitDoc.getPage(1).getSize().width - PAGE_PRESETS.Slide16x9[0]) < 0.5);
  assert.ok(Math.abs(splitDoc.getPage(2).getSize().width - PAGE_PRESETS.iPad[0]) < 0.5);

  // 4. AcroForm 表单字段检查与填写
  const formDoc = await PDFDocument.create();
  const fp = formDoc.addPage([400, 300]);
  const form = formDoc.getForm();
  const tf = form.createTextField('student_name');
  tf.addToPage(fp, { x: 40, y: 200, width: 200, height: 24 });
  const cb = form.createCheckBox('agree_terms');
  cb.addToPage(fp, { x: 40, y: 150, width: 18, height: 18 });
  const rawFormBytes = new Uint8Array(await formDoc.save());

  const beforeInspect = await inspectPDFBytes(rawFormBytes);
  assert.equal(beforeInspect.formFields.length, 2);
  const filled = await editPDFBytes(rawFormBytes, [
    { op: 'fill_form', fields: [{ name: 'student_name', value: 'Alice Chen' }, { name: 'agree_terms', checked: true }] }
  ]);
  const reloadedForm = await PDFDocument.load(filled.bytes);
  assert.equal(reloadedForm.getForm().getTextField('student_name').getText(), 'Alice Chen');
  assert.equal(reloadedForm.getForm().getCheckBox('agree_terms').isChecked(), true);
});

test('边界防护：越界页码、删光全页、非法旋转角、损坏非 PDF 数据均清晰报错不崩溃', async () => {
  const twoPages = await createPDFBytes({ page_count: 2 });

  assert.throws(() => parsePageSelection('0', 2), /超出范围/);
  assert.throws(() => parsePageSelection('3', 2), /超出范围/);
  assert.throws(() => parsePageSelection('1-5', 2), /超出范围/);
  assert.throws(() => parsePageSelection('abc', 2), /无法解析页码/);

  await assert.rejects(
    editPDFBytes(twoPages.bytes, [{ op: 'delete_pages', pages: [1, 2] }]),
    /至少须保留 1 页/
  );
  await assert.rejects(
    editPDFBytes(twoPages.bytes, [{ op: 'delete_pages', pages: [99] }]),
    /超出范围/
  );
  await assert.rejects(
    editPDFBytes(twoPages.bytes, [{ op: 'add_page', at: 10 }]),
    /超出范围/
  );
  await assert.rejects(
    editPDFBytes(twoPages.bytes, [{ op: 'rotate_pages', pages: [1], angle: 45 }]),
    /90 的整数倍/
  );
  await assert.rejects(
    editPDFBytes(twoPages.bytes, [{ op: 'reorder_pages', order: [1, 5] }]),
    /超出范围/
  );
  await assert.rejects(
    inspectPDFBytes(new Uint8Array([1, 2, 3, 4, 5, 6])),
    /不是有效的 PDF/
  );
  await assert.rejects(
    editPDFBytes(new Uint8Array([0x50, 0x4b, 3, 4, 0, 0]), [{ op: 'rotate_pages', angle: 90 }]),
    /不是有效的 PDF/
  );

  // 加密 PDF 防护：inspectPDFBytes 允许只读检查并返回 isEncrypted:true；editPDFBytes 与 merge_pdfs 必须拒绝防止静默破坏
  const encryptedPdf = new TextEncoder().encode([
    '%PDF-1.4',
    '1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj',
    '2 0 obj << /Type /Pages /Kids [3 0 R] /Count 1 >> endobj',
    '3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] >> endobj',
    '4 0 obj << /Filter /Standard /V 1 /R 2 /O (01234567890123456789012345678901) /U (01234567890123456789012345678901) /P -4 >> endobj',
    'trailer << /Root 1 0 R /Encrypt 4 0 R >>',
    '%%EOF'
  ].join('\n'));
  const encInspect = await inspectPDFBytes(encryptedPdf);
  assert.equal(encInspect.ok, true);
  assert.equal(encInspect.isEncrypted, true);
  await assert.rejects(
    editPDFBytes(encryptedPdf, [{ op: 'rotate_pages', pages: [1], angle: 90 }]),
    /已受加密保护/
  );
  await assert.rejects(
    editPDFBytes(twoPages.bytes, [{ op: 'merge_pdfs', sources: [{ bytes: encryptedPdf }] }]),
    /已受加密保护/
  );
});

test('HTML→PDF 混合架构：原生桥接注入离线 KaTeX 并后处理水印/页码；无桥接或桥接报错时优雅回退 pdf-lib', async () => {
  const html = buildHTMLDocumentForPDF({
    title: '二次函数讲义',
    markdown: '# 二次函数\n\n顶点公式：$y = a(x-h)^2 + k$\n\n- 开口方向由 $a$ 决定\n- 对称轴为 $x = h$'
  });
  assert.match(html, /data-ink-runtime="katex"/, '含数学公式的 PDF HTML 必须注入离线 KaTeX 运行时');
  assert.doesNotMatch(html, /https?:\/\/cdn\./i, '禁止引用任何外部 CDN');

  // 1. 模拟原生桥接成功路径
  const mockNativeSeed = await createPDFBytes({ page_count: 2 });
  let capturedHtml = '';
  let capturedOpts = null;
  const nativeResult = await createPDFBytes({
    title: '二次函数讲义',
    html: '<h1>二次函数</h1><p>公式 $y = ax^2 + bx + c$</p>',
    page_size: 'A4',
    watermark: '墨页讲义',
    page_numbers: true,
    page_number_format: '第 {page} / {total} 页'
  }, {
    nativeBridge: {
      async fromHTML(docHtml, opts) {
        capturedHtml = docHtml;
        capturedOpts = opts;
        return { bytes: mockNativeSeed.bytes };
      }
    }
  });
  assert.equal(nativeResult.engine, 'native-webkit-pdf');
  assert.equal(nativeResult.pageCount, 2);
  assertPDFHeader(nativeResult.bytes, 'native HTML->PDF');
  assert.match(capturedHtml, /data-ink-runtime="katex"/);
  assert.equal(capturedOpts.pageSize, 'A4');

  // 2. 无原生桥接（纯 Node 环境）自动回退 pdf-lib
  const fallbackNoBridge = await createPDFBytes({
    title: 'Fallback Notes',
    html: '<h1>微积分讲义</h1><p>导数定义与基本公式。</p><ul><li>常函数导数为 0</li><li>幂函数求导法则</li></ul>'
  });
  assert.equal(fallbackNoBridge.engine, 'pdf-lib-fallback');
  assertPDFHeader(fallbackNoBridge.bytes, 'HTML->PDF 无桥接回退');
  assert.ok(fallbackNoBridge.pageCount >= 1);

  // 3. 原生桥接异常时同样优雅回退 pdf-lib 不崩溃
  const fallbackOnError = await createPDFBytes({
    title: 'Error Fallback',
    markdown: '# 概率论\n\n条件概率与贝叶斯公式。'
  }, {
    nativeBridge: {
      async fromHTML() {
        throw new Error('模拟离屏 WebKit 超时');
      }
    }
  });
  assert.equal(fallbackOnError.engine, 'pdf-lib-fallback');
  assert.match(fallbackOnError.fallbackReason, /WebKit 超时/);
  assertPDFHeader(fallbackOnError.bytes, 'HTML->PDF 异常回退');
});

test('project.js + revisions.js：PDF 资源校验、读写、移除与 Git 持久化往返无损', async () => {
  const created = await createPDFBytes({ title: 'Persist Test', page_count: 2 });
  const baseDoc = fromHTML('notes.html', '<!doctype html><html><body><h1>Test</h1></body></html>');
  const added = addPDF(baseDoc, '物理讲义.pdf', created.bytes);
  assert.equal(added.name, '物理讲义.pdf');
  assert.equal(added.token, 'inkasset://a1');
  assert.equal(listPDFs(added.project).length, 1);

  // 拒绝伪造非 PDF 数据
  assert.throws(() => addPDF(baseDoc, 'fake.pdf', new Uint8Array([1, 2, 3, 4, 5, 6])), /缺少 %PDF-/);

  // 快照持久化 -> 解码还原后 PDF 字节完全一致
  const book = newBook(added.project, '初始含 PDF');
  const snap = snapshotBook(book);
  const restored = decodeBook(snap.payload, book.id);
  const pdfList = listPDFs(active(restored));
  assert.equal(pdfList.length, 1);
  assert.equal(pdfList[0].name, '物理讲义.pdf');
  const asset = resolveProjectAsset(active(restored), '物理讲义', { mimePrefix: 'application/pdf' });
  assert.ok(asset);
  assert.deepEqual(decodeDataURLBytes(asset.url), created.bytes);

  const afterRemove = removeAsset(active(restored), asset.id);
  assert.equal(listPDFs(afterRemove).length, 0);
});

test('agent.js 端到端集成：注册 PDF 四大工具、Zod schema 校验、完整制作→检查→编辑→导出工具循环与只读模式隔离', async () => {
  for (const name of ['inspect_pdf', 'create_pdf', 'edit_pdf', 'export_pdf']) {
    assert.ok(toolTitles[name], `toolTitles 必须包含 ${name}`);
  }
  assert.ok(allSkills().some(s => s.id === 'pdf-authoring'), '内置技能应包含 pdf-authoring');

  function mockReplies(replies) {
    let i = 0;
    const sent = [];
    return {
      sent,
      transmit: async payload => {
        sent.push(JSON.parse(payload));
        const r = replies[i++];
        if (!r) throw new Error('回复耗尽');
        return { status: 200, body: JSON.stringify(r) };
      }
    };
  }
  const toolMsg = (name, args, id) => ({
    id: 'm_' + id,
    object: 'chat.completion',
    created: 1700000000,
    model: 'test-model',
    choices: [{
      index: 0,
      finish_reason: 'tool_calls',
      message: { role: 'assistant', content: '', tool_calls: [{ id, type: 'function', function: { name, arguments: JSON.stringify(args) } }] }
    }],
    usage: { prompt_tokens: 600, completion_tokens: 80 }
  });
  const stopMsg = text => ({
    id: 'm_stop',
    object: 'chat.completion',
    created: 1700000000,
    model: 'test-model',
    choices: [{ index: 0, finish_reason: 'stop', message: { role: 'assistant', content: text } }],
    usage: { prompt_tokens: 700, completion_tokens: 40 }
  });

  // 1. 完整写入闭环：create_pdf -> inspect_pdf -> edit_pdf(加页+旋转+中文水印) -> export_pdf(shelf)
  const doc = fromHTML('blank.html', '<!doctype html><html><body><h1>Blank</h1></body></html>');
  let shelfSavedTitle = '';
  const tx = mockReplies([
    toolMsg('create_pdf', {
      name: '高数错题本.pdf',
      title: 'Math Review',
      page_size: 'A4',
      pages: [
        { title: 'Topic 1: Limits', text: 'Limit definitions and L Hopital rule.' },
        { title: 'Topic 2: Integrals', template: 'lined' }
      ]
    }, 'p1'),
    toolMsg('inspect_pdf', { target: '高数错题本.pdf' }, 'p2'),
    toolMsg('edit_pdf', {
      target: 'inkasset://a1',
      operations: [
        { op: 'add_page', at: 3, template: 'grid', title: '草稿演算页' },
        { op: 'rotate_pages', pages: [2], angle: 90 },
        { op: 'add_watermark', text: '墨页学习专用', style: 'diagonal', opacity: 0.16 }
      ]
    }, 'p3'),
    toolMsg('export_pdf', { target: 'inkasset://a1', destination: 'shelf' }, 'p4'),
    stopMsg('已为您制作并编辑好《高数错题本.pdf》（共 3 页），已放入书架。')
  ]);

  const res = await runAgent({
    project: doc,
    prompt: '请制作一份高数错题本 PDF 并放入书架',
    config: { provider: 'openai', model: 'test-model', context: 65536, output: 4096 },
    transmit: tx.transmit,
    pdfBridge: {
      async saveToShelf(bytes, name) {
        assertPDFHeader(bytes, 'saveToShelf bytes');
        shelfSavedTitle = name;
        return { saved: true, mode: 'shelf', notebookID: '11111111-2222-3333-4444-555555555555' };
      }
    },
    runTests: async (_h, o) => ({ ok: true, visualOk: true, width: o.width, height: o.height, errors: [], warnings: [], checks: [] })
  });

  // 验证发送给模型的工具声明合法（包含 4 个 PDF 工具且均为标准 JSON Schema object）
  const declaredTools = tx.sent[0].tools.map(t => t.function);
  for (const name of ['inspect_pdf', 'create_pdf', 'edit_pdf', 'export_pdf']) {
    const fn = declaredTools.find(t => t.name === name);
    assert.ok(fn, `模型请求必须声明 ${name}`);
    assert.equal(fn.parameters.type, 'object', `${name} 参数 schema 根类型必须为 object`);
  }

  assert.equal(res.changed, true);
  assert.equal(res.incomplete, false);
  assert.equal(shelfSavedTitle, '高数错题本.pdf');

  // 校验落盘在 project.assets 的最终 PDF 为 3 页且第 2 页旋转 90°
  const pdfs = listPDFs(res.project);
  assert.equal(pdfs.length, 1);
  const finalAsset = resolveProjectAsset(res.project, pdfs[0].id);
  const finalBytes = decodeDataURLBytes(finalAsset.url);
  assertPDFHeader(finalBytes, 'agent 最终 PDF');
  const finalDoc = await PDFDocument.load(finalBytes);
  assert.equal(finalDoc.getPageCount(), 3);
  assert.equal(finalDoc.getPage(1).getRotation().angle, 90);

  // 2. 只读/计划模式严禁暴露写工具（create_pdf / edit_pdf / export_pdf），含 PDF 时保留 inspect_pdf
  const roTx = mockReplies([stopMsg('已处于只读计划模式。')]);
  await runAgent({
    project: res.project,
    prompt: '查看 PDF 结构',
    plan: true,
    config: { provider: 'openai', model: 'test-model', context: 65536, output: 4096 },
    transmit: roTx.transmit,
    runTests: async (_h, o) => ({ ok: true, visualOk: true, width: o.width, height: o.height, errors: [], warnings: [], checks: [] })
  });
  const roNames = roTx.sent[0].tools.map(t => t.function.name);
  assert.ok(roNames.includes('inspect_pdf'));
  assert.ok(!roNames.includes('create_pdf'), '计划/只读模式不可开放 create_pdf');
  assert.ok(!roNames.includes('edit_pdf'), '计划/只读模式不可开放 edit_pdf');
  assert.ok(!roNames.includes('export_pdf'), '计划/只读模式不可开放 export_pdf');

  // 3. 参数预检 firstToolInputProblem 能捕获非法 edit_pdf 参数
  const bad = firstToolInputProblem(
    [{ type: 'tool-call', toolName: 'edit_pdf', input: JSON.stringify({ operations: [] }) }],
    { edit_pdf: { inputSchema: { safeParse: () => ({ success: false, error: { issues: [{ code: 'too_small', origin: 'array', minimum: 1, path: ['operations'] }] } }) } } }
  );
  assert.ok(bad && /下限为 1/.test(bad.message));
});

test('打包产物离线合规：native/Packed/editor.html 含 pdf-lib 且零外部 CDN，THIRD_PARTY.txt 完整声明 MIT 许可', () => {
  assert.ok(fs.existsSync(PACKED_HTML), '必须存在打包后的 native/Packed/editor.html');
  assert.ok(fs.existsSync(PACKED_LICENSES), '必须存在打包后的 native/Packed/THIRD_PARTY.txt');
  const html = fs.readFileSync(PACKED_HTML, 'utf8');
  const licenses = fs.readFileSync(PACKED_LICENSES, 'utf8');
  const byteSize = Buffer.byteLength(html, 'utf8');
  assert.ok(byteSize < 6 * 1024 * 1024, `editor.html 体积应可控（当前 ${(byteSize / 1024 / 1024).toFixed(2)} MB）`);
  assert.ok(html.includes('data-tab="pdf"'), 'editor.html 应包含 PDF 预览与编辑标签页');
  assert.ok(html.includes('pdf-lib'), 'editor.html 应离线嵌入 pdf-lib');
  assert.match(html, /Content-Security-Policy[^>]+connect-src 'none'/, 'editor.html 必须保持严格离线 CSP');
  assert.match(licenses, /pdf-lib 1\.17\.1 · MIT/, 'THIRD_PARTY.txt 必须声明 pdf-lib 1.17.1 MIT 许可');
  assert.match(licenses, /@pdf-lib\/standard-fonts/, 'THIRD_PARTY.txt 必须声明 @pdf-lib/standard-fonts');
  assert.match(licenses, /@pdf-lib\/upng/, 'THIRD_PARTY.txt 必须声明 @pdf-lib/upng');
  assert.match(licenses, /pako/, 'THIRD_PARTY.txt 必须声明 pako');
});
