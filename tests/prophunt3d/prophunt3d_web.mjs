// examples/prophunt3d in headless Chromium with WebGPU (SwiftShader), on a check build of the
// roc-boink web host. Run by tests/prophunt3d/run.sh:
//   node prophunt3d_web.mjs <roc-boink checkout> <app.wasm> <local|lockstep|server|nogpu> <turns>
// Each run is a fresh page: it picks its mode with its button (nogpu picks Local), then (with WebGPU) checks the depth
// probe at the start (the near lamp hides the middle of the larger divider behind it, which the
// frame draws after it; the divider shows beside it; the sky in a corner). It asks for the
// pointer lock with a click on the canvas, waits for the warm-up, then plays a key and mouse
// script (walk, look, jump, fire, camera toggle) during <turns> turns of the frame loop. The look
// is raw motion under the lock in the local run, and a drag with the secondary button in the
// nogpu run, which asks for no lock.
// Checks of every run: steps ran, no result is lost, the hunter shot and looked, a turn posts
// at most once for each step and world, the command list keeps its place, no page error, the
// effects world steps with mirrors, and at most 2 allocations a turn (the model box and the
// reports list of the check host), also in a turn of more steps. A turn of the server run that
// brings a snapshot allocates once more. With WebGPU: the effects world runs on the GPU and the
// curtains are drawn. lockstep: the state hashes of the two peers are equal in every step.
// server: snapshots come, the client corrects, the server gets the shots. nogpu: no draw, the
// effects world runs on the CPU.
// Exit 1 on a failed check.
import http from 'node:http';
import { readFileSync } from 'node:fs';
import path from 'node:path';

const [boink, wasm] = process.argv.slice(2, 4).map((f) => path.resolve(f));
const RUN = process.argv[4] ?? 'local';
const MODE = RUN === 'nogpu' ? 'local' : RUN;
const TURNS = Number(process.argv[5] ?? 1200);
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

// An init script: for each turn of the loop, its allocations, and the indexed draws and posts of
// its command list (ops 0x0108 and 0x0601). `curtain` counts the indexed draws of a curtain mesh:
// their index count is that of a sheet of 24 by 24 vertices, which no other mesh of the frame has.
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
      const t = { allocs: x.stat_allocs?.() ?? -1, draws: 0, curtain: 0, posts: 0, dispatches: 0, moved: m - p.moved, bytes: 0 };
      p.moved = m;
      if (out) {
        const [at, len] = new Uint32Array(x.memory.buffer, out, 2);
        t.bytes = len;
        if (len) p.places.add(at);
        const w = new DataView(x.memory.buffer, at, len);
        for (let i = 4; i + 4 <= len; ) {
          const head = w.getUint32(i, true);
          let n = head >>> 16;
          if (n === 0) n = w.getUint32(i + 4, true);
          const op = head & 0xffff;
          if (op === 0x0108) {
            t.draws++;
            if (w.getUint32(i + 4, true) === 23 * 23 * 6) t.curtain++;
          }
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
page.on('console', (m) => (m.type() === 'error' || /CommandInvalid|PassInvalid|ServiceLost/.test(m.text())) && errors.push(m.text()));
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

// The depth probe, before the hunter moves or looks: at the start the camera looks along +z at
// the green lamp, with the magenta divider behind it.
check(await until(async () => (await hud()).steps > 60, 120000), `60 steps (${await text('hud')}, note "${await text('note')}")`);
if (RUN !== 'nogpu') {
  await sleep(300);
  const [mid, left, right, sky] = await page.evaluate(() => window.boinkPresented([[0.5, 0.5], [0.4, 0.5], [0.6, 0.5], [0.02, 0.3]]));
  console.log(`pixels: middle ${mid}, left ${left}, right ${right}, sky ${sky}`);
  const green = ([a, g, b]) => g > 100 && a < 60 && b < 60;
  const magenta = ([a, g, b]) => a > 100 && b > 100 && g < 60;
  check(green(mid), `the near lamp hides the divider that is drawn after it (middle ${mid})`);
  check(magenta(left) && magenta(right), `the divider shows beside the lamp (${left}; ${right})`);
  check(Math.abs(sky[1] - Math.round(0.7 * 255)) <= 3 && !green(sky) && !magenta(sky), `the sky in a corner (${sky})`);
}

// A weak sanity check of the pixels at the start, before the hunter is pushed: some point of a grid
// over one of a few frames is the dark red of a curtain (the props are brown, the hit marker is
// brighter). The number of such points changes much between runs on SwiftShader (4 to 19 in CI),
// so the check of the curtain draws is the one on the command lists, after the turns.
if (RUN !== 'nogpu') {
  check(await until(async () => (await hud()).curtains === 1, 120000), 'the curtains load');
  const grid = [];
  for (let y = 0; y < 45; y++) for (let x = 0; x < 60; x++) grid.push([(x + 0.5) / 60, (y + 0.5) / 45]);
  let red = 0;
  for (let k = 0; k < 10 && red === 0; k++) {
    await sleep(500);
    const px = await page.evaluate((p) => window.boinkPresented(p), grid);
    red = px.filter(([r, g, b]) => r > 80 && r < 170 && g < r / 2 && b < r / 2).length;
  }
  check(red > 0, `a curtain shows in the pixels (${red} of ${grid.length} points dark red)`);
}

// The pointer lock: a click on the canvas asks for it (the click also fires once).
const box = await page.$eval('canvas', (c) => {
  const r = c.getBoundingClientRect();
  return { x: r.left, y: r.top, w: r.width, h: r.height };
});
const cx = box.x + box.w / 2;
const cy = box.y + box.h / 2;
// The nogpu run keeps the mouse free, so it looks with the drag of the secondary button.
if (RUN !== 'nogpu') await page.mouse.click(cx, cy);
await sleep(200);
const locked = await page.evaluate(() => document.pointerLockElement !== null);
console.log(`pointer lock: ${locked ? 'held' : 'not held (the look drags with the secondary button)'}`);
if (RUN !== 'nogpu') check(locked, 'a click on the canvas takes the pointer lock');

// Warm-up: the props settle. One drag before the count: the first pointer press on the page
// allocates once more in its turn (seen in the nogpu run, 3 in 1 of 934 turns).
if (!locked) {
  await page.mouse.move(cx, cy);
  await page.mouse.down({ button: 'right' });
  await page.mouse.move(cx + 10, cy, { steps: 2 });
  await page.mouse.up({ button: 'right' });
}
// The GPU effects world and the curtains load in a task: the CPU world runs until then.
const loaded = async () => {
  const h = await hud();
  return h.steps > 240 && (RUN === 'nogpu' || (h.fxgpu === 1 && h.curtains === 1 && h.fxsteps > 60));
};
check(await until(loaded, 120000), `240 steps of warm-up, the effects world and the curtains loaded (${await text('hud')})`);
await page.evaluate(() => window.probeStats(100));
const before = await hud();
const t0 = Date.now();
await page.evaluate(() => Object.assign(window.probe, { on: true, list: [], places: new Set() }));
const from = await page.evaluate(() => window.probe.turns);

// The key and mouse script, in a loop until the turns are done.
let playing = true;
const script = (async () => {
  const hold = async (keys, ms) => {
    for (const k of keys) await page.keyboard.down(k);
    await sleep(ms);
    for (const k of keys) await page.keyboard.up(k);
  };
  // A look of `dx`, `dy` CSS pixels in 10 moves. Under the lock headless Chromium gives the moves
  // of page.mouse no raw motion, so the moves are events with `movementX` and `movementY` (as
  // tests/e2e/controls_web.mjs of roc-boink does it).
  const look = async (dx, dy) => {
    if (locked) {
      for (let k = 0; k < 10; k++) {
        await page.evaluate(([mx, my]) => window.dispatchEvent(new PointerEvent('pointermove', { isPrimary: true, pointerType: 'mouse', movementX: mx, movementY: my })), [dx / 10, dy / 10]);
        await sleep(16);
      }
      return;
    }
    await page.mouse.move(cx, cy);
    await page.mouse.down({ button: 'right' });
    await page.mouse.move(cx + dx, cy + dy, { steps: 10 });
    await page.mouse.up({ button: 'right' });
    await page.mouse.move(cx, cy);
  };
  while (playing) {
    await hold(['KeyW', 'KeyF'], 800);
    await look(120, 20);
    await hold(['KeyD', 'KeyF'], 600);
    await page.keyboard.press('Space');
    await look(-200, -30);
    await hold(['KeyS'], 500);
    await page.keyboard.press('KeyV');
    await hold(['KeyA', 'KeyF'], 600);
    await look(80, 10);
    await page.keyboard.press('KeyV');
    await hold(['KeyW', 'KeyF'], 400);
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
const drawing = c.list.filter((t) => t.draws > 0);
const two = c.list.filter((t) => t.allocs >= 0 && t.allocs <= 2).length;
// The world posts once a step: a turn with more posts ran more than one step.
const worlds = MODE === 'local' ? 1 : 2;
const multi = c.list.filter((t) => t.posts > worlds).length;
const delta = (k) => after[k] - before[k];
console.log(`hud before ${JSON.stringify(before)}`);
console.log(`hud after ${JSON.stringify(after)}`);
console.log(`note "${await text('note')}"`);
console.log(`${n} turns in ${secs.toFixed(1)} s: ${drawing.length} with draws; draws per turn ${JSON.stringify(counts(c.list.map((t) => t.draws)))}; posts per turn ${JSON.stringify(counts(c.list.map((t) => t.posts)))}`);
console.log(`allocations per turn ${JSON.stringify(counts(c.list.map((t) => t.allocs)).slice(0, 12))}, mean ${(c.list.reduce((s, t) => s + t.allocs, 0) / n).toFixed(2)}, turns with at most 2: ${two} of ${n}`);
const odd = c.list.map((t, i) => ({ i, ...t })).filter((t) => t.allocs > 2);
console.log(`turns with more than 2 allocations (turn: allocs/posts/draws): ${odd.slice(0, 16).map((t) => `${t.i}:${t.allocs}/${t.posts}/${t.draws}`).join(' ')}`);
console.log(`command list bytes: peak ${Math.max(0, ...c.list.map((t) => t.bytes))} of ${n} turns`);
console.log(`counters ${JSON.stringify(stats)}, list places ${c.places.length}, workers ${workers}, turns of more steps ${multi}`);
console.log(`RESULT ${JSON.stringify({ run: RUN, turns: n, steps: delta('steps'), allocs: counts(c.list.map((t) => t.allocs)).slice(0, 6), two, multi, drawing: drawing.length, moved: c.list.filter((t) => t.moved > 0).length, holds: delta('holds'), lost: after.lost, errors: errors.length, shots: delta('shots'), found: delta('found'), wrong: delta('wrong'), looks: delta('looks'), contacts: after.contacts, locked, compared: delta('compared'), different: after.different, netholds: delta('netholds'), serverfound: delta('serverfound'), snapshots: delta('snapshots'), corrections: delta('corrections'), errmm: after.errmm, hidererrmm: after.hidererrmm, lateinputs: after.lateinputs, fxgpu: after.fxgpu, fxsteps: delta('fxsteps'), mirrors: after.mirrors, bursts: delta('bursts'), sparks: delta('sparks'), curtains: after.curtains })}`);

check(after.mode === { local: 1, lockstep: 2, server: 3 }[MODE], `the mode is ${MODE} (${after.mode})`);
check(delta('steps') > TURNS / 3, `steps ran (${delta('steps')})`);
check(after.lost === 0, `no lost result (${after.lost})`);
check(delta('shots') > 0, `the hunter shot (${delta('shots')}, found ${delta('found')}, wrong ${delta('wrong')})`);
check(delta('looks') > 0, `the hunter looked with the mouse (${delta('looks')} steps, ${locked ? 'under the pointer lock' : 'with the secondary button'})`);
check(c.list.every((t) => t.posts <= 4 * worlds), 'at most one post a step for each world in a turn');
const moved = c.list.filter((t) => t.moved > 0).length;
check(stats.shared === 0 && moved === 0 && c.places.length === 1, `the command list stays in its place, also in a turn of more steps (moved in ${moved} turns; shared ${stats.shared}, places ${c.places.length})`);
check(workers >= 2, `two Web Workers ran (${workers})`);
check(errors.length === 0, `no page error (${errors.slice(0, 3).join('; ')})`);
check(delta('fxsteps') > 0 && after.mirrors > 0, `the effects world steps, with mirrors (${delta('fxsteps')} steps, ${after.mirrors} mirrors, ${delta('bursts')} bursts, ${delta('sparks')} sparks)`);
if (RUN === 'nogpu') check(after.fxgpu === 0 && after.curtains === 0, `with no WebGPU the effects world runs on the CPU and there are no curtains (fxgpu ${after.fxgpu})`);
else check(after.fxgpu === 1 && after.curtains === 1 && c.list.some((t) => t.dispatches > 0), `the effects world and the curtains run on the GPU (fxgpu ${after.fxgpu}, curtains ${after.curtains})`);
const base = 'the model box and the reports list of the check host';
if (MODE === 'server') {
  // A snapshot turn allocates the snapshot bytes once.
  const over = c.list.filter((t) => t.allocs > 2);
  check(over.length <= delta('snapshots') && over.every((t) => t.allocs === 3), `a turn allocates at most 2 times (${base}), a snapshot turn once more (${over.length} turns of 3, ${delta('snapshots')} snapshots; ${JSON.stringify(counts(c.list.map((t) => t.allocs)).slice(0, 4))})`);
  check(delta('snapshots') > 0 && delta('corrections') > 0, `snapshots came and the client corrected (${delta('snapshots')} snapshots, ${delta('corrections')} corrections)`);
  check(delta('servershots') > 0, `the server got the shots (${delta('servershots')})`);
} else {
  check(two === n, `every turn allocates at most 2 times, also a turn of more steps: ${base} (${two} of ${n}; ${JSON.stringify(counts(c.list.map((t) => t.allocs)).slice(0, 4))})`);
}
if (MODE === 'lockstep') check(delta('compared') > TURNS / 3 && after.different === 0, `the hashes of the two peers are equal in every step (compared ${delta('compared')}, different ${after.different})`);
if (RUN === 'nogpu') check(drawing.length === 0 && /no GPU/.test(await text('note')), `with no WebGPU nothing is drawn and the note says so (${drawing.length} drawing turns)`);
else check(drawing.length > TURNS / 4 && drawing.every((t) => t.draws === 9 || t.draws === 10), `9 indexed draws in each drawing turn (room, props, marker, debris, two curtains), 10 in third person (${JSON.stringify(counts(drawing.map((t) => t.draws)))})`);
if (RUN !== 'nogpu') check(drawing.length > 0 && drawing.every((t) => t.curtain === 2), `both curtains are drawn in each drawing turn (${JSON.stringify(counts(drawing.map((t) => t.curtain)))} curtain draws per turn)`);

await browser.close();
server.close();
console.log(fails ? `prophunt3d ${RUN}: ${fails} checks failed` : `prophunt3d ${RUN}: all checks passed`);
process.exit(fails ? 1 : 0);
