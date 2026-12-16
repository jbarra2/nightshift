// Runs every saved scenario several times and checks the diagnoses.
//
//   npm run eval             3 runs of each scenario
//   npm run eval -- 1        1 run of each
//   npm run eval -- 3 --save also write a table to evals/results/
import { mkdirSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { pickAlert } from './alert.ts';
import { createClaude } from './claude.ts';
import { loadConfig, readSecret, REPO_ROOT } from './config.ts';
import { investigate } from './investigate.ts';
import { loadScenario, scenarioNames, scenarioSources } from './scenario.ts';

async function main(args: string[]): Promise<void> {
  const save = args.at(-1) === '--save';
  const [count = '3', ...extra] = save ? args.slice(0, -1) : args;
  if (!/^[1-5]$/.test(count) || extra.length > 0) throw new Error('Usage: npm run eval -- [1-5] [--save]');
  const config = loadConfig(process.env);
  const claude = createClaude(readSecret('anthropicKey', config.keyFile));
  const rows: string[] = [];
  const models = new Set<string>();
  let passed = 0;
  let total = 0;

  for (const name of scenarioNames()) {
    const scenario = loadScenario(name);
    const picked = pickAlert(scenario.webhook);
    if (!picked.ok) throw new Error(`${name}: the saved alert is not one the agent takes.`);
    const { expected } = scenario;
    const seconds: number[] = [];
    const tokens: number[] = [];
    const wrong: string[] = [];
    for (let run = 1; run <= Number(count); run++) {
      const outcome = await investigate({
        ...config,
        incident: `eval-${name}`,
        alert: picked.alert,
        sources: scenarioSources(scenario),
        claude,
        audit: { append: async () => {} },
      });
      if (!outcome.ok && (outcome.reason === 'api_error' || outcome.reason === 'spend_limit')) {
        throw new Error(`Stopped at ${name}: the Claude API could not be used (${outcome.detail ?? outcome.reason}).`);
      }
      seconds.push(outcome.stats.seconds);
      tokens.push(outcome.stats.tokens);
      models.add(outcome.stats.model);
      const got = outcome.ok ? outcome.diagnosis : null;
      const answer = outcome.ok
        ? `${outcome.diagnosis.cause}, ${outcome.diagnosis.action} ${outcome.diagnosis.target}`
        : `no diagnosis: ${outcome.reason}`;
      const right =
        got !== null && expected.causes.includes(got.cause) && got.action === expected.action && got.target === expected.target;
      if (!right) wrong.push(answer);
      console.log(`${right ? 'ok  ' : 'MISS'} ${name} #${run}: ${answer}`);
    }
    const right = Number(count) - wrong.length;
    passed += right;
    total += Number(count);
    const average = (list: number[]) => Math.round(list.reduce((sum, n) => sum + n, 0) / list.length);
    rows.push(`| ${name} | ${right}/${count} | ${average(seconds)} s | ${average(tokens)} | ${wrong.join('; ') || 'none'} |`);
  }

  const table = ['| Scenario | Correct | Average time | Average tokens | Wrong answers |', '|---|---|---|---|---|', ...rows].join('\n');
  const line = `${passed} of ${total} correct. Asked ${config.model} at effort ${config.effort}; answered by ${[...models].join(', ')}.`;
  console.log(`\n${table}\n\n${line}`);
  if (passed < total) process.exitCode = 1;
  if (save) {
    const stamp = new Date().toISOString().slice(0, 16).replace(/[T:]/g, '-');
    const dir = join(REPO_ROOT, 'evals/results');
    const file = join(dir, `${stamp}-${config.model}-${config.effort}.md`);
    mkdirSync(dir, { recursive: true });
    writeFileSync(file, `# Eval, ${stamp.slice(0, 10)} (UTC)\n\n${line}\n\n${table}\n`, { flag: 'wx' });
    console.log(`Saved ${file}`);
  }
}

main(process.argv.slice(2)).catch((error: unknown) => {
  console.error(error instanceof Error ? error.message : 'The eval failed.');
  process.exitCode = 1;
});
