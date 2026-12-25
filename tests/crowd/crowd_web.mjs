// examples/crowd in headless Chromium with WebGPU (SwiftShader), on a check build of the
// roc-boink web host. Run by tests/crowd/run.sh:
//   node crowd_web.mjs <roc-boink checkout> <app.wasm> <steps>
// Checks: the loop runs; each frame dispatches compute and draws; the agents of each set get
// nearer to their goal (pixel probe); the dead agents left of the grid are not drawn; at most 2
// allocations a frame (the baseline of the check host) and the command list keeps its place; a
// click moves a goal and the agents go to it; a right click puts a wall; no note and no page
// error. CROWD_SHOTS=<dir> writes screenshots there. Exit 1 on a failed check.
import http from 'node:http';
import { readFileSync, writeFileSync } from 'node:fs';
import path from 'node:path';
const [boink, wasm] = process.argv.slice(2, 4).map((f) => path.resolve(f));
const FRAMES = Number(process.argv[4] ?? 450);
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
    res.writeHead(200, { 'content-type': { '.html': 'text/html', '.js': 'text/javascript', '.wasm': 'application/wasm' }[path.extname(file || '')] ?? 'text/html' }).end(readFileSync(file));
  } catch {
    res.writeHead(404).end('no');
  }
});
await new Promise((r) => server.listen(0, '127.0.0.1', r));
function probe() {
  // `steps`: the reads of each frame, one per fixed step of the crowd; `total`: all of them.
  const p = (window.probe = { turns: 0, total: 0, allocs: [], steps: [], ops: new Set(), places: new Set() });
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
      p.allocs.push(x.stat_allocs?.() ?? -1);
      if (!out) p.steps.push(0);
      if (out) {
        const [at, len] = new Uint32Array(x.memory.buffer, out, 2);
        if (len) p.places.add(at);
        const w = new DataView(x.memory.buffer, at, len);
        const ops = [];
        for (let i = 4; i + 4 <= len; ) {
          const head = w.getUint32(i, true);
          let n = head >>> 16;
          if (n === 0) n = w.getUint32(i + 4, true);
          ops.push((head & 0xffff).toString(16));
          if (n === 0) break;
          i += 4 * n;
        }
        p.ops.add(ops.join(' '));
        const n = ops.filter((o) => o === '208').length;
        p.steps.push(n);
        p.total += n;
      }
      return out;
    };
    return { exports: { ...x, frame } };
  };
}
// A real browser holds the next frame while the GPU is behind. The stand-in canvas does not, and
// SwiftShader is slower than the frame rate under load, so the queue of frames would grow and the
// readbacks would come late: the next frame waits for the work of the last submit.
function pace() {
  if (!window.GPUQueue) return;
  let done = Promise.resolve();
  const submit = GPUQueue.prototype.submit;
  GPUQueue.prototype.submit = function (...a) {
    const r = submit.apply(this, a);
    done = this.onSubmittedWorkDone();
    return r;
  };
  const next = window.requestAnimationFrame.bind(window);
  window.requestAnimationFrame = (f) => next(() => done.then(() => next(f)));
}
// A small canvas: SwiftShader draws a frame faster, so the answers of the steps wait less.
const W = 400, H = 300;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const browser = await chromium.launch({ args: ['--enable-unsafe-webgpu'], env: browserEnv() });
const page = await browser.newPage({ viewport: { width: 820, height: 700 } });
const errors = [];
page.on('pageerror', (e) => errors.push(e.message));
page.on('console', (m) => (m.type() === 'error' || m.type() === 'warning') && errors.push(m.text()));
await page.addInitScript(present);
await page.addInitScript(probe);
await page.addInitScript(pace);
await page.addInitScript(([w, h]) => addEventListener('DOMContentLoaded', () => {
  const style = document.createElement('style');
  style.textContent = `canvas { width: ${w}px !important; height: ${h}px !important }`;
  document.head.append(style);
}), [W, H]);
await page.goto(`http://127.0.0.1:${server.address().port}/`);
const turns = () => page.evaluate(() => window.probe.turns);
const until = async (n, ms = 200000) => { for (const end = Date.now() + ms; Date.now() < end; ) { if ((await turns().catch(() => 0)) >= n) return true; await sleep(100); } return false; };
// Wait for `n` more fixed steps: the crowd then has moved the same way on each machine,
// whatever its frame rate.
const untilSteps = async (n, ms = 250000) => {
  const to = (await page.evaluate(() => window.probe.total)) + n;
  for (const end = Date.now() + ms; Date.now() < end; ) {
    if ((await page.evaluate(() => window.probe.total)) >= to) return true;
    await sleep(100);
  }
  return false;
};
const hud = () => page.evaluate(() => document.getElementById('hud')?.textContent ?? '');

// The grid of 48 by 36 cells is in the middle of the canvas, which shows 38 units of height: the
// canvas pixel of a point of the grid.
const UNIT = H / 38;
const at = (x, y) => [W / 2 + (x - 24) * UNIT, H / 2 - (y - 18) * UNIT];
const cell = (x, y) => at(x + 0.5, y + 0.5);
const rgbaOrder = () => page.evaluate(() => navigator.gpu.getPreferredCanvasFormat() === 'bgra8unorm');
let bgra = false;
// The pixels of the canvas: per agent colour their count and mean
// distance to a goal, the count of agent pixels left of the grid, and the colour at some points.
// The analysis runs in the page: a copy of all bytes to here would be slow.
const look = (goals, probes = []) =>
  page.evaluate(
    async ({ goals, probes, bgra, edge, W, H }) => {
      const points = [];
      for (let y = 0; y < H; y++) for (let x = 0; x < W; x++) points.push([(x + 0.5) / W, (y + 0.5) / H]);
      for (const [x, y] of probes) points.push([(x + 0.5) / W, (y + 0.5) / H]);
      const px = await window.boinkPresented(points);
      const rgb = (p) => (bgra ? [p[2], p[1], p[0]] : [p[0], p[1], p[2]]);
      const sum = [0, 0], count = [0, 0];
      let outside = 0;
      for (let i = 0; i < W * H; i++) {
        const [r, g, b] = rgb(px[i]);
        const set = r > 150 && g > 60 && g < 200 && b < 90 ? 0 : b > 150 && g > 130 && r < 100 ? 1 : -1;
        if (set < 0) continue;
        const x = i % W, y = Math.floor(i / W);
        if (x < edge) outside++;
        sum[set] += Math.hypot(x - goals[set][0], y - goals[set][1]);
        count[set]++;
      }
      return { count, distance: sum.map((s, i) => s / Math.max(count[i], 1)), outside, probes: px.slice(W * H).map(rgb) };
    },
    { goals, probes, bgra, edge: at(0, 0)[0] - 1, W, H },
  );
const picture = async (name) => {
  if (!process.env.CROWD_SHOTS) return;
  // The stand-in canvas shows nothing on a screenshot, so write the pixels themselves.
  const { hex, width, height } = await page.evaluate(() => window.boinkPixels());
  const bytes = Buffer.from(hex, 'hex');
  const out = Buffer.alloc(width * height * 3);
  for (let i = 0; i < width * height; i++) for (let k = 0; k < 3; k++) out[3 * i + k] = bytes[4 * i + (bgra ? 2 - k : k)];
  writeFileSync(path.join(process.env.CROWD_SHOTS, `${name}.ppm`), Buffer.concat([Buffer.from(`P6\n${width} ${height}\n255\n`), out]));
};
const show = (l) => `set 0: ${l.count[0]} pixels at ${l.distance[0].toFixed(0)} px, set 1: ${l.count[1]} at ${l.distance[1].toFixed(0)} px`;

check(await untilHud(/^restarts 1 /, 120000), `the GPU objects are made and the field starts (hud "${await hud()}", note "${await page.evaluate(() => document.getElementById('note')?.textContent)}")`);
await until((await turns()) + 3);
bgra = await rgbaOrder();
const goals = [cell(44, 18), cell(3, 18)];
const first = await look(goals);
await picture('first');
console.log(`at the start: ${show(first)}; hud "${await hud()}"`);
check(first.count[0] > 300 && first.count[1] > 300, 'agents of both sets are drawn');
check(first.outside === 0, `no dead agent is drawn left of the grid (${first.outside} pixels)`);

await page.evaluate(() => { window.probeStats(100); Object.assign(window.probe, { allocs: [], steps: [], ops: new Set(), places: new Set() }); });
const from = await turns();
const t0 = Date.now();
check(await untilSteps(FRAMES), `${FRAMES} fixed steps of the crowd`);
const secs = (Date.now() - t0) / 1000;
const r = await page.evaluate(() => ({ allocs: window.probe.allocs, steps: window.probe.steps, ops: [...window.probe.ops], places: window.probe.places.size, moved: window.probeStats(26), shared: window.probeStats(27) }));
const counts = [...r.allocs.reduce((m, v) => m.set(v, (m.get(v) ?? 0) + 1), new Map())];
console.log(`${r.allocs.length} frames in ${secs.toFixed(1)} s; allocations per frame ${JSON.stringify(counts)}; record ops ${r.ops.length}`);
check(r.ops.length > 0 && r.ops.every((o) => o.split(' ').includes('107') || o.split(' ').includes('108')), `each frame draws (${r.ops[0]})`);
check(r.ops.some((o) => o.split(' ').includes('205')), 'frames dispatch compute');
// A frame makes the 2 allocations of the check host (the model box and the reports list), also
// with fixed steps that read back: nothing grows with the steps, the agents or the cells.
check(r.allocs.every((v) => v >= 0 && v <= 2) && r.steps.some((n) => n > 0), `at most 2 allocations a frame (${JSON.stringify(counts)})`);
check(r.moved === 0 && r.shared === 0 && r.places === 1, `the command list keeps its pointer and capacity (moved ${r.moved}, shared ${r.shared}, places ${r.places})`);

const later = await look(goals);
await picture('later');
console.log(`after ${FRAMES} steps: ${show(later)}; hud "${await hud()}"`);
for (const s of [0, 1]) check(later.distance[s] < 0.7 * first.distance[s], `set ${s} is nearer to its goal (${first.distance[s].toFixed(0)} px, then ${later.distance[s].toFixed(0)} px)`);
check(later.outside === 0, `no dead agent is drawn left of the grid (${later.outside} pixels)`);
check((await hud()) === 'restarts 1 settled', `the field settled after one restart ("${await hud()}")`);

// A click moves the goal of set 0 to the top right; the field restarts and the set goes there.
const box = await page.locator('canvas').boundingBox();
const click = async (p, options) => page.mouse.click(box.x + p[0], box.y + p[1], options);
const next = [cell(44, 32), goals[1]];
const before = await look(next);
await click(next[0]);
check(await untilHud(/^restarts 2 /), `the field restarts after a click ("${await hud()}")`);
await untilSteps(FRAMES);
const after = await look(next);
await picture('moved');
console.log(`new goal of set 0: ${before.distance[0].toFixed(0)} px, then ${after.distance[0].toFixed(0)} px`);
check(after.distance[0] < 0.8 * before.distance[0], `set 0 goes to the new goal (${before.distance[0].toFixed(0)} px, then ${after.distance[0].toFixed(0)} px)`);

// A right click puts a wall on an open cell and takes it away again.
const empty = [cell(8, 34)];
const open0 = (await look(next, empty)).probes[0];
await click(empty[0], { button: 'right' });
check(await untilHud(/^restarts 3 /), `the field restarts after a right click ("${await hud()}")`);
const t1 = await turns();
await until(t1 + 5);
const wall = (await look(next, empty)).probes[0];
await click(empty[0], { button: 'right' });
check(await untilHud(/^restarts 4 /), `the field restarts after the wall is taken away ("${await hud()}")`);
const t2 = await turns();
await until(t2 + 5);
const open1 = (await look(next, empty)).probes[0];
console.log(`cell (8, 34): ${open0}, with a wall ${wall}, then ${open1}`);
check(wall[1] > open0[1] + 40 && Math.abs(open1[1] - open0[1]) < 20, `a right click puts a wall and takes it away (${open0}; ${wall}; ${open1})`);
check(await page.evaluate(() => document.getElementById('note')?.textContent ?? '') === '', 'no note');
check(errors.length === 0, `no page error (${errors.slice(0, 3).join('; ')})`);

await browser.close();
server.close();
console.log(fails ? `crowd: ${fails} checks failed` : 'crowd: all checks passed');
process.exit(fails ? 1 : 0);

async function untilHud(re, ms = 30000) {
  for (const end = Date.now() + ms; Date.now() < end; ) {
    if (re.test(await hud())) return true;
    await sleep(100);
  }
  return false;
}
