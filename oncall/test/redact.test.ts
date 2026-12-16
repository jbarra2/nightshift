import { describe, expect, it } from 'vitest';
import { redact, redactDeep, redactLine, redactLines } from '../src/redact.ts';
import { fake } from './helpers.ts';

const b64 = 'QWxhZGRpbjpvcGVuIHNlc2FtZQ';
const secrets: Array<[string, string, string]> = [
  ['an Anthropic key', `key ${fake.anthropicKey} used`, 'a1B2a1B2'],
  ['a Discord webhook', `post to ${fake.webhook}`, 'tOkEntOkEn'],
  ['a bearer token', `Authorization: Bearer ${b64}`, b64],
  ['a bearer token on its own', `sent Bearer ${b64} upstream`, b64],
  ['a basic credential on its own', `sent basic ${b64} upstream`, b64],
  ['a basic auth header', `authorization: Basic ${b64}`, b64],
  ['a password in a connection string', `postgres://app:${b64}@chaos-db:5432/app`, b64],
  ['password=', `login failed password=${b64}`, b64],
  ['a quoted JSON secret', `{"api_key": "${b64}"}`, b64],
  ['a prefixed variable name', `DB_PASSWORD=${b64}`, b64],
  ['a cookie', `Cookie: sid=${b64}; theme=dark`, b64],
  ['a JWT', `jwt ${['eyJhbGciOiJI', 'eyJzdWIiOiIx', 'c2lnbmF0dXJl'].join('.')} end`, 'eyJzdWIi'],
  ['a GitHub token', `ghp_${'x9Y8'.repeat(9)}`, 'x9Y8'],
  ['an AWS key id', `AKIA${'ABCD'.repeat(4)}`, 'ABCDABCD'],
  ['a *_PASS setting', `SMTP_PASS=${b64}`, b64],
  ['a pass field', `{"pass":"${b64}"}`, b64],
  ['a passphrase', `passphrase: ${b64}`, b64],
  ['a quoted secret that was cut off', `{"password":"${b64} and more`, `${b64} and more`],
  ['a secret with an escaped quote in it', `{"password":"ab\\"${b64}"}`, b64],
  ['a password in SQL', `ALTER ROLE app WITH PASSWORD '${b64}' LOGIN`, b64],
  ['a command-line flag', `run --db-password ${b64} now`, b64],
  ['another authorization scheme', `Authorization: ApiKey ${b64}`, b64],
  ['a digest authorization', `authorization: Digest username="a", response="${b64}"`, b64],
  ['a versioned Discord webhook', fake.webhook.replace('/api/', '/api/v10/'), 'tOkEntOkEn'],
  ['an email', `user ${fake.email} signed in`, fake.email],
  ['an email in a URL', `GET /join?mail=${encodeURIComponent(fake.email)}&x=1`, 'someone'],
  ['a phone number', 'call 206-555-0142 now', '555-0142'],
  ['an international phone number', 'call +1 (206) 555-0142 now', '555-0142'],
  ['a phone number without spaces', 'call +12065550142 now', '2065550142'],
  ['a phone number grouped another way', 'call +44 20 7946 0958 now', '7946 0958'],
  ['a phone number after a 1', 'call 1-206-555-0142 now', '1-206'],
];

describe('redact', () => {
  it.each(secrets)('removes %s', (_name, text, secret) => {
    expect(text).toContain(secret);
    const out = redact(text);
    expect(out).not.toContain(secret);
    expect(out).toContain('[redacted');
  });

  // A logger that puts a JSON body in its own JSON message escapes every quote.
  it.each(secrets)('removes %s from JSON inside JSON, once and twice', (_name, text, secret) => {
    const inner = secret.replaceAll('"', '');
    const once = JSON.stringify({ msg: text });
    const twice = JSON.stringify({ msg: once });
    for (const line of [once, twice]) {
      expect(line).toContain(inner);
      expect(redact(line)).not.toContain(inner);
    }
  });

  it('removes a private key printed over several lines, and nothing else', () => {
    const begin = ['-----BEGIN ', 'PRIVATE KEY-----'].join('');
    const end = ['-----END ', 'PRIVATE KEY-----'].join('');
    const out = redactLines(['before', begin, `12:00 ${b64}${b64}`, `${b64}==`, end, `after ${b64}`]).join('\n');
    expect(out.split(b64)).toHaveLength(2);
    expect(out).toContain('before');
    expect(out).toContain(`after ${b64}`);
  });

  it('is not blinded by a key that never ends', () => {
    const begin = ['-----BEGIN ', 'PRIVATE KEY-----'].join('');
    expect(redactLines([begin, 'the database refused the connection'])[1]).toBe('the database refused the connection');
  });

  it.each([
    ['scheme', 'a://b:'],
    ['token', 'eyJa'],
    ['name', 'password'],
    ['quote', 'password="'],
    ['email', 'a@a.'],
    ['cookie', 'cookie:'],
    ['flag', '--key '],
    ['phone', '+1 23 '],
  ])('stays fast on a 256 KB line full of %s starts', (_name, part) => {
    const started = performance.now();
    redactLine(part.repeat(Math.ceil(262_144 / part.length)));
    expect(performance.now() - started).toBeLessThan(250);
  });

  it('leaves no first half of a secret where it cuts a long line', () => {
    const out = redactLine(`${'x '.repeat(1995)}${fake.anthropicKey}`);
    expect(out).not.toContain('sk-ant');
    expect(out).toContain('cut short');
    expect(redactLine('x'.repeat(5000))).toBe(' (line cut short)');
  });

  it('removes a whole private key block', () => {
    const block = ['-----BEGIN ', 'PRIVATE KEY-----\n', b64, '\n-----END ', 'PRIVATE KEY-----'].join('');
    expect(redact(`x ${block} y`)).toBe('x [redacted key] y');
  });

  it('keeps what a diagnosis needs', () => {
    for (const text of [
      'chaos-db Exited (137) at 2026-01-01T10:00:00Z, 268435456 bytes, sha256:0f3c9a, port 5432',
      'FATAL: password authentication failed for user "app"',
      'a basic connection check passes',
      '{"level":"warn","msg":"GET /health","status":503,"ms":12}',
    ]) {
      expect(redact(text)).toBe(text);
    }
  });

  it('reaches every string at any depth, keys included', () => {
    const out = JSON.stringify(redactDeep({ a: [{ b: `password=${b64}` }], [fake.email]: 1 }));
    expect(out).not.toContain(b64);
    expect(out).not.toContain(fake.email);
  });
});
