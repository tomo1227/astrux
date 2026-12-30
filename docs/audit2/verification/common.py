"""監査スクリプト共通部。環境変数 ASTRUX_HARNESS に harness の場所を渡す。"""
import os, subprocess, tempfile
import numpy as np
H = os.environ["ASTRUX_HARNESS"]
TMP = tempfile.mkdtemp(prefix="astrux-audit-")
def run(*a):
    return subprocess.run([H, *map(str, a)], check=True, capture_output=True, text=True).stdout.strip()
def rgba(x):
    """(...,3) または (...) の線形値に不透明アルファを付ける。"""
    x = np.asarray(x, np.float32)
    if x.shape[-1] != 3: x = np.repeat(x[..., None], 3, -1)
    return np.concatenate([x, np.ones(x.shape[:-1] + (1,), np.float32)], -1)
def save(x, name, dtype=np.float32):
    p = f"{TMP}/{name}"; np.asarray(x, dtype).tofile(p); return p
MODES = ("mean median sigmaClipMean kappaSigmaClipping percentileClipMean madClipMean medianSigmaClipMean "
         "winsorizedSigmaClipMean linearFitClipMean generalizedESDMean minHorizonNoise maxHorizonAccuracy").split()
def combine(x, modes, k=2.5, p=0.5, workers=0, weights=None, step=0):
    """x: (N,H,W,3)。本番の StackPixelCombiner.combine を呼ぶ。戻り値 {mode:(H,W,3)}, 時間。"""
    n, h, w = x.shape[:3]
    src = save(rgba(x), "in.f32"); pre = f"{TMP}/o_"
    a = ["combine", ",".join(modes), n, w, h, k, p, src, pre, workers]
    if weights is not None or step: a.append(",".join(map(str, np.ones(n) if weights is None else weights)))
    if step: a.append(step)   # 符号化値の1段 (8bitなら 1/255)
    t = dict(l.split() for l in run(*a).splitlines())
    return {m: np.fromfile(pre + m + ".f32", np.float32).reshape(h, w, 4)[..., :3] for m in modes}, t
