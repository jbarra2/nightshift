import type { AlertFacts } from './alert.ts';
import type { StopReason } from './audit.ts';
import type { Diagnosis } from './diagnosis.ts';
import type { Stats } from './investigate.ts';
import { redact } from './redact.ts';

const DISCORD_MAX = 2000;
const SUMMARY_MAX = 600;
const EVIDENCE_MAX = 280;

/**
 * Makes text the model wrote safe to post: no hidden characters, secrets, links or
 * line breaks, and nothing that Discord would read as markup or a mention.
 */
export function cleanText(text: string, max: number): string {
  const plain = redact(
    text
      .replace(/[\u00AD\u200B-\u200F\u202A-\u202E\u2060-\u206F\uFEFF]/g, '')
      .replace(/[\u0000-\u001F\u007F-\u009F\u2028\u2029]+/g, ' '),
  )
    .replace(/\[([^\]]*)\]\([^)]*\)/g, '$1')
    .replace(/[a-z][a-z0-9+.-]{0,20}:\/\/\S*/gi, '(link removed)')
    .replace(/\b(?:www\.|discord\.gg\/|discord(?:app)?\.com\/)\S*/gi, '(link removed)')
    .replace(/\s+/g, ' ')
    .trim();
  const characters = [...plain];
  const cut = characters.slice(0, max - 1).join('');
  // Between words, unless the last word is so long that little would be left.
  const short = characters.length > max ? `${cut.replace(/\s+\S{0,30}$/, '')}…` : plain;
  return short
    .replace(/[\\*_~`|<>@[\]]/g, '\\$&')
    .replace(/^(?=-?#|[-+] )/, '\\') // a heading, small text or a bullet
    .replace(/^(\d{1,9})([.)]) /, '$1\\$2 '); // a numbered list
}

const CAUSE_TEXT: Record<Diagnosis['cause'], string> = {
  database_down: 'the database is down',
  bad_deploy: 'a bad deploy',
  memory_leak: 'a memory leak',
  disk_full: 'a full disk',
  bad_secret: 'a wrong or missing secret',
  unknown: 'not clear from the evidence',
};
const ACTION_TEXT = { restart: 'Restart', rollback: 'Roll back' } as const;

const STOP_TEXT: Record<StopReason, string> = {
  time_budget: 'it ran out of time',
  tool_budget: 'it used up its tool calls',
  token_budget: 'it used up its tokens',
  refused: 'the model declined to answer',
  cut_off: 'the answer was cut off',
  invalid_answer: 'the answer did not pass the checks',
  spend_limit: 'the API spend limit is reached',
  api_error: 'the Claude API could not be used',
};

const heading = (alert: AlertFacts) => `**${alert.alertname}** on \`${alert.stack}\` (${alert.severity})`;

export function diagnosisMessage(input: { incident: string; alert: AlertFacts; diagnosis: Diagnosis; stats: Stats }): string {
  const { incident, alert, diagnosis, stats } = input;
  const { action, target } = diagnosis;
  const fix = action === 'none' ? 'no action from the list would fix this' : `${ACTION_TEXT[action]} \`${target}\``;
  const top = [
    heading(alert),
    `**Likely cause:** ${CAUSE_TEXT[diagnosis.cause]} (confidence: ${diagnosis.confidence})`,
    cleanText(diagnosis.summary, SUMMARY_MAX),
  ];
  const evidence = diagnosis.evidence.map((fact) => `- ${cleanText(fact, EVIDENCE_MAX)}`);
  const bottom = [
    `**Proposed fix:** ${fix}. Nothing was changed; that is up to you.`,
    `-# Incident ${incident}, ${stats.toolCalls} checks in ${stats.seconds} s`,
  ];
  const build = () => [...top, ...(evidence.length ? ['**Evidence**', ...evidence] : []), ...bottom].join('\n');
  while (evidence.length > 0 && build().length > DISCORD_MAX) evidence.pop();
  return build();
}

export function noDiagnosisMessage(input: { incident: string; alert: AlertFacts; reason: StopReason }): string {
  return [
    heading(input.alert),
    `**No AI diagnosis:** ${STOP_TEXT[input.reason]}. The raw alert still stands.`,
    `-# Incident ${input.incident}`,
  ].join('\n');
}

export function pausedMessage(limit: 'hourly' | 'daily'): string {
  const why = limit === 'hourly' ? 'It reached its limit for one hour.' : 'It reached its token limit for today (UTC).';
  return `**AI paused; raw alerts continue.** ${why}`;
}
