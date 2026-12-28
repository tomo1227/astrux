"""RAW読込経路の線形性: アプリの経路・CIRAWFilter既定・線形設定を同じ画素で比べる。"""
import sys
from common import *
p = f"{TMP}/r_"; print(run("raw", sys.argv[1], p))
A = {k: np.fromfile(p + k + ".f32", np.float32).reshape(2, 1024, 1024, 4)[..., 1] for k in ("app", "def", "lin")}
box = lambda x: x[:, :1024].reshape(2, 128, 8, 128, 8).mean((2, 4)).ravel()
L, D, X = box(A["lin"]), box(A["def"]), box(A["app"])
print("アプリ経路 vs CIRAWFilter既定: 相対差の中央値", np.median(abs(X - D) / np.maximum(D, 1e-6)))
print("線形値の分位ごとの 出力/線形 の比 (一定なら線形)")
q = np.quantile(L, [.001, .05, .25, .5, .75, .95, .99, .999, 1])
for a, b in zip(q[:-1], q[1:]):
    m = (L >= a) & (L <= b); print(f"線形 {L[m].mean():.5f} | app {X[m].mean():.5f} 比 {X[m].mean()/L[m].mean():.3f} | def 比 {D[m].mean()/L[m].mean():.3f}")
m = (L > np.quantile(L, .01)) & (L < np.quantile(L, .999)) & (X > 0) & (L > 0); print("log-log 傾き(1なら線形)", np.polyfit(np.log(L[m]), np.log(X[m]), 1)[0])
print("負値の割合 app/lin", (A["app"] < 0).mean(), (A["lin"] < 0).mean(), "最大 app", A["app"].max())
