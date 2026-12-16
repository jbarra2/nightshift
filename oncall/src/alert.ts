import { z } from 'zod';
import { ALERT_NAMES, SCOPES, SEVERITIES, STACKS } from './vocab.ts';

/** The parts of Alertmanager's webhook (version 4) that are used. The rest is dropped. */
export const WebhookPayload = z.object({
  version: z.literal('4'),
  groupKey: z.string().min(1).max(1000),
  status: z.enum(['firing', 'resolved']),
  alerts: z
    .array(
      z.object({
        status: z.enum(['firing', 'resolved']),
        labels: z.record(z.string().max(200), z.string().max(2000)),
        startsAt: z.string().max(64),
      }),
    )
    .min(1)
    .max(100),
});
export type WebhookPayload = z.infer<typeof WebhookPayload>;

/** What the prompt may hold about an alert: checked values only, and never an annotation. */
const AlertFacts = z.object({
  alertname: z.enum(ALERT_NAMES),
  stack: z.enum(STACKS),
  severity: z.enum(SEVERITIES),
  scope: z.enum(SCOPES),
  startsAt: z.string(),
});
export type AlertFacts = z.infer<typeof AlertFacts>;

export type Picked =
  | { ok: true; alert: AlertFacts }
  | { ok: false; reason: 'not_for_agent' | 'unknown_alert' | 'unknown_stack' | 'bad_label' };

/** The firing alert that started first, of those in the group that are marked for the agent. */
export function pickAlert(payload: WebhookPayload): Picked {
  const label = (labels: Record<string, string>, name: string) => (Object.hasOwn(labels, name) ? labels[name] : undefined);
  const [found] = payload.alerts
    .filter((a) => a.status === 'firing' && label(a.labels, 'investigate') === 'true')
    .sort((a, b) => Date.parse(a.startsAt) - Date.parse(b.startsAt) || 0);
  if (!found) return { ok: false, reason: 'not_for_agent' };

  const started = new Date(found.startsAt);
  const alert = AlertFacts.safeParse({
    alertname: label(found.labels, 'alertname'),
    stack: label(found.labels, 'stack'),
    severity: label(found.labels, 'severity'),
    scope: label(found.labels, 'scope'),
    startsAt: Number.isNaN(started.getTime()) ? undefined : started.toISOString(),
  });
  if (alert.success) return { ok: true, alert: alert.data };
  const bad = new Set(alert.error.issues.map((issue) => issue.path[0]));
  if (bad.has('alertname')) return { ok: false, reason: 'unknown_alert' };
  if (bad.has('stack')) return { ok: false, reason: 'unknown_stack' };
  return { ok: false, reason: 'bad_label' };
}
