"""ノイズ除去の限界: 淡い星、隣接画素が相関した雑音、星雲。雑音は入力から推定させる。"""
from common import *
from scipy.ndimage import gaussian_filter
rng = np.random.default_rng(12); n = 128; s = .002; yy, xx = np.mgrid[0:n, 0:n] + .5
xy = [(x + .5, y + .5) for y in range(16, 128, 24) for x in range(16, 128, 24)]
blob = sum(np.exp(-((xx - a) ** 2 + (yy - b) ** 2) / (2 * 1.3 ** 2)) for a, b in xy)
def noise(corr):
    z = rng.standard_normal((n, n)); z = gaussian_filter(z, corr) if corr else z; return s * z / z.std()
for corr in (0, .6):
    for amp in (3, 5, 10):
        t = .02 + amp * s * blob; far = blob < 1e-3; row = []
        for m in ("bm3d", "nonLocalMeans", "waveletDenoise"):
            o = []
            for _ in range(6):
                run("filter", m, n, save(t + noise(corr), "f.f32"), f"{TMP}/g.f32"); o.append(np.fromfile(f"{TMP}/g.f32", np.float32).reshape(n, n))
            o = np.array(o); pk = np.mean([o[:, int(b), int(a)].mean() - .02 for a, b in xy]) / (amp * s)
            row.append(f"{m} 背景 {o[:, far].std() / s:.2f} 星 {pk:.2f}")
        print(f"相関σ={corr}px 星{amp}σ:", " | ".join(row))
neb = .02 + 3 * s * np.exp(-((xx - 64) ** 2 + (yy - 64) ** 2) / (2 * 12 ** 2))
for m in ("bm3d", "nonLocalMeans", "waveletDenoise"):
    o = []
    for _ in range(6): run("filter", m, n, save(neb + noise(.6), "f.f32"), f"{TMP}/g.f32"); o.append(np.fromfile(f"{TMP}/g.f32", np.float32).reshape(n, n))
    d = np.mean(o, 0) - neb; print("星雲(3σ, 半径12px)", m, "中心の残存率 %.2f" % (1 + d[60:69, 60:69].mean() / (3 * s)), "RMS誤差/σ %.2f" % (np.sqrt(((np.array(o) - neb) ** 2).mean()) / s))
