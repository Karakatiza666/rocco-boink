// Runs the wasm32 determinism program and writes its words, one hex line each (run.sh).
import { readFileSync, writeSync } from "node:fs";

let memory;
let out = "";
const env = {
  js_emit: (word) => {
    out += BigInt.asUintN(64, word).toString(16).padStart(16, "0") + "\n";
  },
  js_fail: (ptr, len) => {
    writeSync(2, new TextDecoder().decode(new Uint8Array(memory.buffer, ptr >>> 0, len >>> 0)) + "\n");
    process.exit(3);
  },
};
const { instance } = await WebAssembly.instantiate(readFileSync(process.argv[2]), { env });
memory = instance.exports.memory;
instance.exports.det_run(0);
writeSync(1, out);
