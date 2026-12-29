"""Header engravings for the README's illustrated feature cards."""
from math import exp, floor, pi, sin


def _agent():
    loops = ''.join(
        f'<ellipse rx="20" ry="8.2" transform="rotate({i * 360 / 46:.4f}) translate(28 0) rotate(27)"/>'
        for i in range(46)
    )
    return f'<g fill="none" stroke="currentColor" stroke-width="1.15">{loops}</g>'


def _meetings():
    return '''<g transform="rotate(-8)" stroke="currentColor" fill="none" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round">
  <path class="w" d="M-30-41H20L41-24V43Q41 48 36 48H-30Q-34 48-34 44V-37Z"/>
  <path class="p" d="M-35-45Q-38-45-38-42V41Q-38 45-34 45H34Q38 45 38 41V-28L21-45Z"/>
  <path class="w" d="M21-45V-31Q21-28 24-28H38"/>
  <path class="h" d="M22-39l6 10m-6-6 3 6m1-10 6 10m-4-7 8 7"/>
  <g class="f" transform="translate(-28 0) scale(.96 1)">
    <path stroke-width="1.88" d="M1 -27 C4 -30 12 -36 9 -30 S2 -20 11 -28 S18 -33 16 -29 Q12 -22 20 -28 C29 -34 17 -22 27 -27 Q35 -30 33 -27 T40 -28"/>
    <path stroke="currentColor" stroke-width=".92" d="M1 -21 Q13 -23 24 -21"/>
    <path stroke-width="1.54" d="M0 -9 Q5 -14 8 -14 C13 -14 0 -4 10 -10 C22 -19 18 -9 12 -10 Q11 -7 21 -12 Q23 -8 28 -11 M33 -10 C37 -10 46 -20 42 -15 Q31 -3 46 -12 C49 -14 43 -7 53 -11 L58 -12"/>
    <path stroke-width="1.62" d="M1 2 C15 -14 -1 11 12 0 C17 -4 11 6 20 0 S25 -1 28 -1 L32 -2 M36 0 Q54 -14 42 -3 C38 0 39 4 50 -1 Q49 2 57 -1"/>
    <path stroke-width="1.55" d="M0 13 Q5 9 8 9 C11 9 3 13 8 13 S14 8 15 10 Q16 12 22 9 M26 12 C36 6 35 6 31 11 S38 9 40 9 Q40 13 46 10 Q50 8 50 10 L58 9"/>
    <path stroke-width="1.38" d="M1 23 C3 24 16 10 12 18 S6 27 17 20 C22 17 13 24 24 21 L29 20 M33 21 C37 20 43 15 40 20 Q39 22 45 19"/>
    <path stroke-width="1.28" d="M30 34 C36 33 51 21 46 26 C42 30 29 40 42 33 S44 34 52 31 L58 30 M35 36 L55 33"/>
  </g>
</g>'''


def _xy(x, y):
    return f'{floor(x * 10 + .5) / 10:g} {floor(y * 10 + .5) / 10:g}'


def _drop():
    lines = []
    for j in range(36):
        v = j / 35

        def height(x):
            u = (x - 120) / 73
            return 58 + exp(-u * u * 1.3) * (
                sin(u * 5.4 + 2.7 * v - .9) * (12 + 22 * sin(pi * v))
                + 30 * (v - .5) + 11 * sin(4.6 * u + v * 6 + 1))

        # Same cubic Hermite interpolation as readme_figures, with 7.5-unit spans.
        def handle(x):
            return 2.5 * (height(x + .01) - height(x - .01)) / .02

        d = f'M0 {height(0):.2f}C2.5 {height(0) + handle(0):.2f}'
        for i in range(1, 33):
            x = i * 7.5
            d += (' ' if i == 1 else 'S') + f'{x - 2.5:g} {height(x) - handle(x):.2f} {x:g} {height(x):.2f}'
        lines.append(f'<path opacity="{.52 + .35 * sin(pi * v):.4f}" d="{d}"/>')
    return '<g stroke="currentColor" stroke-width="1" fill="none">' + '\n'.join(lines) + '</g>'


def _barbs():
    # Keep the pen strokes identical on each regeneration and at both sizes.
    seed = 584

    def jitter():
        nonlocal seed
        seed = seed * 16807 % 2147483647
        return seed / 2147483647

    def spine(x):
        return .00089 * x * x

    paths = []
    for side in (-1, 1):
        edges, strands = [], []
        for i in range(139):
            t = i / 138
            x = 20 + 177 * t
            shape = sin(pi * t) ** .8
            # Stagger the notches along opposite vanes of the feather.
            gap = 0
            for j, center in enumerate((.16, .26, .29, .46, .59, .72, .88)):
                distance = abs(t - center - (.065 if side > 0 else 0))
                slope, depth = (110, .5) if j % 2 else (48, .25)
                gap += max(0, 1 - distance * slope) * depth
            width = (34 if side < 0 else 26) * shape * (.7 + .3 * sin(2.6 * t))
            width *= (1 - gap) * (.955 + jitter() * .063)
            end = min(197, x + shape * (42 if side < 0 else 32) * (1 - gap))
            y = spine(x) + side * (1 + 1.5 * (1 - t))
            ey = spine(end) + side * width
            edges.append(_xy(end, ey))
            c1 = _xy(x + 5 * shape, y + side * width * .6)
            c2 = _xy(end - 19 * shape, ey - side * 2 * shape)
            d = f'M{_xy(x, y)}C{c1} {c2} {edges[-1]}'
            weight = round(.4 + jitter() * .42, 1) if i % 9 else 1
            opacity = round(.5 + jitter() * .5, 1)
            strands.append(f'<path d="{d}" stroke-width="{weight}" opacity="{opacity}"/>')
        outline = 'M' + 'L'.join(edges) + ' Q110 1 20 0Z'
        paths.append(f'<path d="{outline}" fill="currentColor" stroke="none" opacity="{.17 if side > 0 else .065}"/>')
        paths.extend(strands)
        for _ in range(22):
            x = 11 + jitter() * 41
            start = _xy(x, spine(x) + side * 1.4)
            control = _xy(jitter() * 9, side * 12)
            end = _xy(4 + jitter() * 19, side * (6 + jitter() * 19))
            paths.append(f'<path d="M{start}q{control} {end}" stroke-width=".53" opacity=".68"/>')
    return '\n'.join(paths)


def _edit():
    return f'''<path d="M14 176C73 171 118 184 178 174S189 154 173 159Q165 164 211 168" stroke="currentColor" stroke-width="1.35" opacity=".74" fill="none"/>
<g fill="currentColor" stroke="none">
  <path d="M48 161q-2 9-14 12 6-13 14-12"/>
  <path d="M42 174q4-12 17-11-9 8-17 11"/>
  <circle cx="25" cy="165" r="1.8"/><circle cx="67" cy="185" r="1.1"/><circle cx="185" cy="143" r="1.2"/>
</g>
<g transform="translate(40 167) rotate(-51)" fill="none" stroke="currentColor" stroke-linecap="round">
  {_barbs()}
  <path d="M0 0Q85 -4 197 34.5Q92 2 0 3Z" fill="currentColor" stroke-width=".7"/>
</g>
<g stroke="currentColor" fill="none" stroke-width="1.05">
  <path d="M66 45q2 14 10 14-9 1-10 14-1-13-10-14 9-1 10-14Z M199 98q1 9 7 9-6 1-7 10-1-9-7-10 6 0 7-9Z"/>
  <path d="M180 125v9m-4-4.5h8M94 21v8m-4-4h8"/>
</g>'''


def illustration(key: str) -> tuple[str, str]:
    """Return the viewBox and inner SVG for a lead-card illustration."""
    view_box, draw = {
        "agent": ("-60 -55 120 110", _agent),
        "meetings": ("-61 -55 122 110", _meetings),
        "drop": ("0 0 240 116", _drop),
        "edit": ("0 0 245 192", _edit),
    }[key]
    return view_box, draw()
