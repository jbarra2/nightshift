import { readdirSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { z } from 'zod';
import { WebhookPayload } from './alert.ts';
import { REPO_ROOT } from './config.ts';
import { METRICS, type Sources } from './sources.ts';
import { ACTIONS, APPS, CAUSES, CONTAINERS, TARGETS } from './vocab.ts';

const DIR = join(REPO_ROOT, 'evals/scenarios');

const Scenario = z.strictObject({
  description: z.string(),
  /** When the alert started. It replaces startsAt, so a replay is always about now. */
  startedMinutesAgo: z.number().min(0),
  expected: z.strictObject({
    causes: z.array(z.enum(CAUSES)).min(1),
    action: z.enum(ACTIONS),
    target: z.enum(TARGETS),
  }),
  webhook: WebhookPayload,
  world: z.strictObject({
    metrics: z.partialRecord(
      z.enum(METRICS),
      z.array(z.strictObject({ series: z.string(), points: z.array(z.tuple([z.number(), z.number()])) })),
    ),
    logs: z.record(z.enum(CONTAINERS), z.array(z.strictObject({ minutesAgo: z.number(), line: z.string() }))),
    containers: z.array(
      z.strictObject({ name: z.enum(CONTAINERS), state: z.string(), status: z.string(), health: z.string() }),
    ),
    deploys: z.array(
      z.strictObject({ app: z.enum(APPS), minutesAgo: z.number(), from: z.string(), to: z.string(), result: z.string() }),
    ),
  }),
});
export type Scenario = z.infer<typeof Scenario>;

export function scenarioNames(): string[] {
  return readdirSync(DIR)
    .filter((file) => file.endsWith('.json'))
    .map((file) => file.slice(0, -'.json'.length))
    .sort();
}

export function loadScenario(name: string): Scenario {
  if (!scenarioNames().includes(name)) throw new Error(`Unknown scenario. Choose one of: ${scenarioNames().join(', ')}`);
  const scenario = Scenario.parse(JSON.parse(readFileSync(join(DIR, `${name}.json`), 'utf8')));
  const startsAt = new Date(Date.now() - scenario.startedMinutesAgo * 60_000).toISOString();
  const alerts = scenario.webhook.alerts.map((alert) => ({ ...alert, startsAt }));
  return { ...scenario, webhook: { ...scenario.webhook, alerts } };
}

/** A saved, synthetic server for the tools to read. It never shows what the answer should be. */
export function scenarioSources({ webhook, world }: Scenario): Sources {
  return {
    activeAlerts: async () =>
      webhook.alerts.map(({ labels }) => ({
        alertname: labels.alertname ?? '',
        stack: labels.stack ?? '',
        investigate: labels.investigate ?? '',
        state: 'firing',
      })),
    bootSettled: async () => true,
    queryMetric: async (metric, minutes) =>
      (world.metrics[metric] ?? []).map(({ series, points }) => ({ series, points: points.filter(([ago]) => ago <= minutes) })),
    searchLogs: async (container, minutes) => world.logs[container].filter(({ minutesAgo }) => minutesAgo <= minutes),
    containerStatus: async () => world.containers,
    recentDeploys: async (app) => world.deploys.filter((deploy) => deploy.app === app),
  };
}
