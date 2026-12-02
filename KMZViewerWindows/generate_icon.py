#!/usr/bin/env python3
"""Generate Windows AppIcon.ico (and PNG preview) matching the macOS KMZViewer icon."""

import math
from pathlib import Path
from PIL import Image, ImageDraw, ImageFilter


def render_icon(size: int) -> Image.Image:
    # Render at 4x supersampling for crisp anti-aliasing
    scale = 4 if size <= 256 else 1
    s = size * scale
    img = Image.new("RGBA", (s, s), (0, 0, 0, 0))

    pad = s * 0.08
    rect = (pad, pad, s - pad, s - pad)
    rect_w = rect[2] - rect[0]
    radius = rect_w * 0.225

    # Vertical gradient background matching macOS build_app.sh:
    # top: (0.06, 0.52, 0.88), bottom: (0.05, 0.24, 0.56)
    grad = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    grad_draw = ImageDraw.Draw(grad)
    top_rgb = (0.06 * 255, 0.52 * 255, 0.88 * 255)
    bot_rgb = (0.05 * 255, 0.24 * 255, 0.56 * 255)
    for y in range(s):
        t = y / max(1, s - 1)
        r = int(round(top_rgb[0] * (1 - t) + bot_rgb[0] * t))
        g = int(round(top_rgb[1] * (1 - t) + bot_rgb[1] * t))
        b = int(round(top_rgb[2] * (1 - t) + bot_rgb[2] * t))
        grad_draw.line([(0, y), (s, y)], fill=(r, g, b, 255))

    # Rounded rect clip mask
    mask = Image.new("L", (s, s), 0)
    mask_draw = ImageDraw.Draw(mask)
    mask_draw.rounded_rectangle(rect, radius=radius, fill=255)
    img.paste(grad, (0, 0), mask)

    # Subtle map grid lines inside rounded rect
    grid_layer = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    grid_draw = ImageDraw.Draw(grid_layer)
    line_w = max(1, int(round(s * 0.012)))
    grid_color = (255, 255, 255, int(round(255 * 0.16)))
    for frac in (0.32, 0.5, 0.68):
        y = s * frac
        x = s * frac
        grid_draw.line([(rect[0], y), (rect[2], y)], fill=grid_color, width=line_w)
        grid_draw.line([(x, rect[1]), (x, rect[3])], fill=grid_color, width=line_w)

    clipped_grid = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    clipped_grid.paste(grid_layer, (0, 0), mask)
    img = Image.alpha_composite(img, clipped_grid)

    # Map pin geometry (Note: PIL y-axis goes downward, macOS CoreGraphics goes upward)
    # In macOS: pinCenterY = 0.56 from bottom -> 0.44 from top; pinTipY = 0.24 from bottom -> 0.76 from top
    cx = s / 2.0
    pin_cy = s * 0.44
    pin_r = s * 0.19
    pin_tip_y = s * 0.76

    # Build smooth teardrop pin polygon
    # Tangent angle from tip to circle: sin(alpha) = r / d
    dy = pin_tip_y - pin_cy
    alpha = math.asin(min(0.999, pin_r / dy))
    # Arc goes clockwise from left tangent point over the top to right tangent point
    start_angle = math.pi - alpha  # lower-left tangent
    end_angle = 2 * math.pi + alpha  # lower-right tangent (going upward around top -> negative y in PIL)
    # In standard math (y down): top is -pi/2 (or 3*pi/2), left is pi, right is 0
    # Lower-left is pi - alpha (since y = cy + r*sin(theta) > cy when sin > 0 -> theta in (0, pi))
    # Wait: sin(pi - alpha) = sin(alpha) > 0 -> below center, x = cx + r*cos(pi - alpha) < cx -> left!
    # Going clockwise over the top means INCREASING theta from (pi - alpha) through pi, 3*pi/2 (top), 2*pi to (2*pi + alpha)
    points = []
    steps = 96
    for i in range(steps + 1):
        theta = start_angle + (end_angle - start_angle) * (i / steps)
        px = cx + pin_r * math.cos(theta)
        py = pin_cy + pin_r * math.sin(theta)
        points.append((px, py))
    points.append((cx, pin_tip_y))

    # Drop shadow
    shadow_layer = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    shadow_draw = ImageDraw.Draw(shadow_layer)
    shadow_offset_y = s * 0.02
    shadow_pts = [(x, y + shadow_offset_y) for (x, y) in points]
    shadow_draw.polygon(shadow_pts, fill=(0, 0, 0, int(round(255 * 0.35))))
    shadow_layer = shadow_layer.filter(ImageFilter.GaussianBlur(radius=s * 0.025))
    img = Image.alpha_composite(img, shadow_layer)

    # Red pin body
    pin_layer = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    pin_draw = ImageDraw.Draw(pin_layer)
    pin_draw.polygon(points, fill=(255, int(round(255 * 0.30)), int(round(255 * 0.28)), 255))

    # Inner white hole
    hole_r = pin_r * 0.42
    pin_draw.ellipse(
        (cx - hole_r, pin_cy - hole_r, cx + hole_r, pin_cy + hole_r),
        fill=(255, 255, 255, 255),
    )
    img = Image.alpha_composite(img, pin_layer)

    if scale != 1:
        img = img.resize((size, size), Image.Resampling.LANCZOS)
    return img


def main() -> None:
    script_dir = Path(__file__).resolve().parent
    assets_dir = script_dir / "src" / "KMZViewer.App" / "Assets"
    wwwroot_dir = script_dir / "src" / "KMZViewer.App" / "wwwroot"
    assets_dir.mkdir(parents=True, exist_ok=True)
    wwwroot_dir.mkdir(parents=True, exist_ok=True)

    icon_256 = render_icon(256)
    ico_sizes = [(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)]
    ico_path = assets_dir / "AppIcon.ico"
    icon_256.save(ico_path, format="ICO", sizes=ico_sizes)
    icon_256.resize((64, 64), Image.Resampling.LANCZOS).save(wwwroot_dir / "app-icon.png", format="PNG")
    print(f"Generated {ico_path}")


if __name__ == "__main__":
    main()
