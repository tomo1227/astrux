"""ワーカー数と合成時間 (3回の中央値)。出力の完全一致も確かめる。"""
from common import *
rng = np.random.default_rng(1); x = .1 + .01 * rng.standard_normal((20, 900, 1200, 3), dtype=np.float32); ms = ["median", "sigmaClipMean", "winsorizedSigmaClipMean"]; ref = None
for w in (0, 1, 2, 4, 8):
    T = []
    for _ in range(3): o, t = combine(x, ms, workers=w); ref = ref or o; T.append([float(t[m]) for m in ms])
    print("既定" if w == 0 else w, all(np.array_equal(o[m], ref[m]) for m in ms), dict(zip(ms, np.median(T, 0).round(3).tolist())))
