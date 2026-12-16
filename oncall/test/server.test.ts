import type { AddressInfo } from 'node:net';
import type { Server } from 'node:http';
import { gzipSync } from 'node:zlib';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { createApp } from '../src/server.ts';
import { payload } from './helpers.ts';

const secret = 'test-shared-secret-0123456789abcdef';
let server: Server;
let url: string;
const onPayload = vi.fn();

beforeEach(async () => {
  onPayload.mockReset();
  await new Promise<void>((resolve) => {
    server = createApp({ secret, onPayload }).listen(0, '127.0.0.1', () => resolve());
  });
  url = `http://127.0.0.1:${(server.address() as AddressInfo).port}/alertmanager`;
});
afterEach(() => new Promise<void>((resolve) => server.close(() => resolve())));

const send = (body: string | Uint8Array<ArrayBuffer>, headers: Record<string, string> = {}, to = url, method = 'POST') =>
  fetch(to, {
    method,
    headers: { 'content-type': 'application/json', authorization: `Bearer ${secret}`, ...headers },
    ...(method === 'GET' ? {} : { body }),
  });
const good = () => JSON.stringify(payload());

describe('the webhook receiver', () => {
  it('answers 202 at once and hands over the parsed payload', async () => {
    onPayload.mockReturnValue(new Promise(() => {})); // an investigation that never ends
    const res = await send(good());
    expect(res.status).toBe(202);
    expect(onPayload).toHaveBeenCalledOnce();
    expect(onPayload.mock.calls[0]?.[0].groupKey).toBe(payload().groupKey);
  });

  it.each([
    ['no secret', ''],
    ['a wrong secret of the same length', `Bearer ${'x'.repeat(secret.length)}`],
    ['a shorter secret', 'Bearer x'],
    ['a longer secret', `Bearer ${secret}x`],
    ['another scheme', `Basic ${secret}`],
    ['the bare secret', secret],
  ])('refuses %s', async (_name, authorization) => {
    const res = await send(good(), { authorization });
    expect(res.status).toBe(401);
    expect(await res.text()).not.toContain(secret);
    expect(onPayload).not.toHaveBeenCalled();
  });

  it('checks the secret before it reads the body', async () => {
    const res = await send('{not json', { authorization: 'Bearer wrong' });
    expect(res.status).toBe(401);
  });

  it('takes a body just under 64 KB and refuses one over it', async () => {
    const pad = (n: number) => JSON.stringify({ ...payload(), pad: 'x'.repeat(n) });
    const base = pad(0).length;
    expect((await send(pad(64 * 1024 - base))).status).toBe(202);
    expect((await send(pad(64 * 1024 - base + 1))).status).toBe(413);
    expect(onPayload).toHaveBeenCalledOnce();
  });

  it('refuses a compressed body, so a small one cannot unpack into a big one', async () => {
    const res = await send(new Uint8Array(gzipSync(good())), { 'content-encoding': 'gzip' });
    expect(res.status).toBe(415);
    expect(onPayload).not.toHaveBeenCalled();
  });

  it.each([
    ['broken JSON', '{not json', {}],
    ['a payload that is not from Alertmanager', '{"hello":1}', {}],
    ['another content type', good(), { 'content-type': 'text/plain' }],
  ])('refuses %s with a plain 400', async (_name, body, headers) => {
    const res = await send(body, headers);
    expect(res.status).toBe(400);
    expect(await res.json()).toEqual({ error: 'bad request' });
    expect(onPayload).not.toHaveBeenCalled();
  });

  it('has no other route and names no framework', async () => {
    const res = await send('', {}, url, 'GET');
    expect(res.status).toBe(404);
    expect((await send(good(), {}, new URL('/', url).href)).status).toBe(404);
    expect(res.headers.get('x-powered-by')).toBeNull();
  });

  it('still answers 202 when handling fails, and keeps running', async () => {
    const error = vi.spyOn(console, 'error').mockImplementation(() => {});
    onPayload.mockRejectedValueOnce(new Error(`boom ${secret}`));
    expect((await send(good())).status).toBe(202);
    expect((await send(good())).status).toBe(202);
    expect(error.mock.calls).toEqual([['oncall: handling a notification failed']]);
    error.mockRestore();
  });
});
