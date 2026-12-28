"""センサー値(黒レベル減算後の緑)と各デコード結果のアフィン適合残差。直線なら残差は小さい。"""
import sys, rawpy
from common import *
f = sys.argv[1]; p = f"{TMP}/r_"; run("raw", f, p); r = rawpy.imread(f); z = r.sizes; w = r.raw_image_visible.astype(float) - 512; c = r.raw_colors_visible
for i, (x, y) in enumerate(((1000, 1000), (4000, 2500))):
    t, l = z.crop_top_margin + z.crop_height - y - 1024, z.crop_left_margin + x; s = np.s_[t:t + 1024, l:l + 1024]
    b = lambda v: np.nanmean(v.reshape(32, 32, 32, 32), (1, 3)).ravel(); R, G, B = (b(np.where(np.isin(c[s], k), w[s], np.nan)) for k in ((0,), (1, 3), (2,)))
    for k in ("lin", "app"):
        v = np.fromfile(p + k + ".f32", np.float32).reshape(2, 1024, 1024, 4)[i, ..., 1].astype(float); v = b(v); M = np.c_[R, G, B, np.ones_like(G)]
        e = v - M @ np.linalg.lstsq(M, v, rcond=None)[0]; print("領域", i, k, "R,G,Bの線形結合+定数での R² = %.5f" % (1 - e.var() / v.var()), "相対残差RMS %.2f%%" % (100 * e.std() / v.mean()))
