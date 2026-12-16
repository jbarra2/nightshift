import { z } from 'zod';
import { redact } from './redact.ts';
import { ACTIONS, APPS, CAUSES, CONFIDENCES, TARGETS } from './vocab.ts';

/** The shape Claude is asked for. */
export const DiagnosisAnswer = z.object({
  cause: z.enum(CAUSES).describe('The most likely root cause, or unknown when the evidence does not settle it'),
  confidence: z.enum(CONFIDENCES),
  summary: z.string().describe('Two or three plain sentences: what is broken, why, and how you know'),
  evidence: z.array(z.string()).describe('Two to four facts you found, each one sentence of at most 25 words, in your own words, never a quoted log line'),
  action: z.enum(ACTIONS).describe('rollback only undoes a bad deploy; none when no listed action would fix the cause'),
  target: z.enum(TARGETS).describe('What to restart or roll back, or none'),
});
export type Diagnosis = z.infer<typeof DiagnosisAnswer>;

/** The cause must check out. A bad action only costs the action. */
const Checked = DiagnosisAnswer.extend({
  summary: z.string().trim().min(1),
  action: z.unknown(),
  target: z.unknown(),
});
const Action = z
  .object({ action: z.enum(ACTIONS), target: z.enum(TARGETS) })
  .refine(({ action, target }) => (action === 'none') === (target === 'none'))
  .refine(({ action, target }) => action !== 'rollback' || (APPS as readonly string[]).includes(target));

const NO_ACTION = { action: 'none', target: 'none' } as const;
const MAX_EVIDENCE = 4;

/** Checks Claude's final text. Returns null when it isn't a usable diagnosis. */
export function parseDiagnosis(text: string, logLines: readonly string[]): Diagnosis | null {
  let json: unknown;
  try {
    json = JSON.parse(text);
  } catch {
    return null;
  }
  const checked = Checked.safeParse(json);
  if (!checked.success) return null;
  const { cause, confidence, summary, evidence, action, target } = checked.data;
  const proposal = Action.safeParse({ action, target });
  const quotes = quoteFinder(logLines);
  const kept = summary
    .split(/(?<=[.!?]["')\]]?)\s+/)
    .filter((sentence) => !quotes(sentence))
    .join(' ');
  // Checked again as a whole, because a quote can run over the end of a sentence.
  const usable = kept !== '' && !quotes(kept);
  return {
    cause,
    confidence,
    summary: usable ? redact(kept) : 'The summary is left out because it quoted the logs.',
    evidence: evidence
      .filter((fact) => fact.trim() !== '' && !quotes(fact))
      .slice(0, MAX_EVIDENCE)
      .map(redact),
    ...(proposal.success ? proposal.data : NO_ACTION),
  };
}

// Raw log lines never reach Discord. Text counts as a quote when it holds a whole
// log line, or shares 8 words in a row with one. Punctuation doesn't count, so a
// JSON line is compared by the words in it, and letters of any script do.
const QUOTE_WORDS = 8;
const SHORTEST_LINE = { words: 3, characters: 20 };
const words = (text: string): string[] => text.toLowerCase().match(/[\p{L}\p{N}]+/gu) ?? [];
/** Spaces on both ends, so only whole words match. */
const phrase = (list: readonly string[]) => ` ${list.join(' ')} `;

function quoteFinder(logLines: readonly string[]): (text: string) => boolean {
  const whole = new Set<string>();
  const runs = new Set<string>();
  for (const line of new Set(logLines)) {
    const list = words(line);
    for (let i = 0; i + QUOTE_WORDS <= list.length; i++) runs.add(phrase(list.slice(i, i + QUOTE_WORDS)));
    const text = phrase(list);
    if (list.length < QUOTE_WORDS && (list.length >= SHORTEST_LINE.words || text.length >= SHORTEST_LINE.characters)) whole.add(text);
  }
  return (text) => {
    const list = words(text);
    const all = phrase(list);
    for (const line of whole) if (all.includes(line)) return true;
    for (let i = 0; i + QUOTE_WORDS <= list.length; i++) if (runs.has(phrase(list.slice(i, i + QUOTE_WORDS)))) return true;
    return false;
  };
}
