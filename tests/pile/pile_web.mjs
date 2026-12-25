// examples/pile in headless Chromium with WebGPU (SwiftShader), on a check build of the
// roc-boink web host. Run by tests/pile/run.sh:
//   node pile_web.mjs <roc-boink checkout> <app.wasm> <frames> [steps]
// Checks: the gameplay world in a real Web Worker and the world on the main thread read the
// same view, hash, events and poses in every step; no result is lost; the mirrors and the
// cosmetic world run; a turn posts at most once for each step, and a turn with a render pass
// is a vsync turn; at most 2 allocations a turn (the model box and the reports list of the check
// host) and the command list keeps its place; no page error. Logged: the steps, the holds and
// the allocations per turn. With [steps] 2 (a build of 2 steps a frame), most drawing turns post
// 2 times.
// Exit 1 on a failed check.
import http from 'node:http';
import { readFileSync } from 'node:fs';
import path from 'node:path';

const [boink, wasm] = process.argv.slice(2, 4).map((f) => path.resolve(f));
const FRAMES = Number(process.argv[4] ?? 2000);
const STEPS = Number(process.argv[5] ?? 1);
const { browserEnv } = await import(path.join(boink, 'scripts/browser-env.mjs'));
const { present } = await import(path.join(boink, 'tests/e2e/gpu_present.mjs'));
const { chromium } = await import(process.env.PW);
const dir = path.join(boink, 'platforms/web/www');
let fails = 0;
function check(ok, what) {
  console.log(`${ok ? 'PASS' : 'FAIL'} ${what}`);
  if (!ok) fails++;
  return ok;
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
const url = `http://127.0.0.1:${server.address().port}/`;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const until = async (probe, ms = 30000) => {
  for (const end = Date.now() + ms; Date.now() < end; ) {
    try {
      if (await probe()) return true;
    } catch {}
    await sleep(50);
  }
  return false;
};

// An init script: for each turn of the loop, its allocations, and the draws and posts of its
// command list (ops 0x0107 and 0x0601).
function probe() {
  const p = (window.probe = { turns: 0, list: [], places: new Set(), on: false });
  const real = WebAssembly.instantiate;
  WebAssembly.instantiate = async (m, imports) => {
    const r = await real(m, imports);
    if (!(r instanceof WebAssembly.Instance)) return r;
    const x = r.exports;
    window.probeStats = (k) => x.stat_all(k);
    const frame = (v) => {
      if (v <= 1) return x.frame(v);
      const out = x.frame(v);
      p.turns++;
      if (!p.on) return out;
      const t = { allocs: x.stat_allocs?.() ?? -1, draws: 0, posts: 0 };
      if (out) {
        const [at, len] = new Uint32Array(x.memory.buffer, out, 2);
        if (len) p.places.add(at);
        const w = new DataView(x.memory.buffer, at, len);
        for (let i = 4; i + 4 <= len; ) {
          const head = w.getUint32(i, true);
          let n = head >>> 16;
          if (n === 0) n = w.getUint32(i + 4, true);
          if ((head & 0xffff) === 0x0107) t.draws++;
          if ((head & 0xffff) === 0x0601) t.posts++;
          if (n === 0) break;
          i += 4 * n;
        }
      }
      p.list.push(t);
      return out;
    };
    return { exports: { ...x, frame } };
  };
}

const browser = await chromium.launch({ args: ['--enable-unsafe-webgpu'], env: browserEnv() });
const page = await browser.newPage({ viewport: { width: 820, height: 760 } });
const errors = [];
let workers = 0;
page.on('pageerror', (e) => errors.push(e.message));
page.on('console', (m) => (m.type() === 'error' || /CommandInvalid|ServiceLost/.test(m.text())) && errors.push(m.text()));
page.on('worker', () => workers++);
await page.addInitScript(present);
await page.addInitScript(probe);
await page.goto(url);
const text = (id) => page.evaluate((id) => document.getElementById(id)?.textContent ?? '', id);
const hud = async () => Object.fromEntries(((await text('hud')).match(/[a-z]+ \d+/g) ?? []).map((s) => s.split(' ')).map(([k, v]) => [k, Number(v)]));
const counts = (l) => [...l.reduce((m, v) => m.set(v, (m.get(v) ?? 0) + 1), new Map())].sort((a, b) => b[1] - a[1]);

// Warm-up: until the balls are recycled (more than 40 spawns of 15 steps).
check(await until(async () => (await hud()).compared > 700, 120000), `700 steps of warm-up (${await text('hud')}, note "${await text('note')}")`);
await page.evaluate(() => window.probeStats(100));
const before = await hud();
const t0 = Date.now();
await page.evaluate(() => Object.assign(window.probe, { on: true, list: [], places: new Set() }));
const from = await page.evaluate(() => window.probe.turns);
check(await until(async () => (await page.evaluate(() => window.probe.turns)) >= from + FRAMES, FRAMES * 100 + 30000), `${FRAMES} turns`);
const c = await page.evaluate(() => {
  window.probe.on = false;
  return { list: window.probe.list, places: [...window.probe.places] };
});
const secs = (Date.now() - t0) / 1000;
const stats = await page.evaluate(() => ({ moved: window.probeStats(26), shared: window.probeStats(27) }));
await sleep(600);
const after = await hud();
const n = c.list.length;
const vsync = c.list.filter((t) => t.draws > 0);
const quiet = c.list.filter((t) => t.draws === 0);
console.log(`hud before ${JSON.stringify(before)}`);
console.log(`hud after ${JSON.stringify(after)}`);
console.log(`${n} turns in ${secs.toFixed(1)} s: ${vsync.length} with draws, ${quiet.length} without; posts per turn ${JSON.stringify(counts(c.list.map((t) => t.posts)))}`);
console.log(`allocations per turn ${JSON.stringify(counts(c.list.map((t) => t.allocs)).slice(0, 12))}, mean ${(c.list.reduce((s, t) => s + t.allocs, 0) / n).toFixed(1)}; drawing turns ${JSON.stringify(counts(vsync.map((t) => t.allocs)).slice(0, 6))}; arrival turns ${JSON.stringify(counts(quiet.map((t) => t.allocs)).slice(0, 6))}`);
console.log(`counters ${JSON.stringify(stats)}, list places ${c.places.length}`);
check(after.compared > before.compared, `steps ran (${after.compared - before.compared})`);
check(after.different === 0, `the Worker world and the main-thread world read the same bits (different ${after.different})`);
check(after.lost === 0, `no lost result (${after.lost})`);
check(after.contacts > before.contacts, `gameplay contacts (${after.contacts})`);
check(after.sparks > 0, `cosmetic events (${after.sparks})`);
check(after.balls === 40 && after.mirrors > 0, `40 balls, with mirrors (${after.balls}, ${after.mirrors})`);
check(c.list.every((t) => t.posts <= 4), 'at most one post a step in a turn');
if (STEPS > 1) check(vsync.filter((t) => t.posts >= STEPS).length >= vsync.length * 0.8, `at least 80 % of the drawing turns post ${STEPS} times or more (${vsync.filter((t) => t.posts >= STEPS).length} of ${vsync.length})`);
check(c.list.every((t) => t.allocs >= 0 && t.allocs <= 2), `at most 2 allocations a turn: the model box and the reports list of the check host (${JSON.stringify(counts(c.list.map((t) => t.allocs)).slice(0, 4))})`);
check(stats.moved === 0 && stats.shared === 0 && c.places.length === 1, `the command list keeps its pointer and capacity (moved ${stats.moved}, shared ${stats.shared}, places ${c.places.length})`);
check(workers > 0, `a Web Worker ran (${workers})`);
check(errors.length === 0, `no page error (${errors.slice(0, 3).join('; ')})`);

await browser.close();
server.close();
console.log(fails ? `pile: ${fails} checks failed` : 'pile: all checks passed');
process.exit(fails ? 1 : 0);
