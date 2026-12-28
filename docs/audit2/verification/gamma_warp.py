"""既定の補間がsRGB符号化値に対して行われているかを、画素単位の予測と比べて確かめる。"""
from common import *
from scipy.ndimage import map_coordinates
W, HH = 768, 512; enc = lambda v: np.where(v <= .0031308, 12.92 * v, 1.055 * np.maximum(v, 1e-9) ** (1 / 2.4) - .055)
dec = lambda v: np.where(v <= .04045, v / 12.92, ((v + .055) / 1.055) ** 2.4)
gx, gy = np.meshgrid(np.arange(40, W - 40, 48.), np.arange(40, HH - 40, 48.)); rx, ry = gx.ravel(), gy.ravel()
yy, xx = np.mgrid[0:HH, 0:W] + .5
for name, px in (("similarity", 0), ("projective", 2e-5)):
    dx, dy = 3.5, 2.5; den = lambda x, y: 1 + px * (x - W / 2) + px * (y - HH / 2)
    T = lambda x, y: ((x - W / 2 + dx) / den(x, y) + W / 2, (y - HH / 2 + dy) / den(x, y) + HH / 2)
    mx, my = T(rx, ry); im = np.full((HH, W), .02)
    for x, y in zip(mx, my):
        a, b = int(x) - 10, int(y) - 10; im[b:b + 21, a:a + 21] += .4 * np.exp(-((xx[b:b + 21, a:a + 21] - x) ** 2 + (yy[b:b + 21, a:a + 21] - y) ** 2) / (2 * 1.06 ** 2))
    m = save(np.c_[rx, HH - ry, mx, HH - my], "m.f64", np.float64); src = save(rgba(im), "s.f32"); q = T(xx, yy); c = [q[1] - .5, q[0] - .5]
    lin = map_coordinates(im, c, order=1, mode="nearest"); gam = dec(map_coordinates(enc(im), c, order=1, mode="nearest"))
    s = np.s_[30:-30, 30:-30]; F = (im - .02).sum()
    for tag in ("linear", "srgb", "srgb-linearized"):
        i = run("warp", W, HH, src, m, "automatic,lanczos3", f"{TMP}/g_", 0, tag).split("\n")[0]
        for k in ("automatic", "lanczos3"):
            o = np.fromfile(f"{TMP}/g_{k}.f32", np.float32).reshape(HH, W, 4)[..., 1]
            n = "" if k != "automatic" else f" | RMS差: 線形Bilinear予測 {np.sqrt(((o-lin)[s]**2).mean()):.1e}, 符号化値Bilinear予測 {np.sqrt(((o-gam)[s]**2).mean()):.1e}"
            print(name, i, f"入力={tag} {k}: 総フラックス誤差 {100*((o-.02)[s].sum()/F-1):+.2f}%{n}")
