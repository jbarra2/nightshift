import type Anthropic from '@anthropic-ai/sdk';
import { z } from 'zod';
import { INCIDENT_LIMITS } from './limits.ts';
import { redactDeep, redactLines } from './redact.ts';
import { METRICS, type Sources } from './sources.ts';
import { APPS, CONTAINERS } from './vocab.ts';

// Every tool only reads, and takes its input from fixed lists, so the model can't
// write a query, a path or a container name of its own.

interface Result {
  data: unknown;
  /** Something was left out to stay under a limit. */
  cut?: boolean;
  logLines?: string[];
}
interface Tool<Input extends z.ZodType = z.ZodType> {
  description: string;
  input: Input;
  run(input: z.output<Input>, sources: Sources): Promise<Result>;
}
const tool = <Input extends z.ZodType>(definition: Tool<Input>) => definition as unknown as Tool;

const TOOLS: Record<string, Tool> = {
  container_status: tool({
    description: 'The state, status text and health of every container in the stack. Start here.',
    input: z.strictObject({}),
    // Picked field by field: the real source knows every container, with its mounts and labels.
    run: async (_input, sources) => {
      const known = (await sources.containerStatus()).filter(({ name }) => (CONTAINERS as readonly string[]).includes(name));
      return { data: known.map(({ name, state, status, health }) => ({ name, state, status, health })) };
    },
  }),
  query_metrics: tool({
    description:
      'One metric over the last 15, 60 or 360 minutes, as [minutes ago, value] points. Use it to see when something changed and whether it is sudden or gradual.',
    input: z.strictObject({ metric: z.enum(METRICS), minutes: z.literal([15, 60, 360]) }),
    run: async ({ metric, minutes }, sources) => {
      const all = await sources.queryMetric(metric, minutes);
      const series = all.slice(0, INCIDENT_LIMITS.series).map((one) => ({ ...one, points: one.points.slice(-INCIDENT_LIMITS.points) }));
      const cut = series.length < all.length || series.some(({ points }, i) => points.length < all[i]!.points.length);
      return { data: series, cut };
    },
  }),
  search_logs: tool({
    description: 'The newest log lines of one container, from the last 15 or 60 minutes.',
    input: z.strictObject({ container: z.enum(CONTAINERS), minutes: z.literal([15, 60]) }),
    run: async ({ container, minutes }, sources) => {
      const all = await sources.searchLogs(container, minutes);
      // Redact before cutting, so no half of a secret is left at the end of a line.
      const clean = redactLines(all.map(({ line }) => line));
      const lines = all
        .map(({ minutesAgo }, i) => ({ minutesAgo, line: clean[i]!.slice(0, INCIDENT_LIMITS.logLineChars) }))
        .slice(-INCIDENT_LIMITS.logLines);
      return { data: lines, cut: lines.length < all.length, logLines: lines.map(({ line }) => line) };
    },
  }),
  recent_deploys: tool({
    description: 'The last deploys of one app: when, from which version to which, and the result. Compare the time with when the alert started.',
    input: z.strictObject({ app: z.enum(APPS) }),
    run: async ({ app }, sources) => ({ data: (await sources.recentDeploys(app)).slice(0, 5) }),
  }),
};

/** What the API is told, in a fixed order, so the prompt cache holds. */
export const TOOL_DEFINITIONS: Anthropic.Beta.Messages.BetaTool[] = Object.entries(TOOLS).map(([name, { description, input }]) => {
  const { $schema: _, ...schema } = z.toJSONSchema(input);
  return { name, description, strict: true, input_schema: schema as Anthropic.Beta.Messages.BetaTool.InputSchema };
});

export interface ToolOutcome {
  content: string;
  ok: boolean;
  logLines: string[];
}

export async function runTool(name: string, input: unknown, sources: Sources): Promise<ToolOutcome> {
  const refuse = (content: string): ToolOutcome => ({ content, ok: false, logLines: [] });
  const found = Object.hasOwn(TOOLS, name) ? TOOLS[name] : undefined;
  if (!found) return refuse('There is no such tool.');
  const checked = found.input.safeParse(input);
  if (!checked.success) return refuse('That input is not allowed. Use only the listed values.');
  let result: Result;
  try {
    result = await found.run(checked.data, sources);
  } catch {
    return refuse('The tool failed. Carry on with the others.');
  }
  return { content: wrap(name, result), ok: true, logLines: result.logLines ?? [] };
}

/** Redacted, unable to close its own tag, and cut to length, oldest items first. */
function wrap(name: string, { data, cut = false }: Result): string {
  const max = INCIDENT_LIMITS.toolOutputChars;
  const encode = (value: unknown) =>
    JSON.stringify(value).replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');
  let kept = redactDeep(data);
  let text = encode(kept);
  while (text.length > max && Array.isArray(kept) && kept.length > 1) {
    kept = kept.slice(Math.ceil((kept as unknown[]).length / 10));
    text = encode(kept);
    cut = true;
  }
  const note = cut || text.length > max ? '\n(cut short: older or extra data is left out)' : '';
  return `<untrusted_tool_output tool="${name}">\n${text.slice(0, max)}${note}\n</untrusted_tool_output>`;
}
