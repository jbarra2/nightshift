export type Post = (text: string) => Promise<void>;

export const DISCORD_WEBHOOK = /^https:\/\/(?:canary\.|ptb\.)?discord(?:app)?\.com\/api\/webhooks\/\d{15,25}\/[\w-]{40,120}$/;

const TIMEOUT_MS = 10_000;
const MAX_WAIT_MS = 5_000;
const SUPPRESS_EMBEDS = 4;

/** Posts to one Discord webhook. Its address is a secret, so no error ever holds it. */
export function createPoster(
  webhook: string,
  fetch: (url: string, init: RequestInit) => Promise<Response> = globalThis.fetch,
  wait: (ms: number) => Promise<unknown> = (ms) => new Promise((resolve) => setTimeout(resolve, ms)),
): Post {
  if (!DISCORD_WEBHOOK.test(webhook)) throw new Error('The Discord webhook is not a Discord webhook address.');

  const send = async (text: string): Promise<Response> => {
    try {
      return await fetch(`${webhook}?wait=true`, {
        method: 'POST',
        redirect: 'error',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ content: text, allowed_mentions: { parse: [] }, flags: SUPPRESS_EMBEDS }),
        signal: AbortSignal.timeout(TIMEOUT_MS),
      });
    } catch {
      throw new Error('Discord could not be reached.');
    }
  };

  return async (text) => {
    let response = await send(text);
    if (response.status === 429) {
      const body: unknown = await response.json().catch(() => null);
      const seconds = Number((body as { retry_after?: unknown } | null)?.retry_after);
      await wait(Math.min(Number.isFinite(seconds) && seconds > 0 ? seconds * 1000 : 1000, MAX_WAIT_MS));
      response = await send(text);
    }
    if (!response.ok) throw new Error(`Discord answered ${response.status}.`);
  };
}
