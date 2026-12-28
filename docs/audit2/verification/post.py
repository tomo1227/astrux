"""後段処理と計測: ストレッチ、ノイズ除去、重心、星検出、フレーム品質。"""
import sys
from common import *
rng = np.random.default_rng(3); part = sys.argv[1]
def stars(h, w, xy, s, amp, bg):
    yy, xx = np.mgrid[0:h, 0:w] + .5; im = np.full((h, w), bg, float)
    for (x, y), a in zip(xy, np.broadcast_to(amp, len(xy))):
        im += a * np.exp(-((xx - x) ** 2 + (yy - y) ** 2) / (2 * s * s))
    return im
if part == "stretch":
    print("## Blanshan: 目標背景0.2 に対する実際の出力, ヒストグラムMADの誤差 (画素数1024²)")
    for B, s in ((.002, .0001), (.002, .0005), (.01, .0003), (.01, .001), (.05, .002), (.2, .02)):
        x = B + s * rng.standard_normal((1024, 1024)); mad = np.median(abs(x - np.median(x)))
        for curve in (1, 2):
            r = run("blanshan", 1024, 1024, save(rgba(x), "b.f32"), .2, curve, 2.8, np.median(x)).split(); print(B, s, "curve", curve, "推定MAD/真値 %.2f" % (float(r[3]) / mad), "f(中央値)=%.4f" % float(r[5]))
    g = lambda v: 1.055 * v ** (1 / 2.4) - .055
    print("線形0.2をsRGB符号化した表示値", round(g(.2), 3))
if part == "denoise":
    print("## ノイズ除去 (固定閾値): 背景0.02, σ → 背景RMS比, 星(振幅10σ, σ_psf=1.3px)のピーク残存率, 明るい星(0.3)の残存率")
    for s in (.0005, .002, .005, .03):
        xy = [(x + .5, y + .5) for y in range(16, 128, 24) for x in range(16, 128, 24)]; amp = np.where(np.arange(len(xy)) % 5 == 0, .3, 10 * s)
        t = stars(128, 128, xy, 1.3, amp, .02); far = np.abs(t - .02) < s * .01
        reps = [t + s * rng.standard_normal(t.shape) for _ in range(6)]
        for m in ("bm3d", "nonLocalMeans", "waveletDenoise"):
            o = []
            for x in reps:
                run("filter", m, 128, save(x, "f.f32"), f"{TMP}/g.f32"); o.append(np.fromfile(f"{TMP}/g.f32", np.float32).reshape(128, 128))
            o = np.array(o); pk = np.array([[y[int(b), int(a)] - .02 for a, b in xy] for y in o]).mean(0) / amp
            print(s, m, "背景 %.3f" % (o[:, far].std() / s), "微光星 %.2f" % pk[amp != .3].mean(), "明星 %.2f" % pk[amp == .3].mean())
if part == "centroid":
    W, H_ = 1200, 900; print("## StarCentroid: FWHM, ピークSNR → 測定率, バイアス, 1軸σ px, CRLB(ガウス星, 白色雑音)")
    gx, gy = np.meshgrid(np.arange(40, W - 40, 40.), np.arange(40, H_ - 40, 40.))
    for fw in (1.8, 2.5, 4.):
        for snr in (15, 30, 100):
            s = fw / 2.35482; x = gx.ravel() + rng.uniform(-.5, .5, gx.size); y = gy.ravel() + rng.uniform(-.5, .5, gx.size); A = .3; n = A / snr
            im = stars(H_, W, np.c_[x, y], s, A, .02) + n * rng.standard_normal((H_, W))
            o = np.array([list(map(float, l.split())) for l in run("centroid", W, H_, save(rgba(im), "c.f32"), save(np.c_[np.round(x), H_ - np.round(y)], "c.f64", np.float64), 4).splitlines()])
            d = np.c_[o[:, 0] - x, (H_ - o[:, 1]) - y]; g = np.isfinite(d[:, 0]); d = d[g]
            print(fw, snr, f"{g.mean():.2f} {d.mean(0).round(4)} {d.std():.4f} CRLB {(2/np.pi)**.5*n/A:.4f}")
    print("## detectStars: 星密度と検出率 (上位制限なし, ピークSNR 8〜100の対数一様, FWHM 3px)")
    for k in (50, 200, 800, 2000):
        xy = np.c_[rng.uniform(20, W - 20, k), rng.uniform(20, H_ - 20, k)]; n = .002; A = n * 10 ** rng.uniform(.9, 2, k)
        im = stars(H_, W, xy, 1.27, A, .02) + n * rng.standard_normal((H_, W))
        o = np.array([list(map(float, l.split())) for l in run("detect", W, H_, save(rgba(im), "d.f32")).splitlines()])
        dd = np.hypot(o[:, 0][:, None] - xy[:, 0], (H_ - o[:, 1])[:, None] - xy[:, 1]); hit = dd.min(0) < 2
        q = A / n; print(k, "検出数", len(o), "偽検出", (dd.min(1) >= 2).sum(), "検出率 SNR8-20 %.2f 20-50 %.2f 50-100 %.2f" % tuple(hit[(q >= a) & (q < b)].mean() for a, b in ((8, 20), (20, 50), (50, 101))))
    print("## StackFrameQuality: 同じPSF(FWHM 3px)でSNRだけを変えたときのFWHM推定")
    for snr in (12, 25, 50, 200):
        im = stars(H_, W, np.c_[gx.ravel(), gy.ravel()][:64], 3 / 2.35482, .3, .02) + .3 / snr * rng.standard_normal((H_, W))
        print(snr, run("quality", W, H_, save(rgba(im), "q.f32"), save(np.c_[gx.ravel(), H_ - gy.ravel()][:64], "q.f64", np.float64)))
if part == "raw":
    import rawpy
    from scipy.ndimage import zoom
    f = sys.argv[2]; p = f"{TMP}/r_"; run("raw", f, p)
    r = rawpy.imread(f); print("raw", r.raw_image_visible.shape, "black", r.black_level_per_channel, "white", r.white_level, "WB", r.camera_whitebalance, "sizes", r.sizes)
    A = {k: np.fromfile(p + k + ".f32", np.float32).reshape(2, 1024, 1024, 4)[..., :3] for k in ("app", "lin")}
    # 位置合わせに依存しないよう、値の順位(分位点)どうしを比べる。センサー側は同じ領域の緑画素
    rw = r.raw_image_visible.astype(float) - r.black_level_per_channel[1]; c = r.raw_colors_visible
    hh, ww = rw.shape; print("飽和率", (rw >= r.white_level - r.black_level_per_channel[1] - 1).mean())
    for i, (x, y) in enumerate(((1000, 1000), (4000, 2500))):
        sz = r.sizes; t = sz.crop_top_margin + sz.crop_height - y - 1024; l = sz.crop_left_margin + x; g = rw[t:t + 1024, l:l + 1024]; cc = c[t:t + 1024, l:l + 1024]; g = np.where((cc == 1) | (cc == 3), g, np.nan)
        b = np.nanmean(g.reshape(64, 16, 64, 16), (1, 3)).ravel()
        for k in A:
            z = A[k][i, ..., 1].reshape(64, 16, 64, 16).mean((1, 3)).ravel(); 
            j = (b > np.quantile(b, .02)) & (b < np.quantile(b, .98)); P = np.polyfit(np.log(b[j]), np.log(np.maximum(z[j], 1e-5)), 1)
            print("領域", i, k, "センサー緑に対するlog-log傾き %.3f" % P[0], "相関 %.4f" % np.corrcoef(b[j], z[j])[0, 1], "センサー中央値", np.median(b).round(1))
