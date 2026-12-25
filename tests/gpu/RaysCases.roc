import rbgpu.Cpu
import rbgpu.Rg
import field.Field
import Rec

## The cases of the scene of examples/rays: a step that builds the tree and a step that refits
## it, with the boxes, the fan of rays, their hits and the markers.
RaysCases :: [].{}

emit : Str, Field.Size, U32 -> Str
emit = |name, size, step| {
	made = Cpu.start(Field.spec(size), Field.build_graph(size)) ?? crash "start"
	refit = Rg.compile(made.store, Field.refit_graph(size), Rg.cpu_limits, kernel_ids) ?? crash "compile"
	handles = made.store.handles()
	(store, first) = made.store.step(made.compiled, Field.params(made.store, Rec.new(made.cpu), size, step))
	(_, second) = store.step(refit, Field.params(store, first.cleared(), size, step + 1))
	cpu = second.executor()
	Rec.case({ name: "rays ${name}", faults: cpu.faults().len(), kernels: Field.kernels({}), buffers: Rec.filled(made.cpu, handles), frames: [first.frame(handles), second.frame(handles)], extra: "" })
}

kernel_ids : List(U32)
kernel_ids = {
	var $out = []
	var $i = 0.U32
	while $i.to_u64() < Field.kernels({}).len() {
		$out = $out.append($i)
		$i = $i + 1
	}
	$out
}

expect {
	dbg emit("60 boxes 64 rays", { boxes: 60, side: 8 }, 7)
	dbg emit("300 boxes 1024 rays", { boxes: 300, side: 32 }, 500)
	Bool.True
}
