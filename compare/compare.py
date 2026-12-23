import array, pathlib, sys

before, after = map(pathlib.Path, sys.argv[1:3])
failed = False
names = sorted(p.name for p in before.glob("*.f32"))
assert len(names) == 6, names
for name in names:
    a, b = array.array("f"), array.array("f")
    a.frombytes((before / name).read_bytes())
    b.frombytes((after / name).read_bytes())
    differing = [i for i, (x, y) in enumerate(zip(a, b)) if x != y]
    peak = max((abs(a[i] - b[i]) for i in differing), default=0.0)
    first = differing[0] // 2 if differing else None
    print(f"{name}: frames {len(a) // 2}/{len(b) // 2}, differing samples {len(differing)}, max difference {peak}, first at frame {first}")
    failed |= len(a) != len(b) or bool(differing)
    clock = name[:-4] + ".clock"
    old, new = (before / clock).read_text().split("\n"), (after / clock).read_text().split("\n")
    assert len(old) == len(new), (old, new)
    for x, y in zip(old, new):
        xs, ys = x.split(), y.split()
        close = len(xs) == len(ys)
        for u, v in zip(xs, ys):
            try:
                close &= abs(float(u) - float(v)) <= 0.02
            except ValueError:
                close &= u == v
        print(f"  {'ok  ' if close else 'DIFF'} before [{x}] after [{y}]")
        failed |= not close
sys.exit(1 if failed else 0)
