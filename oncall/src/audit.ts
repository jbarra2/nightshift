import { appendFile, mkdir } from 'node:fs/promises';
import { existsSync, readFileSync } from 'node:fs';
import { dirname } from 'node:path';
import type { AlertFacts } from './alert.ts';
import type { Diagnosis } from './diagnosis.ts';

/** Why an investigation ended without a diagnosis. Names only, never an error's text. */
export type StopReason =
  | 'time_budget'
  | 'tool_budget'
  | 'token_budget'
  | 'refused'
  | 'cut_off'
  | 'invalid_answer'
  | 'spend_limit'
  | 'api_error';

type Event =
  | { type: 'skipped'; groupKey: string; reason: string }
  | { type: 'incident_opened'; incident: string; groupKey: string; alert: AlertFacts }
  | { type: 'incident_closed'; incident: string; groupKey: string }
  | { type: 'investigation_started'; incident: string }
  | { type: 'model_response'; incident: string; model: string; tokens: number; stop: string; text: string }
  | { type: 'tool_call'; incident: string; tool: string; input: string; ok: boolean; output: string }
  | { type: 'diagnosis'; incident: string; diagnosis: Diagnosis }
  | { type: 'no_diagnosis'; incident: string; reason: StopReason; detail?: string }
  | { type: 'posted'; incident: string }
  | { type: 'post_failed'; incident: string; reason: string }
  | { type: 'paused'; limit: 'hourly' | 'daily' };

export type AuditEvent = Event & { at: string };

export interface AuditLog {
  append(event: AuditEvent): Promise<void>;
}

/**
 * One JSON object per line. nightshift-db's audit tables replace this file on the
 * server (docs/design/oncall.md, "Safety rules").
 */
export function fileAudit(path: string): AuditLog {
  let first = true;
  return {
    async append(event) {
      await mkdir(dirname(path), { recursive: true });
      // After a crash the file can end in half a line, so start on a new one.
      const start = first && existsSync(path) ? '\n' : '';
      await appendFile(path, `${start}${JSON.stringify(event)}\n`, { mode: 0o600 });
      first = false;
    },
  };
}

export function readAudit(path: string): AuditEvent[] {
  if (!existsSync(path)) return [];
  return readFileSync(path, 'utf8')
    .split('\n')
    .flatMap((line) => {
      try {
        return line === '' ? [] : [JSON.parse(line) as AuditEvent];
      } catch {
        return []; // a line cut off by a crash
      }
    });
}
