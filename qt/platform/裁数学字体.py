# 裁数学字体.py 放字体的文件夹 输出文件夹：把 New Computer Modern 的数学字体裁到只剩用得上的字，改名 PaperSmith Math 后随程序带。
# 数学斜体单独成一个文件，直接对应 a–z、α–ω，导出的 PDF 里才能搜索、复制。要装 fontTools
import sys
from fontTools import subset
from fontTools.ttLib import TTFont
from fontTools.ttLib.tables._c_m_a_p import CmapSubtable

FAMILY = "PaperSmith Math"
ranges = [(0x20, 0x7E), (0xA0, 0xFF), (0x131, 0x131), (0x237, 0x237), (0x391, 0x3F6), (0x2010, 0x205F), (0x2070, 0x209C), (0x2100, 0x218F), (0x2190, 0x23FF),
          (0x2460, 0x2473), (0x25A0, 0x2606), (0x266D, 0x266F), (0x27C0, 0x27FF), (0x2900, 0x2AFF), (0x1D49C, 0x1D537)]


def alphabet(start, holes={}):
    """起点开始的一套斜体：大小写拉丁字母，再是希腊字母"""
    greek = {0x1D434: 0x1D6E2, 0x1D468: 0x1D71C}[start]
    out = {ord("A") + i: start + i for i in range(26)} | {ord("a") + i: start + 26 + i for i in range(26)}
    out |= {0x391 + i: greek + i for i in range(25) if i != 17} | {0x3B1 + i: greek + 26 + i for i in range(25)}
    out |= {0x3F5: greek + 52, 0x3D1: greek + 53, 0x3F0: greek + 54, 0x3D5: greek + 55, 0x3F1: greek + 56, 0x3D6: greek + 57}
    # ℝ、ℤ 这些也算字母，照原样放进来
    return {k: holes.get(v, v) for k, v in out.items()} | {u: u for u in range(0x2100, 0x2150)}


def cut(source, target, style, codes):
    font = TTFont(source)
    options = subset.Options()
    options.layout_features, options.notdef_outline, options.name_IDs = [], True, ["*"]
    options.drop_tables += ["MATH", "GSUB", "GPOS", "GDEF", "FFTM", "PfEd"]
    own = font.getBestCmap()
    glyphs = {code: own[at] for code, at in codes.items() if at in own}
    tool = subset.Subsetter(options)
    tool.populate(unicodes=set(codes.values()))
    tool.subset(font)
    table = CmapSubtable.newSubtable(12)
    table.platformID, table.platEncID, table.language, table.cmap = 3, 10, 0, glyphs
    small = CmapSubtable.newSubtable(4)
    small.platformID, small.platEncID, small.language, small.cmap = 3, 1, 0, {k: v for k, v in glyphs.items() if k < 0x10000}
    font["cmap"].tables = [small, table]
    name, isBold, isItalic = "PaperSmithMath-" + style.replace(" ", ""), "Bold" in style, "Italic" in style
    for n in font["name"].names:
        new = {1: FAMILY, 2: style, 3: f"{FAMILY} {style}", 4: f"{FAMILY} {style}", 6: name, 16: FAMILY, 17: style}.get(n.nameID)
        if new: n.string = new
    font["name"].setName("由 New Computer Modern Math 裁剪而来，字形没有改动", 10, 3, 1, 0x409)
    top = font["CFF "].cff
    top.fontNames, d = [name], top.topDictIndex[0]
    d.FullName, d.FamilyName, d.Weight = f"{FAMILY} {style}", FAMILY, "Bold" if isBold else "Regular"
    os2, head = font["OS/2"], font["head"]
    os2.usWeightClass = 700 if isBold else 400
    os2.fsSelection = os2.fsSelection & ~0x61 | (0x20 if isBold else 0) | (1 if isItalic else 0) | (0 if isBold or isItalic else 0x40)
    head.macStyle = (1 if isBold else 0) | (2 if isItalic else 0)
    font.save(f"{target}/{name}.otf")


source, target = sys.argv[1:]
plain = {u: u for a, b in ranges for u in range(a, b + 1)}
cut(f"{source}/NewCMMath-Regular.otf", target, "Regular", plain)
cut(f"{source}/NewCMMath-Bold.otf", target, "Bold", plain)
cut(f"{source}/NewCMMath-Regular.otf", target, "Italic", alphabet(0x1D434, {0x1D455: 0x210E}))
cut(f"{source}/NewCMMath-Bold.otf", target, "Bold Italic", alphabet(0x1D434, {0x1D455: 0x210E}))
