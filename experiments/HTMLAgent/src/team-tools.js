import { z } from 'zod';
import { allAgents, resolveAgentID } from './harness.js';
import { askPeer, askPeersParallel, listPeers } from './dsh-go/team.js';

// The host, never the model, chooses a recipient's preset and available tools.
export function installTeam({ tools, define, rules, harness, config, goal, signal, delegate }) {
  if (harness?.team !== true || config?.isSubagent || typeof delegate !== 'function') return;
  const currentID = resolveAgentID(harness.agent);
  const agents = allAgents(harness).filter(a => a.id && a.id !== currentID);
  if (!agents.length) return;
  const byID = new Map(agents.map(a => [a.id, a]));
  const readOnlyIDs = agents.filter(a => a.readOnly).map(a => a.id);

  rules.push(
    '可用 peers 查找团队成员（如 architect 架构总监、visual-critic 视觉验收官、qa-verifier 交互验收官），用 send 委派单人任务' +
    (readOnlyIDs.length > 1 ? '，或用 send_parallel 并行委派多位只读验收官同步审查' : '') +
    '。子代理共享当前项目与截图上下文；同一版本源码 1 轮验收无问题直接结束交付，严禁对未改动代码重复验收。'
  );

  tools.peers = define('peers', '列出可委派的团队角色及其是否只读。', {}, async () => {
    const directory = await listPeers(agents, signal);
    return { agents: directory.agents.map(a => ({ ...a, readOnly: byID.get(a.id).readOnly === true })) };
  });

  tools.send = define(
    'send',
    '将一项架构规划、前端开发、视觉审查或交互验收任务委派给指定团队成员，等待并取回结构化结果。to 用 peers 返回的 id，不能转交权限或再次委派。',
    {
      to: z.enum([...byID.keys()]),
      message: z.string().trim().min(1).max(3000)
    },
    async ({ to, message }) => {
      signal?.throwIfAborted();
      const agent = byID.get(to);
      if (!agent || to === currentID) throw new Error('请选择 peers 列出的其他助手。');
      // 角色 prompt 由子代理系统指令（applyHarness）注入，此处传空串避免长自定义提示挤占任务正文或拼入 undefined。
      return askPeer({
        agent: { id: agent.id, name: agent.name, prompt: '' },
        message,
        goal,
        signal,
        run: (requestText, childSignal) => delegate({ agent, requestText, signal: childSignal })
      });
    }
  );

  if (readOnlyIDs.length >= 2) {
    tools.send_parallel = define(
      'send_parallel',
      '并行委派多位只读验收/审查角色（如同时派发 visual-critic 视觉验收与 qa-verifier 交互验收），统一汇总各方报告。',
      {
        tasks: z.array(z.object({
          to: z.enum(readOnlyIDs),
          message: z.string().trim().min(1).max(2000)
        })).min(1).max(4)
      },
      async ({ tasks }) => {
        signal?.throwIfAborted();
        const mapped = tasks.map(t => {
          const agent = byID.get(t.to);
          if (!agent || !agent.readOnly) throw new Error('并行委派仅允许选择只读角色。');
          return { agent: { id: agent.id, name: agent.name, prompt: '', readOnly: true }, message: t.message };
        });
        const results = await askPeersParallel({
          tasks: mapped,
          goal,
          signal,
          run: ({ agent, requestText, signal: childSignal }) =>
            delegate({ agent: byID.get(agent.id), requestText, signal: childSignal })
        });
        return { results };
      }
    );
  }
}
