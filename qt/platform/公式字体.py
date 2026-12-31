"""公式字体.py：把系统里的可变字体 STIX Two Text 拆成常规、粗、斜、粗斜四个文件，放进 resources/fonts，随 Windows 版带。只在换字体版本时重跑

不直接带可变字体，因为旧的 Windows 10 和 Wine 不认。许可是 SIL OFL，保留的字体名只有 TM Math，这里没用到，可以修改和分发，见 resources/fonts/OFL.txt。需要 fonttools
"""
import os, shutil
from fontTools.ttLib import TTFont
from fontTools.varLib import instancer

source, out = "/System/Library/Fonts/Supplemental/", os.path.dirname(os.path.abspath(__file__)) + "/../resources/fonts/"
for file, weight, style in (("STIXTwoText", 400, "Regular"), ("STIXTwoText", 700, "Bold"), ("STIXTwoText-Italic", 400, "Italic"), ("STIXTwoText-Italic", 700, "Bold Italic")):
    font = instancer.instantiateVariableFont(TTFont(source + file + ".ttf"), {"wght": weight})
    ps = "STIXTwoText-" + style.replace(" ", "")
    names = font["name"]
    for i in (16, 17, 25): names.removeNames(nameID=i)
    for i, text in ((1, "STIX Two Text"), (2, style), (3, ps + " instance"), (4, "STIX Two Text" + ("" if style == "Regular" else " " + style)), (6, ps)):
        names.removeNames(nameID=i)
        names.setName(text, i, 3, 1, 0x409)
    bold, italic = "Bold" in style, "Italic" in style
    font["OS/2"].usWeightClass = weight
    font["OS/2"].fsSelection = font["OS/2"].fsSelection & ~0x61 | bold * 0x20 | italic * 0x01 | (style == "Regular") * 0x40
    font["head"].macStyle = bold * 1 | italic * 2
    if "STAT" in font: del font["STAT"]
    font.save(out + ps + ".ttf")
shutil.copy(source + "STIXTwoMath.otf", out)
