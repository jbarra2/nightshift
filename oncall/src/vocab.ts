// Every name the agent may see, ask about or propose. Anything else is refused.

/** Alerts with investigate="true" (docs/design/monitoring.md, "Labels on every rule"). */
export const ALERT_NAMES = ['SiteDownInside', 'High5xxRate', 'RestartLoop', 'MemoryPressure', 'DiskFilling'] as const;
export const STACKS = ['chaos'] as const;
export const SEVERITIES = ['critical', 'warning', 'info'] as const;
export const SCOPES = ['public', 'internal'] as const;

/** Never a household container. */
export const CONTAINERS = ['chaos-target', 'chaos-db'] as const;
/** What the deploy service deploys by digest, so what a rollback can target. */
export const APPS = ['chaos-target'] as const;

export const CAUSES = ['database_down', 'bad_deploy', 'memory_leak', 'disk_full', 'bad_secret', 'unknown'] as const;
export const CONFIDENCES = ['low', 'medium', 'high'] as const;
export const ACTIONS = ['restart', 'rollback', 'none'] as const;
export const TARGETS = [...CONTAINERS, 'none'] as const;
