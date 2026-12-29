"""A21: 同じ星像で明るさだけを変えたときの、フレーム品質の指標。横長の星像でも調べる。"""
import re
from common import *
W, HH = 640, 480; gx, gy = np.meshgrid(np.arange(40, W - 30, 48.), np.arange(40, HH - 30, 48.)); gx, gy = gx.ravel()[:64], gy.ravel()[:64]
yy, xx = np.mgrid[0:HH, 0:W] + .5
def measure(fx, fy, snr, seed):
    rng = np.random.default_rng(seed); im = np.full((HH, W), .02); x, y = gx + rng.uniform(-.5, .5, gx.size), gy + rng.uniform(-.5, .5, gx.size)
    for a, b in zip(x, y):
        c = np.s_[int(b) - 14:int(b) + 15, int(a) - 14:int(a) + 15]; im[c] += .3 * np.exp(-((xx[c] - a) ** 2 / (2 * (fx / 2.35482) ** 2) + (yy[c] - b) ** 2 / (2 * (fy / 2.35482) ** 2)))
    o = run("quality", W, HH, save(rgba(im + .3 / snr * rng.standard_normal(im.shape)), "q.f32"), save(np.c_[x, HH - y], "q.f64", np.float64))
    return [float(re.search(k + r": ([\d.]+)", o)[1]) for k in ("fwhm", "hfd", "roundness", "concentration", "count")] if o != "nil" else [np.nan] * 5
for fx, fy in ((2., 2.), (3., 3.), (5., 5.), (4., 3.)):
    for snr in (12, 25, 50, 200):
        v = np.mean([measure(fx, fy, snr, s) for s in range(4)], 0); print(f"FWHM {fx}x{fy}px SNR {snr}: fwhm {v[0]:.2f} hfd {v[1]:.2f} 真円度 {v[2]:.2f} PSF Signal/SNR {v[3] / snr:.2f} 星 {v[4]:.0f}")
