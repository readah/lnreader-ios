"""Keep native and Blood semantic palettes aligned and readable.

Run on any host; colors here are the real Swift tokens, Xcode asset, and Blood
renderer palette, not a second palette used by production.
"""
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
native = (ROOT / "Design/Theme.swift").read_text()
blood = (ROOT / "experimental/blood/ui/product/views.blood").read_text()
asset = json.loads((ROOT / "Assets.xcassets/AccentColor.colorset/Contents.json").read_text())


def native_pair(name):
    match = re.search(rf"static let {name} = adaptive\(light: (0x[\da-f]+), dark: (0x[\da-f]+)\)", native, re.I)
    assert match, f"missing native token: {name}"
    return tuple(int(value, 16) for value in match.groups())


def blood_pair(name):
    match = re.search(rf"t\.{name} = ui\.Color\.from_rgb\(if dark \{{ (0x[\da-f]+)u32 \}} else \{{ (0x[\da-f]+)u32 \}}, 1\.0\)", blood, re.I)
    assert match, f"missing Blood token: {name}"
    dark, light = (int(value, 16) for value in match.groups())
    return (light, dark)


def asset_rgb(entry):
    channels = entry["color"]["components"]
    values = [round(float(channels[channel]) * 255) for channel in ("red", "green", "blue")]
    assert float(channels["alpha"]) == 1
    return values[0] << 16 | values[1] << 8 | values[2]


def luminance(rgb):
    def linear(channel):
        value = channel / 255
        return value / 12.92 if value <= 0.04045 else ((value + 0.055) / 1.055) ** 2.4
    r, g, b = (linear((rgb >> shift) & 255) for shift in (16, 8, 0))
    return r * 0.2126 + g * 0.7152 + b * 0.0722


def contrast(a, b):
    lo, hi = sorted((luminance(a), luminance(b)))
    return (hi + 0.05) / (lo + 0.05)


shared = {"canvas": "bg", "panel": "surface", "subtleBorder": "border",
          "foreground": "text", "mutedForeground": "muted"}
palette = {}
for name, remote in shared.items():
    palette[name] = native_pair(name)
    assert palette[name] == blood_pair(remote), f"palette mismatch: {name}"

assert 'static let selectionAccent = Color("AccentColor")' in native
light = next(entry for entry in asset["colors"] if not entry.get("appearances"))
dark = next(entry for entry in asset["colors"] if {"appearance": "luminosity", "value": "dark"} in entry.get("appearances", []))
palette["accent"] = (asset_rgb(light), asset_rgb(dark))
assert palette["accent"] == blood_pair("accent"), "palette mismatch: accent"
palette["selectionSurface"] = native_pair("selectionSurface")
palette["onPrimaryFill"] = native_pair("onPrimaryFill")
for token in ("bar", "raised", "quietForeground", "sage"):
    palette[token] = native_pair(token)
bar = re.search(r"let bar = ui.Color.from_rgb\(if p.dark \{ (0x[\da-f]+)u32 \} else \{ (0x[\da-f]+)u32 \}", blood, re.I)
assert bar and tuple(int(value, 16) for value in reversed(bar.groups())) == palette["bar"], "tab bar mismatch"

# WCAG AA 4.5:1 minimum for normal-size text. Dividers are decorative, not
# required to convey the selected state (labels, weight and markers do that).
for index, appearance in enumerate(("light", "dark")):
    for ink, surface in (("foreground", "canvas"), ("foreground", "panel"),
                         ("mutedForeground", "canvas"), ("mutedForeground", "panel"),
                         ("accent", "canvas"), ("accent", "panel"),
                         ("accent", "selectionSurface"), ("onPrimaryFill", "accent"),
                         ("accent", "bar"), ("mutedForeground", "bar"),
                         ("quietForeground", "canvas"), ("sage", "panel"),
                         ("foreground", "raised")):
        ratio = contrast(palette[ink][index], palette[surface][index])
        assert ratio >= 4.5, f"{appearance}: {ink} on {surface}: {ratio:.2f}"
        print(f"{appearance} {ink}/{surface}: {ratio:.2f}:1")

print("PASS: native/Blood reading-room palette and 26 text contrast pairs")
