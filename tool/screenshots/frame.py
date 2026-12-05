"""Lays the App Store screenshots out with a headline on Runway's dark,
glowing background, at Apple's exact sizes.

    python3 -m pip install pillow   # once
    python3 tool/screenshots/frame.py iphone   # or ipad

Reads build/store_screenshots/<device>/*.png (from store_screenshots.sh)
and writes build/store_screenshots/final/<device>/1-home.png and so on.
The app screen inside is the real, unedited screenshot.
"""

import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter, ImageFont

ROOT = Path(__file__).resolve().parents[2]
FONT = ROOT / "assets/fonts/BricolageGrotesque.ttf"

BG = (13, 13, 16)
TEXT = (244, 244, 241)
MUTED = (160, 160, 171)
LIME = (198, 255, 61)
LILAC = (185, 164, 255)
PINK = (255, 155, 214)

# (screenshot, headline lines, subline). Words in *stars* are lime.
SHOTS = [
    ("01-home", ["Know what you", "can spend *today*"],
     "One number, every morning"),
    ("03-coach", ["Ask before", "you *buy*"],
     "A straight answer, with a plan"),
    ("02-quick-add", ["Log it in", "*two taps*"],
     "Or just tell Siri"),
    ("04-savings", ["Save without", "*thinking*"],
     "Your goal is set aside on day one"),
    ("05b-split", ["Split bills,", "*settle up*"],
     "Your part counts in your budget"),
    ("07-calendar", ["Every day,", "at a *glance*"],
     "Fix anything, any day"),
]

SIZES = {"iphone": (1320, 2868), "ipad": (2064, 2752)}


def font(size, weight=800):
    f = ImageFont.truetype(str(FONT), size)
    f.set_variation_by_axes([96, weight, 100])
    return f


def glow(canvas, center, radius, color, alpha):
    """A soft colored blob, like the website's background."""
    layer = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    x, y = center
    d.ellipse((x - radius, y - radius, x + radius, y + radius),
              fill=color + (alpha,))
    layer = layer.filter(ImageFilter.GaussianBlur(radius * 0.45))
    canvas.alpha_composite(layer)


def headline(draw, lines, width, top, size):
    """Centered lines; *word* parts in lime. Returns the bottom edge."""
    f = font(size)
    y = top
    for line in lines:
        parts = []
        for i, chunk in enumerate(line.split("*")):
            if chunk:
                parts.append((chunk, i % 2 == 1))
        total = sum(f.getlength(t) for t, _ in parts)
        x = (width - total) / 2
        for t, accent in parts:
            draw.text((x, y), t, font=f, fill=LIME if accent else TEXT)
            x += f.getlength(t)
        y += size * 1.08
    return y


def rounded(img, radius):
    mask = Image.new("L", img.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle(
        (0, 0, img.width - 1, img.height - 1), radius, fill=255)
    out = img.convert("RGBA")
    out.putalpha(mask)
    return out


def ipad_cleanup(shot):
    """The iPad simulator runs apps in a resizable window: its status bar
    adds the date and the app's name, and there's a resize handle in the
    bottom-right corner. Neither is part of Runway, so the status bar is
    painted over and the handle covered with the background right next to
    it. The app itself is untouched."""
    w, h = shot.size
    bar = round(h * 0.034)
    # Paint the status bar over with the app's background just below it,
    # keeping the space so nothing sits against the top edge.
    strip = shot.crop((0, bar, w, bar + 1)).resize((w, bar))
    shot.paste(strip, (0, 0))
    size = round(w * 0.07)
    patch = shot.crop((w - 2 * size, h - size, w - size, h))
    shot.paste(patch, (w - size, h - size))
    return shot


def frame(device, name, lines, sub, index):
    width, height = SIZES[device]
    src = ROOT / "build/store_screenshots" / device / f"{name}.png"
    shot = Image.open(src).convert("RGBA")
    if device == "ipad":
        shot = ipad_cleanup(shot)

    canvas = Image.new("RGBA", (width, height), BG + (255,))
    # Glows move a little from one screenshot to the next, so the set
    # flows when they sit side by side in the store.
    shift = (index % 3 - 1) * width * 0.12
    glow(canvas, (width * 0.2 + shift, height * 0.1), width * 0.55, LILAC, 70)
    glow(canvas, (width * 0.85 - shift, height * 0.42), width * 0.5, LIME, 38)
    glow(canvas, (width * 0.5, height * 0.95), width * 0.6, PINK, 34)

    draw = ImageDraw.Draw(canvas)
    scale = width / 1320 if device == "iphone" else width / 1700
    size = round(118 * scale)
    bottom = headline(draw, lines, width, round(170 * scale), size)
    sub_font = font(round(50 * scale), 500)
    sub_w = sub_font.getlength(sub)
    draw.text(((width - sub_w) / 2, bottom + 18 * scale), sub,
              font=sub_font, fill=MUTED)

    # The real screen, a little smaller, running off the bottom edge.
    # On iPad the app keeps to a column, so the screen is shown bigger and
    # runs off the bottom too, rather than showing empty space.
    shot_w = round(width * (0.80 if device == "iphone" else 0.86))
    shot_h = round(shot.height * shot_w / shot.width)
    shot = shot.resize((shot_w, shot_h), Image.LANCZOS)
    radius = round(shot_w * 0.085)
    shot = rounded(shot, radius)
    x = (width - shot_w) // 2
    y = round(bottom + 150 * scale)

    shadow = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rounded_rectangle(
        (x - 10, y + 30, x + shot_w + 10, y + shot_h + 40), radius,
        fill=(0, 0, 0, 170))
    canvas.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(60)))
    halo = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    ImageDraw.Draw(halo).rounded_rectangle(
        (x - 6, y - 6, x + shot_w + 6, y + shot_h + 6), radius + 6,
        outline=LIME + (90,), width=4)
    canvas.alpha_composite(halo.filter(ImageFilter.GaussianBlur(10)))
    canvas.alpha_composite(shot, (x, y))
    ImageDraw.Draw(canvas).rounded_rectangle(
        (x, y, x + shot_w - 1, y + shot_h - 1), radius,
        outline=(255, 255, 255, 40), width=3)

    out = ROOT / "build/store_screenshots/final" / device
    out.mkdir(parents=True, exist_ok=True)
    path = out / f"{index + 1}-{name.split('-', 1)[1]}.png"
    canvas.convert("RGB").save(path, optimize=True)
    print(path.relative_to(ROOT))


def main():
    devices = sys.argv[1:] or ["iphone"]
    for device in devices:
        for i, (name, lines, sub) in enumerate(SHOTS):
            frame(device, name, lines, sub, i)


if __name__ == "__main__":
    main()
