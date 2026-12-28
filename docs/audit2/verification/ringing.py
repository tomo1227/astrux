"""A25: 本番の補間で、明るい星の輪の深さと光量、雑音だけの背景の偏りと分散を測る。"""
from common import *
from scipy.special import erf
W, HH = 512, 384; M = "bicubic,lanczos3,lanczos4".split(","); gx, gy = np.meshgrid(np.arange(30, W - 30, 32.), np.arange(30, HH - 30, 32.)); X, Y = gx.ravel(), gy.ravel()
def field(x, y, fw):
    s = fw / 2.35482; g = lambda n, c: .5 * np.diff(erf((np.arange(n + 1)[None] - c[:, None]) / (s * 2 ** .5)), axis=1); return 2 * np.pi * s * s * .4 * np.einsum("ny,nx->yx", g(HH, y), g(W, x))
def warp(im, dx, dy):
    run("warp", W, HH, save(rgba(im), "r.f32"), save(np.c_[X, HH - Y, X + dx, HH - Y - dy], "r.f64", np.float64), ",".join(M), f"{TMP}/r_", 0); return {m: np.fromfile(f"{TMP}/r_{m}.f32", np.float32).reshape(HH, W, 4)[..., 1].astype(float) for m in M}
for fw in (1.8, 2.5, 4.):
    rng = np.random.default_rng(25); R = {m: [] for m in M}
    for _ in range(8):
        dx, dy = rng.uniform(0, 1, 2); o = warp(.02 + field(X + dx, Y + dy, fw), dx, dy)
        for m in M:
            for x, y in zip(X, Y): i, j = int(x), int(y); p = o[m][j - 12:j + 13, i - 12:i + 13] - .02; R[m].append((100 * (p.sum() / (.8 * np.pi * (fw / 2.35482) ** 2) - 1), 100 * p.min() / .4))
    print(f"FWHM {fw}px:", " | ".join(f"{m} 光量 {np.mean(np.array(R[m])[:, 0]):+.2f}±{np.std(np.array(R[m])[:, 0]):.2f}% 沈み {np.array(R[m])[:, 1].min():+.2f}%" for m in M))
rng = np.random.default_rng(26); R = {m: [] for m in M}
for _ in range(8):
    z = .02 + .002 * rng.standard_normal((HH, W)); o = warp(z, *rng.uniform(0, 1, 2)); c = np.s_[20:-20, 20:-20]
    for m in M: R[m].append(((o[m][c].mean() - z[c].mean()) / .002, o[m][c].var() / 4e-6))
print("雑音だけ:", " | ".join(f"{m} 偏り {np.mean(R[m], 0)[0]:+.3f}σ 分散比 {np.mean(R[m], 0)[1]:.3f}" for m in M))
