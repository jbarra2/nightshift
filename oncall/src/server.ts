import { createHash, timingSafeEqual } from 'node:crypto';
import express, { type ErrorRequestHandler, type Express } from 'express';
import { WebhookPayload } from './alert.ts';

const MAX_BODY = 64 * 1024;
const digest = (value: string) => createHash('sha256').update(value).digest();

/** Alertmanager's webhook: checks the shared secret, then the body, and answers at once. */
export function createApp({ secret, onPayload }: { secret: string; onPayload: (payload: WebhookPayload) => unknown }): Express {
  // Digests have one length, so comparing them never throws or shows the secret's length.
  const expected = digest(`Bearer ${secret}`);
  const app = express();
  app.disable('x-powered-by');

  app.post(
    '/alertmanager',
    (req, res, next) => {
      if (timingSafeEqual(digest(req.get('authorization') ?? ''), expected)) next();
      else res.status(401).json({ error: 'unauthorized' });
    },
    express.json({ limit: MAX_BODY, inflate: false }),
    (req, res) => {
      const payload = WebhookPayload.safeParse(req.body);
      if (!payload.success) {
        res.status(400).json({ error: 'bad request' });
        return;
      }
      res.status(202).json({ ok: true });
      Promise.resolve()
        .then(() => onPayload(payload.data))
        .catch(() => console.error('oncall: handling a notification failed'));
    },
  );

  app.use((_req, res) => void res.status(404).json({ error: 'not found' }));
  const onError: ErrorRequestHandler = (error, _req, res, _next) => {
    const status = error?.status === 413 || error?.status === 415 ? error.status : 400;
    res.status(status).json({ error: status === 400 ? 'bad request' : 'unsupported body' });
  };
  app.use(onError);
  return app;
}
