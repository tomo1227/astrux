"""A20: 誤対応だけ、または誤対応が多い組を位置合わせに渡し、誤った変換が採用される回数を数える。"""
import sys
from common import *
from geometry import simulate, W, HH
rng = np.random.default_rng(2020); N = 40
for name, minutes, true in (("すべて誤対応", 30, 0.), ("正しい対応30%", 30, .3), ("正しい対応70%", 45, .7)):
    bad = none = 0
    for _ in range(N):
        A, B, _ = simulate(14, minutes, 0, n=60); n = len(A); k = rng.uniform(size=n) >= true
        M = B.copy(); M[k] = rng.uniform(20, [W - 20, HH - 20], (k.sum(), 2)); a = A + .05 * rng.standard_normal(A.shape)
        r = run("align", W, HH, save(np.c_[a, M], "f.f64", np.float64))
        if r.startswith("nil"): none += 1; continue
        # 採用した対応の数が、正しい対応の数と大きく違えば誤った変換とみなす
        inl = int(r.split("inliers ")[1].split("/")[0]); bad += inl > (~k).sum() + 3 or inl < .8 * (~k).sum()
    print(f"{name}: {N}組中 不採用 {none}、採用のうち誤り {bad}")
