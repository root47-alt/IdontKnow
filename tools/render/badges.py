"""Makes the badge pictures (512x512, for Config.Badges) from the store renders.

    python3 tools/render/badges.py --fonts <dir with LilitaOne-Regular.ttf> \
        --renders build/renders --out store/badges

Roblox shows badges as circles, so everything important stays inside the
circle and the corners are transparent.
"""

import argparse
import os

from PIL import Image, ImageDraw, ImageEnhance, ImageFilter, ImageFont

parser = argparse.ArgumentParser()
parser.add_argument("--fonts", required=True)
parser.add_argument("--renders", default="build/renders")
parser.add_argument("--out", default="store/badges")
args = parser.parse_args()

FONT = os.path.join(args.fonts, "LilitaOne-Regular.ttf")
SIZE = 512
SCALE = 2  # drawn at twice the size, then scaled down for smooth edges
OUTLINE = (34, 22, 60)
WHITE = (255, 255, 255)

# key: render, crop box centre (fractions of the render), crop height (fraction),
# ring colours (outer, inner), big text (or None), ribbon text, text colours.
BADGES = {
    "Welcome": {
        "render": "mascot.png",
        "centre": (0.5, 0.5),
        "height": 1.0,
        "ring": ((120, 230, 80), (40, 160, 50)),
        "big": None,
        "ribbon": "WELCOME!",
        "ribbon_fill": ((120, 230, 80), (40, 160, 50)),
    },
    "FullFactory": {
        "render": "machines.png",
        "centre": (0.42, 0.55),
        "height": 0.9,
        "ring": ((255, 226, 110), (230, 150, 20)),
        "big": "MAX",
        "big_fill": ((255, 236, 120), (255, 160, 30)),
        "ribbon": "FULL FACTORY",
        "ribbon_fill": ((255, 226, 110), (230, 150, 20)),
    },
    "FirstRebirth": {
        "render": "hub.png",
        "centre": (0.655, 0.43),
        "height": 0.78,
        "ring": ((255, 170, 215), (230, 70, 150)),
        "big": None,
        "ribbon": "REBIRTH!",
        "ribbon_fill": ((255, 170, 215), (230, 70, 150)),
    },
    "Millionaire": {
        "render": "aerial.png",
        "centre": (0.5, 0.5),
        "height": 1.0,
        "ring": ((255, 236, 120), (220, 140, 10)),
        "big": "$1M",
        "big_fill": ((255, 246, 150), (255, 170, 30)),
        "ribbon": "MILLIONAIRE",
        "ribbon_fill": ((255, 226, 110), (230, 150, 20)),
        "tint": (255, 200, 60),
    },
    "Rebirth5": {
        "render": "hub.png",
        "centre": (0.655, 0.43),
        "height": 0.78,
        "ring": ((200, 150, 255), (120, 60, 220)),
        "big": "x5",
        "big_fill": ((240, 220, 255), (190, 130, 255)),
        "ribbon": "REBIRTH x5",
        "ribbon_fill": ((200, 150, 255), (120, 60, 220)),
        "tint": (150, 90, 255),
    },
}


def gradient(size, top, bottom):
    w, h = size
    column = Image.new("RGB", (1, h))
    for y in range(h):
        t = y / max(1, h - 1)
        column.putpixel((0, y), tuple(int(top[i] + (bottom[i] - top[i]) * t) for i in range(3)))
    return column.resize((w, h))


def crop_square(img, centre, height):
    w, h = img.size
    side = int(min(h * height, w, h))
    cx, cy = int(w * centre[0]), int(h * centre[1])
    left = max(0, min(w - side, cx - side // 2))
    top = max(0, min(h - side, cy - side // 2))
    return img.crop((left, top, left + side, top + side))


def outlined_text(draw_on, text, font_size, centre, fill, stroke):
    """Chunky outlined text with a vertical gradient fill and a drop shadow."""
    font = ImageFont.truetype(FONT, font_size)
    box = font.getbbox(text, stroke_width=stroke)
    w, h = box[2] - box[0], box[3] - box[1]
    layer = Image.new("RGBA", (w + 40, h + 40), (0, 0, 0, 0))
    origin = (20 - box[0], 20 - box[1])
    shadow = Image.new("RGBA", layer.size, (0, 0, 0, 0))
    ImageDraw.Draw(shadow).text(
        (origin[0], origin[1] + stroke), text, font=font, fill=(0, 0, 0, 120), stroke_width=stroke, stroke_fill=(0, 0, 0, 120)
    )
    shadow = shadow.filter(ImageFilter.GaussianBlur(stroke / 2))
    layer.alpha_composite(shadow)
    ImageDraw.Draw(layer).text(origin, text, font=font, fill=OUTLINE + (255,), stroke_width=stroke, stroke_fill=OUTLINE + (255,))
    mask = Image.new("L", layer.size, 0)
    ImageDraw.Draw(mask).text(origin, text, font=font, fill=255)
    layer.paste(gradient(layer.size, *fill), (0, 0), mask)
    x = int(centre[0] - layer.size[0] / 2)
    y = int(centre[1] - layer.size[1] / 2)
    draw_on.alpha_composite(layer, (x, y))


def fit_font(text, max_width, start, stroke):
    size = start
    while size > 10:
        font = ImageFont.truetype(FONT, size)
        box = font.getbbox(text, stroke_width=stroke)
        if box[2] - box[0] <= max_width:
            return size
        size -= 4
    return size


def make_badge(key, spec):
    s = SIZE * SCALE
    render = Image.open(os.path.join(args.renders, spec["render"])).convert("RGB")
    art = crop_square(render, spec["centre"], spec["height"]).resize((s, s), Image.LANCZOS)
    art = ImageEnhance.Color(art).enhance(1.15)
    if spec.get("tint"):
        overlay = Image.new("RGB", art.size, spec["tint"])
        art = Image.blend(art, overlay, 0.18)
    if spec.get("big"):
        # Soften the picture behind big text so the text reads at small sizes.
        art = Image.blend(art, art.filter(ImageFilter.GaussianBlur(10)), 0.6)
        art = ImageEnhance.Brightness(art).enhance(0.9)
    badge = Image.new("RGBA", (s, s), (0, 0, 0, 0))

    # Ring: outline, colour band, then the picture inside.
    ring_outer = int(s * 0.012)
    ring_width = int(s * 0.06)
    ImageDraw.Draw(badge).ellipse((ring_outer, ring_outer, s - ring_outer, s - ring_outer), fill=OUTLINE + (255,))
    band = gradient((s, s), *spec["ring"]).convert("RGBA")
    band_mask = Image.new("L", (s, s), 0)
    inset = ring_outer + int(s * 0.012)
    ImageDraw.Draw(band_mask).ellipse((inset, inset, s - inset, s - inset), fill=255)
    badge.paste(band, (0, 0), band_mask)
    inner = inset + ring_width
    ImageDraw.Draw(badge).ellipse((inner - 6, inner - 6, s - inner + 6, s - inner + 6), fill=OUTLINE + (255,))
    art_mask = Image.new("L", (s, s), 0)
    ImageDraw.Draw(art_mask).ellipse((inner, inner, s - inner, s - inner), fill=255)
    badge.paste(art.convert("RGBA"), (0, 0), art_mask)

    # A soft shine at the top of the picture.
    shine = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    ImageDraw.Draw(shine).ellipse((int(s * 0.2), int(s * 0.1), int(s * 0.8), int(s * 0.42)), fill=(255, 255, 255, 46))
    shine = shine.filter(ImageFilter.GaussianBlur(s * 0.03))
    shine_mask = Image.new("L", (s, s), 0)
    shine_mask.paste(art_mask)
    badge.paste(Image.alpha_composite(badge, shine), (0, 0), shine_mask)

    if spec.get("big"):
        stroke = int(s * 0.022)
        size = fit_font(spec["big"], int(s * 0.62), int(s * 0.36), stroke)
        outlined_text(badge, spec["big"], size, (s / 2, s * 0.44), spec["big_fill"], stroke)

    # Ribbon across the lower part, kept inside the circle.
    ribbon_h = int(s * 0.16)
    ribbon_w = int(s * 0.74)
    rx0 = (s - ribbon_w) // 2
    ry0 = int(s * 0.66)
    ribbon = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    rd = ImageDraw.Draw(ribbon)
    rd.rounded_rectangle((rx0 - 8, ry0 - 8, rx0 + ribbon_w + 8, ry0 + ribbon_h + 8), radius=ribbon_h // 2 + 8, fill=OUTLINE + (255,))
    fill_mask = Image.new("L", (s, s), 0)
    ImageDraw.Draw(fill_mask).rounded_rectangle((rx0, ry0, rx0 + ribbon_w, ry0 + ribbon_h), radius=ribbon_h // 2, fill=255)
    ribbon.paste(gradient((s, s), *spec["ribbon_fill"]).convert("RGBA"), (0, 0), fill_mask)
    badge.alpha_composite(ribbon)
    stroke = int(s * 0.012)
    size = fit_font(spec["ribbon"], int(ribbon_w * 0.86), int(ribbon_h * 0.78), stroke)
    outlined_text(badge, spec["ribbon"], size, (s / 2, ry0 + ribbon_h / 2), ((255, 255, 255), (235, 235, 245)), stroke)

    return badge.resize((SIZE, SIZE), Image.LANCZOS)


os.makedirs(args.out, exist_ok=True)
for key, spec in BADGES.items():
    path = os.path.join(args.out, key + ".png")
    make_badge(key, spec).save(path, optimize=True)
    print("Made", path)
