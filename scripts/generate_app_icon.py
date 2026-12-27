import os
import sys
import math
import subprocess
import shutil
from PIL import Image, ImageDraw, ImageFont

def create_master_icon(output_path):
    size = 1024
    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    draw = ImageDraw.Draw(img)

    margin = 72
    chip_box = [margin, margin, size - margin, size - margin]
    corner_radius = 180

    for i in range(12):
        spread = 12 - i
        alpha = int(12 * (1.0 - i / 12.0))
        glow_box = [margin - spread, margin - spread, size - margin + spread, size - margin + spread]
        draw.rounded_rectangle(glow_box, radius=corner_radius + spread, fill=None, outline=(56, 189, 248, alpha), width=2)

    bg_canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    bg_draw = ImageDraw.Draw(bg_canvas)
    for y in range(margin, size - margin):
        ratio = (y - margin) / float(size - 2 * margin)
        r = int(14 + ratio * (24 - 14))
        g = int(20 + ratio * (32 - 20))
        b = int(35 + ratio * (48 - 35))
        bg_draw.line([(margin, y), (size - margin, y)], fill=(r, g, b, 255))

    mask = Image.new("L", (size, size), 0)
    mask_draw = ImageDraw.Draw(mask)
    mask_draw.rounded_rectangle(chip_box, radius=corner_radius, fill=255)

    img.paste(bg_canvas, (0, 0), mask)

    border_draw = ImageDraw.Draw(img)
    border_draw.rounded_rectangle(chip_box, radius=corner_radius, fill=None, outline=(56, 189, 248, 160), width=4)

    inner_margin = 160
    inner_box = [inner_margin, inner_margin, size - inner_margin, size - inner_margin]
    inner_radius = 90

    inner_canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    inner_draw = ImageDraw.Draw(inner_canvas)
    for y in range(inner_margin, size - inner_margin):
        ratio = (y - inner_margin) / float(size - 2 * inner_margin)
        r = int(24 + ratio * (15 - 24))
        g = int(32 + ratio * (22 - 32))
        b = int(52 + ratio * (38 - 52))
        inner_draw.line([(inner_margin, y), (size - inner_margin, y)], fill=(r, g, b, 255))

    inner_mask = Image.new("L", (size, size), 0)
    inner_mask_draw = ImageDraw.Draw(inner_mask)
    inner_mask_draw.rounded_rectangle(inner_box, radius=inner_radius, fill=255)

    img.paste(inner_canvas, (0, 0), inner_mask)

    chip_border = ImageDraw.Draw(img)
    chip_border.rounded_rectangle(inner_box, radius=inner_radius, fill=None, outline=(139, 92, 246, 200), width=3)

    num_pins = 7
    pin_len = 36
    step = (size - 2 * inner_margin) / (num_pins + 1)
    for i in range(1, num_pins + 1):
        coord = inner_margin + i * step
        chip_border.line([(inner_margin - pin_len, coord), (inner_margin, coord)], fill=(56, 189, 248, 220), width=4)
        chip_border.line([(size - inner_margin, coord), (size - inner_margin + pin_len, coord)], fill=(139, 92, 246, 220), width=4)
        chip_border.line([(coord, inner_margin - pin_len), (coord, inner_margin)], fill=(56, 189, 248, 220), width=4)
        chip_border.line([(coord, size - inner_margin), (coord, size - inner_margin + pin_len)], fill=(139, 92, 246, 220), width=4)

    center_x = size // 2
    center_y = size // 2 - 30

    nodes = [
        (center_x, center_y - 120),
        (center_x - 120, center_y - 40),
        (center_x + 120, center_y - 40),
        (center_x - 80, center_y + 80),
        (center_x + 80, center_y + 80),
        (center_x, center_y)
    ]

    for i in range(len(nodes)):
        for j in range(i + 1, len(nodes)):
            x1, y1 = nodes[i]
            x2, y2 = nodes[j]
            dist = math.hypot(x2 - x1, y2 - y1)
            if dist < 210:
                chip_border.line([(x1, y1), (x2, y2)], fill=(125, 211, 252, 160), width=3)

    for nx, ny in nodes:
        chip_border.ellipse([nx - 16, ny - 16, nx + 16, ny + 16], fill=(14, 165, 233, 255), outline=(224, 242, 254, 255), width=3)

    chip_border.ellipse([center_x - 22, center_y - 22, center_x + 22, center_y + 22], fill=(168, 85, 247, 255), outline=(243, 232, 255, 255), width=4)

    text_canvas = ImageDraw.Draw(img)
    font = None
    system_font_paths = [
        "/System/Library/Fonts/SFPro-Bold.otf",
        "/System/Library/Fonts/SFCompact-Bold.ttf",
        "/System/Library/Fonts/Helvetica.ttc",
        "/System/Library/Fonts/Supplemental/Arial Bold.ttf"
    ]
    for font_path in system_font_paths:
        if os.path.exists(font_path):
            try:
                font = ImageFont.truetype(font_path, 110)
                break
            except Exception:
                continue

    if font is None:
        font = ImageFont.load_default()

    label = "MLX"
    bbox = text_canvas.textbbox((0, 0), label, font=font)
    tw = bbox[2] - bbox[0]
    th = bbox[3] - bbox[1]
    tx = center_x - tw // 2
    ty = size // 2 + 130

    text_canvas.text((tx + 2, ty + 2), label, fill=(10, 15, 25, 200), font=font)
    text_canvas.text((tx, ty), label, fill=(255, 255, 255, 255), font=font)

    subtitle_font = None
    for font_path in system_font_paths:
        if os.path.exists(font_path):
            try:
                subtitle_font = ImageFont.truetype(font_path, 40)
                break
            except Exception:
                continue
    if subtitle_font:
        sub = "STATION"
        sbbox = text_canvas.textbbox((0, 0), sub, font=subtitle_font)
        stw = sbbox[2] - sbbox[0]
        stx = center_x - stw // 2
        sty = ty + th + 18
        text_canvas.text((stx, sty), sub, fill=(56, 189, 248, 220), font=subtitle_font)

    img.save(output_path, "PNG")

def generate_icns(master_png, output_icns):
    iconset_dir = master_png + ".iconset"
    if os.path.exists(iconset_dir):
        shutil.rmtree(iconset_dir)
    os.makedirs(iconset_dir, exist_ok=True)

    sizes = [
        (16, "icon_16x16.png"),
        (32, "icon_16x16@2x.png"),
        (32, "icon_32x32.png"),
        (64, "icon_32x32@2x.png"),
        (128, "icon_128x128.png"),
        (256, "icon_128x128@2x.png"),
        (256, "icon_256x256.png"),
        (512, "icon_256x256@2x.png"),
        (512, "icon_512x512.png"),
        (1024, "icon_512x512@2x.png"),
    ]

    for s, name in sizes:
        dest = os.path.join(iconset_dir, name)
        subprocess.run(["sips", "-z", str(s), str(s), master_png, "--out", dest], check=True, stdout=subprocess.DEVNULL)

    subprocess.run(["iconutil", "-c", "icns", iconset_dir, "-o", output_icns], check=True)
    shutil.rmtree(iconset_dir)

if __name__ == "__main__":
    if len(sys.argv) < 3:
        print("Usage: generate_app_icon.py <output_png> <output_icns>")
        sys.exit(1)
    png_target = sys.argv[1]
    icns_target = sys.argv[2]
    create_master_icon(png_target)
    generate_icns(png_target, icns_target)
