// examples/solid in headless Chromium with WebGPU (SwiftShader), on a check build of the
// roc-boink web host. Run by tests/solid/run.sh:
//   node solid_web.mjs <roc-boink checkout> <app.wasm> <frames>
// Checks: the depth test (the green cube in front hides the middle of the larger magenta cube
// behind it, which the frame draws after it; the magenta cube shows around it; the sky in a
// corner); a yellow sphere of the stream, the cyan flag (seen from its back, lit), the red line
// and the red sprite over the 3D pass; nine indexed draws in each drawing turn (one for each
// mesh of each batch, one for the stream, one for the flag) and two other draws (the line and the
// sprites); at most 2
// allocations a turn (the model box and the reports list of the check host) and the command list
// keeps its place; after a resize of the canvas, the same depth test on the new target with its new
// depth texture; no page error. Exit 1 on a failed check.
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

// An init script: for each turn of the loop, its allocations and the indexed draws of its
// command list (op 0x0108).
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
      const t = { allocs: x.stat_allocs?.() ?? -1, draws: 0, plain: 0 };
      if (out) {
        const [at, len] = new Uint32Array(x.memory.buffer, out, 2);
        if (len) p.places.add(at);
        const w = new DataView(x.memory.buffer, at, len);
        for (let i = 4; i + 4 <= len; ) {
          const head = w.getUint32(i, true);
          let n = head >>> 16;
          if (n === 0) n = w.getUint32(i + 4, true);
          if ((head & 0xffff) === 0x0108) t.draws++;
          if ((head & 0xffff) === 0x0107) t.plain++;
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
await page.goto(url);
const text = (id) => page.evaluate((id) => document.getElementById(id)?.textContent ?? '', id);
const counts = (l) => [...l.reduce((m, v) => m.set(v, (m.get(v) ?? 0) + 1), new Map())].sort((a, b) => b[1] - a[1]);

check(await until(async () => (await page.evaluate(() => window.probe.turns)) > 120, 120000), `120 turns of warm-up (hud "${await text('hud')}", note "${await text('note')}")`);
await page.evaluate(() => window.probeStats(100));
await page.evaluate(() => Object.assign(window.probe, { on: true, list: [], places: new Set() }));
const from = await page.evaluate(() => window.probe.turns);
check(await until(async () => (await page.evaluate(() => window.probe.turns)) >= from + FRAMES, FRAMES * 100 + 30000), `${FRAMES} turns`);
const c = await page.evaluate(() => {
  window.probe.on = false;
  return { list: window.probe.list, places: [...window.probe.places] };
});
const stats = await page.evaluate(() => ({ moved: window.probeStats(26), shared: window.probeStats(27) }));
const n = c.list.length;
const drawing = c.list.filter((t) => t.draws > 0);
console.log(`${n} turns: ${drawing.length} with draws; draws per turn ${JSON.stringify(counts(c.list.map((t) => t.draws)))}`);
console.log(`allocations per turn ${JSON.stringify(counts(c.list.map((t) => t.allocs)).slice(0, 8))}; counters ${JSON.stringify(stats)}, list places ${c.places.length}`);
check(drawing.length > 0 && drawing.every((t) => t.draws === 9 && t.plain === 2), 'nine indexed draws and two other draws in each drawing turn');
check(c.list.every((t) => t.allocs >= 0 && t.allocs <= 2), `at most 2 allocations a turn: the model box and the reports list of the check host (${JSON.stringify(counts(c.list.map((t) => t.allocs)).slice(0, 4))})`);
check(stats.moved === 0 && stats.shared === 0 && c.places.length === 1, `the command list keeps its pointer and capacity (moved ${stats.moved}, shared ${stats.shared}, places ${c.places.length})`);

// The pixels: (0.5, 0.5) on the near green cube, (0.5, 0.6) and (0.575, 0.5) on the far magenta
// cube only, (0.02, 0.3) on the sky. The order of the channels (RGBA or BGRA) does not change
// these tests.
const [mid, below, side, sky] = await page.evaluate(() => window.boinkPresented([[0.5, 0.5], [0.5, 0.6], [0.575, 0.5], [0.02, 0.3]]));
console.log(`pixels: middle ${mid}, below ${below}, side ${side}, sky ${sky}`);
const green = ([a, g, b]) => g > 100 && a < 60 && b < 60;
const magenta = ([a, g, b]) => a > 100 && b > 100 && g < 60;
check(green(mid), `the near cube hides the far cube that is drawn after it (middle ${mid})`);
check(magenta(below) && magenta(side), `the far cube shows around the near one (${below}; ${side})`);
check(Math.abs(sky[1] - Math.round(0.7 * 255)) <= 3 && !green(sky) && !magenta(sky), `the sky in a corner (${sky})`);

// The stream, the flag, the line and the sprite. The bytes of a pixel are in the order of the
// canvas format, so swap them to RGB.
const bgra = await page.evaluate(() => navigator.gpu.getPreferredCanvasFormat() === 'bgra8unorm');
const rgb = ([a, g, b]) => (bgra ? [b, g, a] : [a, g, b]);
const column = [];
for (let v = 0.185; v <= 0.21; v += 1 / 600) column.push([0.5, v]);
const [ball, flag, mark, ...across] = (await page.evaluate((at) => window.boinkPresented(at), [[0.338, 0.283], [0.273, 0.396], [0.05, 0.933], ...column])).map(rgb);
console.log(`stream ${ball}, flag ${flag}, sprite ${mark}`);
check(ball[0] > 100 && ball[1] > 100 && ball[2] < 60, `a yellow sphere of the stream (${ball})`);
// Lit from its own side: 0.25 ambient plus the sun, about 0.6 of 255; unlit it would be 64.
check(flag[0] < 60 && flag[1] > 110 && flag[2] > 110, `the flag from its back, lit (${flag})`);
check(across.some(([r, g, b]) => r > 200 && g < 60 && b < 60), 'the red line');
check(mark[0] > 200 && mark[1] < 60 && mark[2] < 60, `the sprite over the 3D pass (${mark})`);

// A resize: the next target has a new size and a new depth texture; the probe holds there too.
// The canvas is at most 800 pixels wide and at most the page wide: a narrower page makes it
// narrower.
const sized = async () => (await page.evaluate(() => window.boinkPixels())).width;
const wide = await sized();
await page.setViewportSize({ width: 600, height: 700 });
check(await until(async () => (await sized()) < 600, 30000), `the target follows the resize (width ${wide}, then ${await sized()})`);
const t1 = await page.evaluate(() => window.probe.turns);
await until(async () => (await page.evaluate(() => window.probe.turns)) > t1 + 30, 30000);
const [mid2, sky2] = await page.evaluate(() => window.boinkPresented([[0.5, 0.5], [0.02, 0.3]]));
console.log(`after the resize: middle ${mid2}, sky ${sky2}`);
check(green(mid2) && !green(sky2) && !magenta(sky2), `the depth test after the resize (middle ${mid2}, sky ${sky2})`);
check(errors.length === 0, `no page error (${errors.slice(0, 3).join('; ')})`);

await browser.close();
server.close();
console.log(fails ? `solid: ${fails} checks failed` : 'solid: all checks passed');
process.exit(fails ? 1 : 0);
