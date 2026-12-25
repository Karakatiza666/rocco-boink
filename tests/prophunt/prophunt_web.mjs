// examples/prophunt in headless Chromium with WebGPU (SwiftShader), on a check build of the
// roc-boink web host. Run by tests/prophunt/run.sh:
//   node prophunt_web.mjs <roc-boink checkout> <app.wasm> <local|lockstep|server|nogpu> <turns>
// Each run is a fresh page: it picks the mode with its button, waits for the warm-up, then
// plays a key script (walk, jump, aim, fire) during <turns> turns of the frame loop.
// Checks of every run: steps ran, no result is lost, the hunter shot, a turn posts at most once
// for each step and world, the command list keeps its place, no page error, and the effects
// world steps with mirrors of the gameplay bodies (on the GPU, or on the CPU with no WebGPU).
// Allocations per turn: at most 2 (the model box and the reports list of the check host) in
// every turn, also in a turn of more steps and with the effects world on the CPU; in server
// play a turn that carries a snapshot allocates once more.
// lockstep: the hashes of the two peers are compared in every step and never differ.
// server: snapshots come, the client corrects, and the errors of the prediction are logged.
// Exit 1 on a failed check.
import http from 'node:http';
import { readFileSync } from 'node:fs';
import path from 'node:path';

const [boink, wasm] = process.argv.slice(2, 4).map((f) => path.resolve(f));
const RUN = process.argv[4] ?? 'local';
const TURNS = Number(process.argv[5] ?? 1200);
const MODE = RUN === 'nogpu' ? 'local' : RUN;
const { browserEnv } = await import(path.join(boink, 'scripts/browser-env.mjs'));
const { present } = await import(path.join(boink, 'tests/e2e/gpu_present.mjs'));
const { chromium } = await import(process.env.PW);
const dir = path.join(boink, 'platforms/web/www');
let fails = 0;
function check(ok, what) {
  console.log(`${ok ? 'PASS' : 'FAIL'} ${RUN}: ${what}`);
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
// command list (ops 0x0107 and 0x0601) and its compute dispatches (0x0205).
function probe() {
  const p = (window.probe = { turns: 0, list: [], places: new Set(), on: false, moved: 0 });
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
      if (!p.on) {
        p.moved = x.stat_all(26);
        return out;
      }
      // `moved`: the command list moved in this turn (frame counter 26).
      const m = x.stat_all(26);
      const t = { allocs: x.stat_allocs?.() ?? -1, draws: 0, posts: 0, dispatches: 0, moved: m - p.moved };
      p.moved = m;
      if (out) {
        const [at, len] = new Uint32Array(x.memory.buffer, out, 2);
        if (len) p.places.add(at);
        const w = new DataView(x.memory.buffer, at, len);
        for (let i = 4; i + 4 <= len; ) {
          const head = w.getUint32(i, true);
          let n = head >>> 16;
          if (n === 0) n = w.getUint32(i + 4, true);
          const op = head & 0xffff;
          if (op === 0x0107) t.draws++;
          if (op === 0x0601) t.posts++;
          if (op === 0x0205) t.dispatches++;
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

// No WebGPU: the page sees no `navigator.gpu`.
function noGpu() {
  Object.defineProperty(Navigator.prototype, 'gpu', { get: () => undefined, configurable: true });
}

const browser = await chromium.launch({ args: ['--enable-unsafe-webgpu'], env: browserEnv() });
const page = await browser.newPage({ viewport: { width: 820, height: 900 } });
const errors = [];
let workers = 0;
page.on('pageerror', (e) => errors.push(e.message));
page.on('console', (m) => (m.type() === 'error' || /CommandInvalid|ServiceLost/.test(m.text())) && errors.push(m.text()));
page.on('worker', () => workers++);
if (RUN === 'nogpu') await page.addInitScript(noGpu);
else await page.addInitScript(present);
await page.addInitScript(probe);
await page.goto(url);
const text = (id) => page.evaluate((id) => document.getElementById(id)?.textContent ?? '', id);
const hud = async () => Object.fromEntries(((await text('hud')).match(/[a-z]+ \d+/g) ?? []).map((s) => s.split(' ')).map(([k, v]) => [k, Number(v)]));
const counts = (l) => [...l.reduce((m, v) => m.set(v, (m.get(v) ?? 0) + 1), new Map())].sort((a, b) => b[1] - a[1]);

check(await until(async () => (await page.$(`#${MODE}`)) !== null, 30000), 'the page shows the mode buttons');
await page.click(`#${MODE}`);
await page.focus('canvas');
// Warm-up: the worlds start, the props settle, the effects world loads.
check(await until(async () => (await hud()).steps > 240, 120000), `240 steps of warm-up (${await text('hud')}, note "${await text('note')}")`);
// The GPU effects world comes from a load task, after its pipelines compile: on a slow machine
// later than 240 steps. Its first turn fills it (about 75 allocations, once), so the turns are
// counted only after it ran.
if (RUN !== 'nogpu') check(await until(async () => (await hud()).fxgpu === 1 && (await hud()).fxsteps > 30, 120000), `the effects world is on the GPU (${await text('hud')})`);
await page.evaluate(() => window.probeStats(100));
const before = await hud();
const t0 = Date.now();
await page.evaluate(() => Object.assign(window.probe, { on: true, list: [], places: new Set() }));
const from = await page.evaluate(() => window.probe.turns);

// The key script, in a loop until the turns are done: walk right and fire, aim up and fire,
// jump, walk left and fire, aim down and fire.
let playing = true;
const script = (async () => {
  const hold = async (keys, ms) => {
    for (const k of keys) await page.keyboard.down(k);
    await sleep(ms);
    for (const k of keys) await page.keyboard.up(k);
  };
  while (playing) {
    await hold(['ArrowRight', 'KeyF'], 900);
    await hold(['ArrowUp', 'KeyF'], 500);
    await page.keyboard.press('Space');
    await hold(['ArrowLeft'], 700);
    await hold(['KeyF'], 600);
    await hold(['ArrowLeft', 'ArrowDown', 'KeyF'], 500);
    await page.keyboard.press('Space');
    await hold(['ArrowRight'], 400);
  }
})();
check(await until(async () => (await page.evaluate(() => window.probe.turns)) >= from + TURNS, TURNS * 100 + 30000), `${TURNS} turns`);
playing = false;
await script;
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
const two = c.list.filter((t) => t.allocs >= 0 && t.allocs <= 2).length;
// A world posts once a step: a turn with more posts than worlds ran more than one step.
const per = { local: 1, lockstep: 2, server: 2, nogpu: 1 }[RUN];
const single = c.list.filter((t) => t.posts <= per);
const multi = n - single.length;
const singleTwo = single.filter((t) => t.allocs >= 0 && t.allocs <= 2).length;
const delta = (k) => after[k] - before[k];
console.log(`hud before ${JSON.stringify(before)}`);
console.log(`hud after ${JSON.stringify(after)}`);
console.log(`note "${await text('note')}"`);
console.log(`${n} turns in ${secs.toFixed(1)} s: ${vsync.length} with draws; posts per turn ${JSON.stringify(counts(c.list.map((t) => t.posts)))}; dispatches per turn ${JSON.stringify(counts(c.list.map((t) => t.dispatches)).slice(0, 4))}`);
console.log(`allocations per turn ${JSON.stringify(counts(c.list.map((t) => t.allocs)).slice(0, 12))}, mean ${(c.list.reduce((s, t) => s + t.allocs, 0) / n).toFixed(2)}, turns with at most 2: ${two} of ${n}`);
const odd = c.list.map((t, i) => ({ i, ...t })).filter((t) => t.allocs > 2);
console.log(`turns with more than 2 allocations (turn: allocs/posts/dispatches/draws): ${odd.slice(0, 16).map((t) => `${t.i}:${t.allocs}/${t.posts}/${t.dispatches}/${t.draws}`).join(' ')}`);
console.log(`one-step turns ${single.length}: ${singleTwo} with at most 2 allocations; turns with more steps ${multi}: allocations ${JSON.stringify(counts(c.list.filter((t) => t.posts > per).map((t) => t.allocs)).slice(0, 4))}`);
console.log(`counters ${JSON.stringify(stats)}, list places ${c.places.length}, workers ${workers}`);
console.log(`RESULT ${JSON.stringify({ run: RUN, turns: n, steps: delta('steps'), allocs: counts(c.list.map((t) => t.allocs)).slice(0, 6), two, single: single.length, singleTwo, multi, moved: c.list.filter((t) => t.moved > 0).length, holds: delta('holds'), netholds: delta('netholds'), lost: after.lost, errors: errors.length, compared: delta('compared'), different: after.different, shots: delta('shots'), found: delta('found'), wrong: delta('wrong'), serverfound: delta('serverfound'), snapshots: delta('snapshots'), corrections: delta('corrections'), errmm: after.errmm, hidererrmm: after.hidererrmm, lateinputs: after.lateinputs, fxgpu: after.fxgpu, fxsteps: delta('fxsteps'), mirrors: after.mirrors, bursts: delta('bursts'), sparks: delta('sparks') })}`);

check(after.mode === { local: 1, lockstep: 2, server: 3 }[MODE], `the mode is ${MODE} (${after.mode})`);
check(delta('steps') > TURNS / 3, `steps ran (${delta('steps')})`);
check(after.lost === 0, `no lost result (${after.lost})`);
check(delta('shots') > 0, `the hunter shot (${delta('shots')}, found ${delta('found')}, wrong ${delta('wrong')})`);
check(c.list.every((t) => t.posts <= 8), 'at most one post a step for each world in a turn');
const moved = c.list.filter((t) => t.moved > 0).length;
check(stats.shared === 0 && moved === 0 && c.places.length === 1, `the command list stays in its place, also in a turn of more steps (moved in ${moved} turns; shared ${stats.shared}, places ${c.places.length})`);
check(workers >= 2, `two Web Workers ran (${workers})`);
check(errors.length === 0, `no page error (${errors.slice(0, 3).join('; ')})`);
check(delta('fxsteps') > 0 && after.mirrors > 0, `the effects world steps, with mirrors (${delta('fxsteps')} steps, ${after.mirrors} mirrors, ${delta('bursts')} bursts, ${delta('sparks')} sparks)`);
if (RUN === 'nogpu') check(after.fxgpu === 0, `with no WebGPU the effects world runs on the CPU (fxgpu ${after.fxgpu})`);
else check(after.fxgpu === 1 && c.list.some((t) => t.dispatches > 0), `the effects world runs on the GPU (fxgpu ${after.fxgpu})`);
const base = 'the model box and the reports list of the check host';
if (MODE === 'server') {
  // A snapshot turn allocates the snapshot bytes once.
  const over = c.list.filter((t) => t.allocs > 2);
  check(over.length <= delta('snapshots') && over.every((t) => t.allocs === 3), `a turn allocates at most 2 times (${base}), a snapshot turn once more (${over.length} turns of 3, ${delta('snapshots')} snapshots; ${JSON.stringify(counts(c.list.map((t) => t.allocs)).slice(0, 4))})`);
  check(delta('snapshots') > 0 && delta('corrections') > 0, `snapshots came and the client corrected (${delta('snapshots')} snapshots, ${delta('corrections')} corrections)`);
  check(delta('servershots') > 0, `the server got the shots (${delta('servershots')})`);
} else {
  check(two === n, `every turn allocates at most 2 times, also a turn of more steps${RUN === 'nogpu' ? ' and with the effects world on the CPU' : ''}: ${base} (${two} of ${n}; ${JSON.stringify(counts(c.list.map((t) => t.allocs)).slice(0, 4))})`);
}
if (MODE === 'lockstep') check(delta('compared') > TURNS / 3 && after.different === 0, `the hashes of the two peers are equal in every step (compared ${delta('compared')}, different ${after.different})`);

await browser.close();
server.close();
console.log(fails ? `prophunt ${RUN}: ${fails} checks failed` : `prophunt ${RUN}: all checks passed`);
process.exit(fails ? 1 : 0);
