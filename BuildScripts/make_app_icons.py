#!/usr/bin/env python3
"""Generates Moonbeam's layered Icon Composer app icons (VoidLink/AppIcons/*.icon).

- Moonbeam.icon: the default icon
- Moonbeam-Dev.icon: the default icon with a DEV badge (Moonbeam Dev builds)
- Moonbeam-<Theme>.icon: one per color theme, tinted with that theme's accent

Theme colors are read from VoidLink/ColorThemes.swift so the icons always
match the in-app themes. Re-run after changing the design or a theme color:

    python3 BuildScripts/make_app_icons.py

The design is a tilted crescent moon with Wi-Fi arcs on a white background.
Glyph color lives in each layer's fill (not in the SVG), so iOS can recolor
the layers for its tinted and clear icon styles.
"""
import json
import math
import os
import re
import shutil

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "VoidLink", "AppIcons")
S = 1024.0

# Default icon glyph color (between the original blue and purple).
DEFAULT_COLOR = 0x5B4AE6


def crescent_path(cx, cy, r, dx, dy):
    """Moon disc minus an equal disc offset by (dx, dy)."""
    d = math.hypot(dx, dy)
    ux, uy = dx / d, dy / d
    a = d / 2
    h = math.sqrt(r * r - a * a)
    mx, my = cx + ux * a, cy + uy * a
    p1 = (mx - uy * h, my + ux * h)
    p2 = (mx + uy * h, my - ux * h)
    return (f"M {p1[0]:.2f} {p1[1]:.2f} "
            f"A {r:.2f} {r:.2f} 0 1 1 {p2[0]:.2f} {p2[1]:.2f} "
            f"A {r:.2f} {r:.2f} 0 0 0 {p1[0]:.2f} {p1[1]:.2f} Z")


def arc_path(cx, cy, rad, a0, a1):
    x0, y0 = cx + rad * math.cos(a0), cy + rad * math.sin(a0)
    x1, y1 = cx + rad * math.cos(a1), cy + rad * math.sin(a1)
    return f"M {x0:.2f} {y0:.2f} A {rad:.2f} {rad:.2f} 0 0 1 {x1:.2f} {y1:.2f}"


def svg(body):
    return ('<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">\n'
            f"{body}\n</svg>\n")


MOON_SVG = svg(f'<path d="{crescent_path(S * 0.43, S * 0.57, S * 0.215, S * 0.13, -S * 0.10)}" fill="#000000"/>')
WAVES_SVG = svg("".join(
    f'<path d="{arc_path(S * 0.49, S * 0.51, S * r, -math.pi * 0.44, math.pi * 0.06)}" fill="none" '
    f'stroke="#000000" stroke-width="{S * 0.06:.1f}" stroke-linecap="round"/>'
    for r in (0.13, 0.23, 0.33)))
BADGE_SVG = svg(
    '<rect x="352" y="846" width="320" height="116" rx="58" fill="#ff3b30"/>\n'
    '<text x="512" y="930" font-family="Helvetica Neue, Helvetica, Arial" font-weight="bold" '
    'font-size="86" text-anchor="middle" fill="#ffffff">DEV</text>')


def color_string(hex_value):
    r, g, b = (hex_value >> 16) & 0xFF, (hex_value >> 8) & 0xFF, hex_value & 0xFF
    return f"extended-srgb:{r / 255:.5f},{g / 255:.5f},{b / 255:.5f},1.00000"


def write_icon(name, glyph_color, badge=False):
    path = os.path.join(OUT, f"{name}.icon")
    if os.path.isdir(path):
        shutil.rmtree(path)
    os.makedirs(os.path.join(path, "Assets"))
    with open(os.path.join(path, "Assets", "moon.svg"), "w") as f:
        f.write(MOON_SVG)
    with open(os.path.join(path, "Assets", "waves.svg"), "w") as f:
        f.write(WAVES_SVG)
    fill = {"automatic-gradient": color_string(glyph_color)}
    groups = [
        {"layers": [{"image-name": "waves.svg", "name": "waves", "fill": fill}],
         "shadow": {"kind": "neutral", "opacity": 0.5},
         "translucency": {"enabled": True, "value": 0.4}},
        {"layers": [{"image-name": "moon.svg", "name": "moon", "fill": fill}],
         "shadow": {"kind": "neutral", "opacity": 0.5},
         "translucency": {"enabled": True, "value": 0.4}},
    ]
    if badge:
        with open(os.path.join(path, "Assets", "badge.svg"), "w") as f:
            f.write(BADGE_SVG)
        groups.append({"layers": [{"image-name": "badge.svg", "name": "badge"}],
                       "shadow": {"kind": "neutral", "opacity": 0.3},
                       "translucency": {"enabled": False, "value": 0}})
    icon = {
        "fill": {"solid": "srgb:1.00000,1.00000,1.00000,1.00000"},
        "groups": groups,
        "supported-platforms": {"squares": ["iOS"]},
    }
    with open(os.path.join(path, "icon.json"), "w") as f:
        json.dump(icon, f, indent=2)
        f.write("\n")


def theme_accents():
    """{case name: accent hex} for every theme in ColorThemes.swift with its own colors."""
    source = open(os.path.join(ROOT, "VoidLink", "ColorThemes.swift")).read()
    accents = {}
    for match in re.finditer(r"case \.(\w+):\s*\n\s*return ThemeStyle\(accent: rgb\(0x([0-9A-Fa-f]{6})\)", source):
        accents[match.group(1)] = int(match.group(2), 16)
    if not accents:
        raise SystemExit("No theme colors found in ColorThemes.swift")
    return accents


def icon_name(case):
    """Matches ColorThemeManager.appIconName(for:): Moonbeam-<CaseName>."""
    return "Moonbeam-" + case[0].upper() + case[1:]


def main():
    os.makedirs(OUT, exist_ok=True)
    for entry in os.listdir(OUT):
        if entry.endswith(".icon"):
            shutil.rmtree(os.path.join(OUT, entry))
    write_icon("Moonbeam", DEFAULT_COLOR)
    write_icon("Moonbeam-Dev", DEFAULT_COLOR, badge=True)
    names = []
    for case, accent in sorted(theme_accents().items()):
        write_icon(icon_name(case), accent)
        names.append(icon_name(case))
    print("Wrote Moonbeam, Moonbeam-Dev and", len(names), "theme icons:")
    print("ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES =", " ".join(names))


if __name__ == "__main__":
    main()
