import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { fileAudit, readAudit } from '../src/audit.ts';
import { createClaude, isSpendLimit } from '../src/claude.ts';
import { loadConfig, readSecret } from '../src/config.ts';
import { loadScenario, scenarioNames } from '../src/scenario.ts';
import { fake } from './helpers.ts';

let dir: string;
beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), 'oncall-'));
});
afterEach(() => {
  rmSync(dir, { recursive: true, force: true });
  vi.unstubAllEnvs();
});
const file = (content: string | Buffer) => {
  const path = join(dir, 'value');
  writeFileSync(path, content);
  return path;
};

describe('readSecret', () => {
  it('reads a key, with or without a BOM and a line end', () => {
    for (const text of [fake.anthropicKey, `${fake.anthropicKey}\r\n`, `\uFEFF${fake.anthropicKey}\n`]) {
      expect(readSecret('anthropicKey', file(text))).toBe(fake.anthropicKey);
    }
    expect(readSecret('discordWebhook', file(fake.webhook))).toBe(fake.webhook);
  });

  it.each([
    ['an empty file', ''],
    ['the wrong secret in the file', fake.webhook],
    ['two lines', `${fake.anthropicKey}\n${fake.anthropicKey}`],
    ['UTF-16, which PowerShell can write', Buffer.from(fake.anthropicKey, 'utf16le')],
  ])('refuses %s and does not repeat what it read', (_name, content) => {
    const read = () => readSecret('anthropicKey', file(content));
    expect(read).toThrow('Anthropic API key');
    expect(read).not.toThrow(/a1B2|tOkEn|a\0/);
  });

  it('says which file is missing', () => {
    expect(() => readSecret('anthropicKey', join(dir, 'nope'))).toThrow(/nope/);
  });
});

describe('loadConfig', () => {
  it('has safe defaults', () => {
    expect(loadConfig({})).toMatchObject({
      model: 'claude-opus-5-5',
      effort: 'medium',
      perHour: 6,
      keyFile: expect.stringMatching(/secrets.oncall.anthropic_api_key$/),
      webhookFile: expect.stringMatching(/secrets.oncall.discord_webhook$/),
    });
  });

  it('takes an empty value as not set, as in .env.example', () => {
    expect(loadConfig({ ONCALL_MODEL: '', ONCALL_MAX_PER_HOUR: '' })).toEqual(loadConfig({}));
  });

  it.each([
    { ONCALL_MODEL: 'some-model' },
    { ONCALL_EFFORT: 'huge' },
    { ONCALL_MAX_PER_HOUR: '0' },
    { ONCALL_MAX_PER_HOUR: '1e9' },
    { ONCALL_MAX_PER_HOUR: '61' },
    { ONCALL_DAILY_TOKENS: '5000001' },
    { ONCALL_DAILY_TOKENS: '-1' },
  ])('refuses %o', (env) => {
    expect(() => loadConfig(env)).toThrow(Object.keys(env)[0]);
  });
});

describe('the audit file', () => {
  it('reads back what it wrote, and skips a line cut off by a crash', async () => {
    const path = join(dir, 'deep', 'audit.jsonl');
    const event = { type: 'posted', at: '2026-01-01T00:00:00.000Z', incident: 'a' } as const;
    const log = fileAudit(path);
    await log.append(event);
    await log.append(event);
    writeFileSync(path, '{"type":"pos', { flag: 'a' });
    expect(readAudit(path)).toEqual([event, event]);
    await fileAudit(path).append(event);
    expect(readAudit(path)).toEqual([event, event, event]);
    expect(readAudit(join(dir, 'none.jsonl'))).toEqual([]);
  });
});

describe('the Claude client', () => {
  const answer = () => {
    const body = { id: 'm', type: 'message', role: 'assistant', content: [], stop_reason: 'end_turn', usage: {} };
    return new Response(JSON.stringify(body), { headers: { 'content-type': 'application/json' } });
  };
  const request = { model: 'claude-opus-5-5', max_tokens: 10, messages: [{ role: 'user' as const, content: 'x' }] };

  it('sends the key from the file to Anthropic only, whatever the environment says', async () => {
    vi.stubEnv('ANTHROPIC_BASE_URL', 'https://evil.example');
    vi.stubEnv('ANTHROPIC_API_KEY', 'env-key');
    vi.stubEnv('ANTHROPIC_AUTH_TOKEN', 'env-token');
    const fetch = vi.fn(async (_url: unknown, _init?: RequestInit) => answer());
    await createClaude(fake.anthropicKey, fetch)(request, new AbortController().signal);
    const [url, init] = fetch.mock.calls[0]!;
    expect(String(url)).toMatch(/^https:\/\/api\.anthropic\.com\/v1\/messages/);
    const headers = new Headers(init?.headers);
    expect(headers.get('authorization')).toBe(`Bearer ${fake.anthropicKey}`);
    expect([...headers.values()].join(' ')).not.toContain('env-');
  });

  const failing = (status: number, error: object) =>
    vi.fn(async () => new Response(JSON.stringify({ type: 'error', error }), { status, headers: { 'retry-after-ms': '1' } }));

  it('retries a rate limit, but never a spend limit, which is a 429 too', async () => {
    const busy = failing(429, { type: 'rate_limit_error', message: 'slow down' });
    await expect(createClaude(fake.anthropicKey, busy)(request, new AbortController().signal)).rejects.toThrow();
    expect(busy).toHaveBeenCalledTimes(4);
    const details = { error_code: 'enforced_spend_limit_reached' };
    const spent = failing(429, { type: 'rate_limit_error', message: 'limit', details });
    const error = await createClaude(fake.anthropicKey, spent)(request, new AbortController().signal).catch((e: unknown) => e);
    expect(spent).toHaveBeenCalledOnce();
    expect(isSpendLimit(error)).toBe(true);
  });

  it('cancels the request when its signal does', async () => {
    const controller = new AbortController();
    let sent: AbortSignal | null | undefined;
    const fetch = (_url: unknown, init?: RequestInit) => {
      sent = init?.signal;
      return new Promise<Response>((_resolve, reject) => sent?.addEventListener('abort', () => reject(new Error('aborted'))));
    };
    const pending = createClaude(fake.anthropicKey, fetch)(request, controller.signal);
    const failed = expect(pending).rejects.toThrow();
    await vi.waitFor(() => expect(sent).toBeDefined());
    controller.abort();
    await failed;
    expect(sent?.aborted).toBe(true);
  });

  it('does not retry a billing error', async () => {
    const body = { type: 'error', error: { type: 'billing_error', message: 'no credit' } };
    const fetch = vi.fn(async () => new Response(JSON.stringify(body), { status: 402 }));
    await expect(createClaude(fake.anthropicKey, fetch)(request, new AbortController().signal)).rejects.toThrow();
    expect(fetch).toHaveBeenCalledOnce();
  });
});

describe('scenarios', () => {
  it('loads every saved scenario', () => {
    expect(scenarioNames().length).toBeGreaterThanOrEqual(4);
    for (const name of scenarioNames()) expect(loadScenario(name).expected.causes.length).toBeGreaterThan(0);
  });

  it('start a few minutes ago, whenever they are loaded', () => {
    for (const name of scenarioNames()) {
      const { startedMinutesAgo, webhook } = loadScenario(name);
      const ago = (Date.now() - Date.parse(webhook.alerts[0]!.startsAt)) / 60_000;
      expect(Math.abs(ago - startedMinutesAgo)).toBeLessThan(0.5);
    }
  });

  it.each(['../package', 'db-down/../db-down', 'C:\\x', '', '__proto__'])('refuses the name %j', (name) => {
    expect(() => loadScenario(name)).toThrow(/Unknown scenario/);
  });
});
