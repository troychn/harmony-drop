import os
from PIL import Image, ImageDraw

SRC = "build/icons/A_arrows_h.png"
img = Image.open(SRC).convert("RGBA")
sizes = [16, 32, 48, 64, 128, 256]
sheet = Image.new("RGBA", (760, 340), (245, 245, 247, 255))
d = ImageDraw.Draw(sheet)
x = 20
for s in sizes:
    small = img.resize((s, s), Image.LANCZOS)
    sheet.alpha_composite(small, (x, 30))
    d.text((x, 300), f"{s}px", fill=(60, 60, 60))
    x += s + 24
# 深色底展示
dark = Image.new("RGBA", (760, 160), (28, 28, 30, 255))
x = 20
for s in [32, 64, 128]:
    small = img.resize((s, s), Image.LANCZOS)
    dark.alpha_composite(small, (x, 16))
    x += s + 24
sheet.alpha_composite(dark, (0, 340))
sheet.save("build/icons/preview_small.png")
print("ok", sheet.size)
