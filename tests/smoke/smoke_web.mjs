// examples/smoke in headless Chromium with WebGPU (SwiftShader), on a check build of the
// roc-boink web host. Run by tests/smoke/run.sh:
//   node smoke_web.mjs <roc-boink checkout> <app.wasm> <frames>
// Checks: 34 dispatches in each drawing turn (advect, divergence, 30 pressure turns, project, dye)
// and one draw of 3 vertices; at most 2 allocations a turn (the model box and the reports list of
// the check host) and the command list keeps its place; the smoke of the jets is on the screen
// and the far top corner is the back colour; a drag paints smoke where there was none; after a
// resize of the canvas the smoke is still drawn; no page error. Exit 1 on a failed check.
import http from 'node:http';
import { readFileSync } from 'node:fs';
import path from 'node:path';

const [boink, wasm] = process.argv.slice(2, 4).map((f) => path.resolve(f));
const FRAMES = Number(process.argv[4] ?? 2000);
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

// SwiftShader runs the fluid slower than a headless page asks for frames; without this the GPU
// queue can grow and a read of the canvas waits for all of it. The next frame waits for the work
// of the last one.
function pace() {
  let done = Promise.resolve();
  const submit = GPUQueue.prototype.submit;
  GPUQueue.prototype.submit = function (...a) {
    submit.apply(this, a);
    done = this.onSubmittedWorkDone();
  };
  const raf = window.requestAnimationFrame.bind(window);
  window.requestAnimationFrame = (f) => raf((t) => done.then(() => f(t)));
}
// An init script: for each turn of the loop, its allocations, dispatches (op 0x0205) and draws
// (op 0x0107) of its command list.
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
      const t = { allocs: x.stat_allocs?.() ?? -1, dispatches: 0, draws: 0 };
      if (out) {
        const [at, len] = new Uint32Array(x.memory.buffer, out, 2);
        if (len) p.places.add(at);
        const w = new DataView(x.memory.buffer, at, len);
        for (let i = 4; i + 4 <= len; ) {
          const head = w.getUint32(i, true);
          let n = head >>> 16;
          if (n === 0) n = w.getUint32(i + 4, true);
          if ((head & 0xffff) === 0x0205) t.dispatches++;
          if ((head & 0xffff) === 0x0107) t.draws++;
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
const page = await browser.newPage({ viewport: { width: 880, height: 700 } });
const errors = [];
page.on('pageerror', (e) => errors.push(e.message));
page.on('console', (m) => (m.type() === 'error' || /CommandInvalid|PassInvalid/.test(m.text())) && errors.push(m.text()));
await page.addInitScript(present);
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

// The first turns draw nothing: the pipelines compile. The warm-up counts from the first draw.
check(await until(() => page.evaluate(() => (window.boinkFrames?.length ?? 0) > 120), 180000), `120 drawn frames of warm-up (hud "${await text('hud')}", note "${await text('note')}")`);
await page.evaluate(() => window.probeStats(100));
await page.evaluate(() => Object.assign(window.probe, { on: true, list: [], places: new Set() }));
const t0 = Date.now();
check(await more(FRAMES), `${FRAMES} turns`);
const c = await page.evaluate(() => {
  window.probe.on = false;
  return { list: window.probe.list, places: [...window.probe.places] };
});
console.log(`${c.list.length} turns in ${((Date.now() - t0) / 1000).toFixed(1)} s`);
const stats = await page.evaluate(() => ({ moved: window.probeStats(26), shared: window.probeStats(27) }));
const drawing = c.list.filter((t) => t.draws > 0);
console.log(`draws per turn ${JSON.stringify(counts(c.list.map((t) => t.draws)))}, dispatches ${JSON.stringify(counts(c.list.map((t) => t.dispatches)))}`);
console.log(`allocations per turn ${JSON.stringify(counts(c.list.map((t) => t.allocs)).slice(0, 8))}; counters ${JSON.stringify(stats)}, list places ${c.places.length}`);
check(drawing.length > 0 && drawing.every((t) => t.draws === 1 && t.dispatches === 34), '34 dispatches and one draw in each drawing turn');
check(c.list.every((t) => t.allocs >= 0 && t.allocs <= 2), `at most 2 allocations a turn: the model box and the reports list of the check host (${JSON.stringify(counts(c.list.map((t) => t.allocs)).slice(0, 4))})`);
check(stats.moved === 0 && stats.shared === 0 && c.places.length === 1, `the command list keeps its pointer and capacity (moved ${stats.moved}, shared ${stats.shared}, places ${c.places.length})`);

// The pixels: near the floor over the two jets, then the top middle, which the jets do not reach.
// A pixel is its three colour channels summed, so that the order of the channels does not matter.
// A jet sways by 6 cells, so the brightest of three points across its way counts.
const light = (px) => px[0] + px[1] + px[2];
const back = Math.round(255 * (0.02 + 0.02 + 0.05));
const shot = (points) => page.evaluate((p) => window.boinkPresented(p), points);
const jets = async () => {
  const px = await shot([0.25, 0.3, 0.35, 0.65, 0.7, 0.75].map((x) => [x, 0.92]));
  const best = (l) => l.reduce((a, b) => (light(b) > light(a) ? b : a));
  return [best(px.slice(0, 3)), best(px.slice(3))];
};
const [left, right] = await jets();
const [top] = await shot([[0.5, 0.06]]);
console.log(`pixels: left jet ${left}, right jet ${right}, top ${top}`);
check(light(left) > back + 60 && light(right) > back + 60, `the smoke of the two jets is drawn (${left}; ${right})`);
check(light(top) < back + 40, `the top middle is near the back colour (${top})`);

// A drag across the top middle paints smoke there.
const box = await page.locator('canvas').boundingBox();
const at = (x, y) => [box.x + x * box.width, box.y + y * box.height];
await page.mouse.move(...at(0.4, 0.12));
await page.mouse.down();
for (let i = 1; i <= 20; i++) {
  await page.mouse.move(...at(0.4 + 0.01 * i, 0.12));
  await more(2);
}
const [painted] = await shot([[0.58, 0.12]]);
await page.mouse.up();
console.log(`after the drag: ${painted}`);
check(light(painted) > light(top) + 60, `a drag paints smoke (${top} before, ${painted} after)`);

// A resize: the next target has a new size. The canvas is at most 800 pixels wide and at most
// the page wide: a narrower page makes it narrower.
const sized = () => page.evaluate(() => document.querySelector('canvas').width);
const wide = await sized();
await page.setViewportSize({ width: 600, height: 700 });
check(await until(async () => (await sized()) < 600, 30000), `the target follows the resize (width ${wide}, then ${await sized()})`);
await more(60);
const [after] = await jets();
check(light(after) > back + 60, `the smoke is drawn after the resize (${after})`);
check(errors.length === 0, `no page error (${errors.slice(0, 3).join('; ')})`);

await browser.close();
server.close();
console.log(fails ? `smoke: ${fails} checks failed` : 'smoke: all checks passed');
process.exit(fails ? 1 : 0);
