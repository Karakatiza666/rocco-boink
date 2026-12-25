# Mutants of the package packages/phys-worker: each edit must make an expect of it fail (or crash it).
# Run by tests/mutants.py, which reads PACKAGE and MUTANTS. An entry is (name, file, old, new);
# old must occur exactly once in the file.
PACKAGE = "packages/phys-worker"

MUTANTS = [
    ("the mail of every port is read", "Port.roc", "if r.tag == id {", "if Bool.True {"),
    ("the mail of the other ports is read", "Port.roc", "if r.tag == id {", "if r.tag != id {"),
    ("the post goes to another port", "Port.roc", "pen.post(port.id, step, batch)", "pen.post(0, step, batch)"),
    ("the stamp is not the step", "Port.roc", "pen.post(port.id, step, batch)", "pen.post(port.id, step + 1, batch)"),
    ("the batch is not posted", "Port.roc", "pen.post(port.id, step, batch)", "pen.post(port.id, step, [])"),
    ("a lost answer reads as done", "Port.roc", "status: r.status,", "status: 200,"),
    ("the arrival loses its stamp", "Port.roc", "stamp: r.stamp,", "stamp: 0,"),
    ("the arrival loses its offset", "Port.roc", "at: r.at,", "at: 0,"),
    ("the arrival loses its length", "Port.roc", "len: r.len }", "len: 0 }"),
    ("the service forgets its world", "Service.roc", "({ world: world2, out: out2 }, answer)", "({ world, out: out2 }, answer)"),
    ("the answers pile up", "Service.roc", "world.run(batch, out.clear())", "world.run(batch, out)"),
    ("the meshes of the start are dropped", "Service.roc", "Ok(meshes) => Ok(Service.of(meshes))", "Ok(_) => Ok(Service.of([]))"),
    ("bad start bytes are accepted", "Service.roc", 'Err(_) => Err("phys: the start bytes are not a mesh list")', "Err(_) => Ok(Service.of([]))"),
    ("the start bytes hold no mesh", "Service.roc", "else Mesh.encode(meshes)", "else []"),
]
