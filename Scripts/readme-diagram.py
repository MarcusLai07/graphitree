#!/usr/bin/env python3
"""Draws the front page's "how it works" picture as frames, for Scripts/readme-pictures.sh.

Usage: Scripts/readme-diagram.py wide|tall <folder> <width in pixels>

Frames rather than an SVG that moves by itself: GitHub serves SVGs with a rule that some browsers
take as "no pictures inside", which would lose the AI tools' logos.
"""
import base64
import concurrent.futures
import pathlib
import subprocess
import sys

shape, folder, width = sys.argv[1], pathlib.Path(sys.argv[2]), sys.argv[3]
root = pathlib.Path(__file__).resolve().parent.parent
FRAMES = 60  # 4 seconds at 15 a second, then it goes round
VIOLET, JADE, GOLD, INK = "#8F7DFF", "#5ED6B2", "#F1CF86", "#04080A"
projects = [("shop", VIOLET), ("till", VIOLET), ("garden", JADE), ("notes", JADE)]
tools = [("claude-code", "Claude Code"), ("codex", "Codex"), ("gemini-cli", "Gemini CLI"), ("copilot", "Copilot"), ("opencode", "OpenCode")]


def picture(path, x, y, size):
    data = base64.b64encode((root / path).read_bytes()).decode()
    # Copilot's mark is black, and the app draws it white on its dark screens too.
    white = ' filter="url(#white)"' if "copilot" in path else ""
    return f'<image href="data:image/png;base64,{data}" x="{x}" y="{y}" width="{size}" height="{size}"{white}/>'


def text(words, x, y, size, anchor="start", fill="#e8eeee", weight=400):
    return f'<text x="{x}" y="{y}" font-size="{size}" text-anchor="{anchor}" fill="{fill}" font-weight="{weight}">{words}</text>'


def ball(x, y, colour, r=11):
    glow = "v" if colour == VIOLET else "j"
    return (f'<circle cx="{x}" cy="{y}" r="{r * 2.6}" fill="url(#{glow})"/><circle cx="{x}" cy="{y}" r="{r}" fill="{colour}"/>'
            f'<circle cx="{x - r * .3}" cy="{y - r * .35}" r="{r * .25}" fill="#fff" opacity=".75"/>')


def curve(points):
    (a, b), (c, d), (e, f), (g, h) = points
    return f'<path d="M{a} {b} C {c} {d}, {e} {f}, {g} {h}" fill="none" stroke="#2b4a4c" stroke-width="1.5"/>'


def moving(points, colour, starts, lasts, back=False):
    """A dot that goes along a curve once a round. `starts` and `lasts` are shares of the round."""
    def at(time):
        gone = ((time - starts) % 1) / lasts
        if gone >= 1:
            return ""
        t = 1 - gone if back else gone
        x, y = (sum(k * p[i] for k, p in zip(((1 - t) ** 3, 3 * t * (1 - t) ** 2, 3 * t * t * (1 - t), t ** 3), points)) for i in (0, 1))
        return f'<circle cx="{x:.2f}" cy="{y:.2f}" r="{3 if back else 3.8}" fill="{colour}" opacity="{min(1, gone * 8, (1 - gone) * 8):.2f}"/>'
    return at


below, above, dots = [], [], []
if shape == "wide":
    size, cx, cy = (1000, 384), 500, 205
    for i, (name, colour) in enumerate(projects):
        y = 106 + i * 66
        line = [(178, y), (300, y), (330, cy), (cx - 74, cy)]
        below.append(curve(line))
        dots.append(moving(line, colour, i * .25, .6))
        above += [ball(160, y, colour), text(name, 132, y + 6, 18, "end")]
    for i, (logo, name) in enumerate(tools):
        y = 90 + i * 57.5
        line = [(cx + 74, cy), (670, cy), (700, y), (776, y)]
        below.append(curve(line))
        dots += [moving(line, "#fff", i * .2, .45, back=True), moving(line, GOLD, i * .2 + .47, .45)]
        above += [picture(f"App/Resources/ModelLogos/ModelLogo-{logo}.png", 786, y - 17, 34), text(name, 832, y + 6, 18)]
    above += [text("Your projects", 160, 44, 19, "middle", GOLD, 600), text("One map, kept on your Mac", cx, 44, 19, "middle", GOLD, 600),
              text("Your AI tools", 852, 44, 19, "middle", GOLD, 600), text("reads the code", 316, 356, 16, "middle", "#93a3a6"),
              text("they ask, it answers", 684, 356, 16, "middle", "#93a3a6")]
else:
    size, cx, cy = (420, 676), 210, 330
    for i, (name, colour) in enumerate(projects):
        x = 54 + i * 104
        line = [(x, 118), (x, 200), (cx, 190), (cx, cy - 74)]
        below.append(curve(line))
        dots.append(moving(line, colour, i * .25, .6))
        above += [ball(x, 98, colour), text(name, x, 70, 18, "middle")]
    for i, (logo, name) in enumerate(tools):
        x = 45 + i * 82.5
        line = [(cx, cy + 74), (cx, 480), (x, 470), (x, 540)]
        below.append(curve(line))
        dots += [moving(line, "#fff", i * .2, .45, back=True), moving(line, GOLD, i * .2 + .47, .45)]
        above += [picture(f"App/Resources/ModelLogos/ModelLogo-{logo}.png", x - 19, 550, 38), text(name, x, 612, 13.5, "middle")]
    above += [text("Your projects", cx, 36, 20, "middle", GOLD, 600), text("One map,", cx + 80, cy - 4, 19, fill=GOLD, weight=600),
              text("on your Mac", cx + 80, cy + 20, 19, fill=GOLD, weight=600), text("Your AI tools", cx, 652, 20, "middle", GOLD, 600),
              text("reads the code", cx + 24, 226, 16, fill="#93a3a6"), text("they ask, it answers", cx + 30, 440, 16, fill="#93a3a6")]
above.insert(0, f'<circle cx="{cx}" cy="{cy}" r="138" fill="url(#g)"/>' + picture("docs/images/icon.png", cx - 62, cy - 62, 124))
glows = "".join(
    f'<radialGradient id="{name}"><stop offset="0" stop-color="{colour}" stop-opacity="{most}"/><stop offset="1" stop-color="{colour}" stop-opacity="0"/></radialGradient>'
    for name, colour, most in [("v", VIOLET, .5), ("j", JADE, .5), ("g", GOLD, .3)])


def draw(frame):
    moved = "".join(dot(frame / FRAMES) for dot in dots)
    svg = (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {size[0]} {size[1]}" font-family="SF Pro Text, Helvetica Neue, Helvetica">'
           f'<defs>{glows}<filter id="white"><feColorMatrix values="0 0 0 0 1  0 0 0 0 1  0 0 0 0 1  0 0 0 1 0"/></filter></defs><rect width="100%" height="100%" fill="{INK}"/>{"".join(below)}{moved}{"".join(above)}</svg>')
    subprocess.run(["rsvg-convert", "-w", width, "-o", folder / f"{frame:03}.png"], input=svg.encode(), check=True)


folder.mkdir(parents=True, exist_ok=True)
with concurrent.futures.ThreadPoolExecutor(6) as pool:
    list(pool.map(draw, range(FRAMES)))
