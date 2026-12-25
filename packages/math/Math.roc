## `sin`, `cos`, `atan2` and `sqrt` of `F32` that give the same bits on every target. They call
## no platform libm function and use no fused multiply-add. Each one computes in `F64` with a
## fixed order of additions, multiplications and divisions, then rounds once to `F32`.
##
## | function | domain | error against the true value |
## | --- | --- | --- |
## | `sqrt` | every `F32` | correctly rounded (at most 0.5 ulp) |
## | `sin`, `cos` | `abs(x) <= 16777216` (2^24) | at most 0.501 ulp |
## | `atan2` | every pair without NaN | at most 0.501 ulp |
##
## `sin` and `cos` give NaN outside the domain, because the step between two `F32` angles there
## is 2 radians or more. `F32.to_bits` reads every NaN as `0x7FC00000`, so a hash of the words
## does not depend on the target.
##
## The guarantee is for these functions. `+`, `-`, `*` and `/` of `F32` are also the same on
## every target.
Math := {}.{

	## The square root. A negative `x` gives NaN, and `-0.0` gives `-0.0`.
	sqrt : F32 -> F32
	sqrt = |x|
		if x < 0.0 {
			F32.nan
		} else if x == 0.0 or x.is_infinite() {
			x
		} else {
			wide = x.to_f64()
			# Half the exponent and mantissa bits: a first guess within 7 percent.
			guess = F64.from_bits(F64.to_bits(wide) // 2 + 0x1FF8000000000000)
			# Four Newton steps reach the precision of F64.
			newton(wide, newton(wide, newton(wide, newton(wide, guess)))).to_f32_wrap()
		}

	## The sine of `x` radians.
	sin : F32 -> F32
	sin = |x|
		if !(in_domain(x)) {
			F32.nan
		} else if x == 0.0 {
			x
		} else {
			turn(x.to_f64(), 0)
		}

	## The cosine of `x` radians.
	cos : F32 -> F32
	cos = |x|
		if !(in_domain(x)) {
			F32.nan
		} else {
			turn(x.to_f64(), 1)
		}

	## The angle of the point `(x, y)` from the +x axis, in `-pi` to `pi`. The signs of zeros
	## and the infinities follow IEEE 754 `atan2`.
	atan2 : { x : F32, y : F32 } -> F32
	atan2 = |{ x, y }|
		if x.is_nan() or y.is_nan() {
			F32.nan
		} else {
			ax = x.abs().to_f64()
			ay = y.abs().to_f64()
			big = if (ay > ax) ay else ax
			small = if (ay > ax) ax else ay
			ratio =
				if big == 0.0 {
					0.0
				} else if x.is_infinite() and y.is_infinite() {
					1.0
				} else {
					small / big
				}
			octant = atan_unit(ratio)
			quarter = if (ay > ax) F64.from_bits(half_pi_bits) - octant else octant
			half = if (sign_set(x)) F64.from_bits(pi_bits) - quarter else quarter
			angle = half.to_f32_wrap()
			if (sign_set(y)) -angle else angle
		}
}

sign_set : F32 -> Bool
sign_set = |x| F32.to_bits(x) >= 0x80000000

# False for NaN, the infinities and every angle above 2^24.
in_domain : F32 -> Bool
in_domain = |x| x.abs() <= 16777216.0

newton : F64, F64 -> F64
newton = |x, y| 0.5 * (y + x / y)

# pi/2 in three parts: the first two have 27 bits, so their product with k < 2^24 is exact.
half_pi_1 : F64
half_pi_1 = F64.from_bits(0x3FF921FB54000000)

half_pi_2 : F64
half_pi_2 = F64.from_bits(0x3E110B4610000000)

half_pi_3 : F64
half_pi_3 = F64.from_bits(0x3C5A62633145C06E)

two_over_pi : F64
two_over_pi = F64.from_bits(0x3FE45F306DC9C883)

half_pi_bits : U64
half_pi_bits = 0x3FF921FB54442D18

pi_bits : U64
pi_bits = 0x400921FB54442D18

quarter_pi_bits : U64
quarter_pi_bits = 0x3FE921FB54442D18

# tan(pi/8), the largest argument of the atan series.
tan_eighth_pi : F64
tan_eighth_pi = F64.from_bits(0x3FDA827999FCEF32)

# sin(x + shift * pi/2): x is k quarter turns and a rest r in -pi/4 to pi/4.
turn : F64, I64 -> F32
turn = |x, shift| {
	scaled = x * two_over_pi
	k = (if (scaled < 0.0) scaled - 0.5 else scaled + 0.5).to_i64_wrap()
	count = k.to_f64()
	r = ((x - count * half_pi_1) - count * half_pi_2) - count * half_pi_3
	quadrant = ((k + shift) % 4 + 4) % 4
	value =
		if quadrant == 0 {
			sin_kernel(r)
		} else if quadrant == 1 {
			cos_kernel(r)
		} else if quadrant == 2 {
			-sin_kernel(r)
		} else {
			-cos_kernel(r)
		}
	value.to_f32_wrap()
}

# Taylor series to r^11. The first term left out is below 1e-11 of the result.
sin_kernel : F64 -> F64
sin_kernel = |r| {
	z = r * r
	p11 = -1.0 / 39916800.0
	p9 = 1.0 / 362880.0 + z * p11
	p7 = -1.0 / 5040.0 + z * p9
	p5 = 1.0 / 120.0 + z * p7
	p3 = -1.0 / 6.0 + z * p5
	r + r * z * p3
}

# Taylor series to r^12. The first term left out is below 1e-12.
cos_kernel : F64 -> F64
cos_kernel = |r| {
	z = r * r
	p12 = 1.0 / 479001600.0
	p10 = -1.0 / 3628800.0 + z * p12
	p8 = 1.0 / 40320.0 + z * p10
	p6 = -1.0 / 720.0 + z * p8
	p4 = 1.0 / 24.0 + z * p6
	p2 = -1.0 / 2.0 + z * p4
	1.0 + z * p2
}

# atan of t in 0 to 1. Above tan(pi/8), atan(t) = pi/4 + atan((t - 1) / (t + 1)).
atan_unit : F64 -> F64
atan_unit = |t|
	if t > tan_eighth_pi {
		F64.from_bits(quarter_pi_bits) + atan_series((t - 1.0) / (t + 1.0))
	} else {
		atan_series(t)
	}

# Taylor series to u^25. The first term left out is below 1e-11 of the result.
atan_series : F64 -> F64
atan_series = |u| {
	z = u * u
	p25 = 1.0 / 25.0
	p23 = -1.0 / 23.0 + z * p25
	p21 = 1.0 / 21.0 + z * p23
	p19 = -1.0 / 19.0 + z * p21
	p17 = 1.0 / 17.0 + z * p19
	p15 = -1.0 / 15.0 + z * p17
	p13 = 1.0 / 13.0 + z * p15
	p11 = -1.0 / 11.0 + z * p13
	p9 = 1.0 / 9.0 + z * p11
	p7 = -1.0 / 7.0 + z * p9
	p5 = 1.0 / 5.0 + z * p7
	p3 = -1.0 / 3.0 + z * p5
	u + u * z * p3
}

# The tests compare with the F64 functions of the builtins, which are far more exact than F32.

# The error of `got` in ulps of the F32 nearest to `want`.
ulps : F32, F64 -> F64
ulps = |got, want| {
	near = want.to_f32_wrap().abs()
	bits = F32.to_bits(near)
	step = F32.from_bits(bits + 1).to_f64() - near.to_f64()
	(got.to_f64() - want).abs() / step
}

# `count` words from `first`, `stride` apart, as F32.
sweep : U32, U32, U32 -> List(F32)
sweep = |first, stride, count| {
	var $out = List.with_capacity(count.to_u64())
	var $i = 0.U32
	while $i < count {
		$out = $out.append(F32.from_bits(first + $i * stride))
		$i = $i + 1
	}
	$out
}

# Words over the whole F32 range, both signs.
all_range : List(F32)
all_range = sweep(0, 1431311, 3000)

# Angles of both signs up to 2^24: small, a few turns, and large.
angles : List(F32)
angles = {
	positive = sweep(0x32000000, 160481, 2500)
		.concat(sweep(0x3F800000, 26711, 2500))
		.concat(sweep(0x4B000000, 6007, 1397))
	positive.concat(positive.map(|x| -x))
}

# The F32 words closest to multiples of pi/2, where the argument reduction cancels most.
near_axes : List(F32)
near_axes = {
	var $out = []
	var $k = 1.U32
	while $k < 1500 {
		near = ($k.to_f64() * F64.from_bits(half_pi_bits) * 1.0).to_f32_wrap()
		word = F32.to_bits(near)
		$out = $out.append(F32.from_bits(word - 1)).append(near).append(F32.from_bits(word + 1))
		$k = $k + 1
	}
	$out
}

points : List({ x : F32, y : F32 })
points = {
	var $out = []
	var $i = 0.U32
	while $i < 3000 {
		x = F32.from_bits(0x3A000000 + $i * 79999)
		y = F32.from_bits(0x46000000 - $i * 70001)
		sx = if ($i % 2 == 0) x else -x
		sy = if ($i % 4 < 2) y else -y
		$out = $out.append({ x: sx, y: sy }).append({ x: sy, y: sx })
		$i = $i + 1
	}
	$out
}

# sqrt gives the F32 nearest to the F64 root.
expect all_range.all(|x| F32.to_bits(Math.sqrt(x.abs())) == F32.to_bits(x.abs().to_f64().sqrt().to_f32_wrap()))

# The same on every mantissa step near 1, 2 and 4, where rounding is closest.
expect sweep(0x3F7FF000, 1, 8192).concat(sweep(0x40000000, 1, 4096)).concat(sweep(0x407FF000, 1, 8192))
	.all(|x| F32.to_bits(Math.sqrt(x)) == F32.to_bits(x.to_f64().sqrt().to_f32_wrap()))

expect F32.to_bits(Math.sqrt(-0.0)) == 0x80000000 and F32.to_bits(Math.sqrt(0.0)) == 0
expect F32.to_bits(Math.sqrt(-1.0)) == 0x7FC00000 and F32.to_bits(Math.sqrt(F32.nan)) == 0x7FC00000
expect Math.sqrt(F32.infinity) == F32.infinity and Math.sqrt(9.0) == 3.0

expect angles.all(|x| ulps(Math.sin(x), x.to_f64().sin()) <= 0.501)
expect angles.all(|x| ulps(Math.cos(x), x.to_f64().cos()) <= 0.501)
expect near_axes.all(|x| ulps(Math.sin(x), x.to_f64().sin()) <= 0.501 and ulps(Math.cos(x), x.to_f64().cos()) <= 0.501)

expect F32.to_bits(Math.sin(-0.0)) == 0x80000000 and F32.to_bits(Math.sin(0.0)) == 0
expect Math.cos(0.0) == 1.0 and Math.cos(-0.0) == 1.0
expect ulps(Math.sin(16777216.0), F64.sin(16777216.0)) <= 0.501
expect F32.to_bits(Math.sin(16777218.0)) == 0x7FC00000 and F32.to_bits(Math.cos(-16777218.0)) == 0x7FC00000
expect F32.to_bits(Math.sin(F32.infinity)) == 0x7FC00000 and F32.to_bits(Math.cos(F32.nan)) == 0x7FC00000

expect points.all(|p| ulps(Math.atan2(p), F64.atan2({ x: p.x.to_f64(), y: p.y.to_f64() })) <= 0.501)

# Every mix of zeros, ones and infinities, with their signs, gives the F64 answer.
expect {
	edge = [0.0, -0.0, 1.0, -1.0, F32.infinity, -F32.infinity]
	edge.all(
		|x|
			edge.all(
				|y|
					F32.to_bits(Math.atan2({ x, y })) == F32.to_bits(F64.atan2({ x: x.to_f64(), y: y.to_f64() }).to_f32_wrap()),
			),
	)
}

expect F32.to_bits(Math.atan2({ x: F32.nan, y: 0.0 })) == 0x7FC00000
expect F32.to_bits(Math.atan2({ x: 0.0, y: F32.nan })) == 0x7FC00000
expect F32.pi == Math.atan2({ x: -1.0, y: 0.0 })
