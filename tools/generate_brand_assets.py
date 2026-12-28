#!/usr/bin/env python3
"""Render the editable Strozz SVG into the Apple asset catalogs."""

import io
import json
from pathlib import Path
import xml.etree.ElementTree as ET
import argparse

import cairosvg
from PIL import Image, ImageFilter


ROOT = Path(__file__).resolve().parents[1]
LOGO = ROOT / "Branding/strozz_logo.svg"
ASSETS = ROOT / "Strozz/Assets.xcassets"
# Plozz's lowercase body is 90 px on an 800 px tile. Strozz is 832 units wide
# with a 160-unit body; the taller t is not part of that measurement.
ICON_LOGO_FRACTION = (90 / 800) * (832 / 160)
ICON_BASELINE = 278 / 480
TOP_SHELF_LOGO_FRACTION = 1.25  # relative to banner height


def render_logo(width, height, *, hide=None) -> Image.Image:
    svg = ET.parse(LOGO).getroot()
    if hide:
        tag = "rect" if hide == "background" else "use"
        for element in svg.findall(f"{{*}}{tag}"):
            svg.remove(element)
    svg.set("preserveAspectRatio", "none")
    png = cairosvg.svg2png(bytestring=ET.tostring(svg), output_width=width, output_height=height)
    with Image.open(io.BytesIO(png)) as image:
        return image.convert("RGBA" if hide == "background" else "RGB")


def background(width, height):
    return render_logo(width, height, hide="wordmark")


def centered_logo(logo: Image.Image, width: int, height: int, fraction: float, *, baseline=None) -> Image.Image:
    layer = Image.new("RGBA", (width, height))
    target = round(width * fraction)
    mark = logo.resize((target, round(target * logo.height / logo.width)), Image.Resampling.LANCZOS)
    top = (height - mark.height) // 2 if baseline is None else round(height * baseline) - mark.height
    layer.alpha_composite(mark, ((width - mark.width) // 2, top))
    return layer


def save_images(imageset: Path, width: int, height: int, render) -> list[Path]:
    """Use catalog entries rather than inventing or renaming asset variants."""
    outputs = []
    contents = json.loads((imageset / "Contents.json").read_text())
    for image in contents["images"]:
        scale = int(image.get("scale", "1x").removesuffix("x"))
        output = imageset / image["filename"]
        render(width * scale, height * scale).save(output)
        outputs.append(output)
    return outputs


def generate(assets: Path = ASSETS) -> list[Path]:
    logo = render_logo(3072, 3072, hide="background")
    logo = logo.crop(logo.getbbox())
    outputs = save_images(assets / "StrozzLogo.imageset", 132, 132, render_logo)
    brand = assets / "AppIcon.brandassets"

    def front(w, h):
        return centered_logo(logo, w, h, ICON_LOGO_FRACTION, baseline=ICON_BASELINE)

    def shadow(w, h):
        mask = front(w, h).getchannel("A").filter(ImageFilter.GaussianBlur(w * 0.018))
        layer = Image.new("RGBA", (w, h), (53, 0, 109))
        layer.putalpha(mask.point(lambda a: a * 0.32))
        return layer

    for stack, width, height in [
        ("App Icon.imagestack", 400, 240),
        ("App Icon - App Store.imagestack", 1280, 768),
    ]:
        for layer, render in [("Front", front), ("Middle", shadow), ("Back", background)]:
            imageset = brand / stack / f"{layer}.imagestacklayer/Content.imageset"
            outputs.extend(save_images(imageset, width, height, render))

    def banner(width, height):
        image = background(width, height).convert("RGBA")
        image.alpha_composite(centered_logo(logo, width, height, TOP_SHELF_LOGO_FRACTION * height / width))
        return image.convert("RGB")

    for name, width in [("Top Shelf Image", 1920), ("Top Shelf Image Wide", 2320)]:
        outputs.extend(save_images(brand / f"{name}.imageset", width, 720, banner))
    outputs.extend(save_images(
        assets / "SplashScreenLogo.imageset", 200, 200,
        lambda w, h: centered_logo(logo, w, h, 0.9),
    ))
    outputs.extend(generate_mobile(assets))
    return outputs


def generate_mobile(assets: Path = ASSETS) -> list[Path]:
    output = assets / "MobileAppIcon.appiconset/mobile-icon.png"
    render_logo(1024, 1024).save(output)
    return [output]


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--mobile-only", action="store_true")
    args = parser.parse_args()
    for output in generate_mobile() if args.mobile_only else generate():
        print(f"wrote {output.relative_to(ROOT)}")
