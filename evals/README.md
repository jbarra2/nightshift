On-call eval scenarios with synthetic logs, their expected causes, and the results.

- `scenarios/<name>.json`: an Alertmanager notification, the made-up server the tools read (`world`), and the diagnosis to expect. The agent never sees `expected` or `description`.
- `results/`: tables written by `npm run eval -- 3 --save` in `oncall/`.
