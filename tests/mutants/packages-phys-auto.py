# Mutants of the package packages/phys-auto: each edit must make an expect of it fail (or crash it).
# Run by tests/mutants.py, which reads PACKAGE and MUTANTS. An entry is (name, file, old, new);
# old must occur exactly once in the file.
PACKAGE = "packages/phys-auto"

MUTANTS = [
    ("a state hash goes to the GPU", "Choose.roc", "need.config.hash_every == 0 and Choose.reasons", "Bool.True and Choose.reasons"),
    ("the GPU takes every world its caps refuse", "Choose.roc", "and Choose.reasons(need, caps).is_empty()", "and Bool.True"),
    ("body checks are skipped", "Choose.roc", "for body in need.bodies {", "for body in [] {"),
    ("a Mac posts to the Worker", "Choose.roc", "or host == Windows\n", "or host == Windows or host == MacOs\n"),
    ("every host posts to the Worker", "Choose.roc", "posts = |host| host == Web or host == Linux or host == Windows", "posts = |host| Bool.True or host == Web"),
    ("the Worker ignores its caps", "Choose.roc", "Ok(caps) => Choose.reasons(need, caps).is_empty()", "Ok(_) => Bool.True"),
    ("a refused world runs inline", "Choose.roc", "} else if main.is_empty() {", "} else if Bool.True {"),
    ("the refusal drops its reasons", "Choose.roc", "Err(Refused(main))", "Err(Refused([]))"),
    ("the GPU is not first", "Choose.roc", "if gpu_ok and !(worker and small) {", "if Bool.False {"),
    ("the Worker is never chosen", "Choose.roc", "} else if worker {", "} else if Bool.False {"),
    ("a small world goes to the GPU too", "Choose.roc", "and !(worker and small)", "and Bool.True"),
    ("every world counts as small", "Choose.roc", "small = need.config.capacity <= Choose.worker_bodies", "small = Bool.True"),
    ("the limit of a small world is one less", "Choose.roc", "need.config.capacity <= Choose.worker_bodies", "need.config.capacity < Choose.worker_bodies"),
    ("a failed Worker open counts as open", "Auto.roc", "Ok(w) => Ok(Port.caps(w))\n\t\t\t\tErr(_) => Err(Unavailable)", "Ok(w) => Ok(Port.caps(w))\n\t\t\t\tErr(_) => Ok(Port.caps(Port.new(0)))"),
    ("a failed GPU load counts as loaded", "Auto.roc", "Ok(g) => Ok(GpuBack.caps(g))\n\t\t\t\tErr(_) => Err(Unavailable)", "Ok(g) => Ok(GpuBack.caps(g))\n\t\t\t\tErr(_) => Ok(Port.caps(Port.new(0)))"),
    ("the GPU arm reports the wrong caps", "Auto.roc", "(OnGpu, Ok(g), _) => GpuBack.caps(g)", "(OnGpu, Ok(g), _) => { ..GpuBack.caps(g), determinism: Exact }"),
    ("a Bytes word is read one word late", "Src.roc", "Bytes(b) => Wire.Bytes.u32_at(b, at)", "Bytes(b) => Wire.Bytes.u32_at(b, at + 4)"),
    ("a Mail word is read one word late", "Src.roc", "Mail(m) => m.u32_at(at)", "Mail(m) => m.u32_at(at + 4)"),
]
