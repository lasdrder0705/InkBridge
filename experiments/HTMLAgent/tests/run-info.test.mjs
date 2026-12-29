import {test} from 'node:test';
import assert from 'node:assert/strict';
import {runUsage,displayUsage,speedFigure} from '../src/dsh-go/run-info.js';

test('流式速度从首段开始计，响应结束以服务用量校准，跨请求分开计算上下文和任务用量',()=>{
  let clock=0;
  const u=runUsage(8192,()=>clock);
  u.begin('one',1100);
  assert.equal(displayUsage(u.snapshot()).rate,'等待响应');
  assert.equal(u.progress('other',100,10),false);
  clock=5200;
  assert.equal(u.progress('one',60,5000),true);
  assert.equal(displayUsage(u.snapshot()).rate,'≈100 tok/s');
  assert.equal(u.snapshot().context,1120);
  clock=6000;
  u.finish({inputTokens:{total:940},outputTokens:{total:42}});
  assert.equal(displayUsage(u.snapshot()).rate,'42 tok/s');
  assert.equal(u.snapshot().input,940);
  assert.equal(u.snapshot().context,982);
  u.begin('two',500);
  assert.equal(u.progress('one',120,5000),false);
  clock=7000;
  u.finish({inputTokens:{total:480},outputTokens:{total:20}});
  assert.equal(u.snapshot().input,1420);
  assert.equal(u.snapshot().output,62);
  assert.equal(u.snapshot().context,500);
  assert.equal(displayUsage(u.snapshot()).rate,'均速 31 tok/s');
  assert.equal(speedFigure(9.97),'10');
});

test('响应太短或缺少计数时不编造速度，历史用量与其他对话隔离',()=>{
  const u=runUsage(64000,()=>1);
  u.begin('a',800);
  u.finish({});
  assert.equal(u.snapshot().speed,null);
  assert.equal(displayUsage(u.snapshot()).rate,'— tok/s');
  assert.equal(runUsage(64000).snapshot().output,undefined);
});
