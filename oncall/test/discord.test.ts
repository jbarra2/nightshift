import { describe, expect, it, vi } from 'vitest';
import { createPoster } from '../src/discord.ts';
import { cleanText, diagnosisMessage, pausedMessage } from '../src/message.ts';
import { fake, goodAnswer } from './helpers.ts';

const facts = {
  incident: 'inc-1',
  alert: {
    alertname: 'SiteDownInside',
    stack: 'chaos',
    severity: 'critical',
    scope: 'internal',
    startsAt: '2026-01-01T10:00:00.000Z',
  },
  stats: { toolCalls: 3, tokens: 1200, seconds: 14, model: 'claude-opus-5-5' },
} as const;
const message = (over: object = {}) => diagnosisMessage({ ...facts, diagnosis: { ...goodAnswer, ...over } as never });

describe('cleanText', () => {
  it.each([
    ['a link', 'see https://evil.example/x?a=1 now', 'evil'],
    ['a masked link', '[Grafana](https://evil.example)', 'evil'],
    ['another scheme', 'open ftp://evil.example/x', 'evil'],
    ['a link without a scheme', 'go to www.evil.example/x', 'evil'],
    ['an invite', 'join discord.gg/abc123', 'abc123'],
    ['a secret', `key ${fake.anthropicKey}`, 'a1B2a1B2'],
    ['an email', `ask ${fake.email}`, 'someone'],
    ['a right-to-left override', 'abc‮def', '‮'],
    ['a link hidden with a zero-width character', 'ht​tps://evil.example', 'evil'],
    ['a word joiner', 'abc\u2060def', '\u2060'],
    ['a line break', 'one\n# two', '\n'],
  ])('removes %s', (_name, text, gone) => {
    expect(text).toContain(gone);
    expect(cleanText(text, 500)).not.toContain(gone);
  });

  it('escapes markdown and mentions', () => {
    expect(cleanText('**b** _i_ `c` ~~s~~ ||x|| <@123> @everyone > q', 500)).toBe(
      '\\*\\*b\\*\\* \\_i\\_ \\`c\\` \\~\\~s\\~\\~ \\|\\|x\\|\\| \\<\\@123\\> \\@everyone \\> q',
    );
  });

  it.each(['# big', '-# small', '- item', '1. item', '12) item'])('does not let %j start a heading or a list', (text) => {
    expect(cleanText(text, 500)).toMatch(/^(\\|\d+\\)/);
  });

  it('cuts long text before escaping, so no escape is split', () => {
    expect(cleanText('*'.repeat(50), 10)).toBe(`${'\\*'.repeat(9)}…`);
  });

  it('cuts between words', () => {
    expect(cleanText('it returned 200 before that', 14)).toBe('it returned…');
    expect(cleanText(`a ${'b'.repeat(90)}`, 60)).toBe(`a ${'b'.repeat(57)}…`);
  });
});

describe('diagnosisMessage', () => {
  it('shows the cause, the evidence and the proposed fix, and says nothing was changed', () => {
    const text = message();
    const parts = ['SiteDownInside', 'chaos', 'database', 'high', 'exited state', 'Restart', 'chaos-db', 'inc-1', 'Nothing was changed'];
    for (const part of parts) expect(text).toContain(part);
  });

  it('proposes nothing when there is no action', () => {
    const text = message({ action: 'none', target: 'none' });
    expect(text).toContain('no action');
    expect(text).not.toContain('Restart');
  });

  it('cleans every field the model wrote', () => {
    const bad = `@everyone https://evil.example ${fake.email}`;
    for (const over of [{ summary: bad }, { evidence: [bad, bad] }]) {
      const text = message(over);
      expect(text).toContain('everyone');
      expect(text).not.toContain('evil');
      expect(text).not.toContain(fake.email);
      expect(text).not.toMatch(/(?<!\\)@everyone/);
    }
  });

  it('never passes the 2000 characters Discord allows', () => {
    const text = message({ summary: '*'.repeat(5000), evidence: Array(4).fill('_'.repeat(5000)) });
    expect(text.length).toBeLessThanOrEqual(2000);
    expect(text).toContain('Nothing was changed');
  });

  it('shows four full-length facts and a full-length summary whole', () => {
    const fact = (letter: string) => `${`${letter}bcd `.repeat(55)}end${letter}`;
    const text = message({ summary: 'word '.repeat(119) + 'last', evidence: ['w', 'x', 'y', 'z'].map(fact) });
    for (const end of ['last', 'endw', 'endx', 'endy', 'endz']) expect(text).toContain(end);
    expect(text).not.toContain('…');
  });

  it('says when the AI is paused and that raw alerts continue', () => {
    expect(pausedMessage('hourly')).toMatch(/AI paused; raw alerts continue\..*hour/);
    expect(pausedMessage('daily')).toMatch(/AI paused; raw alerts continue\..*today/);
  });
});

describe('createPoster', () => {
  const ok = () => new Response('{}', { status: 200 });

  it('sends JSON with mentions and embeds off, and follows no redirect', async () => {
    const fetch = vi.fn(async (_url: string, _init: RequestInit) => ok());
    await createPoster(fake.webhook, fetch)('hello');
    const [url, init] = fetch.mock.calls[0]!;
    expect(url).toBe(`${fake.webhook}?wait=true`);
    expect(init).toMatchObject({ method: 'POST', redirect: 'error', signal: expect.any(AbortSignal) });
    expect(JSON.parse(String(init.body))).toEqual({ content: 'hello', allowed_mentions: { parse: [] }, flags: 4 });
  });

  // The right id and token each time, so only the part named here can be what is refused.
  const path = fake.webhook.slice('https://discord.com'.length);
  it.each([
    ['plain http', `http://discord.com${path}`],
    ['another host', `https://evil.example${path}`],
    ['a host that starts like Discord', `https://discord.com.evil.example${path}`],
    ['a host that ends like Discord', `https://evil-discord.com${path}`],
    ['Discord as the user name', `https://discord.com@evil.example${path}`],
    ['Discord further along', `https://evil.example/https://discord.com${path}`],
    ['another Discord address', 'https://discord.com/api/users/@me'],
    ['something after the token', `${fake.webhook}/../../x`],
    ['a second line', `${fake.webhook}\nhttps://evil.example`],
    ['no address', 'not a url'],
  ])('refuses %s without repeating it', (_name, url) => {
    const create = () => createPoster(url, vi.fn());
    expect(create).toThrow('Discord webhook');
    expect(create).not.toThrow(url);
  });

  it('retries once after a rate limit, then gives up', async () => {
    const wait = vi.fn(async (_ms: number) => {});
    const limited = () => new Response('{"retry_after": 0.5}', { status: 429 });
    const once = vi.fn().mockResolvedValueOnce(limited()).mockResolvedValueOnce(ok());
    await createPoster(fake.webhook, once, wait)('x');
    expect(wait).toHaveBeenCalledWith(500);
    const always = vi.fn(async () => limited());
    await expect(createPoster(fake.webhook, always, wait)('x')).rejects.toThrow('429');
    expect(always).toHaveBeenCalledTimes(2);
  });

  it('never waits long, whatever Discord asks for', async () => {
    const wait = vi.fn(async (_ms: number) => {});
    const fetch = vi.fn(async () => new Response('{"retry_after": 99999}', { status: 429 }));
    await expect(createPoster(fake.webhook, fetch, wait)('x')).rejects.toThrow();
    expect(wait.mock.calls[0]![0]).toBeLessThanOrEqual(5000);
  });

  it.each([
    ['a network error', () => Promise.reject(new TypeError(`failed ${fake.webhook}`))],
    ['a refusal', async () => new Response(fake.webhook, { status: 404 })],
  ])('never puts the webhook in the error for %s', async (_name, fetch) => {
    const error: Error = await createPoster(fake.webhook, fetch)('x').then(
      () => expect.unreachable(),
      (e: Error) => e,
    );
    expect(error.message).toContain('Discord');
    expect(`${error.stack} ${String(error.cause)}`).not.toContain('tOkEn');
  });
});
