"""Erzeugt die Ringgrafiken für den Anzeigestil "Ringe" (media/ring*.png, media/dot*.png).

Alle Grafiken sind weiß mit Alpha und werden im Spiel per SetVertexColor eingefärbt.
Jede Datei ist 128x128 und hat den Mittelpunkt in der Mitte, damit alle Ringe mit
SetAllPoints übereinander liegen. Gezeichnet wird 4-fach vergrößert und dann verkleinert
(Kantenglättung). Aufruf aus dem Repo-Ordner: python3 docs/tools/make_rings.py
"""
from pathlib import Path
from PIL import Image, ImageDraw

SIZE = 128
SS = 4                      # Supersampling
BORDER = 2                  # Rahmen je Seite (Pixel bei 128)
C = SIZE / 2

# Name: (Radius der Ringmitte, Breite) bei 128 Pixeln. ring1 = innen (Nahkampf).
RINGS = {"ring1": (16, 8), "ring2": (31, 7), "ring3": (45, 6)}
DOT = 4


def ring(radius, width):
    img = Image.new("RGBA", (SIZE * SS, SIZE * SS), (255, 255, 255, 0))
    d = ImageDraw.Draw(img)
    outer, inner = (radius + width / 2) * SS, (radius - width / 2) * SS
    c = C * SS
    d.ellipse((c - outer, c - outer, c + outer, c + outer), fill=(255, 255, 255, 255))
    if inner > 0:
        d.ellipse((c - inner, c - inner, c + inner, c + inner), fill=(255, 255, 255, 0))
    alpha = img.getchannel("A").resize((SIZE, SIZE), Image.LANCZOS)
    # Farbe überall reines Weiß, nur Alpha trägt die Form (keine dunklen Ränder beim Filtern)
    out = Image.new("RGBA", (SIZE, SIZE), (255, 255, 255, 0))
    out.putalpha(alpha)
    return out


def main():
    out = Path(__file__).resolve().parents[2] / "media"
    for name, (r, w) in RINGS.items():
        ring(r, w).save(out / f"{name}.png")
        ring(r, w + 2 * BORDER).save(out / f"{name}_border.png")
    ring(DOT / 2, DOT).save(out / "dot.png")                       # gefüllter Kreis, Radius 4
    ring((DOT + BORDER) / 2, DOT + BORDER).save(out / "dot_border.png")


if __name__ == "__main__":
    main()
