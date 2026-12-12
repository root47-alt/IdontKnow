"""Draws the UI snapshots from `lune run tests/playtest.luau screens_pc|screens_phone`
into PNG previews, to check the interface layout without Roblox Studio.

    python3 tools/render/gui_preview.py build/screens/*.json --font <Fredoka.ttf> --out build/screens

It follows Roblox's layout rules for what the game uses: UDim2 position/size,
AnchorPoint, UIScale (nested), UIListLayout, UIGridLayout, UIPadding, UICorner,
UIStroke, UIGradient, ZIndex (sibling order), ClipsDescendants and the top bar
inset. Emoji are drawn as dots (no colour emoji font here). On phone-sized
snapshots, the movement thumbstick and jump button areas are outlined.

With --min-tap 44 it also lists every button and text box that is smaller than
44 pixels on screen (too small for a finger).
"""

import argparse
import json
import os
import re

from PIL import Image, ImageDraw, ImageFont

parser = argparse.ArgumentParser()
parser.add_argument("files", nargs="+")
parser.add_argument("--font", required=True)
parser.add_argument("--out", default="build/screens")
parser.add_argument("--min-tap", type=float, default=0, help="list buttons smaller than this many pixels")
args = parser.parse_args()

_font_cache = {}


def font(size):
    size = max(6, int(round(size)))
    if size not in _font_cache:
        f = ImageFont.truetype(args.font, size)
        try:
            # Weight 600 at normal width, close to Fredoka One. The values go
            # in the font's own axis order: Fredoka lists Weight first.
            wanted = {"Weight": 600, "Width": 100}
            values = []
            for axis in f.get_variation_axes():
                name = axis["name"].decode() if isinstance(axis["name"], bytes) else axis["name"]
                values.append(wanted.get(name, axis["default"]))
            f.set_variation_by_axes(values)
        except Exception:
            pass
        _font_cache[size] = f
    return _font_cache[size]


EMOJI = re.compile("[\U0001F000-\U0001FFFF☀-➿⬀-⯿️‍←-⇿✀-➿]+")


def clean(text):
    return EMOJI.sub("●", text)


def rgb(c, alpha=255):
    return (int(c[0] * 255), int(c[1] * 255), int(c[2] * 255), alpha)


def mods(node):
    found = {"strokes": []}
    for c in node["children"]:
        cls = c["class"]
        if cls == "UIScale":
            found["scale"] = c["scale"]
        elif cls in ("UIListLayout", "UIGridLayout"):
            found["layout"] = c
        elif cls == "UIPadding":
            found["padding"] = c["pad"]
        elif cls == "UICorner":
            found["corner"] = c["radius"]
        elif cls == "UIStroke":
            found["strokes"].append(c)
        elif cls == "UIGradient":
            found["gradient"] = c["keys"]
        elif cls == "UITextSizeConstraint":
            found["textLimit"] = (c["minText"], c["maxText"])
    return found


def gui_children(node):
    return [c for c in node["children"] if c.get("visible") is not None]


def sized(node, pw, ph, k):
    s = node["size"]
    return s[0] * pw + s[1] * k, s[2] * ph + s[3] * k


def apply_scale(x, y, w, h, anchor, s):
    if s == 1:
        return x, y, w, h
    ax, ay = x + anchor[0] * w, y + anchor[1] * h
    w, h = w * s, h * s
    return ax - anchor[0] * w, ay - anchor[1] * h, w, h


def wrap(text, f, width):
    lines = []
    for paragraph in text.split("\n"):
        words = paragraph.split(" ")
        line = ""
        for word in words:
            trial = word if not line else line + " " + word
            if f.getlength(trial) <= width or not line:
                line = trial
            else:
                lines.append(line)
                line = word
        lines.append(line)
    return lines


class Renderer:
    def __init__(self, data):
        self.w, self.h = data["viewport"]
        self.inset = data["inset"]
        self.data = data
        self.img = Image.new("RGBA", (self.w, self.h), (0, 0, 0, 255))
        self.overflow = []
        self.panels = []
        self.buttons = []

    def backdrop(self):
        d = ImageDraw.Draw(self.img)
        horizon = int(self.h * 0.45)
        for y in range(self.h):
            if y < horizon:
                t = y / horizon
                c = (int(70 + 110 * t), int(140 + 80 * t), 255, 255)
            else:
                t = (y - horizon) / (self.h - horizon)
                c = (int(110 - 30 * t), int(200 - 40 * t), int(90 - 20 * t), 255)
            d.line([(0, y), (self.w, y)], fill=c)
        # Roblox's own top bar buttons (menu + chat on the left, more on the right).
        for i, x in enumerate((12, 64)):
            d.rounded_rectangle((x, 12, x + 44, 12 + 44), radius=22, fill=(20, 20, 25, 150))
        d.rounded_rectangle((self.w - 56, 12, self.w - 12, 56), radius=22, fill=(20, 20, 25, 150))

    def phone_controls(self):
        if self.w > 1000:
            return
        d = ImageDraw.Draw(self.img)
        # Where a touch starts the movement thumbstick (left 40%, lower two thirds)
        # and the jump button (70x70 at 95/90 px from the bottom-right corner).
        d.rectangle((0, self.h / 3, self.w * 0.4, self.h), outline=(255, 255, 255, 140), width=2)
        d.text((8, self.h - 18), "thumbstick area", font=font(12), fill=(255, 255, 255, 200))
        d.ellipse((self.w - 95, self.h - 90, self.w - 25, self.h - 20), outline=(255, 255, 255, 200), width=3)

    def draw_box(self, layer, node, rect, k, m):
        x, y, w, h = rect
        if w <= 0 or h <= 0:
            return
        d = ImageDraw.Draw(layer)
        radius = 0
        if "corner" in m:
            radius = m["corner"][0] * min(w, h) + m["corner"][1] * k
            radius = max(0, min(radius, min(w, h) / 2))
        alpha = 1 - node["bgt"]
        if alpha > 0.01:
            color = node["bg"]
            if "gradient" in m:
                keys = m["gradient"]
                avg = [sum(c[i] for c in keys) / len(keys) for i in range(3)]
                color = [color[i] * avg[i] for i in range(3)]
            d.rounded_rectangle((x, y, x + w, y + h), radius=radius, fill=rgb(color, int(alpha * 255)))
        for stroke in m["strokes"]:
            if stroke["mode"] == "Border" and stroke["transparency"] < 0.99:
                t = max(1, int(round(stroke["thickness"] * k)))
                d.rounded_rectangle(
                    (x - t / 2, y - t / 2, x + w + t / 2, y + h + t / 2),
                    radius=radius + t / 2,
                    outline=rgb(stroke["color"], int((1 - stroke["transparency"]) * 255)),
                    width=t,
                )
        text = node.get("text")
        if text and node.get("textTransparency", 0) < 0.99:
            text = clean(text)
            size = node["textSize"] * k
            wrapped = node.get("wrapped")
            if node.get("textScaled") or node.get("fitMax"):
                # Components.FitText: shrink from the size the label was made with.
                low, high = m.get("textLimit") or ((10, node["fitMax"]) if node.get("fitMax") else (1, 100))
                size = high * k

                def fits(sz):
                    f = font(sz)
                    lines = wrap(text, f, w) if wrapped else text.split("\n")
                    return all(f.getlength(line) <= w for line in lines) and len(lines) * sz * 1.1 <= h + 1

                while size > low * k and not fits(size):
                    size -= 0.5
            f = font(size)
            lines = wrap(text, f, w) if wrapped else text.split("\n")
            line_h = size * 1.1
            total = line_h * len(lines)
            if wrapped and total > h + 6:
                self.overflow.append(f"{len(lines)} lines need {total:.0f}px in a {h:.0f}px box ({node['name']}: '{text[:30]}')")
            ty = y + (h - total) / 2
            if node["yalign"] == "Top":
                ty = y
            elif node["yalign"] == "Bottom":
                ty = y + h - total
            outline = None
            for stroke in m["strokes"]:
                if stroke["mode"] == "Contextual":
                    outline = stroke
            for i, line in enumerate(lines):
                lw = f.getlength(line)
                tx = x + (w - lw) / 2
                if node["xalign"] == "Left":
                    tx = x
                elif node["xalign"] == "Right":
                    tx = x + w - lw
                if lw > w + 2 and not node.get("wrapped"):
                    self.overflow.append(f"text '{line}' is {lw:.0f}px wide in a {w:.0f}px box ({node['name']})")
                kwargs = {}
                if outline:
                    kwargs = {"stroke_width": max(1, int(round(outline["thickness"] * k))), "stroke_fill": rgb(outline["color"])}
                d.text((tx, ty + i * line_h), line, font=f, fill=rgb(node["textColor"]), **kwargs)

    def node(self, layer, node, rect, k):
        m = mods(node)
        self.draw_box(layer, node, rect, k, m)
        x, y, w, h = rect
        if node.get("class") in ("TextButton", "ImageButton", "TextBox"):
            self.buttons.append((node.get("name"), clean(node.get("text") or "")[:20], w, h))
        # Everything in a window must stay inside it (except inside something
        # that clips, such as a scrolling list).
        is_panel = node.get("name", "").endswith("Panel") and node.get("class") == "Frame"
        if self.panels and self.panels[-1][1] is not None and not is_panel:
            name, (px, py, pw, ph) = self.panels[-1]
            out = max(px - x, py - y, (x + w) - (px + pw), (y + h) - (py + ph))
            if out > 2:
                self.overflow.append(f"{node['name']} sticks out of {name} by {out:.0f}px")
        pushed = False
        if is_panel or (node.get("clips") and self.panels):
            self.panels.append((node["name"], rect if is_panel else None))
            pushed = True
        pad = m.get("padding", [0, 0, 0, 0])
        cx, cy = x + pad[0] * k, y + pad[2] * k
        cw, ch = w - (pad[0] + pad[1]) * k, h - (pad[2] + pad[3]) * k
        kids = [c for c in gui_children(node) if c["visible"]]
        placed = []
        layout = m.get("layout")
        if layout and layout["class"] == "UIListLayout":
            kids_sorted = sorted(kids, key=lambda c: c["order"])
            sizes = [sized(c, cw, ch, k) for c in kids_sorted]
            pad_px = layout["padding"][0] * (ch if layout["fill"] == "Vertical" else cw) + layout["padding"][1] * k
            if layout["fill"] == "Vertical":
                total = sum(s[1] for s in sizes) + pad_px * max(0, len(sizes) - 1)
                py = cy
                if layout["valign"] == "Center":
                    py = cy + (ch - total) / 2
                elif layout["valign"] == "Bottom":
                    py = cy + ch - total
                for c, (sw, sh) in zip(kids_sorted, sizes):
                    px = cx
                    if layout["halign"] == "Center":
                        px = cx + (cw - sw) / 2
                    elif layout["halign"] == "Right":
                        px = cx + cw - sw
                    placed.append((c, (px, py, sw, sh)))
                    py += sh + pad_px
            else:
                total = sum(s[0] for s in sizes) + pad_px * max(0, len(sizes) - 1)
                px = cx
                if layout["halign"] == "Center":
                    px = cx + (cw - total) / 2
                elif layout["halign"] == "Right":
                    px = cx + cw - total
                for c, (sw, sh) in zip(kids_sorted, sizes):
                    placed.append((c, (px, cy, sw, sh)))
                    px += sw + pad_px
        elif layout and layout["class"] == "UIGridLayout":
            kids_sorted = sorted(kids, key=lambda c: c["order"])
            cell, cp = layout["cell"], layout["cellPadding"]
            cell_w, cell_h = cell[0] * cw + cell[1] * k, cell[2] * ch + cell[3] * k
            gap_x, gap_y = cp[0] * cw + cp[1] * k, cp[2] * ch + cp[3] * k
            per_row = layout["maxCells"] or max(1, int((cw + gap_x) // (cell_w + gap_x)))
            for i, c in enumerate(kids_sorted):
                row, col = divmod(i, per_row)
                in_row = min(per_row, len(kids_sorted) - row * per_row)
                row_w = in_row * cell_w + (in_row - 1) * gap_x
                start = cx
                if layout["halign"] == "Center":
                    start = cx + (cw - row_w) / 2
                elif layout["halign"] == "Right":
                    start = cx + cw - row_w
                placed.append((c, (start + col * (cell_w + gap_x), cy + row * (cell_h + gap_y), cell_w, cell_h)))
        else:
            for c in kids:
                sw, sh = sized(c, cw, ch, k)
                p = c["position"]
                px = cx + p[0] * cw + p[1] * k - c["anchor"][0] * sw
                py = cy + p[2] * ch + p[3] * k - c["anchor"][1] * sh
                placed.append((c, (px, py, sw, sh)))
        # Children's own UIScale, then draw in ZIndex order (stable).
        target = layer
        if node.get("clips"):
            target = Image.new("RGBA", layer.size, (0, 0, 0, 0))
        for c, (px, py, sw, sh) in sorted(placed, key=lambda item: item[0]["z"]):
            s = mods(c).get("scale", 1)
            crect = apply_scale(px, py, sw, sh, c["anchor"], s)
            self.node(target, c, crect, k * s)
        if target is not layer:
            mask = Image.new("L", layer.size, 0)
            ImageDraw.Draw(mask).rectangle((x, y, x + w, y + h), fill=255)
            layer.paste(target, (0, 0), Image.composite(target, Image.new("RGBA", layer.size), mask).getchannel("A"))
        if pushed:
            self.panels.pop()

    def run(self):
        self.backdrop()
        screens = sorted(self.data["roots"], key=lambda r: r.get("displayOrder", 0))
        for screen in screens:
            if screen.get("enabled") is False:
                continue
            top = 0 if screen.get("ignoreInset") else self.inset
            layer = Image.new("RGBA", (self.w, self.h), (0, 0, 0, 0))
            fake = {"children": screen["children"], "bgt": 1, "bg": [0, 0, 0], "name": screen["name"]}
            self.node(layer, fake, (0, top, self.w, self.h - top), 1.0)
            self.img = Image.alpha_composite(self.img, layer)
        self.phone_controls()
        return self.img


os.makedirs(args.out, exist_ok=True)
for path in args.files:
    with open(path, "r", encoding="utf-8") as f:
        data = json.load(f)
    r = Renderer(data)
    img = r.run()
    out = os.path.join(args.out, os.path.splitext(os.path.basename(path))[0] + ".png")
    img.convert("RGB").save(out)
    print(out, "; ".join(r.overflow[:6]))
    if args.min_tap > 0:
        for name, text, w, h in r.buttons:
            if min(w, h) < args.min_tap - 0.5:
                print(f"   small: {name} '{text}' is {w:.0f}x{h:.0f}px")
