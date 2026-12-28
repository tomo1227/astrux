"""固定三脚の幾何: 本番の StarRegistration / StarAlignment / radialCoefficient を合成星野で評価する。"""
from common import *
rng = np.random.default_rng(11)
W, HH = 7008, 4672; C = np.array([W / 2, HH / 2]); R = W / 2
def simulate(f_mm, minutes, k1, n=250, noise=.05, lat=35., alt=40., out=0):
    f = f_mm / 35.9 * W                      # 35mm判の横幅35.9mm
    und = lambda q: q                        # 理想座標
    def dist(p):                             # 放射歪曲 r_d = r_u (1 + k1 r²)、rは半幅で正規化
        r2 = (p ** 2).sum(1, keepdims=True) / R ** 2; return p * (1 + k1 * r2)
    p = rng.uniform(-.5, .5, (n * 3, 2)) * [W, HH]
    v = np.c_[p / f, np.ones(len(p))]; v /= np.linalg.norm(v, axis=1, keepdims=True)
    # カメラ: 方位は南、仰角 alt。天の北極を回転軸として回す
    a, l = np.radians(alt), np.radians(lat)
    axis = np.array([0, np.cos(a) * np.sin(l) + np.sin(a) * np.cos(l), np.sin(a) * np.sin(l) - np.cos(a) * np.cos(l)])
    t = 2 * np.pi * minutes / 1436.07
    K = np.array([[0, -axis[2], axis[1]], [axis[2], 0, -axis[0]], [-axis[1], axis[0], 0]])
    Rm = np.eye(3) + np.sin(t) * K + (1 - np.cos(t)) * K @ K
    u = v @ Rm.T; q = u[:, :2] / u[:, 2:] * f
    A, B = dist(p) + C, dist(q) + C
    ok = (B > 20).all(1) & (B < [W - 20, HH - 20]).all(1) & (A > 20).all(1) & (A < [W - 20, HH - 20]).all(1) & (u[:, 2] > .1)
    A, B = A[ok][:n], B[ok][:n]
    s = np.hypot(*(B - A).T)
    return A, B, s
if __name__ == "__main__":
    print("## f[mm] 分 k1 | 星の移動px(中央値/最大) | 三角形照合 | 位置合わせ(真の対応+重心雑音0.05px)")
    for f, k1 in ((14, 0), (14, -.03), (24, 0), (24, -.02), (50, 0), (50, -.005)):
        for mins in (.5, 2, 5, 15, 30, 60):
            A, B, s = simulate(f, mins, k1)
            if len(A) < 40: print(f, mins, k1, "重なり不足", len(A)); continue
            a, b = A + .05 * rng.standard_normal(A.shape), B + .05 * rng.standard_normal(B.shape)
            i = rng.permutation(len(a))[:150]; j = rng.permutation(len(a))[:150]
            reg = run("register", W, HH, save(a[i], "a.f64", np.float64), save(b[j], "b.f64", np.float64))
            al = run("align", W, HH, save(np.c_[a, b], "m.f64", np.float64))
            print(f, mins, k1, f"| {np.median(s):.0f}/{s.max():.0f} | {reg} | {al}")
    print("## 最小二乗ソルバーの比較 (24mm, 5分)")
    A, B, s = simulate(24, 5, 0); m = save(np.c_[A, B], "m.f64", np.float64)
    for z in ("qr", "svd", "normal"): print(z, run("align", W, HH, m, z))
