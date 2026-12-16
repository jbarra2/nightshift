// Budgets (docs/design/oncall.md, "Budgets").

export const INCIDENT_LIMITS = {
  toolCalls: 8,
  seconds: 120,
  /** Input, output and cached tokens, added up over every request of one investigation. */
  tokens: 100_000,
  /** Thinking counts toward this too. */
  outputTokensPerRequest: 8_000,
  toolOutputChars: 12_000,
  logLines: 200,
  logLineChars: 300,
  series: 4,
  /** Per series, the newest ones. */
  points: 60,
} as const;

export const GLOBAL_LIMITS = {
  perHour: 6,
  dailyTokens: 400_000,
  /** Alerts that may wait while another one is investigated. */
  queue: 5,
} as const;
