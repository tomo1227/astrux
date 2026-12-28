"""スタック統計の検証: 効率・バイアス・棄却の下限枚数・量子化・精度・決定性。"""
import sys
from common import *
rng = np.random.default_rng(20261228)
part = sys.argv[1]
S = 0.01
if part == "gauss":
    print("## ガウスノイズ(平均0.1, σ=0.01, k=2.5): 効率=(σ²/N)/分散, bias/σ")
    print("mode," + ",".join(f"N={n}" for n in (3, 5, 8, 10, 20, 50, 100)))
    R = {m: [] for m in MODES}
    for n in (3, 5, 8, 10, 20, 50, 100):
        x = 0.1 + S * rng.standard_normal((n, 128, 160, 3))
        o, _ = combine(x, MODES)
        for m in MODES:
            d = (o[m] - 0.1).astype(float) / S
            R[m].append(f"{1/(n*d.var()):.3f}/{d.mean():+.3f}")
    for m in MODES: print(m + "," + ",".join(R[m]))
if part == "blind":
    for k in (2.5, 3.0):
        for q in (1, 2):
            print(f"## 外れ値{q}枚(+80σ), k={k}: 結果の平均残差/σ")
            ns = [3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 14, 15, 16, 20, 21]
            print("mode," + ",".join(map(str, ns)))
            R = {m: [] for m in MODES}
            for n in ns:
                x = 0.1 + S * rng.standard_normal((n, 48, 64, 3)); x[:q] = 0.9 + S * rng.standard_normal((q, 48, 64, 3))
                o, _ = combine(x, MODES, k=k)
                for m in MODES: R[m].append(f"{(o[m].astype(float).mean()-0.1)/S:+.2f}")
            for m in MODES: print(m + "," + ",".join(R[m]))
if part == "percentile":
    print("## percentileClipMean: 背景レベル/σ と bias/σ, 効率 (N=20)")
    for r in (0.5, 1, 2, 5, 10, 20, 50):
        x = r * S + S * rng.standard_normal((20, 128, 160, 3)); o, _ = combine(x, ["percentileClipMean"])
        d = (o["percentileClipMean"] - r * S).astype(float) / S; print(r, f"bias {d.mean():+.3f} eff {1/(20*d.var()):.3f}")
    print("## Poisson(平均λ電子): bias/σ, 効率 (N=20, k=2.5)")
    for lam in (2, 5, 20, 100):
        x = rng.poisson(lam, (20, 128, 160, 3)) / 1000.; o, _ = combine(x, MODES)
        s = lam ** .5 / 1000
        print(lam, " ".join(f"{m}:{(o[m].astype(float).mean()-lam/1000)/s:+.3f}/{s*s/20/o[m].astype(float).var():.2f}" for m in MODES))
    print("## 8bit sRGB量子化入力 (線形背景B, σ): bias/σ, RMSE/meanのRMSE (N=20)")
    enc = lambda v: np.where(v <= .0031308, 12.92 * v, 1.055 * np.maximum(v, 1e-9) ** (1 / 2.4) - .055)
    dec = lambda v: np.where(v <= .04045, v / 12.92, ((v + .055) / 1.055) ** 2.4)
    for B, s in ((.02, .0004), (.02, .0008), (.02, .0016), (.02, .004)):
        base = B + np.linspace(0, .002, 160)[None, None, :, None]
        x = dec(np.round(enc(base + s * rng.standard_normal((20, 128, 160, 3))) * 255) / 255); o, _ = combine(x, MODES, step=1 / 255)
        e = {m: np.sqrt(((o[m] - base[0]) ** 2).mean()) for m in MODES}
        print(B, s, " ".join(f"{m}:{(o[m]-base[0]).mean()/s:+.3f}/{e[m]/e['mean']:.2f}" for m in MODES))
if part == "precision":
    print("## Float16出力とFloat32累積: Float64平均との差のRMS / スタック後の理論ノイズσ/√N")
    for B, s in ((.01, .001), (.1, .003), (.8, .01)):
        for n in (10, 100, 400):
            x = (B + s * rng.standard_normal((n, 64, 128, 3))).astype(np.float32); o, _ = combine(x, ["mean", "sigmaClipMean"])
            t = x.astype(np.float64).mean(0); e = np.sqrt(((o["mean"] - t) ** 2).mean())
            f32 = np.sqrt(((np.cumsum(x, 0, dtype=np.float32)[-1] / np.float32(n) - t) ** 2).mean())
            print(B, s, n, f"全体 {e/(s/n**.5):.4f}  Float32累積のみ {f32/(s/n**.5):.2e}")
    print("## ワーカー数: 決定性と時間 (N=20, 1600x1200)")
    x = .1 + S * rng.standard_normal((20, 1200, 1600, 3), dtype=np.float32); ms = ["mean", "median", "sigmaClipMean", "madClipMean", "winsorizedSigmaClipMean", "linearFitClipMean", "generalizedESDMean"]
    ref = None
    for w in (1, 2, 4, 8):
        o, t = combine(x, ms, workers=w); ref = ref or o
        print(w, all(np.array_equal(o[m], ref[m]) for m in ms), {m: round(float(t[m]), 2) for m in ms})
if part == "weights":
    print("## 重み付き平均: フレームごとの雑音比と重みの効率 (Σσ⁻²)⁻¹/分散")
    for name, sig in (("σ比1:2 (10+10枚)", np.r_[np.ones(10), 2 * np.ones(10)]), ("σ比1:4 (10+10枚)", np.r_[np.ones(10), 4 * np.ones(10)])):
        x = .1 + .003 * sig[:, None, None, None] * rng.standard_normal((20, 128, 160, 3)); best = .003 ** 2 / (1 / sig ** 2).sum()
        for w, l in ((np.ones(20), "等重み"), (1 / sig, "1/σ(psfSignalの次数)"), (1 / sig ** 2, "1/σ²")):
            o, _ = combine(x, ["weightedMean"], weights=w); print(name, l, f"{best/o['weightedMean'].astype(float).var():.3f}")
    print("## 背景正規化: 色別ドリフト。補正後のフレーム間背景差(R,G,B)")
    n = 8; yy, xx = np.mgrid[0:256, 0:384]
    base = np.array([.05, .06, .08]); drift = np.linspace(0, 1, n)[:, None] * np.array([.02, .008, 0.])
    x = (base + drift)[:, None, None] + .002 * rng.standard_normal((n, 256, 384, 3)); p = f"{TMP}/n.f32"
    print("重み", run("normalize", n, 384, 256, save(rgba(x), "nin.f32"), p))
    y = np.fromfile(p, np.float32).reshape(n, 256, 384, 4)[..., :3].mean((1, 2)); print("補正前", (x.mean((1, 2)) - x[0].mean((0, 1)))[-1].round(5)); print("補正後", (y - y[0])[-1].round(5))
    print("## 透過率低下(×0.7)+かぶり: 恒星(ピーク0.3)のフレーム間差, σクリップへの影響")
    star = .3 * np.exp(-((xx - 192.) ** 2 + (yy - 128.) ** 2) / (2 * 1.5 ** 2))[None, ..., None]; tr = np.array([1, 1, 1, 1, 1, 1, .7, .7])[:, None, None, None]
    x = np.repeat(tr * star + .05 + (1 - tr) * .1, 3, -1) + .002 * rng.standard_normal((n, 256, 384, 3)); run("normalize", n, 384, 256, save(rgba(x), "nin.f32"), p)
    y = np.fromfile(p, np.float32).reshape(n, 256, 384, 4)[..., :3]; o, _ = combine(y, ["mean", "sigmaClipMean"], k=2.5)
    print("星ピーク: 正解0.35, 正規化後の各枚", y[:, 128, 192, 1].round(3), {m: float(o[m][128, 192, 1].round(3)) for m in o})
