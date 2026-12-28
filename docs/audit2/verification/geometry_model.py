"""歪曲モデルの定式化、位置合わせ可能な時間の上限、計画行列の条件数。"""
import sys
from common import *
from scipy.optimize import least_squares
from geometry import simulate, W, HH, C, R
rng = np.random.default_rng(5)
part = sys.argv[1]
def hom(h, p):
    q = np.c_[p, np.ones(len(p))] @ np.r_[h, 1].reshape(3, 3).T; return q[:, :2] / q[:, 2:]
def D(p, k): return p * (1 + k * (p ** 2).sum(1, keepdims=True))
def U(p, k):
    q = p.copy()
    for _ in range(12): q = p / (1 + k * (q ** 2).sum(1, keepdims=True))
    return q
if part == "distortion":
    print("## 放射歪曲: ホモグラフィのみ / 現行の片側モデル / 両側モデル。検証点(半数)のP90・最大 px, 推定k (真値)")
    for f, k in ((14, -.03), (24, -.02), (50, -.005)):
        for m in (2, 5, 15):
            A, B, _ = simulate(f, m, k); a = (A - C) / R; b = (B - C) / R; s = .05 / R
            a, b = a + s * rng.standard_normal(a.shape), b + s * rng.standard_normal(b.shape); tr = np.arange(len(a)) % 2 == 0
            x0 = np.r_[1, 0, 0, 0, 1, 0, 0, 0, 0.]
            models = {"H": lambda q, p: hom(q[:8], p), "片側": lambda q, p: D(hom(q[:8], p), q[8]), "両側": lambda q, p: D(hom(q[:8], U(p, q[8])), q[8])}
            o = []
            for n, g in models.items():
                q = least_squares(lambda q: ((g(q, a[tr]) - b[tr]) * R).ravel(), x0, x_scale=[1, 1, 1, 1, 1, 1, .1, .1, .01], loss="soft_l1", f_scale=.3).x
                e = np.hypot(*((g(q, a[~tr]) - b[~tr]) * R).T); o.append(f"{n} P90 {np.quantile(e,.9):.3f} max {e.max():.2f} k {q[8]:+.4f}")
            print(f"{f}mm {m}分 真k {k} | " + " | ".join(o))
if part == "limit":
    print("## 真の対応(誤差0)でも棄却され始める基準画像からの時間[分]。四隅の射影分母w, 局所スケール")
    for f in (14, 20, 24, 35, 50):
        last = None
        for m in list(range(5, 61)):
            A, B, _ = simulate(f, m, 0)
            if len(A) < 40: break
            r = run("align", W, HH, save(np.c_[A, B], "m.f64", np.float64)); 
            if r == "nil": break
            last = m
        a, b = (A - C) / R, (B - C) / R
        q = least_squares(lambda q: ((hom(q, b) - a) * R).ravel(), np.r_[1, 0, 0, 0, 1, 0, 0, 0.]).x
        cs = np.array([[x, y] for x in (-1, 1) for y in (-HH / W, HH / W)]); w = 1 + cs @ q[6:]
        sv = []
        for c in cs:
            e = 1e-4; J = np.c_[(hom(q, c[None] + [e, 0]) - hom(q, c[None]))[0], (hom(q, c[None] + [0, e]) - hom(q, c[None]))[0]] / e; sv += list(np.linalg.svd(J)[1])
        # 計画行列の条件数
        x, y = b.T; u, v = a.T; z = 0 * x; o = z + 1
        M = np.r_[np.c_[x, y, o, z, z, z, -u * x, -u * y], np.c_[z, z, z, x, y, o, -v * x, -v * y]]
        print(f"{f}mm: 成功は{last}分まで / {m}分で棄却 w {w.min():.3f}..{w.max():.3f} スケール {min(sv):.3f}..{max(sv):.3f} 回転 {360*m/1436:.1f}° cond(A) {np.linalg.cond(M):.1f}")
