"""Compare the words of one target with golden.txt and name the first word that differs."""
import sys

# The order of the words (app.roc): math results, small scene steps, large scene steps.
MATH, SMALL, LARGE = 432, 90, 300


def where(i):
    if i < MATH:
        return f"math word {i} (rocco-math Golden.words)"
    if i < MATH + SMALL:
        return f"small scene, step {i - MATH + 1}"
    return f"large scene, step {i - MATH - SMALL + 1}"


def main():
    target, golden_path, got_path = sys.argv[1:]
    with open(golden_path) as f:
        golden = f.read().split()
    with open(got_path) as f:
        got = f.read().split()
    if len(golden) != MATH + SMALL + LARGE:
        sys.exit(f"{golden_path}: {len(golden)} words, not {MATH + SMALL + LARGE}")
    for i, (a, b) in enumerate(zip(golden, got)):
        if a != b:
            sys.exit(f"{target}: DIFFERS first at {where(i)}: golden {a}, got {b}")
    if len(got) != len(golden):
        sys.exit(f"{target}: {len(got)} words, golden has {len(golden)}")
    print(f"{target}: {len(got)} words equal")


main()
