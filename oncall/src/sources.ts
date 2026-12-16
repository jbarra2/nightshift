import type { APPS, CONTAINERS } from './vocab.ts';

export const METRICS = [
  'probe_success',
  'http_requests_per_second',
  'http_5xx_ratio',
  'container_memory_bytes',
  'container_memory_limit_bytes',
  'container_restarts',
  'disk_used_ratio',
] as const;

export type Metric = (typeof METRICS)[number];
export type Container = (typeof CONTAINERS)[number];
export type App = (typeof APPS)[number];

export interface ActiveAlert {
  alertname: string;
  stack: string;
  investigate: string;
  state: string;
}
export interface Series {
  series: string;
  /** [minutes ago, value], oldest first. */
  points: Array<[minutesAgo: number, value: number]>;
}
export interface LogLine {
  minutesAgo: number;
  line: string;
}
export interface ContainerState {
  name: string;
  state: string;
  status: string;
  health: string;
}
export interface Deploy {
  app: string;
  minutesAgo: number;
  from: string;
  to: string;
  result: string;
}

/**
 * Where the agent reads from. Every method only reads. On the server these are
 * Prometheus, Loki, the socket proxy and nightshift-db; here they are the saved
 * scenarios in evals/scenarios/ (scenario.ts).
 */
export interface Sources {
  /** Prometheus's own list, so a forged webhook can't start an investigation. */
  activeAlerts(): Promise<ActiveAlert[]>;
  bootSettled(): Promise<boolean>;
  queryMetric(metric: Metric, minutes: number): Promise<Series[]>;
  searchLogs(container: Container, minutes: number): Promise<LogLine[]>;
  containerStatus(): Promise<ContainerState[]>;
  recentDeploys(app: App): Promise<Deploy[]>;
}
