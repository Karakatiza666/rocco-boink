// examples/rays in headless Chromium with WebGPU (SwiftShader), on a check build of the
// roc-boink web host. Run by tests/rays/run.sh:
//   node rays_web.mjs <roc-boink checkout> <app.wasm> <frames>
// Checks: the loop runs; each frame draws; the steps dispatch compute; at most 2 allocations a
// frame (the baseline of the check host) and the command list keeps its place; the hit count of
// the page comes back from the GPU and changes; the canvas shows boxes, hit markers and ray lines;
// no note and no page error. Exit 1 on a failed check.
import http from 'node:http';
import { readFileSync } from 'node:fs';
import path from 'node:path';
const [boink, wasm] = process.argv.slice(2, 4).map((f) => path.resolve(f));
const FRAMES = Number(process.argv[4] ?? 600);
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
  const p = (window.probe = { turns: 0, frames: [], allocs: [], ops: new Set(), places: new Set(), lens: [], frames: [] });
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
        p.lens.push(len);
        p.frames.push([x.stat_allocs?.() ?? -1, ops.includes('205')]);
      }
      return out;
    };
    return { exports: { ...x, frame } };
  };
}
// A real browser holds the next frame while the GPU is behind. The stand-in canvas does not, and
// SwiftShader is slower than the frame rate under load, so the queue would grow without end and
// the readbacks would never come: the next frame waits for the work of the last submit.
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
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const browser = await chromium.launch({ args: ['--enable-unsafe-webgpu'], env: browserEnv() });
const page = await browser.newPage({ viewport: { width: 420, height: 400 } });
const errors = [];
page.on('pageerror', (e) => errors.push(e.message));
page.on('console', (m) => (m.type() === 'error' || m.type() === 'warning') && errors.push(m.text()));
await page.addInitScript(present);
await page.addInitScript(probe);
await page.addInitScript(pace);
await page.goto(`http://127.0.0.1:${server.address().port}/`);
const turns = () => page.evaluate(() => window.probe.turns);
const until = async (n, ms = 200000) => { for (const end = Date.now() + ms; Date.now() < end; ) { if ((await turns().catch(() => 0)) >= n) return true; await sleep(100); } return false; };
const hud = () => page.evaluate(() => ({ hits: Number(/hits (\d+)/.exec(document.getElementById('hud')?.textContent ?? '')?.[1] ?? -1), step: Number(/step (\d+)/.exec(document.getElementById('step')?.textContent ?? '')?.[1] ?? -1) }));
const hudUntil = async (ok, ms = 200000) => { for (const end = Date.now() + ms; Date.now() < end; ) { const h = await hud(); if (ok(h)) return h; await sleep(200); } return hud(); };
// Warm up until the first answers are in: SwiftShader takes long for a step of this size.
await hudUntil((h) => h.hits > 0 && h.step > 8);
check(await until(120), '120 frames of warm-up');
await page.evaluate(() => { window.probeStats(100); Object.assign(window.probe, { allocs: [], ops: new Set(), places: new Set(), lens: [], frames: [] }); });
const from = await turns();
const t0 = Date.now();
check(await until(from + FRAMES), `${FRAMES} frames`);
const secs = (Date.now() - t0) / 1000;
const r = await page.evaluate(() => ({ frames: window.probe.frames, allocs: window.probe.allocs, ops: [...window.probe.ops], places: window.probe.places.size, moved: window.probeStats(26), shared: window.probeStats(27), note: document.getElementById('note')?.textContent ?? '' }));
const first = await hud();
const second = await hudUntil((h) => h.step > first.step + 2 && h.hits !== first.hits, 60000);
// Markers are yellow, lines are red, boxes are blue and lit.
const lit = await page.evaluate(async () => {
  const { hex } = await window.boinkPixels();
  const bytes = Uint8Array.from(hex.match(/../g), (x) => parseInt(x, 16));
  const [red, blue] = navigator.gpu.getPreferredCanvasFormat() === 'bgra8unorm' ? [2, 0] : [0, 2];
  const n = { yellow: 0, red: 0, blue: 0 };
  for (let i = 0; i < bytes.length; i += 4) {
    const [r, g, b] = [bytes[i + red], bytes[i + 1], bytes[i + blue]];
    if (r > 140 && g > 120 && b < 80) n.yellow++;
    else if (r > 200 && g < 90 && b < 90) n.red++;
    else if (b > 100 && b > r + 30 && g > 50) n.blue++;
  }
  return n;
});
const counts = [...r.allocs.reduce((m, v) => m.set(v, (m.get(v) ?? 0) + 1), new Map())];
console.log(`${r.allocs.length} frames in ${secs.toFixed(1)} s; allocations per frame ${JSON.stringify(counts)}; record ops ${r.ops.length}`);
check(r.ops.length > 0 && r.ops.every((o) => o.split(' ').includes('108')) && r.ops.some((o) => o.split(' ').includes('205')), `each frame draws and the steps dispatch (${r.ops.length} shapes)`);
check(r.frames.every(([a]) => a >= 0 && a <= 2), `at most 2 allocations a frame, also with a step that takes an answer (${JSON.stringify(counts)})`);
check(r.moved === 0 && r.shared === 0 && r.places === 1, `the command list keeps its pointer and capacity (moved ${r.moved}, shared ${r.shared}, places ${r.places})`);
check(first.hits > 10 && first.hits < 256 && second.hits > 10 && second.hits < 256, `hits come back from the GPU (${first.hits}, then ${second.hits})`);
check(second.step > first.step && second.hits !== first.hits, `the scene moves (step ${first.step} to ${second.step})`);
check(lit.blue > 500, `the boxes draw (${lit.blue} pixels)`);
check(lit.yellow > 20, `the hit markers draw (${lit.yellow} pixels)`);
check(lit.red > 20, `the ray lines draw (${lit.red} pixels)`);
check(r.note === '', `no note ("${r.note}")`);
check(errors.length === 0, `no page error (${errors.slice(0, 3).join('; ')})`);

await browser.close();
server.close();
console.log(fails ? `rays: ${fails} checks failed` : 'rays: all checks passed');
process.exit(fails ? 1 : 0);
