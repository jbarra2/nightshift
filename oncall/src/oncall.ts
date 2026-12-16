import { randomBytes } from 'node:crypto';
import { type AlertFacts, pickAlert, type WebhookPayload } from './alert.ts';
import type { AuditEvent, AuditLog } from './audit.ts';
import type { Claude } from './claude.ts';
import type { Post } from './discord.ts';
import { type Effort, investigate, type Outcome } from './investigate.ts';
import { diagnosisMessage, noDiagnosisMessage, pausedMessage } from './message.ts';
import type { Sources } from './sources.ts';

const HOUR = 60 * 60 * 1000;
const CONFIRM_TIMEOUT_MS = 10_000;

export interface OnCallOptions {
  sources: Sources;
  claude: Claude;
  model: string;
  effort: Effort;
  audit: AuditLog;
  /** Earlier audit events, so a restart forgets neither open incidents nor spent budget. */
  history: readonly AuditEvent[];
  post: Post;
  now?: () => number;
  perHour: number;
  dailyTokens: number;
  queue: number;
}

/** What one notification led to. */
export type Handled =
  | { type: 'investigated'; outcome: Outcome; postError?: string }
  | { type: 'skipped'; reason: string }
  | { type: 'repeat' }
  | { type: 'closed' };

interface Incident {
  incident: string;
  openedAt: number;
  /** Its investigation ended, with or without a diagnosis. */
  finished: boolean;
}

/**
 * Decides in code what gets investigated and when an incident opens and closes.
 * The model never decides any of it (docs/design/oncall.md, "Investigation flow").
 */
export class OnCall {
  readonly #options: OnCallOptions;
  readonly #now: () => number;
  /** Open incidents by Alertmanager groupKey. */
  readonly #open = new Map<string, Incident>();
  /** Groups being checked or waiting for their turn. */
  readonly #pending = new Map<string, symbol>();
  #starts: number[] = [];
  #day = '';
  #dayTokens = 0;
  #waiting = 0;
  #pauseAnnounced = false;
  #turn: Promise<unknown> = Promise.resolve();

  constructor(options: OnCallOptions) {
    this.#options = options;
    this.#now = options.now ?? Date.now;
    for (const event of options.history) this.#apply(event);
    // Cut short by a crash or a power cut: forget it, so the next notification gets a diagnosis.
    for (const [groupKey, { finished }] of this.#open) if (!finished) this.#open.delete(groupKey);
  }

  openIncidents(): string[] {
    return [...this.#open.values()].map(({ incident }) => incident);
  }

  /** Handles one notification, and resolves when everything it led to is done. */
  async handle(payload: WebhookPayload): Promise<Handled> {
    const { groupKey } = payload;
    if (payload.status === 'resolved') {
      this.#pending.delete(groupKey);
      await this.#close(groupKey);
      return { type: 'closed' };
    }
    const skip = async (reason: string): Promise<Handled> => {
      await this.#record({ type: 'skipped', groupKey, reason });
      return { type: 'skipped', reason };
    };
    const picked = pickAlert(payload);
    if (!picked.ok) return skip(picked.reason);
    if (this.#pending.has(groupKey)) return { type: 'repeat' };
    const open = this.#open.get(groupKey);
    // When everything that fires now began after the incident opened, its own alert
    // has ended and the "resolved" was missed, for example while the server was off.
    if (open && Date.parse(picked.alert.startsAt) <= open.openedAt) return { type: 'repeat' };

    // Claimed before anything is awaited, so a second copy can't slip in.
    const claim = Symbol(groupKey);
    this.#pending.set(groupKey, claim);
    try {
      const blocked = await this.#blocked(picked.alert);
      if (blocked) return await skip(blocked);
      if (this.#waiting > this.#options.queue) return await skip('queue_full');
      this.#waiting++;
      const turn = this.#turn.then(async (): Promise<Handled> => {
        if (this.#pending.get(groupKey) !== claim) return skip('resolved_first');
        const limit = this.#limitReached();
        if (limit) {
          await this.#announcePause(limit);
          return skip(`${limit}_limit`);
        }
        await this.#close(groupKey);
        return this.#investigate(groupKey, picked.alert);
      });
      this.#turn = turn.catch(() => {}).then(() => void this.#waiting--);
      return await turn;
    } finally {
      if (this.#pending.get(groupKey) === claim) this.#pending.delete(groupKey);
    }
  }

  async #close(groupKey: string): Promise<void> {
    const open = this.#open.get(groupKey);
    if (open) await this.#record({ type: 'incident_closed', incident: open.incident, groupKey });
  }

  /** Asks Prometheus, so a forged or stale webhook starts nothing. */
  async #blocked(alert: AlertFacts): Promise<string | null> {
    const { sources } = this.#options;
    let timer: NodeJS.Timeout | undefined;
    const late = new Promise<never>((_resolve, reject) => {
      timer = setTimeout(() => reject(new Error('too slow')), CONFIRM_TIMEOUT_MS);
    });
    try {
      const [all, settled] = await Promise.race([Promise.all([sources.activeAlerts(), sources.bootSettled()]), late]);
      const active = all.filter((a) => a.state === 'firing');
      const confirmed = active.some(
        (a) => a.alertname === alert.alertname && a.stack === alert.stack && a.investigate === 'true',
      );
      if (!confirmed) return 'not_confirmed';
      if (active.some((a) => a.alertname === 'InternetDown')) return 'internet_down';
      return settled ? null : 'booting';
    } catch {
      return 'not_confirmed';
    } finally {
      clearTimeout(timer);
    }
  }

  #limitReached(): 'hourly' | 'daily' | null {
    const now = this.#now();
    this.#starts = this.#starts.filter((at) => at > now - HOUR);
    if (this.#starts.length >= this.#options.perHour) return 'hourly';
    const today = new Date(now).toISOString().slice(0, 10);
    return this.#day === today && this.#dayTokens >= this.#options.dailyTokens ? 'daily' : null;
  }

  /** Once per pause, also across a restart. */
  async #announcePause(limit: 'hourly' | 'daily'): Promise<void> {
    if (this.#pauseAnnounced) return;
    const error = await this.#post(pausedMessage(limit));
    if (error === undefined) await this.#record({ type: 'paused', limit });
  }

  async #investigate(groupKey: string, alert: AlertFacts): Promise<Handled> {
    const { sources, claude, model, effort } = this.#options;
    const incident = randomBytes(4).toString('hex');
    await this.#record({ type: 'incident_opened', incident, groupKey, alert });
    await this.#record({ type: 'investigation_started', incident });
    const audit: AuditLog = { append: (event) => this.#append(event) };
    const outcome = await investigate({ incident, alert, sources, claude, model, effort, audit, now: this.#now });
    const postError = await this.#post(
      outcome.ok
        ? diagnosisMessage({ incident, alert, diagnosis: outcome.diagnosis, stats: outcome.stats })
        : noDiagnosisMessage({ incident, alert, reason: outcome.reason }),
    );
    if (postError === undefined) {
      await this.#record({ type: 'posted', incident });
      return { type: 'investigated', outcome };
    }
    await this.#record({ type: 'post_failed', incident, reason: postError });
    return { type: 'investigated', outcome, postError };
  }

  /** Returns why it failed. The poster's errors are fixed sentences (discord.ts). */
  #post(text: string): Promise<string | undefined> {
    return this.#options.post(text).then(
      () => undefined,
      (error: unknown) => (error instanceof Error ? error.message : 'unknown'),
    );
  }

  #record(event: DistributiveOmit<AuditEvent, 'at'>): Promise<void> {
    return this.#append({ ...event, at: new Date(this.#now()).toISOString() } as AuditEvent);
  }

  /** A full disk is one of the things the agent looks into, so it carries on without the log. */
  async #append(event: AuditEvent): Promise<void> {
    this.#apply(event);
    try {
      await this.#options.audit.append(event);
    } catch {
      console.error(`oncall: could not write a ${event.type} event to the audit log`);
    }
  }

  /** The only place that changes what is open and what is spent, live or from history. */
  #apply(event: AuditEvent): void {
    switch (event.type) {
      case 'incident_opened':
        this.#open.set(event.groupKey, { incident: event.incident, openedAt: Date.parse(event.at), finished: false });
        break;
      case 'incident_closed':
        this.#open.delete(event.groupKey);
        break;
      case 'investigation_started':
        this.#starts.push(Date.parse(event.at));
        this.#pauseAnnounced = false;
        break;
      case 'paused':
        this.#pauseAnnounced = true;
        break;
      case 'diagnosis':
      case 'no_diagnosis':
        for (const open of this.#open.values()) if (open.incident === event.incident) open.finished = true;
        break;
      case 'model_response': {
        const day = event.at.slice(0, 10);
        if (day > this.#day) [this.#day, this.#dayTokens] = [day, 0];
        if (day === this.#day) this.#dayTokens += event.tokens;
        break;
      }
    }
  }
}

type DistributiveOmit<T, K extends PropertyKey> = T extends unknown ? Omit<T, K> : never;
