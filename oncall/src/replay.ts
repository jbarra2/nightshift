// Sends a saved, synthetic alert through the whole agent, the way Alertmanager
// would: HTTP webhook, checks, investigation, Discord post.
//
//   npm run replay -- <scenario>       post the diagnosis to Discord
//   npm run replay:dry -- <scenario>   print it only
import { randomBytes } from 'node:crypto';
import type { AddressInfo } from 'node:net';
import { dirname, join } from 'node:path';
import { fileAudit, readAudit } from './audit.ts';
import { createClaude } from './claude.ts';
import { loadConfig, readSecret } from './config.ts';
import { createPoster, type Post } from './discord.ts';
import { type Handled, OnCall } from './oncall.ts';
import { loadScenario, scenarioNames, scenarioSources } from './scenario.ts';
import { createApp } from './server.ts';

/** More than the live limit, for rehearsals. The daily token cap still holds. */
const REPLAYS_PER_HOUR = 30;

async function main(args: string[]): Promise<void> {
  const dry = args[0] === '--no-post';
  const [name, ...extra] = dry ? args.slice(1) : args;
  if (!name || extra.length > 0) {
    throw new Error(`Usage: npm run replay -- <scenario>, or npm run replay:dry -- <scenario>\nScenarios: ${scenarioNames().join(', ')}`);
  }
  const scenario = loadScenario(name);
  const config = loadConfig(process.env);
  const claude = createClaude(readSecret('anthropicKey', config.keyFile));
  const toDiscord: Post | null = dry ? null : createPoster(readSecret('discordWebhook', config.webhookFile));
  const post: Post = async (text) => {
    console.log(`\n${text}\n`);
    await toDiscord?.(text);
  };
  // Rehearsals keep their own log, so they can't use up the live agent's limits.
  const auditFile = join(dirname(config.auditFile), 'replay.jsonl');
  const oncall = new OnCall({
    ...config,
    perHour: process.env.ONCALL_MAX_PER_HOUR ? config.perHour : REPLAYS_PER_HOUR,
    sources: scenarioSources(scenario),
    claude,
    audit: fileAudit(auditFile),
    history: readAudit(auditFile),
    post,
  });

  const secret = randomBytes(32).toString('hex');
  let done: (result: Handled | Promise<Handled>) => void = () => {};
  const app = createApp({ secret, onPayload: (payload) => done(oncall.handle(payload)) });
  const server = await new Promise<ReturnType<typeof app.listen>>((resolve) => {
    const listening = app.listen(0, '127.0.0.1', () => resolve(listening));
  });
  const { port } = server.address() as AddressInfo;

  // Its own group each time, so an earlier run's incident can't hide this one.
  const groupKey = `${scenario.webhook.groupKey}#replay-${randomBytes(4).toString('hex')}`;
  const notify = async (status: 'firing' | 'resolved'): Promise<Handled> => {
    const handled = new Promise<Handled>((resolve) => (done = resolve));
    const response = await fetch(`http://127.0.0.1:${port}/alertmanager`, {
      method: 'POST',
      headers: { 'content-type': 'application/json', authorization: `Bearer ${secret}` },
      body: JSON.stringify({ ...scenario.webhook, groupKey, status }),
    });
    console.log(`Alertmanager webhook (${status}): ${response.status}`);
    if (response.status !== 202) throw new Error('The receiver refused the notification.');
    return handled;
  };

  try {
    console.log(`Scenario: ${name}\n${scenario.description}`);
    const result = await notify('firing');
    if (result.type !== 'investigated') {
      throw new Error(`The alert was not investigated: ${result.type === 'skipped' ? result.reason : result.type}.`);
    }
    await notify('resolved');
    const { outcome, postError } = result;
    const { toolCalls, tokens, seconds, model } = outcome.stats;
    console.log(`${toolCalls} tool calls, ${tokens} tokens, ${seconds} s${tokens > 0 ? `, answered by ${model}` : ''}.`);
    if (!dry) console.log(postError === undefined ? 'Posted to Discord.' : `Not posted: ${postError}`);
    if (!outcome.ok) console.log(`No diagnosis: ${outcome.reason}${outcome.detail ? ` (${outcome.detail})` : ''}.`);
    if (!outcome.ok || postError !== undefined) process.exitCode = 1;
  } finally {
    server.close();
  }
}

main(process.argv.slice(2)).catch((error: unknown) => {
  console.error(error instanceof Error ? error.message : 'The replay failed.');
  process.exitCode = 1;
});
