"""Vector artwork for the three lead cards, in a 256 × 128 viewport."""
from math import cos, degrees, exp, pi, sin, tau


def _ramp(name, x1, y1, x2, y2, stops):
    colors = ''.join(f'<stop offset="{offset}" stop-color="var(--{tone})"/>'
                     for offset, tone in stops)
    return (f'<linearGradient id="{name}" gradientUnits="userSpaceOnUse" '
            f'x1="{x1}" y1="{y1}" x2="{x2}" y2="{y2}">{colors}</linearGradient>')


def _drop():
    ramp = _ramp("wt-wave", 22, 12, 225, 105,
                 [(0, "far"), (.25, "hi"), (.49, "mid"), (.73, "hi"), (1, "far")])
    lines = []
    for i in range(36):
        v = i / 35

        def height(x):
            u = (x - 127) / 79
            return 64 + exp(-1.3 * u * u) * (
                sin(u * 5.4 + 2.7 * v - .9) * (12 + 22 * sin(pi * v))
                + 30 * (v - .5) + sin(4.6 * u + 6 * v + 1) * 11)

        # Cubic Hermite spans of 9 units. Each handle spans 3 units horizontally.
        def handle(x):
            return 3 * (height(x + .01) - height(x - .01)) / .02

        d = f'M-5 {height(-5):.2f}C-2 {height(-5) + handle(-5):.2f}'
        for x in range(4, 266, 9):
            d += (' ' if x == 4 else 'S') + f'{x-3} {height(x)-handle(x):.2f} {x} {height(x):.2f}'
        lines.append(f'<path stroke-opacity="{.55 + .35 * sin(pi*v):.4f}" d="{d}"/>')
    return f'<defs>{ramp}</defs><g stroke="url(#wt-wave)" stroke-width=".72">' + '\n'.join(lines) + '</g>'


def _agent():
    ramp = _ramp("wt-orbit", 84, 16, 175, 101,
                 [(0, "hi"), (.25, "mid"), (.5, "hi"), (.75, "far"), (1, "hi")])
    rings = []
    for i in range(46):
        t = tau * i / 46
        x, y = 128 + 28 * cos(t), 65 + 28 * sin(t)
        dx, dy = 20 * cos(t + .47), 20 * sin(t + .47)
        # Use arcs to keep the gradient fixed while each ellipse turns.
        arc = f'A20 8.2 {degrees(t+.47):.3f} 0 1 '
        start = f'{x+dx:.4f} {y+dy:.4f}'
        rings.append(f'<path d="M{start}{arc}{x-dx:.4f} {y-dy:.4f}{arc}{start}Z"/>')
    return f'<defs>{ramp}</defs><g stroke="url(#wt-orbit)" stroke-width=".86">' + '\n'.join(rings) + '</g>'


def _meetings():
    leaf = 'M-35 -45 Q-38 -45 -38 -42 L-38 41 Q-38 45 -34 45 H34 Q38 45 38 41 V-28 L21 -45 Z'
    edge = _ramp("wt-edge", -39, -41, 41, 40,
                 [(0, "mid"), (.28, "hi"), (.48, "far"), (.79, "hi"), (1, "mid")])
    mark = _ramp("wt-mark", -30, -30, 22, 38,
                 [(0, "hi"), (.31, "mid"), (.68, "hi"), (1, "mid")])
    hatch = ''.join(f'M{i/2:g} -46l-27 92' for i in range(-200, 200, 5))
    fold = ''.join(f'M{22+j*1.71:g} -28.9L22.2 {-29.3-1.55*j:g}' for j in range(1, 9))
    return f'''<defs>{edge}{mark}<clipPath id="wt-sheet"><path d="{leaf}"/></clipPath></defs>
<g transform="translate(128 64) rotate({degrees(-.097):.5f})">
  <path fill="var(--paper)" d="{leaf}"/>
  <g stroke="url(#wt-edge)">
    <path clip-path="url(#wt-sheet)" opacity=".17" stroke-width=".45" d="{hatch}"/>
    <path stroke-width="1.35" d="{leaf}"/>
    <path stroke-width="1.2" d="M21 -45 V-31 Q21 -28 24 -28 H38"/>
    <path stroke-width=".58" d="{fold}"/>
  </g>
  <g transform="translate(-.7 0) scale(.96 1) translate(-29 0)" stroke="url(#wt-mark)">
    <path stroke="var(--hi)" stroke-width="1.88" d="M1 -27 C4 -30 12 -36 9 -30 S2 -20 11 -28 S18 -33 16 -29 Q12 -22 20 -28 C29 -34 17 -22 27 -27 Q35 -30 33 -27 T40 -28"/>
    <path stroke="var(--mid)" stroke-width=".92" d="M1 -21 Q13 -23 24 -21"/>
    <path stroke-width="1.54" d="M0 -9 Q5 -14 8 -14 C13 -14 0 -4 10 -10 C22 -19 18 -9 12 -10 Q11 -7 21 -12 Q23 -8 28 -11 M33 -10 C37 -10 46 -20 42 -15 Q31 -3 46 -12 C49 -14 43 -7 53 -11 L58 -12"/>
    <path stroke-width="1.62" d="M1 2 C15 -14 -1 11 12 0 C17 -4 11 6 20 0 S25 -1 28 -1 L32 -2 M36 0 Q54 -14 42 -3 C38 0 39 4 50 -1 Q49 2 57 -1"/>
    <path stroke-width="1.55" d="M0 13 Q5 9 8 9 C11 9 3 13 8 13 S14 8 15 10 Q16 12 22 9 M26 12 C36 6 35 6 31 11 S38 9 40 9 Q40 13 46 10 Q50 8 50 10 L58 9"/>
    <path stroke-width="1.38" d="M1 23 C3 24 16 10 12 18 S6 27 17 20 C22 17 13 24 24 21 L29 20 M33 21 C37 20 43 15 40 20 Q39 22 45 19"/>
    <path stroke="var(--hi)" stroke-width="1.28" d="M30 34 C36 33 51 21 46 26 C42 30 29 40 42 33 S44 34 52 31 L58 30 M35 36 L55 33"/>
  </g>
</g>'''


def figure(slug, *, target_dark=False, backdrop=True):
    """Embed in an SVG with viewBox="0 0 256 128"."""
    art = {"drop": _drop, "meetings": _meetings, "agent": _agent}[slug]()
    name = f"wt-figure-{slug}"
    light = "--hi:#201a40; --mid:#6550a4; --far:#8a7fb1; --paper:#eeebfa"
    dark = "--hi:#fbf9ff; --mid:#bdaefb; --far:#8878b9; --paper:#25223b"
    if backdrop:
        light += "; --glow:#9982dc16; --dot:#2612572a"
        dark += "; --glow:#7d5ade22; --dot:#e1d3ff35"
        art = f'''<defs>
  <radialGradient id="{name}-light">
    <stop stop-color="var(--glow)"/><stop offset="1" stop-color="var(--glow)" stop-opacity="0"/>
  </radialGradient>
  <pattern id="{name}-dots" width="10" height="10" patternUnits="userSpaceOnUse">
    <circle fill="var(--dot)" cx="8" cy="8" r=".44"/>
  </pattern>
</defs>
<ellipse cx="128" cy="69" rx="109" ry="85" fill="url(#{name}-light)"/>
<rect width="256" height="128" fill="url(#{name}-dots)"/>
{art}'''
    override = f"\n  svg:target #{name} {{ {dark} }}" if target_dark else ""
    return f'''<g id="{name}" fill="none" stroke-linecap="round" stroke-linejoin="round">
<style>
  #{name} {{ {light} }}
  @media (prefers-color-scheme:dark) {{
    #{name} {{ {dark} }}
  }}{override}
</style>
{art}
</g>'''
