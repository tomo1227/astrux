"""三角形照合の結果(変換行列の全桁)と時間。2つのハーネスの出力を diff して、結果が変わらないことを確かめる。"""
import sys
from common import *
rng = np.random.default_rng(16); W, HH = 1024, 683; T = []
for case in range(60):
    n = int(rng.choice([12, 40, 100, 200, 300])); p = rng.uniform(0, 1, (n, 2)) * [W, HH]; th, s = rng.uniform(-.4, .4), rng.uniform(.95, 1.05)
    q = (p - [W / 2, HH / 2]) @ np.array([[np.cos(th), -np.sin(th)], [np.sin(th), np.cos(th)]]) * s + [W / 2, HH / 2] + rng.uniform(-60, 60, 2) + rng.normal(0, .15, p.shape)
    if case % 3 == 1: q = q[rng.uniform(size=n) > .4]; q = np.r_[q, rng.uniform(0, 1, (n // 3, 2)) * [W, HH]]
    if case % 10 == 9: q = rng.uniform(0, 1, (n, 2)) * [W, HH]                    # 一致しない組
    q = q[rng.permutation(len(q))]
    l = run("register", W, HH, save(p, "p.f64", np.float64), save(q, "q.f64", np.float64), 3).splitlines(); T.append((n, float(l[1].split()[1][:-2]))); print(case, n, l[0])
for n in (12, 40, 100, 200, 300): print(f"星{n}個: 照合1回の中央値 {np.median([t for k, t in T if k == n]):.1f}ms", file=sys.stderr)
