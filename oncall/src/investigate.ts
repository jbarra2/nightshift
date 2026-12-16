import type Anthropic from '@anthropic-ai/sdk';
import { zodOutputFormat } from '@anthropic-ai/sdk/helpers/zod';
import type { AlertFacts } from './alert.ts';
import type { AuditEvent, AuditLog, StopReason } from './audit.ts';
import { type Claude, type ClaudeMessage, type ClaudeRequest, describeError, isSpendLimit, tokensOf } from './claude.ts';
import { type Diagnosis, DiagnosisAnswer, parseDiagnosis } from './diagnosis.ts';
import { INCIDENT_LIMITS } from './limits.ts';
import { buildUserPrompt, SYSTEM_PROMPT } from './prompt.ts';
import { redact, redactDeep } from './redact.ts';
import type { Sources } from './sources.ts';
import { runTool, TOOL_DEFINITIONS, type ToolOutcome } from './tools.ts';

export type Effort = 'low' | 'medium' | 'high';
export interface Stats {
  toolCalls: number;
  tokens: number;
  seconds: number;
  /** The model that answered last: the one asked for, unless a fallback took over. */
  model: string;
}
export type Outcome =
  | { ok: true; diagnosis: Diagnosis; stats: Stats }
  | { ok: false; reason: StopReason; detail?: string; stats: Stats };

export interface Investigation {
  incident: string;
  alert: AlertFacts;
  sources: Sources;
  claude: Claude;
  model: string;
  effort: Effort;
  audit: AuditLog;
  now?: () => number;
}

class Stop extends Error {
  readonly reason: StopReason;
  /** What an API error was, for the log and the command line. Never posted. */
  readonly detail: string | undefined;
  constructor(reason: StopReason, detail?: string) {
    super(reason);
    this.reason = reason;
    this.detail = detail;
  }
}

const { type, schema } = zodOutputFormat(DiagnosisAnswer);

/** Asks Claude for the cause of one alert, inside every budget, and checks the answer. */
export async function investigate(job: Investigation): Promise<Outcome> {
  const now = job.now ?? Date.now;
  const started = Date.now();
  const stats: Stats = { toolCalls: 0, tokens: 0, seconds: 0, model: job.model };
  const deadline = new AbortController();
  const timer = setTimeout(() => deadline.abort(), INCIDENT_LIMITS.seconds * 1000);
  const log = (event: DistributiveOmit<AuditEvent, 'at' | 'incident'>) =>
    job.audit.append({ ...event, incident: job.incident, at: new Date(now()).toISOString() } as AuditEvent);
  try {
    const diagnosis = await converse(job, stats, deadline.signal, log);
    await log({ type: 'diagnosis', diagnosis });
    return { ok: true, diagnosis, stats };
  } catch (error) {
    if (!(error instanceof Stop)) throw error;
    const { reason, detail } = error;
    const failure = { reason, ...(detail !== undefined && { detail }) };
    await log({ type: 'no_diagnosis', ...failure });
    return { ok: false, ...failure, stats };
  } finally {
    clearTimeout(timer);
    stats.seconds = Math.round((Date.now() - started) / 1000);
  }
}

type DistributiveOmit<T, K extends PropertyKey> = T extends unknown ? Omit<T, K> : never;
type Log = (event: DistributiveOmit<AuditEvent, 'at' | 'incident'>) => Promise<void>;

async function converse(job: Investigation, stats: Stats, signal: AbortSignal, log: Log): Promise<Diagnosis> {
  // Only ever added to: Claude's thinking blocks are valid only after the exact
  // messages that came before them.
  const messages: ClaudeRequest['messages'] = [{ role: 'user', content: buildUserPrompt(job.alert, (job.now ?? Date.now)()) }];
  const logLines: string[] = [];

  // One more turn than the tool budget allows, so the model can answer after it is
  // told that the budget is used up.
  for (let turn = 0; turn <= INCIDENT_LIMITS.toolCalls + 1; turn++) {
    const reply = await ask(job, messages, signal);
    const tokens = tokensOf(reply);
    stats.tokens += tokens;
    stats.model = reply.model;
    const text = reply.content.map((block) => (block.type === 'text' ? block.text : '')).join('');
    await log({ type: 'model_response', model: reply.model, tokens, stop: String(reply.stop_reason), text: redact(text) });

    // Checked before any tool runs: a refused or cut-off turn can hold half a call.
    if (reply.stop_reason === 'refusal') throw new Stop('refused');
    if (reply.stop_reason === 'max_tokens') throw new Stop('cut_off');

    const requests = reply.content.filter((block) => block.type === 'tool_use');
    if (requests.length === 0) {
      const diagnosis = parseDiagnosis(text, logLines);
      if (!diagnosis) throw new Stop('invalid_answer');
      return diagnosis;
    }
    if (stats.tokens >= INCIDENT_LIMITS.tokens) throw new Stop('token_budget');
    if (stats.toolCalls >= INCIDENT_LIMITS.toolCalls && turn > INCIDENT_LIMITS.toolCalls) throw new Stop('tool_budget');

    const results: Anthropic.Beta.Messages.BetaToolResultBlockParam[] = [];
    for (const request of requests) {
      const called = {
        type: 'tool_call',
        tool: redact(request.name).slice(0, 100),
        input: JSON.stringify(redactDeep(request.input)).slice(0, 500),
      } as const;
      let outcome: ToolOutcome;
      if (stats.toolCalls >= INCIDENT_LIMITS.toolCalls) {
        outcome = { ok: false, content: 'Not run: the tool budget is used up. Give your answer now.', logLines: [] };
      } else {
        stats.toolCalls++;
        try {
          outcome = await before(signal, runTool(request.name, request.input, job.sources));
        } catch (error) {
          await log({ ...called, ok: false, output: 'Stopped at the deadline.' });
          throw error;
        }
      }
      logLines.push(...outcome.logLines);
      await log({ ...called, ok: outcome.ok, output: outcome.content });
      results.push({ type: 'tool_result', tool_use_id: request.id, is_error: !outcome.ok, content: outcome.content });
    }
    messages.push({ role: 'assistant', content: reply.content }, { role: 'user', content: results });
  }
  throw new Stop('tool_budget');
}

async function ask(job: Investigation, messages: ClaudeRequest['messages'], signal: AbortSignal): Promise<ClaudeMessage> {
  const request: ClaudeRequest = {
    model: job.model,
    max_tokens: INCIDENT_LIMITS.outputTokensPerRequest,
    thinking: { type: 'adaptive' },
    output_config: { effort: job.effort, format: { type, schema } },
    system: [{ type: 'text', text: SYSTEM_PROMPT, cache_control: { type: 'ephemeral' } }],
    cache_control: { type: 'ephemeral' },
    tools: TOOL_DEFINITIONS,
    messages: [...messages],
    // A safety classifier can decline a log that looks like an attack. Anthropic
    // then answers with the model it recommends instead.
    betas: ['server-side-fallback-2026-07-01'],
    fallbacks: 'default',
  };
  try {
    return await before(signal, job.claude(request, signal));
  } catch (error) {
    if (error instanceof Stop) throw error;
    if (signal.aborted) throw new Stop('time_budget');
    throw new Stop(isSpendLimit(error) ? 'spend_limit' : 'api_error', describeError(error));
  }
}

/** Waits for the work, or stops at the deadline even if the work never ends. */
async function before<T>(signal: AbortSignal, work: Promise<T>): Promise<T> {
  work.catch(() => {}); // it may fail after nobody waits for it any more
  if (signal.aborted) throw new Stop('time_budget');
  let stop = () => {};
  const late = new Promise<never>((_resolve, reject) => {
    stop = () => reject(new Stop('time_budget'));
    signal.addEventListener('abort', stop, { once: true });
  });
  try {
    return await Promise.race([work, late]);
  } finally {
    signal.removeEventListener('abort', stop);
  }
}
