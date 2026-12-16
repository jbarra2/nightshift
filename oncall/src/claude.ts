import Anthropic from '@anthropic-ai/sdk';

export type ClaudeRequest = Anthropic.Beta.Messages.MessageCreateParamsNonStreaming;
export type ClaudeMessage = Anthropic.Beta.Messages.BetaMessage;
export type Claude = (request: ClaudeRequest, signal: AbortSignal) => Promise<ClaudeMessage>;

/**
 * The key comes from its file and goes to Anthropic only: the SDK would otherwise
 * take the address from the environment.
 */
export function createClaude(apiKey: string, fetch: typeof globalThis.fetch = globalThis.fetch): Claude {
  const client = new Anthropic({
    apiKey,
    baseURL: 'https://api.anthropic.com',
    maxRetries: 3, // inside the incident's deadline, which stops them
    logLevel: 'warn',
    fetch: async (url, init) => withoutSpendRetry(await fetch(url, init)),
  });
  return (request, signal) => client.beta.messages.create(request, { signal });
}

const SPEND_CODES: readonly unknown[] = [
  'enforced_spend_limit_reached',
  'contract_spend_limit_reached',
  'linked_organization_spend_limit_reached',
];

/** The SDK retries every 429. A spend limit is a 429 too, and asking again can't help. */
async function withoutSpendRetry(response: Response): Promise<Response> {
  if (response.status !== 429) return response;
  const text = await response.text();
  const headers = new Headers(response.headers);
  if (SPEND_CODES.some((code) => text.includes(`"${code}"`))) headers.set('x-should-retry', 'false');
  return new Response(text, { status: response.status, statusText: response.statusText, headers });
}

export function isSpendLimit(error: unknown): boolean {
  return error instanceof Anthropic.APIError && (error.type === 'billing_error' || SPEND_CODES.includes(error.errorCode));
}

/** What an API error was, for the owner. Never its message, which can repeat the request. */
export function describeError(error: unknown): string {
  if (error instanceof Anthropic.APIConnectionError) return 'no connection to the API';
  if (!(error instanceof Anthropic.APIError)) return 'unexpected error';
  const parts = [`HTTP ${error.status ?? '?'}`, error.type, error.errorCode, error.requestID];
  return parts.filter(Boolean).join(', ');
}

/** Every token of one reply. A model that declined before a fallback is listed only per attempt. */
export function tokensOf({ usage }: ClaudeMessage): number {
  type Counts = Pick<typeof usage, 'input_tokens' | 'output_tokens' | 'cache_creation_input_tokens' | 'cache_read_input_tokens'>;
  const sum = (u: Counts) =>
    u.input_tokens + u.output_tokens + (u.cache_creation_input_tokens ?? 0) + (u.cache_read_input_tokens ?? 0);
  return Math.max(sum(usage), (usage.iterations ?? []).reduce((total, attempt) => total + sum(attempt), 0));
}
