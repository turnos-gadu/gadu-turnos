#!/usr/bin/env python3
"""Genera favicons, iconos PWA y la tarjeta OG comercial de GADU Turnos."""
from pathlib import Path
import math
from PIL import Image, ImageDraw, ImageFont, ImageFilter

ROOT = Path(__file__).resolve().parent
SRC = ROOT / "gadu-turnos-emblem.png"
BG = (247, 244, 238, 255)
BG_RGB = (247, 244, 238)

# Paleta de marca (tomada del emblema).
INK = (15, 36, 61)
INK_SOFT = (74, 85, 104)
TEAL = (13, 111, 120)
TEAL_TINT = (231, 243, 241)
ORANGE = (241, 159, 94)
ORANGE_TINT = (253, 240, 230)
ORANGE_DARK = (150, 88, 34)
LINE = (232, 225, 214)
WHITE = (255, 255, 255)

ICONS = [
    ("favicon-16.png", 16, 0.92),
    ("favicon-32.png", 32, 0.92),
    ("apple-touch-icon.png", 180, 0.84),
    ("icon-192.png", 192, 0.84),
    ("icon-512.png", 512, 0.84),
    ("icon-maskable-512.png", 512, 0.70),
]

FUENTES = {
    "regular": [r"C:\Windows\Fonts\segoeui.ttf", "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"],
    "semibold": [r"C:\Windows\Fonts\seguisb.ttf", r"C:\Windows\Fonts\segoeui.ttf", "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"],
    "bold": [r"C:\Windows\Fonts\segoeuib.ttf", "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"],
}


def fuente(candidatas, tamano):
    for ruta in candidatas:
        if Path(ruta).exists():
            return ImageFont.truetype(str(ruta), tamano)
        if not Path(ruta).is_absolute() and Path(ROOT / ruta).exists():
            return ImageFont.truetype(str(ROOT / ruta), tamano)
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

    generar_og_comercial(trimmed, resample)


# ── Tarjeta OG comercial 1200×630 ────────────────────────────────────────────

SS = 2                     # supermuestreo: se dibuja a 2400×1260 y se reduce
W, H = 1200, 630


def _px(v):
    return int(round(v * SS))


def _hex_pts(cx, cy, r, rot=-90):
    return [
        (_px(cx + r * math.cos(math.radians(rot + i * 60))),
         _px(cy + r * math.sin(math.radians(rot + i * 60))))
        for i in range(6)
    ]


def generar_og_comercial(trimmed=None, resample=None):
    """Dibuja la tarjeta comercial 1200×630 y la guarda como JPG optimizado."""
    if trimmed is None:
        src = Image.open(SRC).convert("RGBA")
        bbox = src.getchannel("A").getbbox()
        trimmed = src.crop(bbox) if bbox else src
    if resample is None:
        resample = getattr(Image, "Resampling", Image).LANCZOS

    img = Image.new("RGBA", (W * SS, H * SS), BG_RGB + (255,))
    d = ImageDraw.Draw(img)

    def fnt(tam, peso="regular"):
        return fuente(FUENTES[peso], max(1, int(round(tam * SS))))

    def texto(x, y, s, tam, color, peso="regular", anchor="la"):
        d.text((_px(x), _px(y)), s, font=fnt(tam, peso), fill=color, anchor=anchor)

    def ancho(s, tam, peso="regular"):
        return d.textlength(s, font=fnt(tam, peso)) / SS

    def rr(box, r, fill=None, outline=None, width=1.4):
        d.rounded_rectangle(
            (_px(box[0]), _px(box[1]), _px(box[2]), _px(box[3])),
            radius=_px(r), fill=fill, outline=outline, width=max(1, _px(width)),
        )

    def linea(x1, y1, x2, y2, color, width=1.0):
        d.line((_px(x1), _px(y1), _px(x2), _px(y2)), fill=color, width=max(1, _px(width)))

    def sombra(box, r, blur=20, dy=14, alpha=40):
        capa = Image.new("RGBA", img.size, (0, 0, 0, 0))
        ld = ImageDraw.Draw(capa)
        ld.rounded_rectangle(
            (_px(box[0]), _px(box[1] + dy), _px(box[2]), _px(box[3] + dy)),
            radius=_px(r), fill=(20, 35, 45, alpha),
        )
        img.alpha_composite(capa.filter(ImageFilter.GaussianBlur(_px(blur))))

    def hexagono(cx, cy, r, fill=None, outline=None, width=1.6):
        pts = _hex_pts(cx, cy, r)
        if fill is not None:
            d.polygon(pts, fill=fill)
        if outline is not None:
            d.line(pts + [pts[0]], fill=outline, width=max(1, _px(width)), joint="curve")

    # ── Fondo: hexágono de marca naranja/teal muy suave a la derecha ─────────
    hexagono(1012, 306, 322, fill=(236, 243, 238))
    hexagono(1012, 306, 356, outline=(214, 229, 221), width=1.6)
    capa = Image.new("RGBA", img.size, (0, 0, 0, 0))
    cd = ImageDraw.Draw(capa)
    pts = _hex_pts(1118, 545, 170)
    cd.line(pts + [pts[0]], fill=ORANGE + (95,), width=_px(2.4), joint="curve")
    pts2 = _hex_pts(1118, 545, 128)
    cd.line(pts2 + [pts2[0]], fill=TEAL + (70,), width=_px(1.8), joint="curve")
    img.alpha_composite(capa)

    # ── Emblema naranja/teal: lockup arriba a la izquierda ───────────────────
    logo = trimmed.copy()
    logo.thumbnail((_px(68), _px(68)), resample)
    img.alpha_composite(logo, (_px(70), _px(48)))

    texto(154, 83, "GADU", 29, INK, "bold", anchor="lm")
    w_gadu = ancho("GADU", 29, "bold")
    texto(154 + w_gadu + 8, 83, "Turnos", 29, TEAL, "bold", anchor="lm")

    # ── Titular corto ────────────────────────────────────────────────────────
    tit1 = "Tu agenda llena."
    tit2 = "Sin enredos."
    tam_tit = 72
    while max(ancho(tit1, tam_tit, "bold"), ancho(tit2, tam_tit, "bold")) > 660 and tam_tit > 48:
        tam_tit -= 2
    texto(68, 150, tit1, tam_tit, INK, "bold")
    texto(68, 150 + round(tam_tit * 1.08), tit2, tam_tit, TEAL, "bold")

    # Filete bicolor naranja/teal, guiño al emblema
    rr((70, 318, 150, 325), 3.5, fill=ORANGE)
    rr((158, 318, 240, 325), 3.5, fill=TEAL)

    # ── Bajada ───────────────────────────────────────────────────────────────
    texto(70, 344, "Turnos, reservas online y clientas", 24, INK_SOFT, "regular")
    texto(70, 378, "en un solo lugar.", 24, INK_SOFT, "regular")

    # ── Píldora con el link ──────────────────────────────────────────────────
    url = "gaduturnos.vercel.app"
    w_url = ancho(url, 20, "bold")
    pill_w = w_url + 74
    sombra((68, 478, 68 + pill_w, 534), 28, blur=14, dy=8, alpha=26)
    rr((68, 478, 68 + pill_w, 534), 28, fill=WHITE, outline=LINE, width=1.6)
    d.ellipse((_px(90), _px(497), _px(108), _px(515)), fill=ORANGE)
    texto(124, 506, url, 20, INK, "bold", anchor="lm")

    # ── Mockup: panel de agenda ──────────────────────────────────────────────
    PX0, PX1, PY0, PY1 = 812, 1150, 40, 596
    sombra((PX0, PY0, PX1, PY1), 28, blur=26, dy=18, alpha=46)
    rr((PX0, PY0, PX1, PY1), 28, fill=WHITE, outline=(233, 226, 214), width=1.5)

    # Logo chico + título del panel
    chico = trimmed.copy()
    chico.thumbnail((_px(24), _px(24)), resample)
    img.alpha_composite(chico, (_px(830), _px(60)))
    texto(862, 76, "Agenda", 22, INK, "bold", anchor="lm")
    rr((1088, 62, 1132, 88), 13, fill=(244, 241, 234))
    texto(1110, 75, "Hoy", 11.5, INK_SOFT, "semibold", anchor="mm")
    linea(830, 102, 1132, 102, (239, 233, 222), 1.2)

    # Tira de días: L M M J V S D · resaltando el día de hoy
    dias = ["L", "M", "M", "J", "V", "S", "D"]
    nums = ["16", "17", "18", "19", "20", "21", "22"]
    xc0 = 832 + (1132 - 832) / 14
    paso = (1132 - 832) / 7
    for i, (letra, num) in enumerate(zip(dias, nums)):
        cx = xc0 + paso * i
        if i == 4:
            rr((cx - 17, 112, cx + 17, 158), 12, fill=TEAL)
            texto(cx, 123, letra, 10.5, (210, 240, 236), "semibold", anchor="mm")
            texto(cx, 142, num, 15, WHITE, "bold", anchor="mm")
        else:
            texto(cx, 123, letra, 10.5, (137, 146, 160), "semibold", anchor="mm")
            texto(cx, 142, num, 15, (38, 54, 75), "bold", anchor="mm")

    CARD_X0, CARD_X1 = 852, 1132

    def turno(y, alto, hora, titulo, sub, fill, barra, borde=None, badge=None):
        rr((CARD_X0, y, CARD_X1, y + alto), 13, fill=fill, outline=borde, width=1.4 if borde else 0)
        rr((CARD_X0 + 3, y + 3, CARD_X0 + 7, y + alto - 3), 2, fill=barra)
        texto(CARD_X0 - 11, y + 12, hora, 11, (137, 146, 160), "semibold", anchor="ra")
        texto(CARD_X0 + 19, y + 9, titulo, 15.5, INK, "semibold")
        texto(CARD_X0 + 19, y + 31, sub, 11.5, (104, 115, 131), "regular")
        if badge:
            bw = ancho(badge, 9.5, "bold") + 20
            rr((CARD_X1 - 13 - bw, y + 9, CARD_X1 - 13, y + 29), 10, fill=(252, 227, 206))
            texto(CARD_X1 - 13 - bw / 2, y + 19, badge, 9.5, ORANGE_DARK, "bold", anchor="mm")

    turno(174, 58, "09:00", "Manicura", "Sofía · 45 min", TEAL_TINT, TEAL)
    turno(240, 58, "10:30", "Corte + peinado", "Camila · 60 min", ORANGE_TINT, ORANGE)
    turno(306, 70, "12:00", "Color y brushing", "Lucía · 90 min", WHITE, ORANGE,
          borde=(190, 219, 213), badge="Reserva online")
    turno(384, 58, "14:00", "Pedicura", "Valentina · 30 min", TEAL_TINT, TEAL)

    # Botón inferior del panel
    rr((852, 500, 1132, 548), 15, fill=TEAL)
    texto(992, 524, "+  Nuevo turno", 15, WHITE, "semibold", anchor="mm")

    # ── Tarjeta flotante: reserva online ─────────────────────────────────────
    FX0, FY0, FX1, FY1 = 516, 390, 800, 558
    sombra((FX0, FY0, FX1, FY1), 20, blur=22, dy=14, alpha=52)
    rr((FX0, FY0, FX1, FY1), 20, fill=WHITE, outline=(232, 224, 212), width=1.5)

    # Puntito naranja + kicker
    d.ellipse((_px(536), _px(410), _px(544), _px(418)), fill=ORANGE)
    texto(552, 414, "RESERVA ONLINE", 10, ORANGE_DARK, "bold")

    texto(536, 428, "Mar 20 · 16:30", 22, INK, "bold")
    texto(536, 462, "Pedicura · con Ana", 14, INK_SOFT, "regular")

    rr((536, 494, 666, 536), 21, fill=ORANGE)
    texto(601, 515, "Confirmar", 14, (62, 38, 16), "bold", anchor="mm")
    texto(680, 515, "hace 2 min", 11.5, (131, 140, 155), "regular", anchor="lm")

    # Check de confirmación arriba a la derecha de la tarjeta
    cx, cy, rc = 772, 424, 13
    d.ellipse((_px(cx - rc), _px(cy - rc), _px(cx + rc), _px(cy + rc)), fill=TEAL)
    d.line((_px(cx - 5.5), _px(cy + 0.3), _px(cx - 1.4), _px(cy + 4.5), _px(cx + 6), _px(cy - 4)),
           fill=WHITE, width=_px(2.2), joint="curve")

    # ── Salida: reducir y guardar JPG optimizado ─────────────────────────────
    final = img.convert("RGB").resize((W, H), resample)
    salida = ROOT / "og-gadu-turnos.jpg"
    for calidad, sub in ((88, 2), (86, 2), (84, 2), (82, 2), (80, 2), (78, 2)):
        final.save(salida, "JPEG", quality=calidad, optimize=True, progressive=True, subsampling=sub)
        if salida.stat().st_size < 300 * 1024:
            break
    kb = salida.stat().st_size / 1024
    print(f"OK og-gadu-turnos.jpg: 1200x630 · {kb:.1f} KB (calidad {calidad})")
    if salida.stat().st_size >= 300 * 1024:
        raise SystemExit("ERROR: la tarjeta supera 300 KB")


if __name__ == "__main__":
    main()
