# Mutants of the package rocco-math: each edit must make an expect of it fail (or crash it).
# Run by tests/mutants.py, which reads PACKAGE and MUTANTS. An entry is (name, file, old, new);
# old must occur exactly once in the file.
PACKAGE = "rocco-math"

MUTANTS = [
    # Math.roc
    ("sqrt with two Newton steps", "Math.roc", "newton(wide, newton(wide, newton(wide, newton(wide, guess)))).to_f32_wrap()", "newton(wide, newton(wide, guess)).to_f32_wrap()"),
    ("sqrt of a negative is zero", "Math.roc", "if x < 0.0 {\n\t\t\tF32.nan", "if x < 0.0 {\n\t\t\t0.0"),
    ("sqrt drops the sign of zero", "Math.roc", "} else if x == 0.0 or x.is_infinite() {\n\t\t\tx\n", "} else if x == 0.0 {\n\t\t\t0.0\n\t\t} else if x.is_infinite() {\n\t\t\tx\n"),
    ("sin drops the sign of zero", "Math.roc", "} else if x == 0.0 {\n\t\t\tx\n\t\t} else {\n\t\t\tturn", "} else if x == 0.0 {\n\t\t\t0.0\n\t\t} else {\n\t\t\tturn"),
    ("cos is sin", "Math.roc", "turn(x.to_f64(), 1)", "turn(x.to_f64(), 0)"),
    ("domain is 2^20", "Math.roc", "x.abs() <= 16777216.0", "x.abs() <= 1048576.0"),
    ("domain is 2^26", "Math.roc", "x.abs() <= 16777216.0", "x.abs() <= 67108864.0"),
    ("pi/2 without its third part", "Math.roc", "- count * half_pi_3", ""),
    ("pi/2 without its second part", "Math.roc", "- count * half_pi_2)", ")"),
    ("k truncates", "Math.roc", "(if (scaled < 0.0) scaled - 0.5 else scaled + 0.5)", "scaled"),
    ("quadrant 2 keeps the sign", "Math.roc", "-sin_kernel(r)\n", "sin_kernel(r)\n"),
    ("quadrant 3 keeps the sign", "Math.roc", "-cos_kernel(r)\n", "cos_kernel(r)\n"),
    ("sin series without r^9", "Math.roc", "p9 = 1.0 / 362880.0 + z * p11", "p9 = z * p11"),
    ("sin series wrong r^7", "Math.roc", "p7 = -1.0 / 5040.0 + z * p9", "p7 = -1.0 / 5000.0 + z * p9"),
    ("cos series without r^10", "Math.roc", "p10 = -1.0 / 3628800.0 + z * p12", "p10 = z * p12"),
    ("cos series wrong r^8", "Math.roc", "p8 = 1.0 / 40320.0 + z * p10", "p8 = 1.0 / 40000.0 + z * p10"),
    ("atan series without u^17", "Math.roc", "p17 = 1.0 / 17.0 + z * p19", "p17 = z * p19"),
    ("atan never reduces", "Math.roc", "if t > tan_eighth_pi {", "if t > 2.0 {"),
    ("atan2 both infinite", "Math.roc", "} else if x.is_infinite() and y.is_infinite() {\n\t\t\t\t\t1.0", "} else if x.is_infinite() and y.is_infinite() {\n\t\t\t\t\t0.0"),
    ("atan2 ignores the sign of a zero x", "Math.roc", "if (sign_set(x)) F64", "if (x < 0.0) F64"),
    ("atan2 ignores the sign of a zero y", "Math.roc", "if (sign_set(y)) -angle", "if (y < 0.0) -angle"),
    ("atan2 NaN y passes", "Math.roc", "if x.is_nan() or y.is_nan() {", "if x.is_nan() {"),
    # Vec2.roc
    ("Vec2 sub adds y", "Vec2.roc", "y: a.y - b.y }", "y: a.y + b.y }"),
    ("Vec2 cross sign", "Vec2.roc", "a.x * b.y - a.y * b.x", "a.x * b.y + a.y * b.x"),
    ("Vec2 rotate is clockwise", "Vec2.roc", "{ x: c * v.x - s * v.y, y: s * v.x + c * v.y }", "{ x: c * v.x + s * v.y, y: c * v.y - s * v.x }"),
    ("Vec2 lerp from b", "Vec2.roc", "add(a, scale(sub(b, a), t))", "add(b, scale(sub(b, a), t))"),
    # Vec3.roc
    ("Vec3 cross y sign", "Vec3.roc", "y: a.z * b.x - a.x * b.z,", "y: a.x * b.z - a.z * b.x,"),
    ("Vec3 dot drops z", "Vec3.roc", "a.x * b.x + a.y * b.y + a.z * b.z", "a.x * b.x + a.y * b.y"),
    ("Vec3 normalize of zero is one", "Vec3.roc", "if len == 0.0 {\n\t\t\tzero", "if len == 0.0 {\n\t\t\tone"),
    # Vec4.roc
    ("Vec4 dot drops w", "Vec4.roc", " + a.w * b.w", ""),
    ("Vec4 neg keeps w", "Vec4.roc", "w: -v.w", "w: v.w"),
    ("Vec4 length is the square", "Vec4.roc", "Math.sqrt(dot(v, v))", "dot(v, v)"),
    # Quat.roc
    ("Quat mul order", "Quat.roc", "x: a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,", "x: a.w * b.x + a.x * b.w - a.y * b.z + a.z * b.y,"),
    ("Quat full angle", "Quat.roc", "half = angle / 2.0", "half = angle"),
    ("Quat conjugate keeps z", "Quat.roc", "z: -q.z, w: q.w }", "z: q.z, w: q.w }"),
    ("Quat between opposite is identity", "Quat.roc", "if w < 0.000001 {", "if w < -1.0 {"),
    ("Quat normalize of zero", "Quat.roc", "if len == 0.0 {\n\t\t\tidentity", "if len == 0.0 {\n\t\t\tq"),
    ("Quat rotate drops the double", "Quat.roc", "Vec3.scale(Vec3.cross(u, v), 2.0)", "Vec3.cross(u, v)"),
    # Pose.roc
    ("Pose compose order", "Pose.roc", "rot: Quat.mul(parent.rot, local.rot),", "rot: Quat.mul(local.rot, parent.rot),"),
    ("Pose relative keeps the offset", "Pose.roc", "Vec3.sub(world.pos, parent.pos)", "world.pos"),
    # Golden.roc
    ("golden chain uses another angle", "Golden.roc", "n * 0.37 + 0.2", "n * 0.37 + 0.20001"),
]
