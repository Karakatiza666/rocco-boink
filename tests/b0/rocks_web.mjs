// The pass criteria of the B0 game (examples/rocks) in headless Chromium with WebGPU
// (SwiftShader), on a check build of the roc-boink web host. Run by tests/b0/run.sh:
//   node rocks_web.mjs <roc-boink checkout> <app.wasm> <frames> [dev]
// Checks: the rocks and the shots draw in two instanced draws at the display rate; after the
// warm-up, every frame of <frames> with no input allocates the same number of times and the
// command list keeps its data pointer and capacity (frame counters `moved`, `shared`); no page
// error (the check host reports a captured model part and a stale hole as errors); a Space
// press fires one ring (32 shots) only; and a wrong form ("break": the store from before a wave
// kept in the world) shows in the counters as a copy of the rocks store in each frame that
// starts a wave.
// With `dev` (an --opt=dev build): only the counts are logged, the allocation checks are not
// pass bars. Exit 1 on a failed check.
import http from 'node:http';
import { readFileSync } from 'node:fs';
import path from 'node:path';

const [boink, wasm] = process.argv.slice(2, 4).map((f) => path.resolve(f));
const FRAMES = Number(process.argv[4] ?? 10000);
const DEV = process.argv[5] === 'dev';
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

// An init script: for each turn of the loop, its allocations (`stat_allocs`), its command list's
// place, and the instance counts of its draws (read from the list: op 0x0107, word 3).
function probe() {
  const p = (window.probe = { turns: 0, allocs: [], draws: [], places: new Set(), on: true });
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
      p.allocs.push(x.stat_allocs?.() ?? -1);
      const counts = [];
      if (out) {
        const [at, len] = new Uint32Array(x.memory.buffer, out, 2);
        if (len) p.places.add(at);
        const w = new DataView(x.memory.buffer, at, len);
        for (let i = 4; i + 4 <= len; ) {
          const head = w.getUint32(i, true);
          let n = head >>> 16;
          if (n === 0) n = w.getUint32(i + 4, true);
          if ((head & 0xffff) === 0x0107) counts.push(w.getUint32(i + 8, true));
          if (n === 0) break;
          i += 4 * n;
        }
      }
      p.draws.push(counts.join(','));
      return out;
    };
    return { exports: { ...x, frame } };
  };
}

const browser = await chromium.launch({ args: ['--enable-unsafe-webgpu'], env: browserEnv() });
const page = await browser.newPage({ viewport: { width: 820, height: 760 } });
const errors = [];
page.on('pageerror', (e) => errors.push(e.message));
page.on('console', (m) => m.type() === 'error' && errors.push(m.text()));
await page.addInitScript(present);
await page.addInitScript(probe);
await page.goto(url);
const hud = async () => Object.fromEntries(((await page.evaluate(() => document.getElementById('hud')?.textContent ?? '')).match(/(wave|rocks|shots) (\d+)/g) ?? []).map((s) => s.split(' ')).map(([k, v]) => [k, Number(v)]));
const turns = () => page.evaluate(() => window.probe.turns);
const take = () =>
  page.evaluate(() => {
    const p = window.probe;
    const r = { allocs: p.allocs, draws: p.draws, places: [...p.places] };
    Object.assign(p, { allocs: [], draws: [], places: new Set() });
    return r;
  });
// The rock count of a frame's draws ('' when nothing drew, one number: shots only); a wave starts
// where it goes up.
const rocksOf = (d) => (d.split(',').length === 2 ? Number(d.split(',')[0]) : 0);
const wavesIn = (draws) => draws.map((d, i) => i > 0 && rocksOf(d) > rocksOf(draws[i - 1]));
const counts = (l) => [...l.reduce((m, v) => m.set(v, (m.get(v) ?? 0) + 1), new Map())].sort((a, b) => b[1] - a[1]);
// stat_all(18 + k): 0 turns, 6 allocs (most of one turn), 8 moved, 9 shared; 100 zeroes them.
const stats = () => page.evaluate(() => ({ turns: window.probeStats(18), allocs: window.probeStats(24), moved: window.probeStats(26), shared: window.probeStats(27) }));

check(await until(async () => (await turns()) > 30), 'the loop runs');
if (process.env.B0_QUICK) {
  // A probe run for a change: the counters of FRAMES frames after 2 s, no checks.
  await sleep(2000);
  await take();
  await page.evaluate(() => window.probeStats(100));
  const from = await turns();
  await until(async () => (await turns()) >= from + FRAMES);
  const q = await take();
  console.log(`quick: off ${JSON.stringify(q.allocs.map((a, i) => [i, a, q.draws[i]]).filter(([, a]) => a > 2).slice(0, 12))} allocations ${JSON.stringify(counts(q.allocs))}, counters ${JSON.stringify(await stats())}, places ${q.places.length}, draws ${q.draws.slice(-1)}, errors ${errors.slice(0, 2)}`);
  process.exit(0);
}
check(await until(async () => (await page.evaluate(() => document.getElementById('note')?.textContent ?? '')) === '' && (await hud()).rocks > 0, 20000), `the first wave is out (${JSON.stringify(await hud())}, note "${await page.evaluate(() => document.getElementById('note')?.textContent)}")`);
// The shots reach about 1,000 after 1,000 steps (8.3 s).
check(await until(async () => (await hud()).shots >= 995, 60000), `about 1,000 shots in the air (${JSON.stringify(await hud())})`);

// Display rate: turns against the frames of the page in one second.
const [ticks, drawn] = await page.evaluate(
  () =>
    new Promise((done) => {
      const [t0, start] = [window.probe.turns, performance.now()];
      let n = 0;
      const tick = () => (performance.now() - start < 1000 ? (n++, requestAnimationFrame(tick)) : done([n, window.probe.turns - t0]));
      requestAnimationFrame(tick);
    }),
);
check(drawn >= 0.9 * ticks && drawn <= 1.1 * ticks + 2, `a turn for each frame of the display (${drawn} turns, ${ticks} frames)`);

// A Space press fires one ring of 32 shots: the edge reaches one fixed step only.
await page.focus('canvas');
await take();
// Frames from before the press: the jump is a difference of two frames.
const before = await turns();
await until(async () => (await turns()) >= before + 5);
await page.keyboard.press('Space');
await sleep(500);
{
  const d = (await take()).draws.map((s) => s.split(',').map(Number));
  // The shot count of the draws: up by 32 at the press (plus at most 4 of the turret), else by at most the turret's 4 a frame.
  const shots = d.map((c) => c[c.length - 1]);
  const jumps = shots.slice(1).map((v, i) => v - shots[i]).filter((j) => j > 8);
  check(jumps.length === 1 && jumps[0] >= 32 && jumps[0] <= 36, `a Space press fires one ring (jumps ${jumps})`);
}

// Warm-up of 120 frames, then the counted frames with no input.
await page.evaluate(() => (window.probe.on = false));
let at = await turns();
await until(async () => (await turns()) >= at + 120);
await page.evaluate(() => window.probeStats(100));
await take();
await page.evaluate(() => (window.probe.on = true));
at = await turns();
const t0 = Date.now();
check(await until(async () => (await turns()) >= at + FRAMES, FRAMES * 100 + 30000), `${FRAMES} frames after the warm-up`);
await page.evaluate(() => (window.probe.on = false));
const secs = (Date.now() - t0) / 1000;
const s = await stats();
const c = await take();
const n = c.allocs.length;
const per = counts(c.allocs);
const shapes = counts(c.draws.map((d) => (d.split(',').length === 2 ? 'two draws' : `${d.split(',').length} draws`)));
const most = c.draws.reduce((m, d) => {
  const [r, sh] = d.split(',').map(Number);
  return [Math.max(m[0], d.split(',').length === 2 ? r : 0), Math.max(m[1], sh ?? r ?? 0)];
}, [0, 0]);
const waves = wavesIn(c.draws).filter(Boolean).length;
console.log(`B0 ${DEV ? 'dev' : 'speed'}: ${n} frames in ${secs.toFixed(1)} s (${(n / secs).toFixed(1)} a second), allocations per frame ${JSON.stringify(per)}, draws ${JSON.stringify(shapes)}, most rocks ${most[0]}, most shots ${most[1]}, waves started ${waves}, counters ${JSON.stringify(s)}, list places ${c.places.length}`);
const off = c.allocs.map((a, i) => [i, a, wavesIn(c.draws)[i], c.draws[i]]).filter(([, a]) => a !== per[0][0]);
console.log(`frames off the most common count: ${JSON.stringify(off.slice(0, 20))}`);
check(most[0] === 10000 && most[1] >= 1000, `10,000 rocks and 1,000 shots in one frame (most ${most[0]} and ${most[1]})`);
check(c.draws.every((d) => d.split(',').length <= 2), 'at most two draws a frame (one per paint)');
check(waves >= 1, `a wave started in the counted frames (${waves})`);
if (!DEV) {
  check(per.length === 1, `every frame allocates the same number of times (${JSON.stringify(per)})`);
  check(per[0][0] <= 2, `at most 2 allocations a frame: the model box and the reports list of the check host (${per[0][0]})`);
}
check(s.moved === 0 && s.shared === 0 && c.places.length === 1, `the command list keeps its pointer and capacity (moved ${s.moved}, shared ${s.shared}, places ${c.places.length})`);
check(errors.length === 0, `no page error: no captured part, no stale hole (${errors.slice(0, 3).join('; ')})`);

// The wrong spawn form: each frame that starts a wave allocates more, the others do not.
if (!DEV) {
  const base = per[0][0];
  await page.click('#break');
  await page.evaluate(() => (window.probe.on = false));
  at = await turns();
  await until(async () => (await turns()) >= at + 60);
  await take();
  await page.evaluate(() => (window.probe.on = true));
  const w0 = (await hud()).wave;
  check(await until(async () => (await hud()).wave >= w0 + 2, 60000), `two more waves (${w0} to ${(await hud()).wave})`);
  await page.evaluate(() => (window.probe.on = false));
  const b = await take();
  const starts = wavesIn(b.draws);
  const extra = b.allocs.map((a, i) => [a - base, starts[i]]).filter(([d]) => d !== 0);
  console.log(`break: ${b.allocs.length} frames, ${starts.filter(Boolean).length} wave starts, frames off the base ${JSON.stringify(extra)}`);
  const waveFrames = b.allocs.map((a, i) => [a - base, starts[i]]).filter(([, st]) => st);
  // The copied lists have no spare capacity, so they grow again in the frames after: those
  // allocations are logged, not checked.
  check(waveFrames.length >= 1 && waveFrames.every(([d]) => d >= 6), `the wrong form shows as a store copy (6 lists or more) in each frame that starts a wave (${JSON.stringify(waveFrames)})`);
}

await browser.close();
server.close();
console.log(fails ? `B0: ${fails} checks failed` : 'B0: all checks passed');
process.exit(fails ? 1 : 0);
