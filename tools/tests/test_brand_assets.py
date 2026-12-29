import importlib.util
from pathlib import Path
import shutil
import tempfile
import unittest

import numpy as np
from PIL import Image


SPEC = importlib.util.spec_from_file_location(
    "brand_assets", Path(__file__).parents[1] / "generate_brand_assets.py"
)
brand_assets = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(brand_assets)


class BrandAssetsTests(unittest.TestCase):
    def test_vector_tracks_original_colors_and_letter_contours(self):
        with Image.open(brand_assets.LOGO.with_name("strozz-reference.png")) as original:
            reference = np.array(original.convert("RGB"), dtype=int)
        rendered = np.array(brand_assets.render_logo(1024, 1024))
        self.assertLess(np.abs(reference - rendered).mean(), 2)
        # Green separates the pearl lettering from the purple background.
        self.assertLess(np.mean((reference[..., 1] > 95) != (rendered[..., 1] > 95)), 0.002)

    def test_tv_mark_is_centered_with_safe_margins(self):
        logo = brand_assets.render_logo(1024, 1024, hide="background")
        logo = logo.crop(logo.getbbox())
        layer = brand_assets.centered_logo(logo, 400, 240, brand_assets.ICON_LOGO_FRACTION,
                                           lift=brand_assets.ICON_LIFT)
        left, top, right, bottom = layer.getbbox()
        self.assertAlmostEqual(right - left, 238.5, delta=6)
        self.assertGreaterEqual(left, 30)
        self.assertGreaterEqual(top, 20)
        self.assertLessEqual(right, 370)
        self.assertLessEqual(bottom, 220)
        self.assertLessEqual(abs((left + right) / 2 - 200), 1)

    def test_every_declared_variant_is_regenerated_without_changing_catalog_metadata(self):
        with tempfile.TemporaryDirectory() as directory:
            assets = Path(directory)
            for name in ("AppIcon.brandassets", "MobileAppIcon.appiconset", "SplashScreenLogo.imageset", "StrozzLogo.imageset"):
                for source in (brand_assets.ASSETS / name).rglob("Contents.json"):
                    target = assets / source.relative_to(brand_assets.ASSETS)
                    target.parent.mkdir(parents=True, exist_ok=True)
                    shutil.copyfile(source, target)
            metadata = {path: path.read_bytes() for path in assets.rglob("Contents.json")}
            outputs = brand_assets.generate(assets)
            expected = {}
            for name in ("AppIcon.brandassets", "SplashScreenLogo.imageset", "StrozzLogo.imageset"):
                for path in (brand_assets.ASSETS / name).rglob("*.png"):
                    relative = path.relative_to(brand_assets.ASSETS)
                    if "StrozzLogo" in str(relative):
                        width, height = 132, 132
                    elif "SplashScreenLogo" in str(relative):
                        width, height = 200, 200
                    elif "App Icon - App Store" in str(relative):
                        width, height = 1280, 768
                    elif "App Icon.imagestack" in str(relative):
                        width, height = 400, 240
                    elif "Top Shelf Image Wide" in str(relative):
                        width, height = 2320, 720
                    else:
                        width, height = 1920, 720
                    scale = 3 if "@3x" in path.name else 2 if "@2x" in path.name else 1
                    expected[relative] = (width * scale, height * scale)
            self.assertEqual(len(expected), 21)
            self.assertEqual(len(outputs), 22)
            with Image.open(assets / "MobileAppIcon.appiconset/mobile-icon.png") as image:
                self.assertEqual(image.size, (1024, 1024))
                self.assertEqual(image.mode, "RGB")
            for relative, size in expected.items():
                with Image.open(assets / relative) as image:
                    self.assertEqual(image.size, size, str(relative))
                    if "Front.imagestacklayer" in str(relative):
                        ink = np.array(image.getchannel("A")) >= 128
                        # The rightmost z has no ascender or descender.
                        body = ink[:, 2 * image.width // 3:].any(axis=1)
                        self.assertAlmostEqual(body.sum(), 90 * image.width / 800, delta=1)
                        rows, columns = np.nonzero(ink)
                        center_y = (rows.min() + rows.max() + 1) / 2
                        self.assertAlmostEqual(center_y, 232 * image.height / 480, delta=1)
                        self.assertAlmostEqual(columns.min() + columns.max() + 1, image.width, delta=1)
                    if any(key in str(relative) for key in ("Back.imagestacklayer", "Top Shelf Image", "StrozzLogo")):
                        self.assertEqual(image.mode, "RGB", str(relative))
                    else:
                        alpha = image.getchannel("A")
                        self.assertEqual(alpha.getpixel((0, 0)), 0)
                        self.assertIsNotNone(alpha.getbbox())
            self.assertEqual(metadata, {path: path.read_bytes() for path in metadata})


if __name__ == "__main__":
    unittest.main()
