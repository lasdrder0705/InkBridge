import test from 'node:test';
import assert from 'node:assert/strict';
import { strToU8, zipSync } from 'fflate';
import {
  decodeCsvTsv,
  decodeDocx,
  decodePptx,
  decodeProjectFile,
  decodeXlsx
} from '../src/file-decoders.js';
import {
  addProjectFile,
  classifyProjectFile,
  findProjectFile,
  fromHTML,
  listAllProjectFiles,
  normalizeProjectTextPath,
  removeProjectFile
} from '../src/project.js';
import { codeTools } from '../src/code-tools.js';

function makeZip(entries) {
  const obj = {};
  for (const [k, v] of Object.entries(entries)) {
    obj[k] = typeof v === 'string' ? strToU8(v) : v;
  }
  return zipSync(obj, { level: 6 });
}

function makeSampleXlsx() {
  return makeZip({
    'xl/sharedStrings.xml': `<?xml version="1.0" encoding="UTF-8"?>
      <sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
        <si><t>姓名</t></si>
        <si><t>数学</t></si>
        <si><t>物理</t></si>
        <si><t>张三</t></si>
        <si><t>李四</t></si>
      </sst>`,
    'xl/workbook.xml': `<?xml version="1.0" encoding="UTF-8"?>
      <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
        <sheets>
          <sheet name="期中成绩" sheetId="1" r:id="rId1"/>
          <sheet name="备注说明" sheetId="2" r:id="rId2"/>
        </sheets>
      </workbook>`,
    'xl/_rels/workbook.xml.rels': `<?xml version="1.0" encoding="UTF-8"?>
      <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Target="worksheets/sheet1.xml"/>
        <Relationship Id="rId2" Target="worksheets/sheet2.xml"/>
      </Relationships>`,
    'xl/worksheets/sheet1.xml': `<?xml version="1.0" encoding="UTF-8"?>
      <worksheet><sheetData>
        <row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c><c r="C1" t="s"><v>2</v></c></row>
        <row r="2"><c r="A2" t="s"><v>3</v></c><c r="B2"><v>96</v></c><c r="C2"><v>89</v></c></row>
        <row r="3"><c r="A3" t="s"><v>4</v></c><c r="C3"><v>94</v></c></row>
      </sheetData></worksheet>`,
    'xl/worksheets/sheet2.xml': `<?xml version="1.0" encoding="UTF-8"?>
      <worksheet><sheetData>
        <row r="1"><c r="A1" t="inlineStr"><is><t>满分 100</t></is></c></row>
      </sheetData></worksheet>`
  });
}

function makeSampleDocx() {
  return makeZip({
    'word/document.xml': `<?xml version="1.0" encoding="UTF-8"?>
      <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
        <w:body>
          <w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>圆锥曲线讲义</w:t></w:r></w:p>
          <w:p><w:r><w:t>椭圆标准方程与离心率性质。</w:t></w:r></w:p>
          <w:tbl>
            <w:tr><w:tc><w:p><w:r><w:t>曲线</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>离心率</w:t></w:r></w:p></w:tc></w:tr>
            <w:tr><w:tc><w:p><w:r><w:t>椭圆</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>0 &lt; e &lt; 1</w:t></w:r></w:p></w:tc></w:tr>
          </w:tbl>
        </w:body>
      </w:document>`
  });
}

function makeSamplePptx() {
  return makeZip({
    'ppt/slides/slide1.xml': `<?xml version="1.0" encoding="UTF-8"?>
      <p:sld xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
        <p:cSld><p:spTree>
          <p:sp><p:txBody><a:p><a:r><a:t>第一讲：牛顿第二定律</a:t></a:r></a:p><a:p><a:r><a:t>F = ma 的矢量意义</a:t></a:r></a:p></p:txBody></p:sp>
        </p:spTree></p:cSld>
      </p:sld>`,
    'ppt/slides/slide2.xml': `<?xml version="1.0" encoding="UTF-8"?>
      <p:sld xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
        <p:cSld><p:spTree>
          <p:sp><p:txBody><a:p><a:r><a:t>课堂例题</a:t></a:r></a:p><a:p><a:r><a:t>斜面滑块受力分析</a:t></a:r></a:p></p:txBody></p:sp>
        </p:spTree></p:cSld>
      </p:sld>`,
    'ppt/notesSlides/notesSlide1.xml': `<?xml version="1.0" encoding="UTF-8"?>
      <p:notes xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
        <p:cSld><p:spTree><p:sp><p:txBody><a:p><a:r><a:t>提醒学生注意正方向选取</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld>
      </p:notes>`
  });
}

test('离线解码 .xlsx 多工作表、.docx 段落表格、.pptx 幻灯片备注与 CSV/TSV', () => {
  const xlsx = decodeXlsx(makeSampleXlsx());
  assert.equal(xlsx.ok, true);
  assert.equal(xlsx.sheets.length, 2);
  assert.equal(xlsx.sheets[0].name, '期中成绩');
  assert.deepEqual(xlsx.sheets[0].rows[0], ['姓名', '数学', '物理']);
  assert.deepEqual(xlsx.sheets[0].rows[1], ['张三', '96', '89']);
  assert.deepEqual(xlsx.sheets[0].rows[2], ['李四', '', '94'], '稀疏空单元格必须保留列对齐');
  assert.equal(xlsx.sheets[1].rows[0][0], '满分 100');

  const docx = decodeDocx(makeSampleDocx());
  assert.equal(docx.ok, true);
  assert.equal(docx.paragraphs[0], '圆锥曲线讲义');
  assert.equal(docx.tables.length, 1);
  assert.deepEqual(docx.tables[0][1], ['椭圆', '0 < e < 1']);
  assert.ok(docx.text.includes('# 圆锥曲线讲义'));

  const pptx = decodePptx(makeSamplePptx());
  assert.equal(pptx.ok, true);
  assert.equal(pptx.slides.length, 2);
  assert.equal(pptx.slides[0].title, '第一讲：牛顿第二定律');
  assert.equal(pptx.slides[0].lines[0], 'F = ma 的矢量意义');
  assert.equal(pptx.slides[0].notes, '提醒学生注意正方向选取');
  assert.equal(pptx.slides[1].title, '课堂例题');

  const csv = decodeCsvTsv('姓名,评语,分数\n"王五","表现""优秀"",稳步提升",98\n');
  assert.equal(csv.format, 'csv');
  assert.deepEqual(csv.rows[1], ['王五', '表现"优秀",稳步提升', '98']);

  const tsv = decodeCsvTsv('题号\t答案\n1\tA\n2\tC\n');
  assert.equal(tsv.format, 'tsv');
  assert.deepEqual(tsv.rows[2], ['2', 'C']);
});

test('decodeProjectFile 对 PDF/音频/视频/图片调用 native(decodeFile) 桥接并兼容离线回退', async () => {
  const calls = [];
  const mockBridge = async (method, args) => {
    calls.push({ method, args });
    if (args.kind === 'audio') {
      return { ok: true, kind: 'audio', transcript: '同学们大家好，今天讲解导数。', metadata: { durationSec: 12, engine: 'sensevoice' } };
    }
    if (args.kind === 'video') {
      return {
        ok: true,
        kind: 'video',
        transcript: '演示电磁感应实验。',
        frames: [{ label: '00:02', timestampSec: 2, dataURL: 'data:image/jpeg;base64,AAAA' }],
        metadata: { durationSec: 20, engine: 'avfoundation' }
      };
    }
    return { ok: true, kind: args.kind, text: 'OCR 提取正文：勾股定理' };
  };

  const audioBytes = new Uint8Array([0x49, 0x44, 0x33, 0x03, 0x00]);
  const audioRes = await decodeProjectFile({ name: 'lesson.mp3', mime: 'audio/mpeg', bytes: audioBytes, nativeBridge: mockBridge, useCache: false });
  assert.equal(audioRes.ok, true);
  assert.equal(audioRes.nativeDecoded, true);
  assert.ok(audioRes.text.includes('今天讲解导数'));
  assert.equal(calls[0].method, 'decodeFile');
  assert.equal(calls[0].args.kind, 'audio');

  const videoRes = await decodeProjectFile({ name: 'lab.mp4', mime: 'video/mp4', bytes: new Uint8Array([0, 0, 0, 24]), nativeBridge: mockBridge, useCache: false });
  assert.equal(videoRes.frames.length, 1);
  assert.ok(videoRes.text.includes('电磁感应'));

  // 无原生桥接时优雅返回元数据摘要
  const offlineRes = await decodeProjectFile({ name: 'lecture.wav', mime: 'audio/wav', bytes: audioBytes, useCache: false });
  assert.equal(offlineRes.ok, true);
  assert.equal(offlineRes.nativeDecoded, false);
  assert.ok(offlineRes.summary.includes('lecture.wav'));
});

test('project.js 全格式导入与 code-tools.js list_project_files / read_decoded_file / PLAN.md 读写', async () => {
  assert.equal(normalizeProjectTextPath('PLAN.md'), 'PLAN.md');
  assert.equal(normalizeProjectTextPath('data/成绩单.csv'), 'data/成绩单.csv');
  assert.equal(classifyProjectFile('report.xlsx'), 'table');
  assert.equal(classifyProjectFile('slides.pptx'), 'presentation');
  assert.equal(classifyProjectFile('clip.mp4'), 'video');
  assert.equal(classifyProjectFile('voice.m4a'), 'audio');

  let project = fromHTML('课件.html', '<!doctype html><html><body><h1>Demo</h1></body></html>');
  const xlsxAdd = addProjectFile(project, { name: '成绩表.xlsx', bytes: makeSampleXlsx() });
  project = xlsxAdd.project;
  assert.equal(xlsxAdd.kind, 'asset');
  assert.equal(xlsxAdd.category, 'table');

  const docxAdd = addProjectFile(project, { name: '讲义.docx', bytes: makeSampleDocx() });
  project = docxAdd.project;

  const mdAdd = addProjectFile(project, { name: 'PLAN.md', text: '# 实施计划\n\n1. 构建首页' });
  project = mdAdd.project;
  assert.equal(mdAdd.kind, 'text');
  assert.equal(project.files['PLAN.md'], '# 实施计划\n\n1. 构建首页');

  const all = listAllProjectFiles(project);
  assert.ok(all.some(f => f.path === 'PLAN.md' && f.category === 'markdown'));
  assert.ok(all.some(f => f.name === '成绩表.xlsx' && f.category === 'table'));
  assert.ok(all.some(f => f.name === '讲义.docx' && f.category === 'document'));

  assert.ok(findProjectFile(project, '成绩表.xlsx'));
  assert.ok(findProjectFile(project, 'PLAN.md'));

  // 验证 code-tools.js 的 list_project_files / read_decoded_file / write_file(PLAN.md)
  let rev = 1;
  const define = (name, desc, schema, execute) => ({ name, desc, schema, execute });
  const tools = codeTools({
    draft: () => project,
    revision: () => rev,
    base: project,
    define,
    change: (src, nextProj) => { project = nextProj || { ...project, source: src }; rev++; return { ok: true, revision: rev }; },
    changeFiles: nextFiles => {
      project = { ...project, files: nextFiles };
      rev++;
      return { ok: true, revision: rev };
    },
    readOnly: false,
    extended: true
  });

  const listed = tools.list_project_files.execute({});
  assert.ok(listed.total >= 4);
  assert.ok(listed.files.some(f => f.name === '成绩表.xlsx'));

  const decodedXlsx = await tools.read_decoded_file.execute({ ref: '成绩表.xlsx', sheet: '期中成绩' });
  assert.equal(decodedXlsx.ok, true);
  assert.equal(decodedXlsx.sheet, '期中成绩');
  assert.ok(decodedXlsx.text.includes('张三'));

  const decodedDocx = await tools.read_decoded_file.execute({ ref: '讲义.docx' });
  assert.equal(decodedDocx.ok, true);
  assert.ok(decodedDocx.text.includes('圆锥曲线讲义'));

  const writePlan = tools.write_file.execute({
    path: 'PLAN.md',
    revision: rev,
    content: '# 更新计划\n\n- 完成全部功能',
    overwrite: true
  });
  assert.equal(writePlan.ok, true);
  assert.equal(project.files['PLAN.md'], '# 更新计划\n\n- 完成全部功能');

  // 删除非代码资产
  project = removeProjectFile(project, docxAdd.id);
  assert.equal(findProjectFile(project, '讲义.docx'), null);
});
