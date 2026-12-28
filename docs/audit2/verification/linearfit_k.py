"""linearFitClipMean の係数kと効率。純ガウス雑音、および外れ値1枚の残差。"""
from common import *
rng = np.random.default_rng(8); S = .01
for k in (2.5, 4., 5.):
    r = []
    for n in (10, 20, 50, 100):
        x = .1 + S * rng.standard_normal((n, 96, 128, 3)); o, _ = combine(x, ["linearFitClipMean"], k=k); e = 1 / (n * (o["linearFitClipMean"].astype(float) / S).var())
        x[0] = .9; o, _ = combine(x, ["linearFitClipMean"], k=k); r.append(f"N={n} 効率{e:.2f} 外れ値残差{(o['linearFitClipMean'].astype(float).mean()-.1)/S:+.2f}σ")
    print("k", k, " | ".join(r))
