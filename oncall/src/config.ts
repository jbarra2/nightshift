import { readFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { z } from 'zod';
import { DISCORD_WEBHOOK } from './discord.ts';
import { GLOBAL_LIMITS } from './limits.ts';

export const REPO_ROOT = resolve(import.meta.dirname, '../..');
const whole = (max: number) =>
  z
    .string()
    .regex(/^[1-9]\d{0,8}$/)
    .transform(Number)
    .refine((n) => n <= max);

const Env = z.object({
  ONCALL_ANTHROPIC_KEY_FILE: z.string().min(1).default(join(REPO_ROOT, 'secrets/oncall/anthropic_api_key')),
  ONCALL_DISCORD_WEBHOOK_FILE: z.string().min(1).default(join(REPO_ROOT, 'secrets/oncall/discord_webhook')),
  ONCALL_AUDIT_FILE: z.string().min(1).default(join(REPO_ROOT, 'data/oncall/audit.jsonl')),
  ONCALL_MODEL: z.enum(['claude-opus-5-5', 'claude-sonnet-5-5']).default('claude-opus-5-5'),
  ONCALL_EFFORT: z.enum(['low', 'medium', 'high']).default('medium'),
  ONCALL_MAX_PER_HOUR: whole(60).default(GLOBAL_LIMITS.perHour),
  ONCALL_DAILY_TOKENS: whole(5_000_000).default(GLOBAL_LIMITS.dailyTokens),
});

export function loadConfig(env: Record<string, string | undefined>) {
  // .env.example lists the names with nothing after them, so empty means not set.
  const parsed = Env.safeParse(Object.fromEntries(Object.entries(env).filter(([, value]) => value !== '')));
  if (!parsed.success) {
    throw new Error(`These settings have a value that isn't allowed: ${parsed.error.issues.map((i) => i.path[0]).join(', ')}`);
  }
  const e = parsed.data;
  return {
    keyFile: e.ONCALL_ANTHROPIC_KEY_FILE,
    webhookFile: e.ONCALL_DISCORD_WEBHOOK_FILE,
    auditFile: e.ONCALL_AUDIT_FILE,
    model: e.ONCALL_MODEL,
    effort: e.ONCALL_EFFORT,
    perHour: e.ONCALL_MAX_PER_HOUR,
    dailyTokens: e.ONCALL_DAILY_TOKENS,
    queue: GLOBAL_LIMITS.queue,
  };
}

const SECRETS = {
  anthropicKey: { name: 'Anthropic API key', shape: /^sk-ant-[\w-]{20,200}$/ },
  discordWebhook: { name: 'Discord webhook', shape: DISCORD_WEBHOOK },
} as const;

/** Reads a secret from its file and checks its shape. An error names the file, never what is in it. */
export function readSecret(kind: keyof typeof SECRETS, path: string): string {
  const { name, shape } = SECRETS[kind];
  let text: string;
  try {
    text = readFileSync(path, 'utf8');
  } catch {
    throw new Error(`Can't read the ${name} from ${path}.`);
  }
  const value = text.replace(/^\uFEFF/, '').trim();
  if (!shape.test(value)) {
    throw new Error(`${path} doesn't hold a ${name}. Save it as plain text (UTF-8), with nothing else in the file.`);
  }
  return value;
}
