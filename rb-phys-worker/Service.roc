## The code of the physics service: its state is a CPU world, and each message is one batch
## of the wire format of `rb-phys`. The answer is the results of that batch. The app makes the
## service of roc-boink from these three:
##
## ```roc
## physics : Worker.Service
## physics = Worker.service(Service.name, Service.start, Service.step)
## ```
##
## A load task opens it with `Worker.open!(io, physics, Service.start_bytes(meshes))`, and
## `Sim.start(config, Port.new(Worker.port_id(port)))` uses it. One service holds one world, so
## each `Sim` needs a port of its own.
import cpu.CpuWorld
import cpu.Mesh
import phys.Wire

Service :: { world : CpuWorld, out : Wire.Writer }.{

	## The name of the service in `main.services`.
	name : Str
	name = "rb-phys"

	## The start bytes for a world with these meshes; no bytes for none.
	start_bytes : List(Mesh.Source) -> List(U8)
	start_bytes = |meshes| if (meshes.is_empty()) [] else Mesh.encode(meshes)

	## The first state from the start bytes. `Err` when the bytes hold no mesh list.
	start : List(U8) -> Try(Service, Str)
	start = |bytes|
		if bytes.is_empty() {
			Ok(Service.of([]))
		} else {
			match Mesh.decode(bytes) {
				Ok(meshes) => Ok(Service.of(meshes))
				Err(_) => Err("rb-phys: the start bytes are not a mesh list")
			}
		}

	of : List(Mesh.Source) -> Service
	of = |meshes| { world: CpuWorld.new(meshes), out: Wire.Writer.new(65536) }

	## One batch in, its results out. A broken batch gives no bytes, so `Sim` reads a lost step.
	step : Service, List(U8) -> (Service, List(U8))
	step = |s, batch| {
		{ world, out } = s
		# The host has dropped the last answer, so the list is cleared in place.
		(world2, out2) = world.run(batch, out.clear())
		answer = out2.bytes()
		({ world: world2, out: out2 }, answer)
	}
}

expect Service.start([1, 0, 0, 0]).is_err() and Service.start([]).is_ok()
expect Service.start_bytes([]) == []

# A batch that is not one gives no answer bytes, also after a good one.
expect {
	match Service.start([]) {
		Ok(s) => {
			(s1, a1) = s.step(Wire.put_batch_head([], 1, 0))
			(_, a2) = s1.step([9, 9, 9])
			!a1.is_empty() and a2.is_empty()
		}
		Err(_) => False
	}
}
