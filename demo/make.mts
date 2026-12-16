// Makes the demo video from video.html, from the repo root on Windows:
//
//   node demo/make.mts              writes demo/nightshift-demo.mp4 and checks it
//   node demo/make.mts --stills     writes a few frames to a temp folder instead, to look at
//
// It needs Chrome or Edge, and Docker for ffmpeg, so nothing is installed. The images in
// assets/ are cropped from real screenshots, with no addresses, IDs or other names in them.
import { spawn, spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

const FPS = 30;
const SIZE = { width: 1920, height: 1080 };
const SECONDS = { min: 60, max: 120 }; // what the assignment allows
const MAX_MB = 25;
const PORT = 9333;
const IMAGE = 'nightshift-demo-ffmpeg';
const DOCKERFILE = `FROM debian@sha256:3cda3ca472ce45507a5109c6a3907093e24d9ae67d55954c9a07a45665dafba2
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends ffmpeg >/dev/null && rm -rf /var/lib/apt/lists/*
`;
const BROWSERS = [
  'C:/Program Files/Google/Chrome/Application/chrome.exe',
  'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe',
];
const here = import.meta.dirname;
const out = join(here, 'nightshift-demo.mp4');

type Reply = { result?: Record<string, any>; error?: { message: string } };
type Page = { send: (method: string, params?: object) => Promise<Record<string, any>>; close: () => void };

async function openPage(url: string): Promise<Page> {
  const browser = BROWSERS.find((path) => existsSync(path));
  if (!browser) throw new Error('Needs Chrome or Edge.');
  const child = spawn(
    browser,
    ['--headless=new', `--remote-debugging-port=${PORT}`, `--user-data-dir=${mkdtempSync(join(tmpdir(), 'nightshift-demo-'))}`, '--no-first-run', '--hide-scrollbars', 'about:blank'],
    { stdio: 'ignore' },
  );
  let address: string | undefined;
  for (let i = 0; i < 60 && !address; i++) {
    await new Promise((resolve) => setTimeout(resolve, 250));
    const tabs = await fetch(`http://127.0.0.1:${PORT}/json`).then((r) => r.json() as Promise<{ type: string; webSocketDebuggerUrl: string }[]>, () => []);
    address = tabs.find((tab) => tab.type === 'page')?.webSocketDebuggerUrl;
  }
  if (!address) {
    child.kill();
    throw new Error("The browser didn't start.");
  }
  const socket = new WebSocket(address);
  await new Promise((resolve, reject) => {
    socket.onopen = resolve;
    socket.onerror = () => reject(new Error("Can't talk to the browser."));
  });
  const waiting = new Map<number, (reply: Reply) => void>();
  let last = 0;
  socket.onmessage = ({ data }) => {
    const reply = JSON.parse(String(data)) as Reply & { id?: number };
    if (reply.id !== undefined) waiting.get(reply.id)?.(reply);
  };
  const send: Page['send'] = async (method, params = {}) => {
    const id = ++last;
    const reply = await new Promise<Reply>((resolve) => {
      waiting.set(id, resolve);
      socket.send(JSON.stringify({ id, method, params }));
    });
    waiting.delete(id);
    if (reply.error) throw new Error(`${method}: ${reply.error.message}`);
    return reply.result ?? {};
  };
  await send('Emulation.setDeviceMetricsOverride', { ...SIZE, deviceScaleFactor: 1, mobile: false });
  await send('Page.enable');
  await send('Page.navigate', { url });
  return { send, close: () => (socket.close(), child.kill()) };
}

async function main(): Promise<void> {
  const stills = process.argv.includes('--stills');
  const page = await openPage(`${pathToFileURL(join(here, 'video.html')).href}#make`);
  try {
    const run = async (expression: string): Promise<any> => {
      const { result, exceptionDetails } = await page.send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
      if (exceptionDetails) throw new Error(`In the page: ${exceptionDetails.exception?.description ?? exceptionDetails.text}`);
      return result.value;
    };
    for (let i = 0; i < 40 && !(await run('document.readyState === "complete" && typeof window.seek === "function"')); i++) {
      await new Promise((resolve) => setTimeout(resolve, 250));
    }
    const broken = await run('document.fonts.ready.then(() => [...document.images].filter((i) => !i.naturalWidth).map((i) => i.getAttribute("src")))');
    if (broken.length > 0) throw new Error(`Missing images: ${broken.join(', ')}`);
    const total: number = await run('window.total');
    if (total < SECONDS.min || total > SECONDS.max) throw new Error(`The scenes add up to ${total} s.`);
    const picture = async () => Buffer.from((await page.send('Page.captureScreenshot', { format: 'png' })).data as string, 'base64');

    if (stills) {
      // Near the end of every scene, and wherever one caption is about to replace another.
      const times: number[] = await run(`[...document.querySelectorAll('section')].flatMap((s) => [s.start + s.length - 0.5,
        ...[...s.querySelectorAll('.caption[data-until]')].map((c) => s.start + Number(c.dataset.until) - 0.2)]).sort((a, b) => a - b)`);
      const dir = mkdtempSync(join(tmpdir(), 'nightshift-stills-'));
      for (const t of times) {
        await run(`window.seek(${t})`);
        writeFileSync(join(dir, `${t.toFixed(1).padStart(5, '0')}.png`), await picture());
      }
      console.log(`${total} s in all. ${times.length} stills in ${dir}`);
      return;
    }

    const built = spawnSync('docker', ['build', '-q', '-t', IMAGE, '-'], { input: DOCKERFILE, encoding: 'utf8' });
    if (built.status !== 0) throw new Error(`Docker couldn't build the ffmpeg image. ${built.stderr ?? built.error?.message}`);
    mkdirSync(here, { recursive: true });
    const ffmpeg = spawn(
      'docker',
      ['run', '--rm', '-i', '--network', 'none', '-v', `${here}:/out`, IMAGE, 'ffmpeg', '-v', 'error', '-y', '-f', 'image2pipe', '-framerate', String(FPS), '-c:v', 'png', '-i', '-',
        '-c:v', 'libx264', '-preset', 'slow', '-crf', '18', '-pix_fmt', 'yuv420p', '-movflags', '+faststart', '/out/nightshift-demo.mp4'],
      { stdio: ['pipe', 'inherit', 'inherit'] },
    );
    const ended = new Promise<number | null>((resolve) => ffmpeg.on('close', resolve));
    const frames = Math.round(total * FPS);
    let before = '';
    let image = Buffer.alloc(0);
    let drawn = 0;
    for (let i = 0; i < frames; i++) {
      const state: string = await run(`window.seek(${i / FPS})`);
      if (state !== before) {
        image = await picture();
        before = state;
        drawn++;
      }
      if (!ffmpeg.stdin.write(image)) await new Promise((resolve) => ffmpeg.stdin.once('drain', resolve));
      if (i % (FPS * 10) === 0) console.log(`${i / FPS} of ${total} s`);
    }
    ffmpeg.stdin.end();
    if ((await ended) !== 0) throw new Error('ffmpeg failed.');
    console.log(`${frames} frames, ${drawn} of them drawn.`);
  } finally {
    page.close();
  }

  // The checks: the length the assignment allows, the picture size, and a file GitHub takes.
  const probe = spawnSync('docker', ['run', '--rm', '--network', 'none', '-v', `${here}:/out:ro`, IMAGE, 'ffprobe', '-v', 'error', '-show_entries', 'format=duration:stream=codec_name,width,height', '-of', 'json', '/out/nightshift-demo.mp4'], { encoding: 'utf8' });
  if (probe.status !== 0) throw new Error(`ffprobe failed. ${probe.stderr}`);
  const { format, streams } = JSON.parse(probe.stdout) as { format: { duration: string }; streams: { codec_name: string; width: number; height: number }[] };
  const seconds = Number(format.duration);
  const megabytes = statSync(out).size / 1e6;
  console.log(`${out}: ${seconds} s, ${streams[0]?.width}x${streams[0]?.height} ${streams[0]?.codec_name}, ${megabytes.toFixed(1)} MB`);
  if (!(seconds >= SECONDS.min && seconds <= SECONDS.max)) throw new Error(`It must run ${SECONDS.min} to ${SECONDS.max} seconds.`);
  if (streams[0]?.width !== SIZE.width || streams[0]?.height !== SIZE.height) throw new Error('The picture has the wrong size.');
  if (megabytes > MAX_MB) throw new Error(`Keep it under ${MAX_MB} MB.`);
  console.log('All checks pass.');
}

main().catch((error: unknown) => {
  console.error(error instanceof Error ? error.message : error);
  process.exitCode = 1;
});
