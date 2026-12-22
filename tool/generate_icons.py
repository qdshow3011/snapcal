#!/usr/bin/env python3
"""Generate SnapCal app icons (iOS AppIcon set + Android mipmaps).

The repository is text-only, so icon PNGs are generated, not committed:
CI runs this before building, and local builds run it once after clone.

    pip install pillow
    python3 tool/generate_icons.py

Design: deep-green gradient, a white plate seen from above, three macro
dots (protein / carbs / fat) on the plate, and a small camera lens dot
in the corner -- "snap a meal, get the macros".
"""
import os
import sys

try:
    from PIL import Image, ImageDraw
except ImportError:
    sys.exit("Pillow is required: pip install pillow")

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
S = 1024  # master size


def lerp(a, b, t):
    return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))


def master() -> Image.Image:
    top, bottom = (16, 185, 129), (6, 95, 70)  # emerald gradient
    img = Image.new("RGB", (S, S))
    px = img.load()
    for y in range(S):
        c = lerp(top, bottom, y / S)
        for x in range(0, S, 8):
            for dx in range(8):
                px[x + dx, y] = c
    d = ImageDraw.Draw(img, "RGBA")
    cx = cy = S // 2
    # plate: outer rim, inner well
    r_out, r_in = 330, 238
    d.ellipse([cx - r_out, cy - r_out, cx + r_out, cy + r_out],
              fill=(255, 255, 255, 255))
    d.ellipse([cx - r_in, cy - r_in, cx + r_in, cy + r_in],
              fill=(238, 246, 241, 255))
    d.ellipse([cx - r_in, cy - r_in, cx + r_in, cy + r_in],
              outline=(203, 224, 213, 255), width=6)
    # three macro dots on the plate
    dots = [(-118, -52, (244, 114, 182)),   # protein pink
            (118, -52, (251, 191, 36)),     # carbs amber
            (0, 108, (56, 189, 248))]       # fat sky
    for dx, dy, color in dots:
        r = 74
        d.ellipse([cx + dx - r, cy + dy - r, cx + dx + r, cy + dy + r],
                  fill=color + (255,))
        hr = 26
        d.ellipse([cx + dx - 30 - hr, cy + dy - 34 - hr,
                   cx + dx - 30 + hr, cy + dy - 34 + hr],
                  fill=(255, 255, 255, 90))
    # camera lens badge, top-right
    bx, by, br = 800, 224, 104
    d.ellipse([bx - br, by - br, bx + br, by + br], fill=(255, 255, 255, 255))
    d.ellipse([bx - 66, by - 66, bx + 66, by + 66], fill=(17, 24, 39, 255))
    d.ellipse([bx - 30, by - 30, bx + 30, by + 30], fill=(52, 211, 153, 255))
    d.ellipse([bx - 44, by - 52, bx - 14, by - 22], fill=(255, 255, 255, 200))
    return img


IOS_SIZES = {  # filename -> pixel size (Contents.json from flutter create)
    "Icon-App-20x20@1x.png": 20, "Icon-App-20x20@2x.png": 40,
    "Icon-App-20x20@3x.png": 60, "Icon-App-29x29@1x.png": 29,
    "Icon-App-29x29@2x.png": 58, "Icon-App-29x29@3x.png": 87,
    "Icon-App-40x40@1x.png": 40, "Icon-App-40x40@2x.png": 80,
    "Icon-App-40x40@3x.png": 120, "Icon-App-60x60@2x.png": 120,
    "Icon-App-60x60@3x.png": 180, "Icon-App-76x76@1x.png": 76,
    "Icon-App-76x76@2x.png": 152, "Icon-App-83.5x83.5@2x.png": 167,
    "Icon-App-1024x1024@1x.png": 1024,
}
ANDROID_SIZES = {"mipmap-mdpi": 48, "mipmap-hdpi": 72, "mipmap-xhdpi": 96,
                 "mipmap-xxhdpi": 144, "mipmap-xxxhdpi": 192}


def main() -> None:
    img = master()
    ios_dir = os.path.join(
        ROOT, "ios/Runner/Assets.xcassets/AppIcon.appiconset")
    os.makedirs(ios_dir, exist_ok=True)
    for name, size in IOS_SIZES.items():
        img.resize((size, size), Image.LANCZOS).save(
            os.path.join(ios_dir, name))
    for folder, size in ANDROID_SIZES.items():
        out = os.path.join(ROOT, "android/app/src/main/res", folder)
        os.makedirs(out, exist_ok=True)
        img.resize((size, size), Image.LANCZOS).save(
            os.path.join(out, "ic_launcher.png"))
    # Launch images: plain plate-green splash at the three template sizes.
    launch_dir = os.path.join(
        ROOT, "ios/Runner/Assets.xcassets/LaunchImage.imageset")
    os.makedirs(launch_dir, exist_ok=True)
    for name, size in [("LaunchImage.png", 168), ("LaunchImage@2x.png", 336),
                       ("LaunchImage@3x.png", 504)]:
        img.resize((size, size), Image.LANCZOS).save(
            os.path.join(launch_dir, name))
    # Windows .ico (multi-size) for the runner resources.
    win_dir = os.path.join(ROOT, "windows/runner/resources")
    os.makedirs(win_dir, exist_ok=True)
    img.save(os.path.join(win_dir, "app_icon.ico"),
             sizes=[(16, 16), (32, 32), (48, 48), (64, 64), (128, 128),
                    (256, 256)])
    print(f"icons written: {len(IOS_SIZES)} iOS, "
          f"{len(ANDROID_SIZES)} Android, 3 launch, 1 Windows ico")


if __name__ == "__main__":
    main()
