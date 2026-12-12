"""Draws the icons for the game passes and developer products (Pillow only).

    python3 tools/render/shop_icons.py --fonts <dir with LilitaOne-Regular.ttf> \
        [--out store] [--sheet build/shop_icons_sheet.png]

Writes one 512x512 PNG per key of Config.GamePasses and Config.Products:
store/passes/<Key>.png and store/products/<Key>.png. Upload each one as the
image of its pass or product, or Roblox shows its grey default picture on the
Store page and in the purchase prompt.

Each picture says what the item is and nothing more: the only words are ones
that are true of the item ("2x", "VIP", "30 MIN"). Roblox shows pass icons in
a circle, so everything that matters stays inside the circle. Same palette,
dark outline and chunky font as the game icon and the badges.
"""

import argparse
import math
import os

from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont

parser = argparse.ArgumentParser()
parser.add_argument("--fonts", required=True)
parser.add_argument("--out", default="store")
parser.add_argument("--sheet", default="", help="also write a contact sheet of all ten here")
args = parser.parse_args()

FONT = os.path.join(args.fonts, "LilitaOne-Regular.ttf")
S = 1024  # drawing size; saved at half that
OUT = 512

OUTLINE = (34, 22, 60)
WHITE = (255, 255, 255)
SLIME = ((190, 255, 110), (70, 205, 60))
SLIME_DARK = ((110, 225, 70), (40, 160, 50))
GOLD = ((255, 240, 130), (255, 165, 30))
GOLD_DARK = ((240, 170, 40), (200, 120, 10))
PINK = ((255, 170, 215), (240, 80, 160))
PURPLE = ((190, 150, 255), (120, 70, 235))
ORANGE = ((255, 190, 90), (255, 110, 30))
STEEL = ((225, 232, 245), (140, 150, 185))
STEEL_DARK = ((150, 160, 195), (90, 96, 135))
DARK = ((90, 80, 130), (52, 44, 86))
WOOD = ((225, 160, 95), (160, 95, 50))
RED = ((255, 120, 120), (225, 50, 70))
GLASS = ((235, 246, 255), (190, 220, 250))
PAPER = ((255, 255, 255), (222, 226, 245))


# ---------------------------------------------------------------------------
# Drawing helpers
# ---------------------------------------------------------------------------


def gradient(size, top, bottom):
    w, h = size
    img = Image.new("RGB", (1, max(1, h)))
    px = img.load()
    for y in range(h):
        t = y / max(1, h - 1)
        px[0, y] = tuple(int(top[i] + (bottom[i] - top[i]) * t) for i in range(3))
    return img.resize((w, max(1, h)))


def grow(mask, by):
    """The mask, made `by` pixels fatter all round (for outlines)."""
    if by <= 0:
        return mask
    blurred = mask.filter(ImageFilter.GaussianBlur(by / 2))
    return blurred.point(lambda v: 255 if v > 24 else 0).filter(ImageFilter.GaussianBlur(1))


def paint(layer, mask, colors, stroke=16):
    """Fills the mask with a top-to-bottom gradient and a dark outline."""
    box = mask.getbbox()
    if not box:
        return
    if stroke > 0:
        layer.paste(Image.new("RGB", layer.size, OUTLINE), (0, 0), grow(mask, stroke))
    fill = gradient((layer.width, box[3] - box[1]), colors[0], colors[1])
    full = Image.new("RGB", layer.size, colors[1])
    full.paste(fill, (0, box[1]))
    layer.paste(full, (0, 0), mask)


def shape(layer, draw_fn, colors, stroke=16, rotate=0.0, pivot=None):
    """draw_fn(draw) draws the shape in white (fill=255) on a black mask."""
    mask = Image.new("L", layer.size, 0)
    draw_fn(ImageDraw.Draw(mask))
    if rotate:
        mask = mask.rotate(rotate, resample=Image.BICUBIC, center=pivot or (layer.width / 2, layer.height / 2))
    paint(layer, mask, colors, stroke)
    return mask


def new_layer():
    return Image.new("RGBA", (S, S), (0, 0, 0, 0))


def put(base, layer, scale=1.0, dx=0, dy=0, rotate=0.0, shadow=True):
    """Pastes a layer, scaled about the middle, with a soft drop shadow."""
    if rotate:
        layer = layer.rotate(rotate, resample=Image.BICUBIC)
    if scale != 1.0:
        size = int(S * scale)
        small = layer.resize((size, size), Image.LANCZOS)
        layer = new_layer()
        layer.paste(small, ((S - size) // 2, (S - size) // 2))
    if dx or dy:
        layer = ImageChops.offset(layer, int(dx), int(dy))
    if shadow:
        alpha = layer.getchannel("A")
        dark = Image.new("RGBA", (S, S), (20, 10, 40, 0))
        dark.putalpha(ImageChops.offset(alpha, 0, 18).filter(ImageFilter.GaussianBlur(14)).point(lambda v: int(v * 0.45)))
        base.alpha_composite(dark)
    base.alpha_composite(layer)


def background(top, bottom, glow=(255, 255, 255), rays=True):
    """Gradient square with a soft light in the middle and faint sun rays."""
    img = gradient((S, S), top, bottom).convert("RGBA")
    if rays:
        fan = Image.new("L", (S, S), 0)
        d = ImageDraw.Draw(fan)
        for i in range(12):
            a0 = math.radians(i * 30 - 7)
            a1 = math.radians(i * 30 + 7)
            d.polygon(
                [(S / 2, S / 2), (S / 2 + math.cos(a0) * S, S / 2 + math.sin(a0) * S), (S / 2 + math.cos(a1) * S, S / 2 + math.sin(a1) * S)],
                fill=38,
            )
        img.paste(Image.new("RGBA", (S, S), glow + (255,)), (0, 0), fan.filter(ImageFilter.GaussianBlur(3)))
    light = Image.new("L", (S, S), 0)
    ImageDraw.Draw(light).ellipse((S * 0.14, S * 0.14, S * 0.86, S * 0.86), fill=120)
    img.paste(Image.new("RGBA", (S, S), glow + (255,)), (0, 0), light.filter(ImageFilter.GaussianBlur(S * 0.12)))
    return img


def text(layer, words, cx, cy, size, colors, stroke=18, rotate=0.0):
    font = ImageFont.truetype(FONT, size)
    mask = Image.new("L", layer.size, 0)
    ImageDraw.Draw(mask).text((cx, cy), words, font=font, fill=255, anchor="mm")
    if rotate:
        mask = mask.rotate(rotate, resample=Image.BICUBIC, center=(cx, cy))
    paint(layer, mask, colors, stroke)


def coin(layer, cx, cy, r, stroke=14):
    shape(layer, lambda d: d.ellipse((cx - r, cy - r, cx + r, cy + r), fill=255), GOLD, stroke)
    shape(layer, lambda d: d.ellipse((cx - r * 0.76, cy - r * 0.76, cx + r * 0.76, cy + r * 0.76), fill=255), GOLD_DARK, 0)
    shape(layer, lambda d: d.ellipse((cx - r * 0.66, cy - r * 0.66, cx + r * 0.66, cy + r * 0.66), fill=255), GOLD, 0)
    font = ImageFont.truetype(FONT, int(r * 1.25))
    ImageDraw.Draw(layer).text((cx, cy - r * 0.04), "$", font=font, fill=(190, 110, 10, 255), anchor="mm")


def sparkle(layer, cx, cy, r, color=WHITE):
    d = ImageDraw.Draw(layer)
    t = r * 0.22
    d.polygon([(cx, cy - r), (cx + t, cy - t), (cx + r, cy), (cx + t, cy + t), (cx, cy + r), (cx - t, cy + t), (cx - r, cy), (cx - t, cy - t)], fill=color + (255,))


def shine(layer, box, radius=20, alpha=110):
    """A soft white highlight (a rounded bar) on top of what is drawn."""
    glint = Image.new("RGBA", layer.size, (0, 0, 0, 0))
    ImageDraw.Draw(glint).rounded_rectangle(box, radius=radius, fill=(255, 255, 255, alpha))
    layer.alpha_composite(glint)


def slime_drips(layer, x0, x1, y, depth, colors=SLIME, stroke=14, drips=4):
    """A band of slime along y with drips hanging down from it."""

    def draw(d):
        d.rounded_rectangle((x0, y - depth * 0.5, x1, y + depth * 0.35), radius=depth * 0.4, fill=255)
        step = (x1 - x0) / drips
        for i in range(drips):
            cx = x0 + step * (i + 0.5)
            long = depth * (0.9 + 0.7 * ((i * 7) % 3) / 2)
            w = step * 0.3
            d.rounded_rectangle((cx - w, y, cx + w, y + long), radius=w, fill=255)

    shape(layer, draw, colors, stroke)


# ---------------------------------------------------------------------------
# The ten pictures
# ---------------------------------------------------------------------------


def double_cash():
    img = background((150, 240, 120), (40, 170, 90))
    coins = new_layer()
    coin(coins, 345, 345, 165)
    coin(coins, 680, 345, 165)
    put(img, coins)
    words = new_layer()
    text(words, "2x", 512, 660, 430, (WHITE, (200, 255, 170)), 24, rotate=4)
    put(img, words)
    sparkle(img, 512, 175, 46)
    sparkle(img, 180, 600, 34)
    sparkle(img, 850, 610, 38)
    return img


def auto_collect():
    img = background((170, 150, 255), (90, 70, 220))
    magnet = new_layer()
    pivot = (512, 430)

    def horseshoe(d):
        d.pieslice((282, 200, 742, 660), 180, 360, fill=255)
        d.rectangle((282, 428, 742, 560), fill=255)
        d.pieslice((402, 320, 622, 540), 180, 360, fill=0)
        d.rectangle((402, 428, 622, 700), fill=0)

    def tips(d):
        d.rectangle((282, 560, 402, 670), fill=255)
        d.rectangle((622, 560, 742, 670), fill=255)

    shape(magnet, horseshoe, RED, 18, rotate=38, pivot=pivot)
    shape(magnet, tips, STEEL, 18, rotate=38, pivot=pivot)
    put(img, magnet, dx=-90, dy=-70)
    # Coins flying to the magnet's poles, with pull lines.
    pull = new_layer()
    d = ImageDraw.Draw(pull)
    for x0, y0, x1, y1 in ((560, 560, 640, 650), (640, 470, 760, 520), (470, 640, 500, 760)):
        d.line((x0, y0, x1, y1), fill=WHITE + (230,), width=16)
    put(img, pull, shadow=False)
    coins = new_layer()
    coin(coins, 730, 730, 105)
    coin(coins, 860, 520, 72)
    coin(coins, 520, 860, 72)
    put(img, coins)
    sparkle(img, 830, 250, 40)
    return img


def turbo_droppers():
    img = background((255, 220, 120), (255, 140, 50))
    # Speed lines behind the machine.
    lines = new_layer()
    d = ImageDraw.Draw(lines)
    for y, x0, x1 in ((300, 80, 330), (400, 40, 300), (500, 100, 330), (640, 60, 360), (760, 120, 400)):
        d.rounded_rectangle((x0, y - 13, x1, y + 13), radius=13, fill=WHITE + (235,))
    put(img, lines, shadow=False)
    m = new_layer()
    shape(m, lambda d: d.rounded_rectangle((410, 150, 690, 400), radius=36, fill=255), GLASS)
    shape(m, lambda d: d.rounded_rectangle((436, 235, 664, 400), radius=20, fill=255), SLIME, 0)
    shine(m, (446, 180, 476, 380), 15, 150)
    shape(m, lambda d: d.rounded_rectangle((385, 112, 715, 165), radius=18, fill=255), DARK)
    shape(m, lambda d: d.rounded_rectangle((350, 420, 750, 650), radius=30, fill=255), PAPER)
    shape(m, lambda d: d.rounded_rectangle((335, 385, 765, 440), radius=18, fill=255), SLIME)
    shape(m, lambda d: d.polygon([(450, 650), (650, 650), (610, 735), (490, 735)], fill=255), DARK)
    shape(m, lambda d: d.rounded_rectangle((515, 730, 585, 790), radius=12, fill=255), SLIME)
    # Two blobs in the air: it drops faster.
    shape(m, lambda d: d.ellipse((498, 800, 602, 904), fill=255), SLIME)
    shine(m, (520, 818, 548, 846), 14, 170)
    put(img, m, dx=40, dy=-20)
    bolt = new_layer()
    shape(bolt, lambda d: d.polygon([(330, 420), (210, 640), (300, 640), (240, 850), (430, 580), (330, 580), (400, 420)], fill=255), GOLD, 18)
    put(img, bolt, dx=-40, dy=40)
    return img


def vip():
    img = background((200, 160, 255), (110, 60, 220))
    c = new_layer()
    shape(c, lambda d: d.polygon([(300, 560), (250, 300), (400, 430), (512, 210), (624, 430), (774, 300), (724, 560)], fill=255), GOLD, 18)
    shape(c, lambda d: d.rounded_rectangle((286, 540, 738, 620), radius=24, fill=255), GOLD_DARK, 18)
    for x, y in ((250, 290), (512, 200), (774, 290)):
        shape(c, lambda d, x=x, y=y: d.ellipse((x - 40, y - 40, x + 40, y + 40), fill=255), GOLD, 16)
    for x, colors in ((400, PINK), (512, SLIME), (624, PINK)):
        shape(c, lambda d, x=x: d.ellipse((x - 26, 554, x + 26, 606), fill=255), colors, 8)
    shine(c, (345, 455, 372, 520), 13, 130)
    put(img, c, dy=-10)
    words = new_layer()
    text(words, "VIP", 512, 765, 250, GOLD, 22)
    put(img, words)
    sparkle(img, 170, 470, 38)
    sparkle(img, 850, 450, 44)
    sparkle(img, 690, 160, 30)
    return img


def night_shift():
    img = background((36, 34, 110), (88, 60, 170), glow=(150, 150, 255), rays=False)
    stars = ImageDraw.Draw(img)
    for x, y, r in ((170, 250, 9), (300, 150, 7), (420, 300, 6), (250, 420, 6), (860, 420, 8), (520, 130, 8), (760, 110, 6), (130, 520, 6), (900, 300, 5)):
        stars.ellipse((x - r, y - r, x + r, y + r), fill=(255, 255, 230, 255))
    sparkle(img, 330, 300, 34, (255, 250, 200))
    moon = new_layer()

    def crescent(d):
        d.ellipse((470, 130, 810, 470), fill=255)
        d.ellipse((400, 90, 700, 390), fill=0)

    shape(moon, crescent, ((255, 250, 180), (255, 205, 80)), 18)
    put(img, moon, dx=30, dy=10)
    f = new_layer()
    # The factory: saw-tooth roof, a slime tank, lit windows.
    shape(f, lambda d: d.rounded_rectangle((250, 470, 350, 660), radius=30, fill=255), GLASS)
    shape(f, lambda d: d.rounded_rectangle((268, 540, 332, 660), radius=14, fill=255), SLIME, 0)
    shape(f, lambda d: d.rounded_rectangle((236, 440, 364, 482), radius=14, fill=255), DARK)

    def body(d):
        d.rectangle((190, 660, 834, 900), fill=255)
        for i in range(3):
            x = 400 + i * 145
            d.polygon([(x, 660), (x, 560), (x + 145, 660)], fill=255)

    shape(f, body, ((120, 104, 190), (70, 58, 130)), 18)
    for i in range(4):
        x = 240 + i * 145
        shape(f, lambda d, x=x: d.rounded_rectangle((x, 720, x + 90, 800), radius=14, fill=255), ((235, 255, 150), (150, 240, 90)), 10)
    put(img, f, dy=-40)
    # The ground it stands on (cut off by the circle, which is fine).
    ground = new_layer()
    shape(ground, lambda d: d.rectangle((-40, 860, S + 40, S + 40), fill=255), ((60, 110, 90), (40, 80, 80)), 16)
    put(img, ground, shadow=False)
    coins = new_layer()
    coin(coins, 720, 560, 62, 12)
    coin(coins, 820, 640, 46, 10)
    put(img, coins)
    return img


def starter_pack():
    img = background((130, 215, 255), (60, 130, 240))
    g = new_layer()
    shape(g, lambda d: d.rounded_rectangle((270, 480, 754, 850), radius=30, fill=255), PINK, 18)
    shape(g, lambda d: d.rectangle((462, 480, 562, 850), fill=255), SLIME, 0)
    shape(g, lambda d: d.rounded_rectangle((236, 390, 788, 510), radius=28, fill=255), ((255, 200, 230), (250, 120, 185)), 18)
    shape(g, lambda d: d.rectangle((462, 390, 562, 510), fill=255), SLIME, 0)
    # Bow: two loops and a knot.
    shape(g, lambda d: d.ellipse((300, 235, 520, 405), fill=255), SLIME, 18, rotate=-18, pivot=(512, 390))
    shape(g, lambda d: d.ellipse((504, 235, 724, 405), fill=255), SLIME, 18, rotate=18, pivot=(512, 390))
    shape(g, lambda d: d.ellipse((350, 280, 470, 365), fill=255), SLIME_DARK, 0, rotate=-18, pivot=(512, 390))
    shape(g, lambda d: d.ellipse((554, 280, 674, 365), fill=255), SLIME_DARK, 0, rotate=18, pivot=(512, 390))
    shape(g, lambda d: d.ellipse((452, 330, 572, 440), fill=255), SLIME, 16)
    shine(g, (300, 540, 330, 760), 15, 110)
    put(img, g, dy=-20)
    sparkle(img, 180, 300, 50)
    sparkle(img, 850, 250, 60)
    sparkle(img, 880, 640, 36)
    sparkle(img, 150, 700, 30)
    return img


CASH_TOP, CASH_BOTTOM = (160, 245, 130), (40, 175, 95)


def cash_small():
    """A bucket: the smallest of the three."""
    img = background(CASH_TOP, CASH_BOTTOM)
    b = new_layer()
    # Handle behind, slime heaped inside, then the bucket in front.
    shape(b, lambda d: d.arc((300, 200, 724, 700), 180, 360, fill=255, width=34), STEEL_DARK, 16)
    shape(b, lambda d: d.ellipse((300, 360, 724, 560), fill=255), SLIME, 18)
    coin(b, 430, 380, 90)
    coin(b, 600, 400, 80)
    shape(b, lambda d: d.polygon([(290, 470), (734, 470), (680, 830), (344, 830)], fill=255), STEEL, 18)
    shape(b, lambda d: d.rounded_rectangle((266, 440, 758, 510), radius=30, fill=255), STEEL_DARK, 18)
    shine(b, (350, 540, 384, 770), 17, 150)
    slime_drips(b, 420, 640, 510, 60, drips=3)
    put(img, b, scale=0.72, dy=24)
    sparkle(img, 780, 300, 36)
    return img


def cash_medium():
    """A barrel: bigger than the bucket, smaller than the vault."""
    img = background(CASH_TOP, CASH_BOTTOM)
    b = new_layer()
    shape(b, lambda d: d.ellipse((240, 210, 784, 430), fill=255), SLIME, 18)
    coin(b, 370, 240, 95)
    coin(b, 530, 205, 100)
    coin(b, 680, 255, 88)
    coin(b, 455, 300, 80)
    coin(b, 610, 310, 76)

    def barrel(d):
        d.rounded_rectangle((250, 330, 774, 880), radius=70, fill=255)
        d.ellipse((205, 400, 330, 810), fill=255)
        d.ellipse((694, 400, 819, 810), fill=255)

    shape(b, barrel, WOOD, 18)
    lines = ImageDraw.Draw(b)
    for x in (380, 512, 644):
        lines.line((x, 360, x, 860), fill=(120, 70, 35, 255), width=10)
    shape(b, lambda d: d.rounded_rectangle((215, 440, 809, 500), radius=20, fill=255), STEEL_DARK, 14)
    shape(b, lambda d: d.rounded_rectangle((215, 720, 809, 780), radius=20, fill=255), STEEL_DARK, 14)
    shape(b, lambda d: d.rounded_rectangle((236, 320, 788, 385), radius=24, fill=255), STEEL_DARK, 16)
    slime_drips(b, 300, 724, 385, 70, drips=5)
    put(img, b, scale=0.87, dy=6)
    sparkle(img, 850, 250, 44)
    sparkle(img, 160, 330, 34)
    return img


def cash_large():
    """A vault: the biggest, filling the picture, with stacks of coins."""
    img = background(CASH_TOP, CASH_BOTTOM)
    v = new_layer()
    shape(v, lambda d: d.rounded_rectangle((250, 880, 350, 940), radius=14, fill=255), STEEL_DARK, 16)
    shape(v, lambda d: d.rounded_rectangle((674, 880, 774, 940), radius=14, fill=255), STEEL_DARK, 16)
    shape(v, lambda d: d.rounded_rectangle((150, 150, 874, 900), radius=60, fill=255), STEEL_DARK, 20)
    shape(v, lambda d: d.rounded_rectangle((215, 215, 809, 835), radius=40, fill=255), STEEL, 14)
    for y in (300, 700):
        shape(v, lambda d, y=y: d.rounded_rectangle((176, y, 236, y + 90), radius=14, fill=255), DARK, 10)
    # The door wheel.
    shape(v, lambda d: d.ellipse((352, 345, 672, 665), fill=255), GOLD, 18)
    shape(v, lambda d: d.ellipse((402, 395, 622, 615), fill=255), STEEL, 12)
    spokes = ImageDraw.Draw(v)
    for a in range(0, 180, 45):
        dx, dy = math.cos(math.radians(a)) * 150, math.sin(math.radians(a)) * 150
        spokes.line((512 - dx, 505 - dy, 512 + dx, 505 + dy), fill=OUTLINE + (255,), width=30)
        spokes.line((512 - dx, 505 - dy, 512 + dx, 505 + dy), fill=(255, 190, 50, 255), width=14)
    shape(v, lambda d: d.ellipse((462, 455, 562, 555), fill=255), GOLD_DARK, 14)
    shine(v, (250, 250, 290, 520), 20, 150)
    slime_drips(v, 230, 794, 170, 80, drips=6)
    # Stacks of coins in front.
    for x, n in ((250, 4), (770, 5), (130, 2), (890, 2)):
        for i in range(n):
            y = 930 - i * 34
            shape(v, lambda d, x=x, y=y: d.ellipse((x - 92, y - 34, x + 92, y + 34), fill=255), GOLD, 12)
    put(img, v, scale=0.94, dy=-6)
    sparkle(img, 900, 150, 44)
    sparkle(img, 110, 190, 36)
    return img


def boost30():
    img = background((255, 170, 220), (235, 70, 150))
    r = new_layer()
    # Flame, fins, nose, body, bands, window, nozzle (like the Slime Rocket).
    shape(r, lambda d: d.polygon([(440, 760), (584, 760), (512, 990)], fill=255), ORANGE, 16)
    shape(r, lambda d: d.polygon([(470, 770), (554, 770), (512, 900)], fill=255), ((255, 250, 170), (255, 220, 80)), 0)
    shape(r, lambda d: d.polygon([(425, 560), (300, 790), (430, 730)], fill=255), ORANGE, 16)
    shape(r, lambda d: d.polygon([(599, 560), (724, 790), (594, 730)], fill=255), ORANGE, 16)
    shape(r, lambda d: d.ellipse((402, 120, 622, 520), fill=255), ORANGE, 18)
    shape(r, lambda d: d.rounded_rectangle((402, 320, 622, 740), radius=36, fill=255), PAPER, 18)
    shape(r, lambda d: d.rectangle((402, 430, 622, 468), fill=255), ORANGE, 0)
    shape(r, lambda d: d.rectangle((402, 660, 622, 698), fill=255), ORANGE, 0)
    shape(r, lambda d: d.ellipse((456, 500, 568, 612), fill=255), ((180, 230, 255), (90, 170, 250)), 14)
    shape(r, lambda d: d.polygon([(452, 738), (572, 738), (596, 790), (428, 790)], fill=255), DARK, 14)
    shine(r, (425, 345, 450, 420), 12, 150)
    put(img, r, scale=0.86, dx=-175, dy=-60, rotate=-38)
    words = new_layer()
    text(words, "2x", 660, 600, 340, GOLD, 22, rotate=4)
    put(img, words)
    # How long it lasts: part of the product's name.
    tag = new_layer()
    shape(tag, lambda d: d.rounded_rectangle((470, 800, 850, 910), radius=55, fill=255), PURPLE, 14)
    font = ImageFont.truetype(FONT, 82)
    d = ImageDraw.Draw(tag)
    d.text((660, 853), "30 MIN", font=font, fill=WHITE, anchor="mm", stroke_width=6, stroke_fill=OUTLINE)
    put(img, tag)
    sparkle(img, 870, 250, 44)
    sparkle(img, 420, 880, 26)
    return img


# The file names are the keys of Config.GamePasses and Config.Products.
PASSES = {
    "DoubleCash": double_cash,
    "AutoCollect": auto_collect,
    "TurboDroppers": turbo_droppers,
    "VIP": vip,
    "NightShift": night_shift,
}
PRODUCTS = {
    "StarterPack": starter_pack,
    "CashSmall": cash_small,
    "CashMedium": cash_medium,
    "CashLarge": cash_large,
    "Boost30": boost30,
}

made = []
for folder, items in (("passes", PASSES), ("products", PRODUCTS)):
    directory = os.path.join(args.out, folder)
    os.makedirs(directory, exist_ok=True)
    for key, draw in items.items():
        picture = draw().convert("RGB").resize((OUT, OUT), Image.LANCZOS)
        path = os.path.join(directory, key + ".png")
        picture.save(path, optimize=True)
        made.append((folder, key, picture))

if args.sheet:
    # All ten, big and at the size Roblox shows them (passes in a circle).
    pad, big, small = 24, 256, 150
    sheet = Image.new("RGB", (pad + 5 * (big + pad), 2 * (pad + big + pad + small + 34) + pad), (38, 30, 62))
    d = ImageDraw.Draw(sheet)
    label = ImageFont.truetype(FONT, 22)
    for i, (folder, key, picture) in enumerate(made):
        x = pad + (i % 5) * (big + pad)
        y = pad + (i // 5) * (pad + big + pad + small + 34)
        sheet.paste(picture.resize((big, big), Image.LANCZOS), (x, y))
        tile = picture.resize((small, small), Image.LANCZOS)
        if folder == "passes":
            circle = Image.new("L", (small * 4, small * 4), 0)
            ImageDraw.Draw(circle).ellipse((0, 0, small * 4, small * 4), fill=255)
            sheet.paste(tile, (x + (big - small) // 2, y + big + pad), circle.resize((small, small), Image.LANCZOS))
        else:
            sheet.paste(tile, (x + (big - small) // 2, y + big + pad))
        d.text((x + big // 2, y + big + pad + small + 16), f"{folder}/{key}.png", font=label, fill=WHITE, anchor="mm")
    os.makedirs(os.path.dirname(os.path.abspath(args.sheet)), exist_ok=True)
    sheet.save(args.sheet)
    print("Contact sheet written to", args.sheet)

print(f"{len(made)} shop icons written to {args.out}/passes and {args.out}/products")
