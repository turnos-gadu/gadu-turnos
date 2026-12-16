#!/usr/bin/env python3
"""Genera favicons, iconos PWA y OG de GADU Turnos desde el emblema maestro."""
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parent
SRC = ROOT / "gadu-turnos-emblem.png"
BG = (247, 244, 238, 255)
BG_RGB = (247, 244, 238)

ICONS = [
    ("favicon-16.png", 16, 0.92),
    ("favicon-32.png", 32, 0.92),
    ("apple-touch-icon.png", 180, 0.84),
    ("icon-192.png", 192, 0.84),
    ("icon-512.png", 512, 0.84),
    ("icon-maskable-512.png", 512, 0.70),
]


def fuente(candidatas, tamano):
    for ruta in candidatas:
        if Path(ruta).exists():
            return ImageFont.truetype(str(ruta), tamano)
    return ImageFont.load_default()


def main():
    if not SRC.exists():
        raise SystemExit(f'ERROR: no existe "{SRC.name}".')
    im = Image.open(SRC).convert("RGBA")
    bbox = im.getchannel("A").getbbox()
    trimmed = im.crop(bbox) if bbox else im
    print(f"Fuente: {im.size} (recortada {trimmed.size})")
    resample = getattr(Image, "Resampling", Image).LANCZOS

    for name, size, content in ICONS:
        canvas = Image.new("RGBA", (size, size), BG)
        target = max(4, round(size * content))
        logo = trimmed.copy()
        logo.thumbnail((target, target), resample)
        canvas.alpha_composite(logo, ((size - logo.width) // 2, (size - logo.height) // 2))
        canvas.save(ROOT / name, "PNG", optimize=True)
        print(f"OK {name}: {size}x{size}")

    og = Image.new("RGB", (1200, 630), BG_RGB)
    draw = ImageDraw.Draw(og)
    logo = trimmed.copy()
    logo.thumbnail((300, 300), resample)
    og.paste(logo, (90 + (300 - logo.width) // 2, 165 + (300 - logo.height) // 2), logo)
    draw.line([(440, 170), (440, 460)], fill=(217, 210, 196), width=3)
    title = fuente([r"C:\Windows\Fonts\segoeuib.ttf", "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"], 74)
    body = fuente([r"C:\Windows\Fonts\segoeui.ttf", "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"], 30)
    small = fuente([r"C:\Windows\Fonts\segoeui.ttf", "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"], 22)
    draw.text((480, 205), "GADU Turnos", font=title, fill=(15, 36, 61))
    draw.text((483, 315), "Agenda y gestión para tu salón", font=body, fill=(74, 85, 104))
    draw.line([(480, 380), (590, 380)], fill=(241, 159, 94), width=6)
    draw.line([(596, 380), (706, 380)], fill=(13, 111, 120), width=6)
    draw.text((480, 420), "gaduturnos.vercel.app", font=small, fill=(13, 111, 120))
    og.save(ROOT / "og-gadu-turnos.png", "PNG", optimize=True)
    print("OK og-gadu-turnos.png: 1200x630")


if __name__ == "__main__":
    main()
