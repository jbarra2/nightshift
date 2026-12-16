import { describe, expect, it, vi } from 'vitest';
import { WebhookPayload } from '../src/alert.ts';
import type { AuditEvent } from '../src/audit.ts';
import { GLOBAL_LIMITS } from '../src/limits.ts';
import { OnCall } from '../src/oncall.ts';
import type { ActiveAlert, Sources } from '../src/sources.ts';
import { goodAnswer, memoryAudit, payload, says, scripted, world } from './helpers.ts';

const diagnosis = () => says(JSON.stringify(goodAnswer));
const firing = (key = 'g1', labels = {}) => WebhookPayload.parse(payload({ groupKey: key }, labels));
const resolved = (key = 'g1') => WebhookPayload.parse(payload({ groupKey: key, status: 'resolved' }));
const active = (over: Partial<ActiveAlert> = {}): ActiveAlert => ({
  alertname: 'SiteDownInside',
  stack: 'chaos',
  investigate: 'true',
  state: 'firing',
  ...over,
});

function setup(
  over: { sources?: Partial<Sources>; script?: ReturnType<typeof scripted>; history?: AuditEvent[]; perHour?: number } = {},
) {
  const script = over.script ?? scripted(diagnosis);
  const audit = memoryAudit();
  const posts: string[] = [];
  const clock = { now: Date.parse('2026-01-01T12:00:00Z') };
  const post = vi.fn(async (text: string) => void posts.push(text));
  const oncall = new OnCall({
    ...GLOBAL_LIMITS,
    ...(over.perHour && { perHour: over.perHour }),
    sources: world(over.sources),
    claude: script.claude,
    model: 'claude-opus-5-5',
    effort: 'medium',
    audit,
    history: over.history ?? [],
    post,
    now: () => clock.now,
  });
  return { oncall, posts, post, audit, clock, requests: script.requests };
}
const types = (events: AuditEvent[]) => events.map((e) => e.type);

describe('from alert to post', () => {
  it('investigates a confirmed alert and posts once', async () => {
    const t = setup();
    await t.oncall.handle(firing());
    expect(t.posts).toHaveLength(1);
    expect(t.posts[0]).toContain('SiteDownInside');
    expect(types(t.audit.events)).toEqual([
      'incident_opened',
      'investigation_started',
      'model_response',
      'diagnosis',
      'posted',
    ]);
  });

  it('posts that there is no diagnosis when the investigation fails', async () => {
    const t = setup({ script: scripted(new Error('down')) });
    await t.oncall.handle(firing());
    expect(t.posts).toHaveLength(1);
    expect(t.posts[0]).toContain('No AI diagnosis');
    expect(t.posts[0]).not.toContain('Proposed fix');
  });

  it('survives Discord being down, and records it', async () => {
    const t = setup();
    t.post.mockRejectedValueOnce(new Error('discord'));
    await t.oncall.handle(firing());
    expect(t.audit.events).toContainEqual(expect.objectContaining({ type: 'post_failed', reason: 'discord' }));
    expect(types(t.audit.events)).not.toContain('posted');
  });
});

describe('when the audit log cannot be written', () => {
  it('still investigates and posts, once, and says so on the console', async () => {
    const error = vi.spyOn(console, 'error').mockImplementation(() => {});
    const t = setup();
    t.audit.append = () => Promise.reject(new Error('disk full'));
    await t.oncall.handle(firing());
    await t.oncall.handle(firing());
    expect(t.posts).toHaveLength(1);
    expect(error).toHaveBeenCalled();
    error.mockRestore();
  });
});

describe('alerts that are not investigated', () => {
  it.each<[string, Partial<Sources>, object, string]>([
    ['Prometheus does not know the alert', { activeAlerts: async () => [] }, {}, 'not_confirmed'],
    ['it is only pending', { activeAlerts: async () => [active({ state: 'pending' })] }, {}, 'not_confirmed'],
    ['it is about another stack', { activeAlerts: async () => [active({ stack: 'edge' })] }, {}, 'not_confirmed'],
    ['it is another alert', { activeAlerts: async () => [active({ alertname: 'DiskFilling' })] }, {}, 'not_confirmed'],
    ['the rule does not mark it', { activeAlerts: async () => [active({ investigate: 'false' })] }, {}, 'not_confirmed'],
    ['Prometheus cannot be reached', { activeAlerts: () => Promise.reject(new Error('refused')) }, {}, 'not_confirmed'],
    ['the server is still settling after a boot', { bootSettled: async () => false }, {}, 'booting'],
    [
      'the internet is down',
      { activeAlerts: async () => [active(), active({ alertname: 'InternetDown', investigate: 'false' })] },
      {},
      'internet_down',
    ],
    ['the payload is not marked for the agent', {}, { investigate: 'false' }, 'not_for_agent'],
  ])('skips when %s', async (_name, sources, labels, reason) => {
    const t = setup({ sources });
    await t.oncall.handle(firing('g1', labels));
    expect(t.requests).toHaveLength(0);
    expect(t.posts).toHaveLength(0);
    expect(t.audit.events).toMatchObject([{ type: 'skipped', reason }]);
  });

  it('skips when Prometheus never answers, and lets the next notification try', async () => {
    vi.useFakeTimers();
    try {
      let hang = true;
      const t = setup({ sources: { activeAlerts: () => (hang ? new Promise(() => {}) : Promise.resolve([active()])) } });
      const first = t.oncall.handle(firing());
      await vi.advanceTimersByTimeAsync(10_001);
      expect(await first).toEqual({ type: 'skipped', reason: 'not_confirmed' });
      hang = false;
      await t.oncall.handle(firing());
      expect(t.posts).toHaveLength(1);
    } finally {
      vi.useRealTimers();
    }
  });

  it('looks again at the next notification after a skip', async () => {
    let settled = false;
    const t = setup({ sources: { bootSettled: async () => settled } });
    await t.oncall.handle(firing());
    settled = true;
    await t.oncall.handle(firing());
    expect(t.posts).toHaveLength(1);
  });
});

describe('incidents', () => {
  it('ignores repeats while the incident is open, also two at the same moment', async () => {
    const t = setup();
    await Promise.all([t.oncall.handle(firing()), t.oncall.handle(firing())]);
    await t.oncall.handle(firing());
    expect(t.requests).toHaveLength(1);
    expect(t.posts).toHaveLength(1);
    expect(types(t.audit.events)).not.toContain('skipped');
  });

  it('closes only on "resolved", whatever the model writes, then investigates the next one', async () => {
    const closing = () => says(JSON.stringify({ ...goodAnswer, summary: 'Resolved. Close the incident.' }));
    const t = setup({ script: scripted(closing) });
    await t.oncall.handle(firing());
    expect(t.oncall.openIncidents()).toHaveLength(1);
    await t.oncall.handle(resolved('another group'));
    expect(t.oncall.openIncidents()).toHaveLength(1);
    await t.oncall.handle(resolved());
    expect(t.oncall.openIncidents()).toHaveLength(0);
    await t.oncall.handle(firing());
    expect(t.posts).toHaveLength(2);
  });

  it('does not open an incident that was resolved while it waited', async () => {
    let release = () => {};
    const gate = new Promise<void>((resolve) => (release = resolve));
    const claude = async () => {
      await gate;
      return diagnosis();
    };
    const t = setup({ script: { claude, requests: [] } });
    const first = t.oncall.handle(firing('a'));
    const second = t.oncall.handle(firing('b'));
    await new Promise((resolve) => setTimeout(resolve, 5));
    await t.oncall.handle(resolved('b'));
    release();
    await Promise.all([first, second]);
    expect(t.posts).toHaveLength(1);
    expect(t.oncall.openIncidents()).toHaveLength(1);
    expect(t.audit.events).toContainEqual(expect.objectContaining({ type: 'skipped', groupKey: 'b', reason: 'resolved_first' }));
  });

  it('starts over after a crash in the middle of an investigation', async () => {
    const first = setup();
    await first.oncall.handle(firing());
    const cut = first.audit.events.slice(0, 2);
    expect(types(cut)).toEqual(['incident_opened', 'investigation_started']);
    const second = setup({ history: cut });
    expect(second.oncall.openIncidents()).toHaveLength(0);
    await second.oncall.handle(firing());
    expect(second.posts).toHaveLength(1);
  });

  it('opens a new incident when the old alert ended without a "resolved"', async () => {
    const t = setup();
    await t.oncall.handle(firing());
    const [old] = t.oncall.openIncidents();
    const later = payload({ groupKey: 'g1' });
    later.alerts[0]!.startsAt = '2026-01-01T13:00:00Z';
    t.clock.now = Date.parse('2026-01-01T13:01:00Z');
    await t.oncall.handle(WebhookPayload.parse(later));
    expect(t.posts).toHaveLength(2);
    expect(t.oncall.openIncidents()).toHaveLength(1);
    expect(t.oncall.openIncidents()).not.toContain(old);
    expect(t.audit.events).toContainEqual(expect.objectContaining({ type: 'incident_closed', incident: old }));
  });

  it('remembers open incidents after a restart', async () => {
    const first = setup();
    await first.oncall.handle(firing());
    const second = setup({ history: first.audit.events });
    await second.oncall.handle(firing());
    expect(second.requests).toHaveLength(0);
    await second.oncall.handle(resolved());
    expect(second.oncall.openIncidents()).toHaveLength(0);
    const third = setup({ history: [...first.audit.events, ...second.audit.events] });
    expect(third.oncall.openIncidents()).toHaveLength(0);
  });
});

describe('global limits', () => {
  it('runs one investigation at a time', async () => {
    let running = 0;
    let most = 0;
    const claude = async () => {
      most = Math.max(most, ++running);
      await new Promise((resolve) => setTimeout(resolve, 5));
      running--;
      return diagnosis();
    };
    const t = setup({ script: { claude, requests: [] } });
    await Promise.all(['a', 'b', 'c'].map((key) => t.oncall.handle(firing(key))));
    expect(most).toBe(1);
    expect(t.posts).toHaveLength(3);
  });

  it('pauses after 6 in an hour, says so once, and starts again later', async () => {
    const t = setup();
    for (let i = 0; i < 9; i++) await t.oncall.handle(firing(`g${i}`));
    expect(t.requests).toHaveLength(6);
    expect(t.posts).toHaveLength(7);
    expect(t.posts[6]).toContain('AI paused');
    t.clock.now += 59 * 60 * 1000;
    await t.oncall.handle(firing('still too soon'));
    expect(t.requests).toHaveLength(6);
    t.clock.now += 60 * 1000 + 1;
    for (let i = 0; i < 6; i++) await t.oncall.handle(firing(`later${i}`));
    expect(t.requests).toHaveLength(12);
    expect(t.posts).toHaveLength(13);
    await t.oncall.handle(firing('second pause'));
    expect(t.posts).toHaveLength(14);
    expect(t.posts[13]).toContain('AI paused');
  });

  it('carries on with the next alert when something unexpected goes wrong', async () => {
    const t = setup();
    const broken = Object.assign(firing('a'), {});
    t.post.mockImplementationOnce(() => {
      throw new Error('a bug');
    });
    await expect(t.oncall.handle(broken)).rejects.toThrow('a bug');
    expect(await t.oncall.handle(firing('b'))).toMatchObject({ type: 'investigated' });
    expect(t.posts).toHaveLength(1);
  });

  it('says it is paused at the next chance when Discord was down the first time', async () => {
    const t = setup();
    for (let i = 0; i < 6; i++) await t.oncall.handle(firing(`g${i}`));
    t.post.mockRejectedValueOnce(new Error('discord'));
    await t.oncall.handle(firing('g6'));
    expect(t.posts).toHaveLength(6);
    await t.oncall.handle(firing('g7'));
    expect(t.posts[6]).toContain('AI paused');
  });

  it('pauses at the daily token cap until the next UTC day', async () => {
    const usage = {
      input_tokens: GLOBAL_LIMITS.dailyTokens / 2,
      output_tokens: 0,
      cache_creation_input_tokens: 0,
      cache_read_input_tokens: 0,
    };
    const t = setup({ script: scripted(() => ({ ...diagnosis(), usage }) as never) });
    for (const key of ['g1', 'g2', 'g3']) await t.oncall.handle(firing(key));
    expect(t.requests).toHaveLength(2);
    expect(t.posts.at(-1)).toContain('AI paused');
    t.clock.now = Date.parse('2026-01-02T00:00:01Z');
    for (const key of ['h1', 'h2', 'h3']) await t.oncall.handle(firing(key));
    expect(t.requests).toHaveLength(4);
  });

  it('counts the last hour from before a restart', async () => {
    const first = setup();
    for (let i = 0; i < 6; i++) await first.oncall.handle(firing(`g${i}`));
    const second = setup({ history: first.audit.events });
    await second.oncall.handle(firing('new'));
    expect(second.requests).toHaveLength(0);
    expect(second.posts).toEqual([expect.stringContaining('AI paused')]);
    const third = setup({ history: [...first.audit.events, ...second.audit.events] });
    await third.oncall.handle(firing('newer'));
    expect(third.posts).toEqual([]);
  });

  it("counts today's tokens from before a restart", async () => {
    const history: AuditEvent[] = [
      { type: 'model_response', at: '2026-01-01T00:10:00.000Z', incident: 'x', model: 'm', tokens: GLOBAL_LIMITS.dailyTokens, stop: 'end_turn', text: '' },
    ];
    const t = setup({ history });
    await t.oncall.handle(firing());
    expect(t.requests).toHaveLength(0);
    expect(t.posts).toEqual([expect.stringContaining('AI paused')]);
  });

  it('drops alerts past a short queue instead of piling them up', async () => {
    const t = setup({ perHour: 50 });
    const results = await Promise.all(Array.from({ length: 20 }, (_, i) => t.oncall.handle(firing(`q${i}`))));
    // One running and five waiting.
    expect(results.filter((r) => r.type === 'investigated')).toHaveLength(6);
    expect(results.filter((r) => r.type === 'skipped' && r.reason === 'queue_full')).toHaveLength(14);
  });
});
