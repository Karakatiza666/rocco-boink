// examples/phys in headless Chromium, on a check build of the roc-boink web host. Run by
// tests/phys/run.sh: node phys_web.mjs <roc-boink checkout> <app.wasm>
// Checks: the 240 steps of the Worker world run, each reads the same bits as the world on the
// main thread, a Web Worker is used, and there is no page error. Exit 1 on a failed check.
import http from 'node:http';
import { readFileSync } from 'node:fs';
import path from 'node:path';

const [boink, wasm] = process.argv.slice(2, 4).map((f) => path.resolve(f));
const { browserEnv } = await import(path.join(boink, 'scripts/browser-env.mjs'));
const { chromium } = await import(process.env.PW);
const dir = path.join(boink, 'platforms/web/www');
let fails = 0;
function check(ok, what) {
  console.log(`${ok ? 'PASS' : 'FAIL'} ${what}`);
  if (!ok) fails++;
}

const server = http.createServer((req, res) => {
  const p = new URL(req.url, 'http://x').pathname;
  const file = p === '/' ? path.join(dir, 'index.html') : p === '/app.wasm' ? wasm : /^\/[a-z-]+\.js$/.test(p) ? path.join(dir, p.slice(1)) : null;
  try {
    res.writeHead(200, { 'content-type': { '.html': 'text/html', '.js': 'text/javascript', '.wasm': 'application/wasm' }[path.extname(file || '')] ?? 'text/html', 'cache-control': 'no-store' }).end(readFileSync(file));
  } catch {
    res.writeHead(404).end('no');
  }
});
await new Promise((r) => server.listen(0, '127.0.0.1', r));

const browser = await chromium.launch({ env: browserEnv() });
const page = await browser.newPage();
const errors = [];
let workers = 0;
page.on('pageerror', (e) => errors.push(String(e)));
page.on('console', (m) => m.type() === 'error' && errors.push(m.text()));
page.on('worker', () => workers++);
await page.goto(`http://127.0.0.1:${server.address().port}/`);
let line = '';
for (const end = Date.now() + 60000; Date.now() < end && !line.startsWith('done'); ) {
  line = (await page.textContent('#line', { timeout: 1000 }).catch(() => '')) ?? '';
  await new Promise((r) => setTimeout(r, 100));
}
console.log(line);
check(line.startsWith('done: steps 240,'), 'the 240 steps ran');
check(line.includes('different 0,'), 'the Worker world and the main-thread world read the same bits');
check(workers > 0, `a Web Worker ran (${workers})`);
check(errors.length === 0, `no page error ${errors.slice(0, 3).join(' | ')}`);
await browser.close();
server.close();
process.exit(fails ? 1 : 0);
