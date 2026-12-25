// examples/cloth in headless Chromium with WebGPU (SwiftShader), on a check build of the
// roc-boink web host. Run by tests/cloth/run.sh:
//   node cloth_web.mjs <roc-boink checkout> <app.wasm> <frames>
// Checks: the loop runs; each frame dispatches compute and makes three indexed draws (the floor,
// the ball and the curtain); at most 2 allocations a frame (the baseline of the check host) and
// the command list keeps its place; the red curtain lights pixels of the canvas, and they change
// between two times (the wind and the ball move it); the green ball shows; no note and no page
// error. Exit 1 on a failed check.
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
  const p = (window.probe = { turns: 0, allocs: [], ops: new Set(), places: new Set(), lens: [] });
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
      }
      return out;
    };
    return { exports: { ...x, frame } };
  };
}
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const browser = await chromium.launch({ args: ['--enable-unsafe-webgpu'], env: browserEnv() });
const page = await browser.newPage({ viewport: { width: 820, height: 700 } });
const errors = [];
page.on('pageerror', (e) => errors.push(e.message));
page.on('console', (m) => (m.type() === 'error' || m.type() === 'warning') && errors.push(m.text()));
await page.addInitScript(present);
await page.addInitScript(probe);
await page.goto(`http://127.0.0.1:${server.address().port}/`);
const turns = () => page.evaluate(() => window.probe.turns);
const until = async (n, ms = 200000) => { for (const end = Date.now() + ms; Date.now() < end; ) { if ((await turns().catch(() => 0)) >= n) return true; await sleep(100); } return false; };
check(await until(360), '360 frames of warm-up');
await page.evaluate(() => { window.probeStats(100); Object.assign(window.probe, { allocs: [], ops: new Set(), places: new Set(), lens: [] }); });
const from = await turns();
const t0 = Date.now();
check(await until(from + FRAMES), `${FRAMES} frames`);
const secs = (Date.now() - t0) / 1000;
const r = await page.evaluate(() => ({ allocs: window.probe.allocs, ops: [...window.probe.ops], places: window.probe.places.size, moved: window.probeStats(26), shared: window.probeStats(27), note: document.getElementById('note')?.textContent ?? '' }));
// The pixels of the canvas in RGB: the red curtain, the green ball.
const shot = () => page.evaluate(async () => {
  const { hex } = await window.boinkPixels();
  const bytes = Uint8Array.from(hex.match(/../g), (x) => parseInt(x, 16));
  const [red, blue] = navigator.gpu.getPreferredCanvasFormat() === 'bgra8unorm' ? [2, 0] : [0, 2];
  const cloth = [];
  let n = 0;
  let green = 0;
  for (let i = 0; i < bytes.length; i += 4) {
    const [r, g, b] = [bytes[i + red], bytes[i + 1], bytes[i + blue]];
    const is = r > 60 && g < 0.45 * r && b < 0.45 * r;
    cloth.push(is);
    if (is) n++;
    if (g > 100 && r < 0.6 * g && b < 0.6 * g) green++;
  }
  return { cloth, n, green };
});
const first = await shot();
let changed = 0;
let green = first.green;
// The ball is behind the curtain for part of its swing, so look a few times.
for (let k = 0; k < 8 && (changed <= 500 || green <= 200); k++) {
  const t1 = await turns();
  await until(t1 + 30);
  const next = await shot();
  changed = Math.max(changed, first.cloth.reduce((n, v, i) => n + (v !== next.cloth[i] ? 1 : 0), 0));
  green = Math.max(green, next.green);
}
const counts = [...r.allocs.reduce((m, v) => m.set(v, (m.get(v) ?? 0) + 1), new Map())];
console.log(`${r.allocs.length} frames in ${secs.toFixed(1)} s; allocations per frame ${JSON.stringify(counts)}; record ops ${r.ops.length}`);
const draws = (o) => o.split(' ').filter((x) => x === '108').length;
check(r.ops.length > 0 && r.ops.every((o) => o.split(' ').includes('205') && draws(o) === 3), `each frame dispatches and makes three indexed draws (${r.ops[0]?.slice(0, 120)})`);
check(r.allocs.every((v) => v >= 0 && v <= 2), `at most 2 allocations a frame (${JSON.stringify(counts)})`);
check(r.moved === 0 && r.shared === 0 && r.places === 1, `the command list keeps its pointer and capacity (moved ${r.moved}, shared ${r.shared}, places ${r.places})`);
check(first.n > 5000, `the curtain is drawn (${first.n} red pixels)`);
check(changed > 500, `the curtain moves (${changed} pixels change)`);
check(green > 200, `the ball shows (${green} green pixels)`);
check(r.note === '', `no note ("${r.note}")`);
check(errors.length === 0, `no page error (${errors.slice(0, 3).join('; ')})`);

await browser.close();
server.close();
console.log(fails ? `cloth: ${fails} checks failed` : 'cloth: all checks passed');
process.exit(fails ? 1 : 0);
