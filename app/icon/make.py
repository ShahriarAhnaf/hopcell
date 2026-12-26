"""Draws the app's icon: a tower's hexagon with five signal bars. python make.py <android res folder>"""
import pathlib
import sys

from PIL import Image, ImageDraw

PINE, PALE, BLAZE = "#12564B", "#F4FAF7", "#FF8A4C"
HEX = [("M", 42, 6.5), ("Q", 50, 2, 58, 6.5), ("L", 86, 22.5), ("Q", 92, 26, 92, 33), ("L", 92, 67), ("Q", 92, 74, 86, 77.5),
       ("L", 58, 93.5), ("Q", 50, 98, 42, 93.5), ("L", 14, 77.5), ("Q", 8, 74, 8, 67), ("L", 8, 33), ("Q", 8, 26, 14, 22.5)]
BARS = [(26 + i * 10, 71 - h, 33 + i * 10, 71) for i, h in enumerate((9, 17, 25, 33, 42))]


def hexagon():
    points = []
    for c in HEX:
        if c[0] == "Q":
            (x0, y0), (cx, cy, x, y) = points[-1], c[1:]
            points += [((1 - t) ** 2 * x0 + 2 * t * (1 - t) * cx + t * t * x, (1 - t) ** 2 * y0 + 2 * t * (1 - t) * cy + t * t * y) for t in (i / 12 for i in range(1, 13))]
        else:
            points.append(c[1:])
    return points


def png(size):
    s = size * 8
    image = Image.new("RGBA", (s, s))
    d = ImageDraw.Draw(image)
    d.polygon([(x * s / 100, y * s / 100) for x, y in hexagon()], fill=PINE)
    for i, b in enumerate(BARS):
        d.rounded_rectangle([v * s / 100 for v in b], s * .015, fill=BLAZE if i == 4 else PALE)
    return image.resize((size, size), Image.LANCZOS)


def vector(size, scale, bars, extra=""):
    move = 50 - 50 * scale
    paths = extra + "".join(f'<path android:fillColor="{bars[i]}" android:pathData="M{a},{b}H{c}V{e}H{a}Z"/>\n' for i, (a, b, c, e) in enumerate(BARS))
    return (f'<vector xmlns:android="http://schemas.android.com/apk/res/android" android:width="{size}dp" android:height="{size}dp" android:viewportWidth="100" android:viewportHeight="100">\n'
            f'<group android:scaleX="{scale}" android:scaleY="{scale}" android:translateX="{move}" android:translateY="{move}">\n{paths}</group>\n</vector>\n')


if __name__ == "__main__":
    res = pathlib.Path(sys.argv[1])
    for name, size in (("mdpi", 48), ("hdpi", 72), ("xhdpi", 96), ("xxhdpi", 144), ("xxxhdpi", 192)):
        png(size).save(res / f"mipmap-{name}/ic_launcher.png")
        (res / f"drawable-{name}/ic_launcher_foreground.png").unlink(missing_ok=True)
    (res / "drawable/ic_launcher_foreground.xml").write_text(vector(108, 1, [PALE] * 4 + [BLAZE]))
    # Android uses only the shape of this one.
    outline = "M" + "L".join(f"{x:.1f},{y:.1f}" for x, y in hexagon()) + "Z"
    (res / "drawable/ic_stat_notification.xml").write_text(
        vector(24, 1, ["#FFFFFF"] * 5, f'<path android:strokeColor="#FFFFFF" android:strokeWidth="8" android:pathData="{outline}"/>\n'))
    colors = res / "values/colors.xml"
    text = colors.read_text()
    assert "#9F9D95" in text
    colors.write_text(text.replace("#9F9D95", PINE))
