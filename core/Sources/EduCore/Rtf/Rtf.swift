import CoreBase

public enum Rtf {
    public enum Failure: LocalizedError {
        case damaged, tooLarge
        public var errorDescription: String? {
            switch self {
            case .damaged: "RTF 内容不完整或无法读取"
            case .tooLarge: "RTF 内容超过大小限制"
            }
        }
    }

    /// 剪贴板的正文和图片沿用 Word 导出的结果。
    public static func fromDocx(_ data: Data, map: WordMap = WordMap()) throws -> Data {
        try RtfWriter(Unzip(data), map).write()
    }

    public static let limit = 24 << 20
    static let blobLimit = 8 << 20
    static let underlines = ["ul", "uldb", "ulth", "uld", "ulthd", "uldash", "ulthdash", "uldashld", "ulthdashl",
                             "uldashd", "ulthdashd", "uldashdd", "ulthdashdd", "ulwave", "ulhwave", "ululdbwave"]
    static let emphasis = ["accnone", "accdot", "acccomma", "acccircle", "accunderdot"]
    static let emphasisNames = ["none", "dot", "comma", "circle", "underDot"]
    static let alignments = ["ql": "left", "qr": "right", "qc": "center", "qj": "both"]
    static let tabKinds = ["tql": "left", "tqr": "right", "tqc": "center", "tqdec": "decimal"]
    static let tabLeaders = ["tldot": "dot", "tlhyph": "hyphen", "tlul": "underscore", "tlmdot": "middleDot"]
    static let sides = ["l": "left", "r": "right", "t": "top", "b": "bottom", "tl": "tl2br", "tr": "tr2bl"]
    static let mathGroups = Set(("oMathPara oMath oMathParaPr acc accPr argPr bar barPr borderBox borderBoxPr box boxPr ctrlPr d dPr deg den e eqArr eqArrPr f fName fPr func funcPr groupChr groupChrPr lim limLow limLowPr limUpp limUppPr m mPr mc mcPr mcs mr nary naryPr num phant phantPr r rPr rad radPr sPre sPrePr sSub sSubPr sSubSup sSubSupPr sSup sSupPr sub sup").split(separator: " ").map(String.init))
    static let mathEnums = ["sty": ["p", "b", "i", "bi"], "type": ["bar", "skw", "lin", "noBar"],
                            "limLoc": ["subSup", "undOvr"], "pos": ["bot", "top"], "vertJc": ["bot", "top"],
                            "mcJc": ["left", "center", "right"], "baseJc": ["inline", "top", "center", "bot"], "jc": ["left", "center", "right", "centerGroup"],
                            "shp": ["centered", "match"]]
    static let mathChars: Set<String> = ["chr", "begChr", "endChr", "sepChr"]
    static let mathFlags: Set<String> = ["degHide", "subHide", "supHide", "plcHide", "nor", "aln", "alnScr", "grow", "lit", "noBreak", "opEmu", "diff", "transp", "zeroAsc", "zeroDesc", "zeroWid", "hideBot", "hideTop", "hideLeft", "hideRight", "strikeH", "strikeV", "strikeBLTR", "strikeTLBR"]
    static let mathNumbers: Set<String> = ["argSz", "count", "cGp", "cGpRule", "cSp", "maxDist", "objDist", "rSp", "rSpRule"]

    static let charsets = [0: 1252, 77: 10000, 128: 932, 129: 949, 130: 1361, 134: 936, 136: 950, 161: 1253, 162: 1254, 163: 1258, 177: 1255, 178: 1256, 186: 1257, 204: 1251, 222: 874, 238: 1250, 255: 437]
}

public extension Document {
    func rtf(edition: Edition = .all, map: WordMap = WordMap(), parts: WordParts = WordParts()) throws -> Data {
        try Rtf.fromDocx(docx(edition: edition, map: map, parts: parts).data, map: map)
    }

    static func rtf(_ data: Data, name: String, styles: ParagraphStyleTable, map: WordMap = WordMap(), symbols: WsdMap = WsdMap(), keepsLook: Bool = false) throws -> (document: Document, notes: [String]) {
        let files = try RtfReader(data).wordFiles()
        let work = DocxImport({ files[$0] }, styles, map, symbols)
        work.keepsLook = keepsLook
        return try work.document(name)
    }
}
