"""色ずれ補正: 赤と青を既知の量だけずらした星野で、補正前後の残差(緑との重心差)を測る。"""
from common import *
from scipy.special import erf
rng = np.random.default_rng(15); W, HH = 640, 480; gx, gy = np.meshgrid(np.arange(40, W - 30, 40.), np.arange(40, HH - 30, 40.))
X = gx.ravel() + rng.uniform(-.5, .5, gx.size); Y = gy.ravel() + rng.uniform(-.5, .5, gx.size); s = 2.5 / 2.35482
def field(dx, dy):
    g = lambda n, c: .5 * np.diff(erf((np.arange(n + 1)[None] - c[:, None]) / (s * 2 ** .5)), axis=1)
    return .03 + .3 * 2 * np.pi * s * s * np.einsum("ny,nx->yx", g(HH, Y + dy), g(W, X + dx))
def center(im, x, y):
    x0, y0 = int(x) - 8, int(y) - 8; p = im[y0:y0 + 17, x0:x0 + 17] - np.median(im); v, u = np.mgrid[0:17, 0:17] + .5; cx, cy = x - x0, y - y0
    for _ in range(20):
        w = np.exp(-((u - cx) ** 2 + (v - cy) ** 2) / 8) * p; cx += 2 * ((w * u).sum() / w.sum() - cx) * .7; cy += 2 * ((w * v).sum() / w.sum() - cy) * .7
    return cx + x0, cy + y0
def flux(im, d):
    """半径7pxの開口の合計から、外側の環の平均背景を引く。開口は星の位置に合わせる。"""
    t = 0; v, u = np.mgrid[-14:15, -14:15]
    for x, y in zip(X + d[0], Y + d[1]):
        i, j = int(x), int(y); q = im[j - 14:j + 15, i - 14:i + 15]; e = np.hypot(u + i + .5 - x, v + j + .5 - y); m = e < 7; t += q[m].sum() - q[(e > 9) & (e < 14)].mean() * m.sum()
    return t
def residual(im):
    g = np.array([center(im[..., 1], a, b) for a, b in zip(X, Y)]); return [np.sqrt(((np.array([center(im[..., c], a, b) for a, b in zip(X, Y)]) - g) ** 2).sum(1).mean()) for c in (0, 2)]
for d in (0, .3, .5, .8, 1.2, 1.5):
    r, b = (d, -.6 * d), (-.7 * d, d); im = np.stack([field(*r), field(0, 0), field(*b)], -1) + .002 * rng.standard_normal((HH, W, 3))
    run("chroma", W, HH, save(rgba(im), "c.f32"), save(np.c_[X / W, Y / HH], "c.f64", np.float64), f"{TMP}/o.f32"); o = np.fromfile(f"{TMP}/o.f32", np.float32).reshape(HH, W, 4)[..., :3].astype(float)
    f = [flux(o[..., c], (0, 0)) / flux(im[..., c], q) - 1 for c, q in ((0, r), (2, b))]
    print(f"ずれ 赤{np.hypot(*r):.2f}px 青{np.hypot(*b):.2f}px → 残差(RMS) 赤{residual(o)[0]:.3f} 青{residual(o)[1]:.3f}px 光量の変化 赤{100*f[0]:+.2f}% 青{100*f[1]:+.2f}%")
