"""图标.py：画 EduPaper（原来叫 PaperSmith）图标的几版草图，现在用的是“丙”（2027-01-02 选定，原来用“甲”），和 GeoSketch 一套：同样的底板、方格、线宽和圆点。输出 SVG，用 转PNG.swift 转成 PNG"""
import os
out = os.path.dirname(os.path.abspath(__file__))
INK, BLUE, NAVY, TAN = "#292e3d", "#2166d9", "#1f3f7f", "#b87326"

def board(light=True):
    top, bottom, line = ("#faf7f0", "#e6ebf5", "#334d80") if light else ("#2f5597", "#172c59", "#ffffff")
    grid = "".join(f'<path d="M{i} 100V924M100 {i}H924"/>' for i in range(160, 881, 80))
    return (f'<defs><linearGradient id="g" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{top}"/><stop offset="1" stop-color="{bottom}"/></linearGradient>'
            f'<clipPath id="c"><rect x="100" y="100" width="824" height="824" rx="185"/></clipPath></defs>'
            f'<g clip-path="url(#c)"><rect x="100" y="100" width="824" height="824" fill="url(#g)"/><g stroke="{line}" stroke-opacity="{0.1 if light else 0.09}" stroke-width="4">{grid}</g></g>')
def node(x, y, color=BLUE): return f'<circle cx="{x}" cy="{y}" r="38" fill="{color}"/><circle cx="{x}" cy="{y}" r="16" fill="#fff"/>'
def line(d, color, width, fill="none", more=""): return f'<path d="{d}" fill="{fill}" stroke="{color}" stroke-width="{width}" stroke-linecap="round" stroke-linejoin="round" {more}/>'
def save(name, body): open(f"{out}/{name}.svg", "w").write(f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024">{body}</svg>\n')

sheet = "M300 212H610L740 342V812H300Z"
# 甲：卷子上一个根号，两头是 GeoSketch 的圆点
save("甲", board() + line(sheet, INK, 20, "#fffdf8") + line("M610 212V342H740", INK, 20, "#ead9c4")
     + line("M372 590L424 562L488 716L560 452H672", BLUE, 28) + line("M580 560L656 692M656 560L580 692", INK, 24) + node(372, 590) + node(672, 452))
# 乙：字母 P 是一张折了角的纸，里面两行字；弯是蓝色圆弧，和 GeoSketch 的外接圆呼应
save("乙", board() + f'<path d="M330 222H540A184 184 0 0 1 540 590H330Z" fill="#fffdf8"/><path d="M330 222H540A184 184 0 0 1 540 590H330Z" fill="{TAN}" fill-opacity="0.18"/>'
     + line("M330 222V806", INK, 28) + line("M330 222H540A184 184 0 0 1 540 590H330", BLUE, 30) + line("M432 356H612M432 456H556", INK, 26)
     + node(330, 222) + node(330, 590) + node(724, 406) + node(330, 806))
# 丙：铁砧上放一张卷子，Smith 是工匠
anvil = "M236 560H756C756 620 684 652 596 658C566 690 566 716 596 744H664V812H350V744H418C446 716 446 690 424 656C330 652 256 622 236 560Z"
save("丙", board() + f'<g transform="rotate(-5 512 400)">' + line("M376 196H594L680 282V534H376Z", INK, 20, "#fffdf8") + line("M594 196V282H680", INK, 20, "#ead9c4")
     + line("M452 344H540M452 428H606", BLUE, 26) + "</g>" + f'<path d="{anvil}" fill="{INK}" stroke="{INK}" stroke-width="16" stroke-linejoin="round"/>')
# 丁：藏青底，和 GeoSketch 一深一浅成对；卷子上是选择题，选中的那个是圆点
row = lambda y, w, on: (node(392, y, "#d98a29") if on else f'<circle cx="392" cy="{y}" r="28" fill="none" stroke="{NAVY}" stroke-width="16"/>') + line(f"M468 {y}H{w}", NAVY if on else "#b4c3de", 26)
save("丁", board(False) + line(sheet, "#fffdf8", 20, "#fffdf8") + '<path d="M610 212V342H740Z" fill="#c8d5ec" stroke="#c8d5ec" stroke-width="20" stroke-linejoin="round"/>'
     + row(460, 640, False) + row(580, 668, True) + row(700, 610, False))
