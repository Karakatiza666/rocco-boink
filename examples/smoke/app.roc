app [Model, main] {
	core: "../../.tmp/roc-boink/packages/core/main.roc",
	draw: "../../packages/draw/main.roc",
	fluid: "../../packages/fluid/main.roc",
	html: "../../.tmp/roc-boink/packages/html/main.roc",
	math: "../../packages/math/main.roc",
	pf: platform "../../.tmp/roc-boink/platforms/web/main.roc",
}

import core.App
import core.Ctx
import core.Encoder
import core.Frame
import core.Gpu
import core.GpuDevice
import core.Io
import core.Lens
import core.Render
import core.View
import html.Html exposing [attr, el, text_of]
import draw.Field
import fluid.Smoke
import math.Math

# Smoke in a box, on a grid of 320 by 240 cells that lives on the GPU: two jets rise from the
# floor, and a drag of the pointer pushes the smoke and paints it (fluid `Smoke`, drawn by
# draw `Field`).

cols : U32
cols = 320

rows : U32
rows = 240

config : Smoke.Config
config = { ..Smoke.config(cols, rows), iterations: 30, drag: 0.4, fade: 0.5 }

step_dt : F32
step_dt = 0.016666668

Fx : Smoke(GpuDevice.Buffer, Encoder.Pipeline)

Scene : { target : U64, pipeline : U64, a : U64, b : U64, view : GpuDevice.Buffer }

# `held`: the pointer was down in the last frame, at (x, y) in cells.
Play : { list : Encoder, sim : [Loading, On({ fx : Fx, scene : Scene })], held : Bool, x : F32, y : F32, tick : U32 }

Model : { play : Play, note : Str }

frame_spec : Frame.Spec
frame_spec = { surface: "board", at: "play", labels: ["tick"], ui_every_ns: 250000000 }

main = App.{ init!, view, game: Frame.loop(frame_spec, Lens.new(|m| m.play, |m, f| { ..m, play: f(m.play) }), frame_step, out) }

init! : Str, Ctx(Model) => Model
init! = |_flags, ctx| {
	ctx.run!(|io| run!(io))
	{
		play: { list: Encoder.new({}), sim: Loading, held: Bool.False, x: 0, y: 0, tick: 0 },
		note: "",
	}
}

# The size of a jet and of a drag, in cells, follows the grid.
k : F32
k = rows.to_f32() / 96

# A jet at the floor that sways.
jet : F32, F32, F32, F32, F32 -> Smoke.Splat
jet = |x, sway, r, g, b| { x: x + 6 * k * sway, y: rows.to_f32() - 6 * k, radius: 6 * k, vx: 0.6 * k * sway, vy: -3 * k, r, g, b }

# A drag pushes by the move of the pointer (cells per second) and paints.
drag : F32, F32, F32, F32 -> Smoke.Splat
drag = |x, y, from_x, from_y| { x, y, radius: 7 * k, vx: (x - from_x) / step_dt, vy: (y - from_y) / step_dt, r: 0.2, g: 0.25, b: 0.3 }

frame_step : Play, Frame.Input -> Play
frame_step = |play, input| {
	{ list, sim, held, x, y, tick } = play
	down = input.controls.button_down(Primary)
	at = input.controls.pointer()
	cx = at.x * cols.to_f32() / input.surface.width.max(1).to_f32()
	cy = at.y * rows.to_f32() / input.surface.height.max(1).to_f32()
	empty = list.reset()
	match sim {
		Loading => { list: empty, sim: Loading, held: down, x: cx, y: cy, tick: tick + 1 }
		On(on) => {
			{ fx, scene } = on
			sway = Math.sin(0.02 * tick.to_f32())
			(fx1, l1) = fx.splat(empty, jet(0.3 * cols.to_f32(), sway, 0.36, 0.14, 0.02))
			(fx2, l2) = fx1.splat(l1, jet(0.7 * cols.to_f32(), 0 - sway, 0.02, 0.17, 0.36))
			(fx3, l3) = if (down) fx2.splat(l2, drag(cx, cy, if (held) x else cx, if (held) y else cy)) else (fx2, l2)
			(stepped, p1) = fx3.step(l3, step_dt)
			viewed = Field.view(p1, scene.view, { cols, rows, gain: 1, back: { r: 0.02, g: 0.02, b: 0.05 } })
			group = match stepped.side() {
				A => scene.a
				B => scene.b
			}
			p2 = Field.draw(viewed, { target: scene.target, pipeline: scene.pipeline, group })
			{ list: p2, sim: On({ fx: stepped, scene }), held: down, x: cx, y: cy, tick: tick + 1 }
		}
	}
}

out : Play -> Frame.Out
out = |play| {
	commands: play.list.bytes(),
	changed: 1,
	run: Continue,
	on_arrival: Bool.False,
}

# The GPU objects, then a new target at each resize.
scene! : Io(Model) => Try({}, GpuDevice.Error)
scene! = |io| {
	device = GpuDevice.open!(io)?
	render = Render.on(device)
	var $surface = device.target!("board")?
	sim = match Smoke.new!(device, Gpu.on(device), config, |b| b.id) {
		Ok(made) => made
		Err(Failed(e)) => return Err(e)
		Err(Refused(_)) => {
			io.write!(|m| { ..m, note: "smoke refused" })
			return Ok({})
		}
	}
	view_buffer = device.buffer!({ size: Field.view_bytes, usage: [Uniform], owner: App })?
	pipeline = render.pipeline!(Field.shape(Screen))?
	buffers = sim.buffers()
	group_a = render.bind_group!(pipeline, 0, [Buf(view_buffer, 0, 0), Buf(buffers.a.buf, 0, 0)])?
	group_b = render.bind_group!(pipeline, 0, [Buf(view_buffer, 0, 0), Buf(buffers.b.buf, 0, 0)])?
	scene = { target: $surface.id, pipeline: pipeline.id, a: group_a.id, b: group_b.id, view: view_buffer }
	io.write!(|m| { ..m, play: { ..m.play, sim: On({ fx: sim, scene }) } })
	while Bool.True {
		$surface = device.resized!($surface)?
		target = $surface.id
		io.write!(|m| { ..m, play: retarget(m.play, target) })
	}
}

retarget : Play, U64 -> Play
retarget = |play, target| {
	{ list, sim, held, x, y, tick } = play
	next = match sim {
		Loading => Loading
		On(on) => On({ fx: on.fx, scene: { ..on.scene, target } })
	}
	{ list, sim: next, held, x, y, tick }
}

run! : Io(Model) => Try({}, [Canceled])
run! = |io|
	match scene!(io) {
		Ok({}) => Ok({})
		Err(Canceled) => Err(Canceled)
		Err(e) => {
			io.write!(|m| { ..m, note: GpuDevice.message(e) })
			Ok({})
		}
	}

view : View(Model)
view =
	el(
		"main",
		[],
		[
			el("canvas", [attr("data-gpu", "board"), attr("tabindex", "0"), attr("style", "width: 100%; max-width: 800px; height: 600px; display: block; touch-action: none")], []),
			el("p", [attr("id", "hud")], [Html.scope("play.tick", text_of(|m| "tick ${m.play.tick.to_str()}"))]),
			el("p", [attr("id", "note")], [Html.scope("note", text_of(|m| m.note))]),
		],
	)
