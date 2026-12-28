"""補間の検証: 本番の StackResampler / StarAlignment.warp を既知のサブピクセル移動で評価する。"""
from common import *
from scipy.optimize import least_squares
from scipy.special import erf
rng = np.random.default_rng(7)
W, HH = 768, 512; SAMP = "automatic,bicubic,lanczos3,lanczos4,drizzle2".split(",")
def field(cx, cy, fw, noise=0, bg=.02, amp=.4, ell=1.):
    s = fw / 2.35482; im = np.full((HH, W), bg)
    xx = np.arange(W + 1)[None]; yy = np.arange(HH + 1)[None]
    G = lambda e, c: .5 * np.diff(erf((e - c[:, None]) / (s * 2 ** .5)), axis=1)  # 画素積分
    im = im + 2 * np.pi * s * s * amp * np.einsum("ny,nx->yx", G(yy, cy), G(xx, cx))
    return im + noise * rng.standard_normal(im.shape)
def fit(im, cx, cy, r=9):
    x0, y0 = int(cx) - r, int(cy) - r; p = im[y0:y0 + 2 * r + 1, x0:x0 + 2 * r + 1]
    yy, xx = np.mgrid[0:2 * r + 1, 0:2 * r + 1] + .5
    f = lambda q: (q[0] + q[1] * np.exp(-((xx - q[2]) ** 2 / (2 * q[4] ** 2) + (yy - q[3]) ** 2 / (2 * q[5] ** 2))) - p).ravel()
    q = least_squares(f, [np.median(p), p.max() - np.median(p), cx - x0, cy - y0, 1.3, 1.3]).x
    return q[2] + x0, q[3] + y0, 2.35482 * np.sqrt(abs(q[4] * q[5])), p
gx, gy = np.meshgrid(np.arange(40, W - 40, 48.), np.arange(40, HH - 40, 48.)); rx, ry = gx.ravel(), gy.ravel()
def go(fw, T, noise, tag):
    """moving = T(ref)。座標は top-down、CIは y-up なので変換して渡す。"""
    mx, my = T(rx, ry)
    m = save(np.c_[rx, HH - ry, mx, HH - my], "m.f64", np.float64)
    src = field(mx, my, fw, noise); pre = f"{TMP}/w_"
    info = run("warp", W, HH, save(rgba(src), "s.f32"), m, ",".join(SAMP), pre, 0)
    out = {}
    for s in SAMP:
        z = 2 if s == "drizzle2" else 1
        o = np.fromfile(pre + s + ".f32", np.float32).reshape(HH * z, W * z, 4)
        out[s] = np.where(o[..., 3] > 0, o[..., 1] / np.maximum(o[..., 3], 1e-9), np.nan)
    return src, (mx, my), out, info
for fw in (1.8, 2.5, 4.0):
    acc = {s: [] for s in ["source"] + SAMP}
    for i in range(6):
        dx, dy, th = rng.uniform(-6, 6), rng.uniform(-6, 6), rng.uniform(-.01, .01)
        T = lambda x, y: (np.cos(th) * (x - W / 2) - np.sin(th) * (y - HH / 2) + W / 2 + dx, np.sin(th) * (x - W / 2) + np.cos(th) * (y - HH / 2) + HH / 2 + dy)
        src, (mx, my), out, info = go(fw, T, 0, "")
        truth = field(rx, ry, fw)
        for s in acc:
            im, X, Y = (src, mx, my) if s == "source" else (out[s], rx, ry)
            z = 2 if s == "drizzle2" else 1
            for x, y in zip(X, Y):
                if not (30 < x < W - 30 and 30 < y < HH - 30): continue
                if z == 2 and np.isnan(im[int(y * 2) - 18:int(y * 2) + 19, int(x * 2) - 18:int(x * 2) + 19]).any(): im = np.nan_to_num(im, nan=.02)
                a, b, f, p = fit(im, x * z, y * z, 9 * z)
                acc[s].append((np.hypot(a / z - x, b / z - y), f / z, (p - .02).sum() / z ** 2 / (.4 * 2 * np.pi * (fw / 2.35482) ** 2) - 1, (p.min() - .02) / .4, p.max() - .02))
    print(f"## 入力FWHM {fw}px (画素積分込み)  重心誤差px / FWHM px / フラックス誤差% / 最小アンダーシュート(星ピーク比%) / ピーク")
    for s, v in acc.items():
        v = np.array(v); print(f"{s:10s} {np.sqrt((v[:,0]**2).mean()):.4f} {v[:,1].mean():.3f} {100*v[:,2].mean():+.2f}±{100*v[:,2].std():.2f} {100*v[:,3].min():+.2f} {v[:,4].mean():.4f}")
print("## 白色ノイズの分散比 (出力/入力) と隣接画素相関。ランダムなサブピクセル移動の平均")
rr = {s: [] for s in SAMP}
for i in range(12):
    dx, dy = rng.uniform(0, 1, 2); mx, my = rx + dx, ry + dy
    n = .1 + .01 * rng.standard_normal((HH, W)); pre = f"{TMP}/n_"
    run("warp", W, HH, save(rgba(n), "s.f32"), save(np.c_[rx, HH - ry, mx, HH - my], "m.f64", np.float64), ",".join(SAMP[:4]), pre, 0)
    for s in SAMP[:4]:
        o = np.fromfile(pre + s + ".f32", np.float32).reshape(HH, W, 4)[20:-20, 20:-20, 1].astype(float); o -= o.mean()
        rr[s].append((o.var() / 1e-4, (o[:, 1:] * o[:, :-1]).mean() / o.var()))
for s in SAMP[:4]: print(s, np.mean(rr[s], 0).round(3), "範囲", np.min(rr[s], 0)[0].round(3), np.max(rr[s], 0)[0].round(3))
