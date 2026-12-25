import core.Encoder
import core.GpuDevice
import rbgpu.Rg
import rbdraw.Pen
import fx.Particles
import Rec

## The cases of rb-particles. The commands are the words of `core.Encoder`, which run.mjs
## decodes as the hosts do; the buffers are those of the same calls on the CPU executor. Then
## run.mjs draws the last particle buffer and reads pixels.
ParticlesCases :: [].{}

spray : U32, F32, F32, U32 -> Particles.Burst
spray = |count, x, y, seed| { x, y, angle: -1.57, spread: 1.2, speed_min: 20, speed_max: 90, ttl_min: 0.6, ttl_max: 3, sprite: Pen.sprite_of({ cell: 0, size: 4 }), count, seed }

# The same calls on any pen.
drive = |fx0, pen0, steps, per_step| {
	var $fx = fx0
	var $pen = pen0
	var $i = 0.U32
	while $i < steps {
		(f1, p1) = $fx.emit($pen, spray(per_step, 50 + $i.to_f32(), 55, $i))
		x = 20 + 3 * $i.to_f32()
		f2 = f1.clear_mirrors().mirror_at({ x, y: 80, r: 8, vx: 90, vy: 0 }).mirror_at({ x: 60, y: 40, r: 12, vx: 0, vy: 0 })
		(f3, p2) = f2.step(p1, 0.0166667)
		$fx = f3
		$pen = p2
		$i = $i + 1
	}
	($fx, $pen)
}

case : Str, Particles.Config, U32, U32 -> Str
case = |name, cfg, steps, per_step| {
	spec = Particles.spec(cfg)
	graph = Particles.graph(cfg)
	sizes = Rg.layout(spec) ?? crash "layout"
	made = sizes.map_with_index(
		|len, i| {
			id = i + 1
			buf : GpuDevice.Buffer
			buf = { id, len }
			{ buf, id }
		},
	)
	store = Rg.from_buffers(spec, made) ?? crash "buffers"
	pipes = graph.kernels.map_with_index(
		|_, i| {
			p : Encoder.Pipeline
			p = { id: i + 1 }
			p
		},
	)
	compiled = Rg.compile(store, graph, Rg.default_limits, pipes) ?? crash "compile"
	a = made.get(0) ?? crash "a"
	b = made.get(1) ?? crash "b"
	gpu = Particles.from(cfg, store, compiled, { a, b })
	(fx, enc) = drive(gpu, Encoder.new({}), steps, per_step)
	draw = fx.draw(Encoder.new({}), { target: 1, pipeline: 1, a: a.id, b: b.id })
	cpu0 = Particles.on_cpu(cfg) ?? crash "on_cpu"
	(_, cpu) = drive(cpu0.fx, cpu0.cpu, steps, per_step)
	ids = made.map(|m| m.id)
	buffers = sizes.map_with_index(|len, i| "{\"id\":${(i + 1).to_str()},\"size\":${len.to_str()}}")
	frame = "{\"list\":\"${Rec.hex(enc.bytes())}\",\"expect\":${Rec.contents(cpu, ids)}}"
	extra = ",\"capacity\":${cfg.capacity.to_str()},\"draw\":\"${Rec.hex(draw.bytes())}\",\"drawSource\":\"${Rec.esc(Particles.source)}\""
	Rec.case({ name: "rb-particles ${name}", faults: cpu.faults().len(), kernels: graph.kernels, buffers, frames: [frame], extra })
}

plain : Particles.Config
plain = { ..Particles.config(256), bounds: { width: 100, height: 100 }, gravity: { x: 5, y: 60 }, drag: 0.4, radius: 1 }

expect {
	dbg case("plain", plain, 1, 40)
	dbg case("plain ring wrap", plain, 30, 25)
	dbg case("contacts", { ..plain, collide: Bool.True, radius: 2 }, 3, 60)
	dbg case("contacts 20 steps", { ..plain, capacity: 128, collide: Bool.True, radius: 2 }, 20, 6)
	Bool.True
}
