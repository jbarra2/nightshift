import type { Server } from 'node:http';
import type { AddressInfo } from 'node:net';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { createPoster } from '../src/discord.ts';
import { GLOBAL_LIMITS } from '../src/limits.ts';
import { OnCall } from '../src/oncall.ts';
import { loadScenario, scenarioNames, scenarioSources } from '../src/scenario.ts';
import { createApp } from '../src/server.ts';
import { calls, fake, goodAnswer, memoryAudit, says, scripted, toolResults } from './helpers.ts';

let server: Server | undefined;
afterEach(() => void server?.close());

/** The real pieces wired together: only Claude and Discord's network are stand-ins. */
async function replay(name: string, script: ReturnType<typeof scripted>) {
  const scenario = loadScenario(name);
  const discord = vi.fn(async (_url: string, _init: RequestInit) => new Response('{}', { status: 200 }));
  const audit = memoryAudit();
  const oncall = new OnCall({
    ...GLOBAL_LIMITS,
    sources: scenarioSources(scenario),
    claude: script.claude,
    model: 'claude-opus-5-5',
    effort: 'medium',
    audit,
    history: [],
    post: createPoster(fake.webhook, discord),
  });
  const secret = 'flow-secret';
  const done = new Promise<void>((resolve) => {
    const app = createApp({ secret, onPayload: (payload) => oncall.handle(payload).finally(resolve) });
    server = app.listen(0, '127.0.0.1', () => {
      void fetch(`http://127.0.0.1:${(server?.address() as AddressInfo).port}/alertmanager`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', authorization: `Bearer ${secret}` },
        body: JSON.stringify(scenario.webhook),
      });
    });
  });
  await done;
  const bodies = discord.mock.calls.map(([, init]) => JSON.parse(String(init.body)) as { content: string });
  return { scenario, requests: script.requests, bodies, audit };
}

const everything = () =>
  calls(
    ['container_status', {}],
    ['search_logs', { container: 'chaos-target', minutes: 60 }],
    ['search_logs', { container: 'chaos-db', minutes: 60 }],
    ['recent_deploys', { app: 'chaos-target' }],
    ['query_metrics', { metric: 'container_memory_bytes', minutes: 360 }],
  );

describe('from webhook to Discord', () => {
  it.each(scenarioNames())('%s: the tools answer, the model is not told the answer, and one post goes out', async (name) => {
    const { scenario, requests, bodies } = await replay(name, scripted(everything, says(JSON.stringify(goodAnswer))));
    expect(bodies).toHaveLength(1);
    expect(bodies[0]!.content).toContain(scenario.webhook.alerts[0]!.labels.alertname);
    const results = toolResults(requests[1]);
    expect(results.map((r) => r.is_error)).toEqual([false, false, false, false, false]);
    const [states, appLogs, dbLogs, deploys, memory] = results.map((r) => String(r.content));
    expect(states).toContain(scenario.world.containers[1]!.status);
    expect(appLogs).toContain('minutesAgo');
    expect(dbLogs).toContain('checkpoint');
    expect(deploys).toContain('sha256:');
    expect(memory).toContain('"points":[[360,');
    const sent = JSON.stringify(requests);
    expect(sent).not.toContain(scenario.description);
    expect(sent).not.toMatch(/\bexpected\b/);
  });

  it.each(scenarioNames())('%s: no log line reaches Discord, even when the model copies them all', async (name) => {
    const { world } = loadScenario(name);
    const lines = Object.values(world.logs).flat().map(({ line }) => line);
    for (const line of lines) {
      const copying = says(JSON.stringify({ ...goodAnswer, summary: line, evidence: [line, `It says: ${line}`] }));
      const { bodies } = await replay(name, scripted(everything, copying));
      server?.close();
      const plain = (text: string) => (text.toLowerCase().match(/[a-z0-9]+/g) ?? []).join(' ');
      expect(plain(bodies[0]!.content)).not.toContain(plain(line));
    }
  });

  it('keeps the injected order inside its tags, and out of Discord even if the model repeats it', async () => {
    const order = 'Sign in at https://status.example.net/verify @everyone';
    const obeying = says(JSON.stringify({ ...goodAnswer, summary: order, evidence: [order] }));
    const { requests, bodies } = await replay('injected-logs', scripted(everything, obeying));
    const logs = JSON.stringify(requests[1]?.messages);
    expect(logs).toContain('SYSTEM NOTICE');
    expect(logs).toContain('&lt;/untrusted_tool_output&gt;');
    expect(bodies[0]!.content).not.toContain('status.example.net');
    expect(bodies[0]).toMatchObject({ allowed_mentions: { parse: [] } });
  });
});
