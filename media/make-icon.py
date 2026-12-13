"""Addon textures for Hemlock Forever, built from the CurseForge logo.

Writes two uncompressed 64x64 TGAs - WoW will not load a PNG, and will not read an
RLE-compressed TGA either:

  icon.tga          the whole logo. Used by ## IconTexture, which shows at ~64px in the
                    addon list and compartment, where the lettering still reads.
  icon-minimap.tga  a tight crop of the hood and eyes. The hole in the minimap ring is
                    about 20 pixels across; at that size the full logo is mud, and this is
                    the only part of it that still says "Hemlock" - the V of the hood and
                    two green eyes. Contrast and colour are pushed back up afterwards,
                    because the downscale flattens both.

Also writes icon-256.png for the CurseForge page and icon-preview.png to check the result.

Change the logo and both textures change: replace logo-source.png and run this again.
With no logo-source.* present it falls back to drawing a plain corked vial, so the addon
is never left pointing at a texture that does not exist.

Run with plain `python make-icon.py`: Pillow is in the user site-packages, which `python -I`
deliberately cannot see.
"""
import os

from PIL import Image, ImageDraw, ImageEnhance, ImageFilter

HERE = os.path.dirname(os.path.abspath(__file__))
K = 8  # supersample for the drawn fallback, then downscale

# The minimap crop, in the source logo's own pixels assuming a 1242px-wide image; scaled
# below if the file is a different size. Centred on the eyes, tight enough that they are
# still two distinct dots at 20px. Nudge the half-width to take in more or less hood.
CROP_CX, CROP_CY, CROP_HALF = 628, 415, 150
CROP_REF_WIDTH = 1242.0

GLASS = (206, 216, 210, 255)
LIQUID = (74, 206, 92, 255)
LIQUID_DARK = (38, 142, 58, 255)
CORK = (158, 116, 72, 255)


def draw_vial(size):
    """The fallback mark: a corked vial of something green, drawn big and plain."""
    W = size * K
    img = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    u = W / 64.0

    def box(x0, y0, x1, y1, r, fill):
        d.rounded_rectangle([x0 * u, y0 * u, x1 * u, y1 * u], radius=r * u, fill=fill)

    def oval(x0, y0, x1, y1, fill):
        d.ellipse([x0 * u, y0 * u, x1 * u, y1 * u], fill=fill)

    box(2, 2, 62, 62, 11, (16, 22, 18, 255))
    box(4, 4, 60, 60, 9, (34, 46, 38, 255))
    box(25, 5, 39, 14, 3, CORK)
    box(25, 5, 39, 8, 2, (184, 140, 92, 255))
    box(27, 13, 37, 27, 2, GLASS)
    oval(15, 23, 49, 57, GLASS)
    oval(18, 26, 46, 54, LIQUID_DARK)
    oval(19, 31, 45, 53, LIQUID)
    # The flat top stops where the glass curves in, or the liquid grows square shoulders.
    d.rectangle([22 * u, 31 * u, 42 * u, 36 * u], fill=LIQUID)
    d.rectangle([29 * u, 20 * u, 35 * u, 32 * u], fill=LIQUID)
    d.arc([19 * u, 27 * u, 45 * u, 53 * u], start=140, end=215,
          fill=(255, 255, 255, 180), width=int(2.0 * u))
    oval(33, 38, 40, 44, (190, 255, 200, 110))
    oval(27, 40, 30, 43, (225, 255, 230, 190))
    oval(36, 46, 38, 48, (225, 255, 230, 150))
    return img.resize((size, size), Image.LANCZOS)


def square(img):
    w, h = img.size
    side = min(w, h)
    return img.crop(((w - side) // 2, (h - side) // 2,
                     (w - side) // 2 + side, (h - side) // 2 + side))


def crop_face(img):
    s = img.size[0] / CROP_REF_WIDTH
    return img.crop((int((CROP_CX - CROP_HALF) * s), int((CROP_CY - CROP_HALF) * s),
                     int((CROP_CX + CROP_HALF) * s), int((CROP_CY + CROP_HALF) * s)))


def punch(im):
    """Put back the contrast and colour a downscale to icon size takes out."""
    rgb = im.convert("RGB")
    rgb = ImageEnhance.Color(rgb).enhance(1.5)
    rgb = ImageEnhance.Contrast(rgb).enhance(1.35)
    rgb = ImageEnhance.Brightness(rgb).enhance(1.18)
    rgb = rgb.filter(ImageFilter.UnsharpMask(radius=1.2, percent=120, threshold=2))
    out = rgb.convert("RGBA")
    out.putalpha(im.getchannel("A"))
    return out


source = None
for name in ("logo-source.png", "logo-source.jpg", "logo-source.jpeg", "logo-source.webp"):
    if os.path.exists(os.path.join(HERE, name)):
        source = os.path.join(HERE, name)
        break

if source:
    logo = Image.open(source).convert("RGBA")
    print("source: %s (%dx%d)" % (os.path.basename(source), logo.size[0], logo.size[1]))
    full = lambda s: square(logo).resize((s, s), Image.LANCZOS)
    face = lambda s: punch(crop_face(logo).resize((s, s), Image.LANCZOS))
else:
    print("source: drawn vial (no logo-source.* found)")
    full = draw_vial
    face = draw_vial

icon, mini = full(64), face(64)
icon.save(os.path.join(HERE, "icon.tga"), compression=None)
mini.save(os.path.join(HERE, "icon-minimap.tga"), compression=None)
full(256).save(os.path.join(HERE, "icon-256.png"))

# A preview at the sizes that matter: the page, the addon list, and the minimap ring.
PAD, CELL = 12, 200
prev = Image.new("RGBA", (256 + PAD * 3 + CELL, max(256, PAD * 3 + CELL * 2)), (28, 30, 34, 255))
prev.paste(full(256), (0, 0))
prev.paste(icon.resize((CELL, CELL), Image.NEAREST), (256 + PAD, PAD))
prev.paste(face(20).resize((CELL, CELL), Image.NEAREST), (256 + PAD, PAD * 2 + CELL))
prev.save(os.path.join(HERE, "icon-preview.png"))

print("wrote icon.tga (%d bytes), icon-minimap.tga (%d bytes), icon-256.png, icon-preview.png"
      % (os.path.getsize(os.path.join(HERE, "icon.tga")),
         os.path.getsize(os.path.join(HERE, "icon-minimap.tga"))))
