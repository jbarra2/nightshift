The AI on-call agent and the morning handoff (TypeScript; docs/design/oncall.md and handoff.md).

Built so far: the agent, working on the saved, synthetic alerts in `evals/scenarios/`. `npm ci`, then:

| Command | What it does |
|---|---|
| `npm run verify` | typecheck and tests; needs no key |
| `npm run replay -- db-down` | sends one saved alert through the whole agent and posts the diagnosis to Discord |
| `npm run replay:dry -- db-down` | the same, printed only |
| `npm run eval -- 3 --save` | runs every scenario 3 times, checks the answers, and saves a table in `evals/results/` |

The scenarios are `db-down`, `bad-deploy`, `memory-leak` and `injected-logs`. Replays keep their own audit log, `data/oncall/replay.jsonl`.

`replay` and `eval` call the Claude API, which costs money. The key and the webhook are read from files, never from the environment: `../.env.example` lists the settings that hold the paths, and by default they are in the git-ignored `secrets/oncall/`.
