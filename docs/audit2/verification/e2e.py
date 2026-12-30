"""エンドツーエンド: 本番 buildStackedImage に合成フレームを通し、既知の正解と比べる。"""
import sys
from common import *
from scipy.special import erf
from skimage.metrics import structural_similarity
W, HH = 1536, 1024; N = int(sys.argv[1]); case = sys.argv[2]
rng = np.random.default_rng(99); S = 2.4 / 2.35482
K = 260; sx, sy = rng.uniform(30, W - 30, K), rng.uniform(30, HH - 30, K)
flux = np.r_[rng.uniform(1.0, 3.0, 110), 10 ** rng.uniform(-1.7, -.3, K - 110)]; col = np.clip(1 + .25 * rng.standard_normal((K, 3)), .5, 1.6)
def render(x, y):
    im = np.zeros((HH, W, 3))
    for i in range(K):
        x0, y0 = int(x[i]) - 9, int(y[i]) - 9
        if x0 < 0 or y0 < 0 or x0 + 19 > W or y0 + 19 > HH: continue
        e = np.arange(20); g = lambda c, o: .5 * np.diff(erf((e + o - c) / (S * 2 ** .5)))
        im[y0:y0 + 19, x0:x0 + 19] += flux[i] * np.outer(g(y[i], y0), g(x[i], x0))[..., None] * col[i]
    return im
yy, xx = np.mgrid[0:HH, 0:W]; sky = (.03 + .01 * yy / HH)[..., None] * [1, .9, 1.1]
truth = render(sx, sy) + sky
hot = rng.integers(0, [HH, W], (150, 2)); dead = rng.integers(0, [HH, W], (150, 2)); frames = []; tr = []
for f in range(N):
    th = 2e-4 * f; dx, dy = 1.37 * f, -.61 * f; c, s = np.cos(th), np.sin(th)
    X, Y = c * (sx - W / 2) - s * (sy - HH / 2) + W / 2 + dx, s * (sx - W / 2) + c * (sy - HH / 2) + HH / 2 + dy; tr.append((X, Y))
    im = render(X, Y) * (.7 if "haze" in case and f in (5, 6, 7, 8) else 1) + sky * (1 + (.25 * f / N if "drift" in case else 0) * np.array([1, .6, .2]))
    e = 6000 * np.array([.6, 1, .5]); im = rng.poisson(im * e) / e + .0012 * (6 if "noisy" in case and f % 2 else 1) * np.array([1.2, 1, 1.4]) * rng.standard_normal(im.shape)
    if "clean" not in case:
        im[hot[:, 0], hot[:, 1]] = .8; im[dead[:, 0], dead[:, 1]] = 0
        for _ in range(25): y, x = rng.integers(5, HH - 5), rng.integers(5, W - 5); im[y, x:x + rng.integers(1, 5)] = .9
        if f in (3, 4, 5):   # 衛星は3枚にまたがる線
            t = np.linspace(0, 1, 3000); im[(200 + 90 * (f - 3) + 80 * t).astype(int), (100 + 1300 * t).astype(int)] += .25
        if f == N // 2: t = np.linspace(0, 1, 900); im[(700 + 200 * t).astype(int), (400 + 500 * t).astype(int)] += np.sin(np.pi * t)[:, None] * .6
    frames.append(np.clip(im, 0, 1))
src = save(rgba(np.array(frames)), "e.f32")
inn = (sx > 60) & (sx < W - 90) & (sy > 60) & (sy < HH - 60); d = np.hypot(sx[:, None] - sx, sy[:, None] - sy); np.fill_diagonal(d, 99); inn &= d.min(1) > 22
br, fa = inn & (flux >= 1), inn & (flux < .2) & (flux > .03)
far = (render(sx, sy).sum(-1) < 1e-6); far[:60] = far[-60:] = False; far[:, :60] = far[:, -90:] = False
def measure(o, z=1):
    g = o[..., 1]; r = 7 * z; FW, CE, FE, FS = [], [], [], []
    for i in np.flatnonzero(br | fa):
        x, y = sx[i] * z, sy[i] * z; x0, y0 = int(x) - r, int(y) - r; p = g[y0:y0 + 2 * r + 1, x0:x0 + 2 * r + 1]
        Y, X = np.mgrid[0:2 * r + 1, 0:2 * r + 1] + .5; R = np.hypot(X + x0 - x, Y + y0 - y) / z; q = p - np.median(p[R > 5.5]); m = R < 5; F = q[m].sum() / z ** 2; tru = flux[i] * col[i, 1]
        if br[i]:
            w = np.maximum(q, 0) * np.exp(-R ** 2 / (2 * 1.5 ** 2)); a, b = (w * X).sum() / w.sum() + x0, (w * Y).sum() / w.sum() + y0; CE.append(np.hypot(a - x, b - y) / z); FE.append(F / tru - 1)
            v = (w * R ** 2).sum() / w.sum() / 2; FW.append(2.35482 * np.sqrt(1 / (1 / v - 1 / 1.5 ** 2)))
        else: FS.append(F / tru)
    return f"FWHM {np.median(FW):.3f} 重心誤差 {np.sqrt(np.mean(np.square(CE))):.4f} フラックス誤差% {100*np.median(FE):+.2f} 微光星フラックス比 {np.mean(FS):.3f}±{np.std(FS):.3f}"
print("正解画像:", measure(truth)); r0 = measure(frames[0]) ; print("1枚目:", r0, "背景RMS %.2e" % (frames[0] - truth)[far].std())
runs = [("mean", "automatic", 2.5, "none"), ("median", "automatic", 2.5, "none"), ("sigmaClipMean", "automatic", 2.5, "none"), ("sigmaClipMean", "bicubic", 2.5, "none"), ("sigmaClipMean", "lanczos3", 2.5, "none"), ("sigmaClipMean", "lanczos4", 2.5, "none"), ("winsorizedSigmaClipMean", "automatic", 2.5, "none"), ("madClipMean", "automatic", 2.5, "none"), ("kappaSigmaClipping", "automatic", 2.5, "none"), ("medianSigmaClipMean", "automatic", 2.5, "none"), ("linearFitClipMean", "automatic", 2.5, "none"), ("generalizedESDMean", "automatic", 2.5, "none"), ("percentileClipMean", "automatic", 2.5, "none"), ("minHorizonNoise", "automatic", 2.5, "none"), ("max", "automatic", 2.5, "none"), ("min", "automatic", 2.5, "none"), ("drizzleIntegration", "drizzle2", 2.5, "none"), ("sigmaClipMean", "bilinear", 2.5, "none"), ("weightedMean", "automatic", 2.5, "none"), ("weightedMean", "automatic", 2.5, "psf")]
if "drift" in case: runs = [runs[i] for i in (0, 2, 4, 6)]
if len(sys.argv) > 3: runs = [r for r in runs if f"{r[0]}/{r[1]}" in sys.argv[3].split(",")]   # 例: mean/automatic,sigmaClipMean/bicubic
sel = far[60:-60, 60:-90]
for m, s, k, w in runs:
    z = 2 if s.startswith("drizzle") else 1; p = f"{TMP}/eo.f32"
    r = subprocess.run(["/usr/bin/time", "-l", H, *map(str, ("full", N, W, HH, src, p, m, s, k, w, 0))], capture_output=True, text=True, check=True); mem = next(int(l.split()[0]) for l in r.stderr.splitlines() if "peak memory footprint" in l) / 2 ** 20
    o = np.fromfile(p, np.float32).reshape(HH * z, W * z, 4)[..., :3]
    t = r.stdout.split(); line = f"{m}/{s}{'' if w == 'none' else '/' + w}: 採用{t[1]} "
    line += measure(o, z)
    if z == 1:
        a, b = o[60:-60, 60:-90], truth[60:-60, 60:-90]; e = a - b; rm = np.sqrt((e ** 2).mean())
        line += f" RMSE {rm:.2e} MAE {abs(e).mean():.2e} PSNR {-20*np.log10(rm):.1f} SSIM {structural_similarity(a.astype(float), b.astype(float), channel_axis=-1, data_range=.1):.4f} 背景RMS(MAD) {1.4826*np.median(abs(e[sel]-np.median(e[sel]))):.2e} 背景バイアス {np.median(e[sel],0).round(6)} 残存アーティファクト率 {(abs(e[sel][:,1])>.003).mean():.2e}"
    print(line, f"時間 {float(t[5]):.2f}s 最大メモリ {mem:.0f}MiB", flush=True)
