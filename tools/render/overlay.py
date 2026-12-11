"""Adds the title and captions to the rendered store images (Pillow).

    python3 tools/render/overlay.py --fonts <dir with LilitaOne-Regular.ttf> \
        --renders build/renders --out store

Makes store/icon.png (512x512), store/icon_plain.png and store/thumbnail_*.png
(1920x1080). Every caption describes a real feature of the game and what its
picture shows. --tiles <dir> also writes copies at the sizes Roblox shows.
"""

import argparse
import os

from PIL import Image, ImageDraw, ImageEnhance, ImageFilter, ImageFont

parser = argparse.ArgumentParser()
parser.add_argument("--fonts", required=True)
parser.add_argument("--renders", default="build/renders")
parser.add_argument("--out", default="store")
parser.add_argument("--tiles", default="", help="also write tile-size copies here, to check they read small")
args = parser.parse_args()

TITLE_FONT = os.path.join(args.fonts, "LilitaOne-Regular.ttf")
OUTLINE = (34, 22, 60)
SLIME_TOP = (190, 255, 110)
SLIME_BOTTOM = (70, 205, 60)
GOLD_TOP = (255, 236, 120)
GOLD_BOTTOM = (255, 160, 30)
PINK_TOP = (255, 170, 215)
PINK_BOTTOM = (240, 80, 160)
WHITE = (255, 255, 255)


def gradient(size, top, bottom):
    w, h = size
    img = Image.new("RGB", (w, h))
    px = img.load()
    for y in range(h):
        t = y / max(1, h - 1)
        c = tuple(int(top[i] + (bottom[i] - top[i]) * t) for i in range(3))
        for x in range(w):
            px[x, y] = c
    return img


def text_block(lines, size, top, bottom, stroke, align="left", spacing=0.92):
    """Renders lines of chunky outlined gradient text on a transparent canvas."""
    font = ImageFont.truetype(TITLE_FONT, size)
    pad = stroke * 2 + 8
    boxes = [font.getbbox(line) for line in lines]
    widths = [b[2] - b[0] for b in boxes]
    line_h = int(size * spacing)
    w = max(widths) + pad * 2
    h = line_h * (len(lines) - 1) + (boxes[-1][3]) + pad * 2
    canvas = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    shadow = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    sd = ImageDraw.Draw(shadow)
    od = ImageDraw.Draw(canvas)
    mask = Image.new("L", (w, h), 0)
    md = ImageDraw.Draw(mask)
    for i, line in enumerate(lines):
        if align == "center":
            x = (w - widths[i]) // 2 - boxes[i][0]
        else:
            x = pad - boxes[i][0]
        y = pad + i * line_h
        sd.text((x + stroke * 0.5, y + stroke * 0.9), line, font=font, fill=(0, 0, 0, 150), stroke_width=stroke, stroke_fill=(0, 0, 0, 150))
        od.text((x, y), line, font=font, fill=OUTLINE + (255,), stroke_width=stroke, stroke_fill=OUTLINE + (255,))
        md.text((x, y), line, font=font, fill=255)
    shadow = shadow.filter(ImageFilter.GaussianBlur(stroke * 0.6))
    fill = gradient((w, h), top, bottom).convert("RGBA")
    canvas.paste(fill, (0, 0), mask)
    out = Image.alpha_composite(shadow, canvas)
    return out


def place(base, block, x, y, rotate=0.0, anchor="topleft"):
    if rotate:
        block = block.rotate(rotate, resample=Image.BICUBIC, expand=True)
    bx, by = x, y
    if anchor == "center":
        bx, by = x - block.width // 2, y - block.height // 2
    elif anchor == "topright":
        bx = x - block.width
    elif anchor == "topcenter":
        bx = x - block.width // 2
    elif anchor == "bottomcenter":
        bx, by = x - block.width // 2, y - block.height
    elif anchor == "bottomleft":
        by = y - block.height
    base.alpha_composite(block, (int(bx), int(by)))


def pill(base, text, x, y, size, color, anchor="topleft", rotate=0.0):
    """A rounded sticker with white outlined text (e.g. '+10% CASH PER FRIEND')."""
    font = ImageFont.truetype(TITLE_FONT, size)
    box = font.getbbox(text)
    tw, th = box[2] - box[0], box[3] - box[1]
    padx, pady = int(size * 0.55), int(size * 0.32)
    stroke = max(3, size // 9)
    w, h = tw + padx * 2 + stroke * 2, th + pady * 2 + stroke * 2
    sticker = Image.new("RGBA", (w + 16, h + 16), (0, 0, 0, 0))
    d = ImageDraw.Draw(sticker)
    d.rounded_rectangle((8, 12, w + 8, h + 12), radius=h // 2, fill=(0, 0, 0, 110))
    d.rounded_rectangle((8, 8, w + 8, h + 8), radius=h // 2, fill=color + (255,), outline=OUTLINE + (255,), width=stroke)
    d.text((8 + padx + stroke - box[0], 8 + pady + stroke - box[1]), text, font=font, fill=WHITE, stroke_width=max(2, stroke - 1), stroke_fill=OUTLINE)
    place(base, sticker, x, y, rotate=rotate, anchor=anchor)


def load(name, size):
    path = os.path.join(args.renders, name)
    img = Image.open(path).convert("RGB")
    if img.size != size:
        img = img.resize(size, Image.LANCZOS)
    # A little extra punch: Roblox thumbnails are shown small and next to very
    # colourful neighbours.
    img = ImageEnhance.Color(img).enhance(1.22)
    img = ImageEnhance.Contrast(img).enhance(1.06)
    return img.convert("RGBA")


def vignette(img, strength=0.35):
    w, h = img.size
    mask = Image.new("L", (w, h), 0)
    d = ImageDraw.Draw(mask)
    d.ellipse((-w * 0.25, -h * 0.35, w * 1.25, h * 1.35), fill=255)
    mask = mask.filter(ImageFilter.GaussianBlur(min(w, h) * 0.12))
    dark = Image.new("RGBA", (w, h), (20, 10, 40, int(255 * strength)))
    edges = Image.eval(mask, lambda v: 255 - v)
    return Image.alpha_composite(img, Image.composite(dark, Image.new("RGBA", (w, h), (0, 0, 0, 0)), edges))


os.makedirs(args.out, exist_ok=True)
THUMB = (1920, 1080)
PURPLE = (138, 92, 255)
PINK = (255, 95, 170)
BLUE = (70, 170, 255)
ORANGE = (255, 150, 30)
written = []


def save(img, name):
    path = os.path.join(args.out, name)
    img.convert("RGB").save(path, optimize=True)
    written.append(path)


# Rules for every caption (Roblox's thumbnail guidance):
# - it says what the picture shows and what the game really has;
# - nothing important in the bottom fifth: Roblox draws the player count there;
# - it must still read on a tile about 384 pixels wide, so few, big words.
# The game's name is not repeated: Roblox prints it next to every tile.

# 1. The fully built factory fills the frame; one short line.
img = vignette(load("factory.png", THUMB), 0.25)
pill(img, "BUILD YOUR SLIME EMPIRE!", 50, 36, 104, PURPLE, rotate=2)
save(img, "thumbnail_1_factory.png")

# 2. Close-up: slime changes colour under the x2 and x3 upgraders, then sells.
img = vignette(load("upgrade.png", THUMB), 0.25)
title = text_block(["UPGRADE", "YOUR SLIME!"], 132, GOLD_TOP, GOLD_BOTTOM, 13, align="center")
place(img, title, 1890, 6, anchor="topright")
pill(img, "UP TO x3 VALUE", 1870, 770, 84, PINK, anchor="topright", rotate=-3)
save(img, "thumbnail_2_upgrade.png")

# 3. The Slime Rocket, the reward for rebirthing, with its owner.
img = vignette(load("rebirth.png", THUMB), 0.25)
title = text_block(["REBIRTH", "FOR MORE", "CASH!"], 176, PINK_TOP, PINK_BOTTOM, 15)
place(img, title, 60, 40, rotate=3)
pill(img, "UNLOCK THE SLIME ROCKET", 80, 640, 70, BLUE, rotate=3)
save(img, "thumbnail_3_rebirth.png")

# 4. Friends between two neighbouring factories (+10% cash per friend in the
# server). The sticker sits under the title, not on the bottom edge.
img = vignette(load("friends.png", THUMB), 0.25)
title = text_block(["PLAY WITH FRIENDS!"], 168, SLIME_TOP, SLIME_BOTTOM, 15, align="center")
place(img, title, 960, 20, anchor="topcenter")
pill(img, "+10% CASH PER FRIEND", 960, 210, 84, ORANGE, anchor="topcenter")
save(img, "thumbnail_4_friends.png")

# 5. Event art (not a store thumbnail): use it for a Roblox Event when a 2x
# cash weekend runs.
img = vignette(load("weekend.png", THUMB), 0.25)
title = text_block(["2x SLIME WEEKEND!"], 150, GOLD_TOP, GOLD_BOTTOM, 14)
place(img, title, 1890, 16, anchor="topright")
pill(img, "DOUBLE CASH!", 540, 196, 62, PURPLE)
save(img, "thumbnail_5_weekend.png")

# Icon: Gloopy in front of the conveyors, plain and with a banner.
icon = load("icon.png", (512, 512))
save(icon, "icon_plain.png")
banner = text_block(["TYCOON"], 118, GOLD_TOP, GOLD_BOTTOM, 12, align="center")
place(icon, banner, 256 - banner.width // 2, 512 - banner.height + 8)
save(icon, "icon.png")

for path in written:
    size = os.path.getsize(path)
    assert size < 3_000_000, f"{path} is over Roblox's 3 MB limit"

# Small copies at the sizes Roblox shows them (icon about 150 px, thumbnail
# tiles about 384 px wide): look at these before uploading.
if args.tiles:
    os.makedirs(args.tiles, exist_ok=True)
    for path in written:
        img = Image.open(path)
        width = 150 if img.width == img.height else 384
        small = img.resize((width, round(img.height * width / img.width)), Image.LANCZOS)
        small.save(os.path.join(args.tiles, os.path.basename(path)))
    print("Tile-size copies written to", args.tiles)

print("Store images written to", args.out)
