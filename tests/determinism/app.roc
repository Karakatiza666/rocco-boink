app [main!] {
	cpu: "../../packages/phys-cpu/main.roc",
	math: "../../packages/math/main.roc",
	pf: platform "platform/main.roc",
	roc: "nightly-2026-12-16-0107675",
}

import pf.Out
import cpu.Golden
import math.Golden as MathGolden

## Words, in order: the math results, the hashes of the small scene, those of the large one.
main! : U32 => {}
main! = |seed| {
	inputs = MathGolden.inputs.map(|w| w.plus_wrap(seed))
	for w in MathGolden.words(inputs) {
		Out.emit!(w.to_u64())
	}
	for h in Golden.hashes(Golden.small, seed) {
		Out.emit!(h)
	}
	for h in Golden.hashes(Golden.large, seed) {
		Out.emit!(h)
	}
}
