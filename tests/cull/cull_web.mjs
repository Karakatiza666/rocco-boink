// examples/cull in headless Chromium with WebGPU (SwiftShader), on a check build of the
// roc-boink web host. Run by tests/cull/run.sh:
//   node cull_web.mjs <roc-boink checkout> <app.wasm> <gpu|nogpu> <frames>
// gpu: three indexed indirect draws in each turn and no direct draw; the culling dispatches run;
// pixels show the shapes; the count on the page equals the CPU frustum count of the same view (at
// most 2 off) before and after a turn of the camera, which changes it; at most 2 allocations a
// turn and the command list keeps its place; no page error. nogpu: a note, no draw, at most 2
// allocations a turn, no page error. Exit 1 on a failed check.
import http from 'node:http';
import { readFileSync } from 'node:fs';
import path from 'node:path';

const [boink, wasm] = process.argv.slice(2, 4).map((f) => path.resolve(f));
const RUN = process.argv[4] ?? 'gpu';
const FRAMES = Number(process.argv[5] ?? 600);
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

// An init script: for each turn of the loop, its allocations and the draws of its command list
// (op 0x010C: indexed indirect; 0x0108: indexed).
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
      const t = { allocs: x.stat_allocs?.() ?? -1, indirect: 0, indexed: 0, dispatch: 0 };
      if (out) {
        const [at, len] = new Uint32Array(x.memory.buffer, out, 2);
        if (len) p.places.add(at);
        const w = new DataView(x.memory.buffer, at, len);
        for (let i = 4; i + 4 <= len; ) {
          const head = w.getUint32(i, true);
          let n = head >>> 16;
          if (n === 0) n = w.getUint32(i + 4, true);
          if ((head & 0xffff) === 0x010c) t.indirect++;
          if ((head & 0xffff) === 0x0108) t.indexed++;
          if ((head & 0xffff) === 0x0205) t.dispatch++;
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

// A real browser holds the next frame while the GPU is behind. The stand-in canvas does not, and
// SwiftShader is slower than the frame rate here, so the queue would grow without end and the
// readbacks would never come: the next frame waits for the work of the last submit.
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

// No WebGPU: the page sees no `navigator.gpu`.
function noGpu() {
  Object.defineProperty(Navigator.prototype, 'gpu', { get: () => undefined, configurable: true });
}

const browser = await chromium.launch({ args: ['--enable-unsafe-webgpu'], env: browserEnv() });
const page = await browser.newPage({ viewport: { width: 880, height: 800 } });
const errors = [];
page.on('pageerror', (e) => errors.push(e.message));
page.on('console', (m) => (m.type() === 'error' || /CommandInvalid|PassInvalid/.test(m.text())) && errors.push(m.text()));
await page.addInitScript(RUN === 'nogpu' ? noGpu : present);
await page.addInitScript(probe);
await page.addInitScript(pace);
await page.goto(url);
const text = (id) => page.evaluate((id) => document.getElementById(id)?.textContent ?? '', id);
const counts = (l) => [...l.reduce((m, v) => m.set(v, (m.get(v) ?? 0) + 1), new Map())].sort((a, b) => b[1] - a[1]);
const turns = () => page.evaluate(() => window.probe.turns);
const more = async (n) => {
  const t = await turns();
  return until(async () => (await turns()) >= t + n, n * 200 + 30000);
};
const fields = async (id) => Object.fromEntries(((await text(id)).match(/[a-z]+ \d+/g) ?? []).map((s) => s.split(' ')).map(([k, v]) => [k, Number(v)]));

// The turns of `n` frames: their allocations and draws.
async function record(n) {
  await page.evaluate(() => window.probeStats(100));
  await page.evaluate(() => Object.assign(window.probe, { on: true, list: [], places: new Set() }));
  check(await more(n), `${n} turns`);
  const c = await page.evaluate(() => {
    window.probe.on = false;
    return { list: window.probe.list, places: [...window.probe.places] };
  });
  const stats = await page.evaluate(() => ({ moved: window.probeStats(26), shared: window.probeStats(27) }));
  console.log(`allocations per turn ${JSON.stringify(counts(c.list.map((t) => t.allocs)).slice(0, 8))}; counters ${JSON.stringify(stats)}, list places ${c.places.length}`);
  check(c.list.every((t) => t.allocs >= 0 && t.allocs <= 2), 'at most 2 allocations a turn');
  return { ...c, stats };
}

check(await until(async () => (await turns()) > 120, 120000), `120 turns of warm-up (hud "${await text('hud')}", note "${await text('note')}")`);

if (RUN === 'nogpu') {
  const c = await record(120);
  check((await text('note')) !== '', `a note says that there is no WebGPU ("${await text('note')}")`);
  check(c.list.every((t) => t.indirect === 0 && t.indexed === 0 && t.dispatch === 0), 'no draw and no dispatch');
} else {
  const hud = () => fields('hud');
  check(await until(async () => (await hud()).drawn > 0, 60000), `shapes are counted (hud "${await text('hud')}", note "${await text('note')}")`);
  const c = await record(FRAMES);
  const drawing = c.list.filter((t) => t.indirect > 0);
  console.log(`dispatches per turn ${JSON.stringify(counts(c.list.map((t) => t.dispatch)))}`);
  check(drawing.length === c.list.length && drawing.every((t) => t.indirect === 3 && t.indexed === 0), `three indirect draws and no direct draw in each turn (${drawing.length} of ${c.list.length})`);
  check(c.list.filter((t) => t.dispatch > 0).length > c.list.length / 4, 'the culling runs');
  check(c.stats.moved === 0 && c.stats.shared === 0 && c.places.length === 1, 'the command list keeps its pointer and capacity');

  // The count of the page against the CPU oracle of the view (a press of C), at rest.
  const compare = async (what) => {
    await more(20);
    const before = (await fields('cpu')).checks;
    await page.keyboard.press('KeyC');
    check(await until(async () => (await fields('cpu')).checks > before, 60000), `the CPU counts ${what}`);
    const [gpu, cpu] = [await hud(), (await fields('cpu')).cpu];
    console.log(`${what}: ${await text('hud')}; cpu ${cpu}`);
    check(Math.abs(gpu.drawn - cpu) <= 2, `${what}: the GPU count ${gpu.drawn} matches the CPU count ${cpu}`);
    check(gpu.drawn > 0 && gpu.drawn < gpu.of, `${what}: some shapes are culled and some are drawn`);
    return gpu;
  };
  // The part of a grid of pixels that is not the clear colour: the shapes of the indirect draws.
  const covered = async () => {
    const grid = [];
    for (let u = 0.05; u < 1; u += 0.03) for (let v = 0.05; v < 1; v += 0.03) grid.push([u, v]);
    const px = await page.evaluate((at) => window.boinkPresented(at), grid);
    // The clear colour (0.03, 0.04, 0.09) in either channel order.
    const clear = ([a, g, b]) => Math.abs(g - 10) <= 3 && Math.min(a, b) <= 11 && Math.max(a, b) <= 27;
    return px.filter((p) => !clear(p)).length / px.length;
  };

  await page.focus('canvas');
  const first = await compare('at the start');
  const seen = await covered();
  console.log(`covered pixels ${seen.toFixed(3)}`);
  check(seen > 0.05, `the indirect draws show shapes (${seen.toFixed(3)} of the pixels)`);
  check(first.near > 0 && first.mid > 0 && first.far > 0, `each LOD draws (${first.near}, ${first.mid}, ${first.far})`);

  // Turn left until the view is away from most of the field.
  await page.keyboard.down('ArrowLeft');
  await more(5);
  await until(async () => (await hud()).drawn < first.drawn / 2, 60000);
  await page.keyboard.up('ArrowLeft');
  const second = await compare('after a turn');
  check(second.drawn !== first.drawn, `the turn changes the count (${first.drawn}, then ${second.drawn})`);
}
check(errors.length === 0, `no page error (${errors.slice(0, 3).join('; ')})`);

await browser.close();
server.close();
console.log(fails ? `cull ${RUN}: ${fails} checks failed` : `cull ${RUN}: all checks passed`);
process.exit(fails ? 1 : 0);
