// Removes secrets, emails and phone numbers from text that came from a tool or
// from the model, before it reaches Claude, Discord or the audit log.
//
// It errs on the side of removing too much. Repeated parts are bounded, and tool
// text is capped first (redactLine), so a long line can't make a pattern slow.

// A quote, also inside JSON that was put in a JSON string once or twice (\" and \\\").
const QUOTE = String.raw`\\{0,3}["']`;
const SEPARATOR = String.raw`(?:${QUOTE})?\s{0,3}[:=]\s{0,3}`;
/** A quoted value up to its own closing quote (or the end, if it was cut off), or whatever `bare` allows. */
const value = (bare: string) => String.raw`(?:(?<quote>${QUOTE})(?:.{0,2000}?(?<!\\)\k<quote>|.*)|${bare})`;
const SECRET_NAME = String.raw`(?:password|passwd|passphrase|pwd|secret|token|api[_-]?key|access[_-]?key|private[_-]?key|credential)`;

const rule = (pattern: string, flags: string) => new RegExp(pattern, flags);
const RULES: Array<[pattern: RegExp, replacement: string]> = [
  [/-----BEGIN [A-Z ]{0,40}PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z ]{0,40}PRIVATE KEY-----|$)/g, '[redacted key]'],
  [/https?:\/\/(?:\w{1,20}\.)?discord(?:app)?\.com\/api\/(?:v\d{1,2}\/)?webhooks\/\S+/gi, '[redacted webhook]'],
  // Cookies and authorization: the whole value, whatever the scheme.
  [rule(String.raw`(?<name>\b(?:set-)?cookie${SEPARATOR})${value(String.raw`[^\r\n]+`)}`, 'gi'), '$<name>[redacted]'],
  [rule(String.raw`(?<name>\bauthorization${SEPARATOR})${value(String.raw`[^\r\n]+`)}`, 'gi'), '$<name>[redacted]'],
  [/\b(bearer)\s+[\w+/.~-]{8,}=*/gi, '$1 [redacted]'],
  [/\b(basic|Basic|BASIC)\s+(?=[\w+/]{0,200}[A-Z0-9])[\w+/]{8,}={0,2}/g, '$1 [redacted]'],
  [/([a-z][a-z0-9+.-]{0,20}:\/\/[^\s:@/]{0,100}:)[^\s@]{1,500}@/gi, '$1[redacted]@'],
  [/\beyJ[\w-]{4,2000}\.[\w-]{4,4000}(?:\.[\w-]{0,1000})?/g, '[redacted token]'],
  [/\bsk-[\w-]{12,}/g, '[redacted key]'],
  [/\b(?:gh[pousr]_|github_pat_)\w{16,}/g, '[redacted token]'],
  [/\b(?:AKIA|ASIA)[A-Z0-9]{12,}/g, '[redacted key]'],
  // password=..., "api_key": "...", DB_PASS=...
  [
    rule(
      String.raw`(?<name>(?<![\w-])(?:[\w-]{0,40}${SECRET_NAME}[\w-]{0,20}|(?:[\w-]{0,40}[_-])?pass)${SEPARATOR})${value(String.raw`[^\s,;&}"'\\]+`)}`,
      'gi',
    ),
    '$<name>[redacted]',
  ],
  // SQL (PASSWORD '...') and command lines (--password ...).
  [rule(String.raw`(?<name>\b(?:password|passwd|passphrase)\s{1,3})(?<quote>${QUOTE}).{0,500}?\k<quote>`, 'gi'), '$<name>[redacted]'],
  [rule(String.raw`(?<name>(?<![\w-])--[\w-]{0,40}(?:${SECRET_NAME}|pass|key)[\w-]{0,20}\s{1,3})(?!-)\S+`, 'gi'), '$<name>[redacted]'],
  [/[\w.+-]{1,64}(?:@|%(?:25)?40)[\w-]{1,63}(?:\.[\w-]{1,63}){1,5}/gi, '[redacted email]'],
  // +12065550142, +44 20 7946 0958, and 206-555-0142 with or without a leading 1.
  [/(?:\+|%2B)\d{8,15}(?!\d)/gi, '[redacted phone]'],
  [/\+\d{1,3}(?:[ .()-]{1,2}\d{2,5}){2,5}(?![\w-])/g, '[redacted phone]'],
  [/(?<![\w.-])(?:1[ .-])?(?:\(\d{3}\) ?|\d{3}[ .-])\d{3}[ .-]\d{4}(?![\w-])/g, '[redacted phone]'],
];

export function redact(text: string): string {
  return RULES.reduce((out, [pattern, replacement]) => out.replace(pattern, replacement), text);
}

const LINE_MAX = 4000;

/** For text of any length from a tool: capped, then redacted. */
export function redactLine(text: string): string {
  if (text.length <= LINE_MAX) return redact(text);
  // Back to the last space, so no first half of a secret is left at the cut.
  const space = text.lastIndexOf(' ', LINE_MAX);
  return `${redact(text.slice(0, Math.max(space, 0)))} (line cut short)`;
}

/** Log lines in order, so a private key printed over several lines goes too. */
export function redactLines(lines: readonly string[]): string[] {
  let inKey = 0;
  return lines.map((line) => {
    const begins = /-----BEGIN [A-Z ]{0,40}PRIVATE KEY-----/.test(line);
    const ends = /-----END [A-Z ]{0,40}PRIVATE KEY-----/.test(line);
    const inside = inKey > 0 && !begins;
    if (begins) inKey = ends ? 0 : KEY_LINES_MAX;
    else if (ends) inKey = 0;
    else if (inKey > 0) inKey--;
    // Only what looks like key material, so a fake first line can't blank out the rest.
    return redactLine(inside ? line.replace(/[A-Za-z0-9+/]{12,}={0,2}/g, '[redacted key]') : line);
  });
}
const KEY_LINES_MAX = 100;

/** Redacts every string in a JSON value, object keys included. */
export function redactDeep(value: unknown): unknown {
  if (typeof value === 'string') return redactLine(value);
  if (Array.isArray(value)) return value.map(redactDeep);
  if (value !== null && typeof value === 'object') {
    return Object.fromEntries(Object.entries(value).map(([key, inner]) => [redactLine(key), redactDeep(inner)]));
  }
  return value;
}
