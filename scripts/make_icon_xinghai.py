#!/usr/bin/env python3
"""生成「星海互联」的候选应用图标（1024px 母版），挑选后导出为 .icns。"""
import math
import os
import random
import shutil
import subprocess

from PIL import Image, ImageDraw, ImageFilter

SS = 4
SIZE = 1024
S = SIZE * SS
ROOT = os.path.join(os.path.dirname(__file__), "..")
OUT = os.path.join(ROOT, "build", "icons_xinghai")
os.makedirs(OUT, exist_ok=True)


def lerp(a, b, t):
    return tuple(round(a[i] + (b[i] - a[i]) * t) for i in range(3))


def gradient(size, stops, angle_deg=135):
    """按角度做线性多段渐变，返回 RGB 图。"""
    img = Image.new("RGB", (size, size))
    px = img.load()
    rad = math.radians(angle_deg)
    dx, dy = math.cos(rad), math.sin(rad)
    vals = [x * dx + y * dy for x in (0, size) for y in (0, size)]
    lo, hi = min(vals), max(vals)
    for y in range(size):
        for x in range(size):
            t = ((x * dx + y * dy) - lo) / (hi - lo)
            for i in range(len(stops) - 1):
                p0, c0 = stops[i]
                p1, c1 = stops[i + 1]
                if t <= p1 or i == len(stops) - 2:
                    tt = max(0.0, min(1.0, (t - p0) / (p1 - p0)))
                    px[x, y] = lerp(c0, c1, tt)
                    break
    return img


def squircle_mask(size, inset, radius):
    """Big Sur 图标网格：内容 824/1024，圆角 185.4/1024。"""
    m = Image.new("L", (size, size), 0)
    d = ImageDraw.Draw(m)
    d.rounded_rectangle([inset, inset, size - inset, size - inset], radius=radius, fill=255)
    return m


def rgba_layer():
    return Image.new("RGBA", (S, S), (0, 0, 0, 0))


def glow_from_mask(mask, color, radius, strength=1.0):
    alpha = mask.filter(ImageFilter.GaussianBlur(radius))
    if strength != 1.0:
        alpha = alpha.point(lambda v: max(0, min(255, int(v * strength))))
    layer = Image.new("RGBA", (S, S), color + (255,))
    layer.putalpha(alpha)
    return layer


def composite_masked(base, layer, mask):
    return Image.composite(layer, Image.new("RGBA", (S, S), (0, 0, 0, 0)), mask)


def base_icon():
    bg = gradient(SIZE, [(0.0, (5, 18, 40)), (0.52, (7, 30, 58)), (1.0, (2, 9, 22))], 125)
    bg = bg.resize((S, S), Image.LANCZOS).convert("RGBA")
    mask = squircle_mask(S, inset=100 * SS, radius=186 * SS)
    icon = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    icon.paste(bg, (0, 0), mask)

    # 右上冷光 + 左下海光
    for cx, cy, rx, ry, color, alpha, blur in [
        (0.66, 0.25, 0.55, 0.42, (28, 126, 190), 72, 0.075),
        (0.24, 0.74, 0.50, 0.38, (18, 126, 142), 52, 0.085),
        (0.52, 0.48, 0.34, 0.26, (34, 86, 180), 30, 0.10),
    ]:
        layer = rgba_layer()
        d = ImageDraw.Draw(layer)
        d.ellipse([(cx - rx) * S, (cy - ry) * S, (cx + rx) * S, (cy + ry) * S],
                  fill=color + (alpha,))
        layer = layer.filter(ImageFilter.GaussianBlur(S * blur))
        icon = Image.alpha_composite(icon, layer)

    # 顶部柔和高光
    hi = Image.new("L", (S, S), 0)
    hd = ImageDraw.Draw(hi)
    hd.ellipse([-S * 0.28, -S * 0.62, S * 1.28, S * 0.28], fill=44)
    hi = hi.filter(ImageFilter.GaussianBlur(S * 0.065))
    hi = Image.composite(hi, Image.new("L", (S, S), 0), mask)
    white = Image.new("RGBA", (S, S), (255, 255, 255, 255))
    white.putalpha(hi)
    icon = Image.alpha_composite(icon, white)

    # 底部压暗，增加纵深
    shade = Image.new("L", (S, S), 0)
    sd = ImageDraw.Draw(shade)
    sd.rectangle([0, S * 0.70, S, S], fill=76)
    shade = shade.filter(ImageFilter.GaussianBlur(S * 0.07))
    shade = Image.composite(shade, Image.new("L", (S, S), 0), mask)
    dark = Image.new("RGBA", (S, S), (1, 7, 18, 255))
    dark.putalpha(shade)
    icon = Image.alpha_composite(icon, dark)
    return icon, mask


def sparkle_points(cx, cy, outer, inner_ratio=0.18, rotation=-90):
    pts = []
    for i in range(8):
        a = math.radians(rotation + i * 45)
        r = outer if i % 2 == 0 else outer * inner_ratio
        pts.append((cx + r * math.cos(a), cy + r * math.sin(a)))
    return pts


def draw_stars(icon, mask, seed=7):
    rng = random.Random(seed)
    layer = rgba_layer()
    d = ImageDraw.Draw(layer)
    for _ in range(34):
        x = rng.uniform(0.13, 0.87) * S
        y = rng.uniform(0.13, 0.78) * S
        r = rng.uniform(1.2, 4.6) * SS
        a = rng.randint(26, 130)
        d.ellipse([x - r, y - r, x + r, y + r], fill=(214, 244, 255, a))
    for x, y, r, a in [
        (0.21, 0.29, 0.014, 120),
        (0.77, 0.34, 0.010, 90),
        (0.30, 0.55, 0.008, 70),
    ]:
        d.polygon(sparkle_points(x * S, y * S, r * S, 0.20), fill=(226, 249, 255, a))
    layer = layer.filter(ImageFilter.GaussianBlur(0.9 * SS))
    icon = Image.alpha_composite(icon, composite_masked(icon, layer, mask))
    return icon


def orbit_layer(cx, cy, rx, ry, angle_deg, width, color, alpha):
    rot = math.radians(angle_deg)
    pts = []
    for i in range(361):
        a = math.radians(i)
        x = cx * S + rx * S * math.cos(a) * math.cos(rot) - ry * S * math.sin(a) * math.sin(rot)
        y = cy * S + rx * S * math.cos(a) * math.sin(rot) + ry * S * math.sin(a) * math.cos(rot)
        pts.append((x, y))
    mask = Image.new("L", (S, S), 0)
    md = ImageDraw.Draw(mask)
    md.line(pts, fill=255, width=int(width * S), joint="curve")
    layer = glow_from_mask(mask, color, S * 0.028, 0.75)
    core = Image.new("RGBA", (S, S), color + (alpha,))
    core.putalpha(mask)
    return layer, core


def node(icon, x, y, r, color, glow_color, glow_alpha=1.0):
    layer = rgba_layer()
    d = ImageDraw.Draw(layer)
    d.ellipse([x * S - r * S, y * S - r * S, x * S + r * S, y * S + r * S],
              fill=color + (255,))
    glow = layer.filter(ImageFilter.GaussianBlur(S * 0.022))
    if glow_alpha != 1.0:
        glow.putalpha(glow.getchannel("A").point(lambda v: int(v * glow_alpha)))
    icon = Image.alpha_composite(icon, glow)
    icon = Image.alpha_composite(icon, layer)
    return icon


def wave(icon, phase=0.0, y0=0.705, amp=0.045, tilt=-0.025, half=0.033, alpha=1.0):
    n = 420
    top, bottom, center = [], [], []
    for i in range(n + 1):
        t = i / n
        x = 0.10 + 0.80 * t
        y = y0 + amp * math.sin(2 * math.pi * (t * 0.95 + 0.03 + phase)) + tilt * t
        # 两端稍微收窄，避免像一条横杠
        hw = half * (0.78 + 0.22 * math.sin(math.pi * t))
        dy = amp * 2 * math.pi * 0.95 * math.cos(2 * math.pi * (t * 0.95 + 0.03 + phase)) + tilt
        norm = math.hypot(1.0, dy)
        nx, ny = -dy / norm, 1.0 / norm
        center.append((x * S, y * S))
        top.append(((x + nx * hw) * S, (y + ny * hw) * S))
        bottom.append(((x - nx * hw) * S, (y - ny * hw) * S))
    poly = top + bottom[::-1]
    mask = Image.new("L", (S, S), 0)
    ImageDraw.Draw(mask).polygon(poly, fill=255)

    # 海面：把浪线以下压成更深的颜色
    sea_mask = Image.new("L", (S, S), 0)
    sea_poly = bottom + [(S, S), (0, S)]
    ImageDraw.Draw(sea_mask).polygon(sea_poly, fill=255)
    sea = Image.new("RGBA", (S, S), (2, 13, 30, 112))
    icon = Image.alpha_composite(icon, composite_masked(icon, sea, sea_mask))

    # 浪的辉光
    glow = glow_from_mask(mask, (44, 198, 235), S * 0.038, 0.75)
    icon = Image.alpha_composite(icon, glow)

    # 浪身：横向青蓝到青绿
    grad = Image.new("RGB", (SIZE, 1))
    stops = [(0.00, (45, 130, 255)), (0.38, (58, 196, 255)),
             (0.62, (74, 233, 232)), (0.82, (54, 220, 190)), (1.00, (66, 138, 255))]
    gp = grad.load()
    for x in range(SIZE):
        t = x / (SIZE - 1)
        for i in range(len(stops) - 1):
            p0, c0 = stops[i]
            p1, c1 = stops[i + 1]
            if t <= p1 or i == len(stops) - 2:
                gp[x, 0] = lerp(c0, c1, max(0.0, min(1.0, (t - p0) / (p1 - p0))))
                break
    grad = grad.resize((S, S), Image.LANCZOS).convert("RGBA")
    grad.putalpha(mask.point(lambda v: int(v * alpha)))
    icon = Image.alpha_composite(icon, grad)

    # 浪脊高光
    crest = Image.new("L", (S, S), 0)
    ImageDraw.Draw(crest).line([(x, y - half * 0.22 * S) for x, y in center],
                               fill=190, width=max(1, int(0.0055 * S)), joint="curve")
    crest = crest.filter(ImageFilter.GaussianBlur(0.0015 * S))
    crest_layer = Image.new("RGBA", (S, S), (222, 252, 255, 255))
    crest_layer.putalpha(crest)
    icon = Image.alpha_composite(icon, crest_layer)

    # 下方细浪，像倒影
    thin = Image.new("L", (S, S), 0)
    ImageDraw.Draw(thin).line([(x, y + 0.052 * S) for x, y in center],
                              fill=58, width=max(1, int(0.0045 * S)), joint="curve")
    thin_layer = Image.new("RGBA", (S, S), (115, 238, 255, 255))
    thin_layer.putalpha(thin)
    icon = Image.alpha_composite(icon, thin_layer)
    return icon


def central_star(icon, cx=0.50, cy=0.425, outer=0.098):
    pts = sparkle_points(cx * S, cy * S, outer * S, 0.17)
    mask = Image.new("L", (S, S), 0)
    ImageDraw.Draw(mask).polygon(pts, fill=255)
    glow = glow_from_mask(mask, (86, 222, 255), S * 0.034, 0.95)
    icon = Image.alpha_composite(icon, glow)
    core = Image.new("RGBA", (S, S), (255, 255, 255, 255))
    core.putalpha(mask)
    icon = Image.alpha_composite(icon, core)
    # 极小的内星，让中心更亮
    inner = Image.new("L", (S, S), 0)
    ImageDraw.Draw(inner).polygon(sparkle_points(cx * S, cy * S, outer * 0.35 * S, 0.20), fill=255)
    inner_layer = Image.new("RGBA", (S, S), (223, 251, 255, 255))
    inner_layer.putalpha(inner)
    icon = Image.alpha_composite(icon, inner_layer)
    return icon


def finish(icon, mask):
    out = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    out.paste(icon, (0, 0), mask)
    return out.resize((SIZE, SIZE), Image.LANCZOS)


def variant_a():
    """星轨 + 海浪：一颗星在倾斜星轨中央，下面一道青蓝海浪。"""
    icon, mask = base_icon()
    icon = draw_stars(icon, mask, seed=7)
    # 星轨
    ring_glow, ring_core = orbit_layer(0.50, 0.445, 0.300, 0.112, -18, 0.0052, (170, 242, 255), 150)
    icon = Image.alpha_composite(icon, ring_glow)
    icon = Image.alpha_composite(icon, ring_core)
    # 轨道两端节点
    rot = math.radians(-18)
    for ang, col, gcol in [(194, (107, 237, 255), (80, 220, 255)), (14, (228, 251, 255), (150, 240, 255))]:
        a = math.radians(ang)
        x = 0.50 + 0.300 * math.cos(a) * math.cos(rot) - 0.112 * math.sin(a) * math.sin(rot)
        y = 0.445 + 0.300 * math.cos(a) * math.sin(rot) + 0.112 * math.sin(a) * math.cos(rot)
        icon = node(icon, x, y, 0.0165, col, gcol, 0.9)
    # 海浪
    icon = wave(icon)
    # 主星
    icon = central_star(icon)
    return finish(icon, mask)


def variant_b():
    """双星连线：一颗星与一颗光点由弧线相连，下面是海浪。"""
    icon, mask = base_icon()
    icon = draw_stars(icon, mask, seed=11)
    # 连接弧
    pts = []
    for i in range(101):
        t = i / 100
        # 三次贝塞尔
        x = (1 - t) ** 3 * 0.40 + 3 * (1 - t) ** 2 * t * 0.48 + 3 * (1 - t) * t * t * 0.63 + t ** 3 * 0.70
        y = (1 - t) ** 3 * 0.40 + 3 * (1 - t) ** 2 * t * 0.31 + 3 * (1 - t) * t * t * 0.38 + t ** 3 * 0.47
        pts.append((x * S, y * S))
    arc = Image.new("L", (S, S), 0)
    ImageDraw.Draw(arc).line(pts, fill=255, width=int(0.008 * S), joint="curve")
    icon = Image.alpha_composite(icon, glow_from_mask(arc, (74, 214, 255), S * 0.032, 0.8))
    arc_core = Image.new("RGBA", (S, S), (155, 242, 255, 205))
    arc_core.putalpha(arc)
    icon = Image.alpha_composite(icon, arc_core)
    # 左星、右光点
    icon = central_star(icon, 0.40, 0.40, 0.082)
    icon = node(icon, 0.70, 0.47, 0.024, (232, 253, 255), (110, 236, 255), 1.0)
    icon = wave(icon, phase=0.10, y0=0.710)
    return finish(icon, mask)


def contact_sheet(paths, out_path):
    W, H = 1280, 640
    sheet = Image.new("RGBA", (W, H), (246, 247, 249, 255))
    d = ImageDraw.Draw(sheet)
    x = 40
    for path in paths:
        img = Image.open(path).convert("RGBA")
        big = img.resize((300, 300), Image.LANCZOS)
        sheet.alpha_composite(big, (x, 80))
        d.text((x, 395), os.path.basename(path), fill=(30, 35, 45, 255))
        for i, pt in enumerate((16, 32, 64, 128)):
            sm = img.resize((pt, pt), Image.LANCZOS)
            sheet.alpha_composite(sm, (x + i * 42, 440))
            d.text((x + i * 42, 470 + pt), str(pt), fill=(90, 95, 105, 255))
        x += 400
    sheet.convert("RGB").save(out_path)
    print("sheet:", out_path)


def export_icns(src_png, out_icns):
    base = os.path.splitext(out_icns)[0]
    iconset = base + ".iconset"
    shutil.rmtree(iconset, ignore_errors=True)
    os.makedirs(iconset)
    img = Image.open(src_png).convert("RGBA")
    for pt in (16, 32, 128, 256, 512):
        img.resize((pt, pt), Image.LANCZOS).save(os.path.join(iconset, f"icon_{pt}x{pt}.png"))
        img.resize((pt * 2, pt * 2), Image.LANCZOS).save(os.path.join(iconset, f"icon_{pt}x{pt}@2x.png"))
    subprocess.run(["iconutil", "-c", "icns", iconset, "-o", out_icns], check=True)
    shutil.rmtree(iconset, ignore_errors=True)
    print("icns:", out_icns, os.path.getsize(out_icns), "bytes")


if __name__ == "__main__":
    paths = []
    for name, fn in (("A_orbit_wave", variant_a), ("B_two_stars", variant_b)):
        img = fn()
        path = os.path.join(OUT, name + ".png")
        img.save(path)
        img.resize((128, 128), Image.LANCZOS).save(os.path.join(OUT, name + "_128.png"))
        paths.append(path)
        print("saved", path)
    contact_sheet(paths, os.path.join(OUT, "contact.png"))
