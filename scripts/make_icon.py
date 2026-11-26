#!/usr/bin/env python3
"""生成 HarmonyDrop 的候选应用图标（1024px），用于挑选后打包成 .icns。"""
import math, os
from PIL import Image, ImageDraw, ImageFilter

SS = 4  # 超采样倍数
SIZE = 1024
OUT = os.path.join(os.path.dirname(__file__), "..", "build", "icons")
os.makedirs(OUT, exist_ok=True)


def lerp(a, b, t):
    return tuple(round(a[i] + (b[i] - a[i]) * t) for i in range(3))


def gradient(size, c0, c1, angle_deg=135):
    """对角线性渐变。"""
    w = h = size
    img = Image.new("RGB", (w, h))
    px = img.load()
    rad = math.radians(angle_deg)
    dx, dy = math.cos(rad), math.sin(rad)
    # 投影范围归一化
    vals = [x * dx + y * dy for x in (0, w) for y in (0, h)]
    lo, hi = min(vals), max(vals)
    for y in range(h):
        for x in range(w):
            t = ((x * dx + y * dy) - lo) / (hi - lo)
            px[x, y] = lerp(c0, c1, t)
    return img


def squircle_mask(size, inset, radius):
    """Big Sur 图标网格：内容 824/1024，圆角 185.4/1024。"""
    m = Image.new("L", (size, size), 0)
    d = ImageDraw.Draw(m)
    d.rounded_rectangle(
        [inset, inset, size - inset, size - inset],
        radius=radius, fill=255,
    )
    return m


def arrow(draw, tail, tip, width, head_len, head_w, color):
    """带圆头尾巴 + 三角箭头的实心箭头。tail/tip 都是 (x, y)。"""
    tx, ty = tail
    hx, hy = tip
    dx, dy = hx - tx, hy - ty
    L = math.hypot(dx, dy)
    ux, uy = dx / L, dy / L
    # 箭杆终点（箭头底边中点）
    bx, by = hx - ux * head_len, hy - uy * head_len
    r = width / 2
    draw.line([(tx, ty), (bx, by)], fill=color, width=width, joint="curve")
    for p in ((tx, ty),):
        draw.ellipse([p[0] - r, p[1] - r, p[0] + r, p[1] + r], fill=color)
    # 箭头三角
    px, py = -uy, ux
    draw.polygon(
        [(hx, hy),
         (bx + px * head_w / 2, by + py * head_w / 2),
         (bx - px * head_w / 2, by - py * head_w / 2)],
        fill=color,
    )


def base(c0, c1, angle=135):
    S = SIZE * SS
    bg = gradient(S, c0, c1, angle).convert("RGBA")
    mask = squircle_mask(S, inset=100 * SS, radius=186 * SS)
    icon = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    icon.paste(bg, (0, 0), mask)

    # 顶部柔光，模拟一层高光
    glow = Image.new("L", (S, S), 0)
    gd = ImageDraw.Draw(glow)
    gd.ellipse([-S * 0.25, -S * 0.55, S * 1.25, S * 0.35], fill=70)
    glow = glow.filter(ImageFilter.GaussianBlur(S * 0.05))
    glow = Image.composite(glow, Image.new("L", (S, S), 0), mask)
    white = Image.new("RGBA", (S, S), (255, 255, 255, 255))
    icon = Image.composite(white, icon, glow.point(lambda v: v // 3))

    # 底部轻微压暗
    shade = Image.new("L", (S, S), 0)
    sd = ImageDraw.Draw(shade)
    sd.rectangle([0, S * 0.72, S, S], fill=48)
    shade = shade.filter(ImageFilter.GaussianBlur(S * 0.06))
    shade = Image.composite(shade, Image.new("L", (S, S), 0), mask)
    dark = Image.new("RGBA", (S, S), (10, 12, 40, 255))
    icon = Image.composite(dark, icon, shade.point(lambda v: v // 3))
    return icon, mask


def finish(icon):
    return icon.resize((SIZE, SIZE), Image.LANCZOS)


def variant_a():
    """⇄：上下两支相反方向的箭头。"""
    icon, _ = base((56, 132, 255), (99, 91, 255), 140)
    S = SIZE * SS
    d = ImageDraw.Draw(icon)
    w = int(S * 0.088)
    hl = int(S * 0.155)
    hw = int(S * 0.215)
    white = (255, 255, 255, 255)
    # 上：向右
    arrow(d, (S * 0.255, S * 0.375), (S * 0.745, S * 0.375), w, hl, hw, white)
    # 下：向左
    arrow(d, (S * 0.745, S * 0.625), (S * 0.255, S * 0.625), w, hl, hw, white)
    return finish(icon)


def variant_b():
    """↑↓：上下两支相反方向的箭头。"""
    icon, _ = base((24, 168, 224), (46, 92, 230), 160)
    S = SIZE * SS
    d = ImageDraw.Draw(icon)
    w = int(S * 0.088)
    hl = int(S * 0.155)
    hw = int(S * 0.215)
    white = (255, 255, 255, 255)
    arrow(d, (S * 0.375, S * 0.745), (S * 0.375, S * 0.255), w, hl, hw, white)
    arrow(d, (S * 0.625, S * 0.255), (S * 0.625, S * 0.745), w, hl, hw, white)
    return finish(icon)


def variant_c():
    """两支弯箭头组成的环形循环（互传）。"""
    icon, _ = base((74, 144, 255), (124, 77, 255), 130)
    S = SIZE * SS
    d = ImageDraw.Draw(icon)
    w = int(S * 0.085)
    hl = int(S * 0.15)
    hw = int(S * 0.21)
    white = (255, 255, 255, 255)
    # 上半弧：从左到右
    box = [S * 0.255, S * 0.255, S * 0.745, S * 0.745]
    d.arc(box, start=160, end=340, fill=white, width=w)
    # 上半弧末端（约 -20°）加向右下的箭头
    import math as _m
    cx, cy = S * 0.5, S * 0.5
    r = S * 0.245
    a = _m.radians(-20)
    tip = (cx + r * _m.cos(a) + S * 0.02, cy + r * _m.sin(a) + S * 0.01)
    tail = (cx + r * _m.cos(a), cy + r * _m.sin(a))
    arrow(d, tail, tip, w, hl, hw, white)
    # 下半弧：从右到左
    d.arc(box, start=-20, end=160, fill=white, width=w)
    a2 = _m.radians(160)
    tail2 = (cx + r * _m.cos(a2), cy + r * _m.sin(a2))
    tip2 = (tail2[0] - S * 0.02, tail2[1] - S * 0.01)
    arrow(d, tail2, tip2, w, hl, hw, white)
    return finish(icon)


# --- 导出 .icns -------------------------------------------------------------

def export_icns(src_png, out_icns):
    """把 1024px 母版转成 macOS .icns（iconutil 需要标准 iconset 目录）。"""
    import subprocess, shutil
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
    for name, fn in (("A_arrows_h", variant_a), ("B_arrows_v", variant_b), ("C_cycle", variant_c)):
        img = fn()
        path = os.path.join(OUT, name + ".png")
        img.save(path)
        small = img.resize((128, 128), Image.LANCZOS)
        small.save(os.path.join(OUT, name + "_128.png"))
        print("saved", path)
    root = os.path.join(os.path.dirname(__file__), "..")
    export_icns(os.path.join(root, "build", "icons", "A_arrows_h.png"),
                os.path.join(root, "Resources", "AppIcon.icns"))