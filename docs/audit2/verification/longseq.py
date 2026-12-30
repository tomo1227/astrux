"""長時間の固定撮影(基準=先頭 または 中央): 本番パイプラインの採用枚数。引数: 焦点距離mm first|middle|swap|last"""
import sys
from common import *
f_mm, ref = float(sys.argv[1]), sys.argv[2]; W, HH, N, DT = 1536, 1024, 24, 1.5
rng = np.random.default_rng(21); f = f_mm / 35.9 * W; a, l = np.radians(40), np.radians(35)
ax = np.array([0, np.cos(a) * np.sin(l) + np.sin(a) * np.cos(l), np.sin(a) * np.sin(l) - np.cos(a) * np.cos(l)])
K = np.array([[0, -ax[2], ax[1]], [ax[2], 0, -ax[0]], [-ax[1], ax[0], 0]])
v = rng.standard_normal((60000, 3)); v /= np.linalg.norm(v, axis=1, keepdims=True); mag = rng.uniform(0, 1, len(v)) ** 3
dens = 350 / (W * HH); keep = rng.uniform(size=len(v)) < min(1, dens * 4 * np.pi * f * f / len(v)); v, mag = v[keep], mag[keep]; frames = []
for i in range(N):
    t = 2 * np.pi * i * DT / 1436.07; R = np.eye(3) + np.sin(t) * K + (1 - np.cos(t)) * K @ K; u = v @ R.T; u, m = u[u[:, 2] > .05], mag[u[:, 2] > .05]
    p = u[:, :2] / u[:, 2:] * f + [W / 2, HH / 2]; ok = (p > 12).all(1) & (p < [W - 12, HH - 12]).all(1); im = np.full((HH, W), .03); g = np.arange(-7, 8)
    for (x, y), b in zip(p[ok], m[ok]):
        X, Y = int(x), int(y); im[Y - 7:Y + 8, X - 7:X + 8] += (.03 + .5 * b) * np.exp(-((Y + g + .5 - y)[:, None] ** 2 + (X + g + .5 - x) ** 2) / 2.2)
    frames.append(im + .002 * rng.standard_normal(im.shape))
if ref == "middle": frames.insert(0, frames.pop(N // 2))
if ref == "swap": frames[0], frames[N // 2] = frames[N // 2], frames[0]   # アプリの並べ方 (基準と先頭を入れ替える)
if ref == "last": frames[0], frames[-1] = frames[-1], frames[0]
src = save(rgba(np.clip(frames, 0, 1)), "l.f32"); q = [H, *map(str, ("full", N, W, HH, src, f"{TMP}/lo.f32", "mean", "automatic", 2.5, "none", 0))]
p = subprocess.Popen(q, stdout=subprocess.PIPE, text=True)
if len(sys.argv) > 3 and sys.argv[3] != "frames": subprocess.run(["sample", str(p.pid), "8", "-file", sys.argv[3]], capture_output=True)
print(f"{f_mm}mm 基準={ref} 星{ok.sum()}個/枚 全{(N-1)*DT}分:", p.communicate()[0].strip())
if sys.argv[-1] == "frames": print("コマごとの対応数/P90(-は不採用):", run("frames", N, W, HH, src))
