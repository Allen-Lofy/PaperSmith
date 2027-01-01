import CoreBase
import EduCore

/// 导出前检查发现的一条问题。
public struct ExportIssue: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case missingGlyph
        case brokenPicture
        case unfinished
        case missingAnswer
        case questionNumber
        case overflow
    }
    public enum Severity: String, Codable, Sendable {
        /// 一定会丢失或印出方框
        case severe
        /// 提醒确认，不阻断导出
        case notice
    }

    public var kind: Kind
    public var severity: Severity
    public var message: String
    /// 所在段落（0 起），界面用 outline.go 跳转
    public var paragraph: Int
    /// 第几题，没有时为 nil
    public var question: String?

    public init(kind: Kind, severity: Severity, message: String, paragraph: Int, question: String? = nil) {
        (self.kind, self.severity, self.message, self.paragraph, self.question) = (kind, severity, message, paragraph, question)
    }
}

/// 导出 PDF、Word、打印前的只读检查，直接复用已有排版结果。
public enum ExportCheck {
    public static func check(
        document: Document,
        layout: DocumentLayout,
        edition: Edition? = nil,
        layoutEdition: Edition? = nil,
        builtinFigures: [String: Figure] = [:],
        pictureFonts: WsdMap = WsdMap(),
        writingHints: Set<Int> = []
    ) -> [ExportIssue] {
        let edition = edition ?? document.edition
        let shownFlags = document.paragraphs.map { edition.state(of: $0) == .shown }
        let numbers = document.numbers()
        let questionLabels = questionMap(in: document, numbers: numbers)
        let figureOwners = figureOwnerMap(in: document, shownFlags: shownFlags)

        var issues: [ExportIssue] = []
        issues += checkMissingGlyphs(document: document, shownFlags: shownFlags, edition: edition, builtinFigures: builtinFigures, questionLabels: questionLabels)
        issues += checkBrokenPictures(document: document, shownFlags: shownFlags, builtinFigures: builtinFigures, pictureFonts: pictureFonts, questionLabels: questionLabels)
        issues += checkUnfinished(document: document, shownFlags: shownFlags, writingHints: writingHints, questionLabels: questionLabels)
        if !edition.hidesAnswers {
            issues += checkMissingAnswers(document: document, shownFlags: shownFlags, numbers: numbers, questionLabels: questionLabels)
        }
        issues += checkQuestionNumbers(document: document, shownFlags: shownFlags, numbers: numbers)
        issues += checkOverflow(document: document, layout: layout, shownFlags: shownFlags, builtinFigures: builtinFigures, figureOwners: figureOwners, questionLabels: questionLabels)

        return issues.sorted { a, b in
            if a.severity != b.severity { return a.severity == .severe }
            if a.paragraph != b.paragraph { return a.paragraph < b.paragraph }
            return a.kind.rawValue < b.kind.rawValue
        }
    }

    // MARK: 辅助映射

    private static func cleanNumber(_ raw: String) -> String {
        raw.trimmed { $0.isWhitespace || ".、．:：)）".contains($0) }
    }

    private static func questionMap(in document: Document, numbers: [UUID: Document.Number]) -> [Int: String] {
        var map: [Int: String] = [:]
        for range in document.questionRanges {
            let head = document.paragraphs[range.lowerBound]
            guard let raw = numbers[head.id]?.text else { continue }
            let label = cleanNumber(raw)
            guard !label.isEmpty else { continue }
            for i in range { map[i] = label }
        }
        return map
    }

    private static func figureOwnerMap(in document: Document, shownFlags: [Bool]) -> [String: Int] {
        var owners: [String: Int] = [:]
        for (i, p) in document.paragraphs.enumerated() where shownFlags[i] {
            if let name = p.figure, owners[name] == nil { owners[name] = i }
            for name in figureNames(in: p.content) where owners[name] == nil { owners[name] = i }
        }
        return owners
    }

    private static func figureNames(in list: [Inline]) -> [String] {
        var out: [String] = []
        func walk(_ inlines: [Inline]) {
            for inline in inlines {
                switch inline {
                case .figure(let name): out.append(name)
                case .table(let table):
                    for cell in table.cells {
                        for p in cell.paragraphs {
                            if let name = p.figure { out.append(name) }
                            walk(p.content)
                        }
                    }
                case .note(let note):
                    for row in note.rows { walk(row) }
                default:
                    for group in inline.groups { walk(group) }
                }
            }
        }
        walk(list)
        return out
    }

    // MARK: 1. 缺字形

    private static func hex(_ value: UInt32) -> String {
        let text = String(value, radix: 16, uppercase: true)
        return String(repeating: "0", count: max(0, 4 - text.count)) + text
    }

    private struct FontKey: Hashable {
        var name: String, bold: Bool, italic: Bool
        init(_ font: TextFont) { (name, bold, italic) = (font.name, font.bold, font.italic) }
        var sampleFont: TextFont { TextFont(name: name, size: 12, bold: bold, italic: italic) }
    }

    private static func shouldCheckScalar(_ v: UInt32) -> Bool {
        // 空白、控制字符、零宽字符、双向标记、变体选择符没有可见字形
        if v <= 0x20 || v == 0xA0 || v == 0x3000 || (0x7F...0x9F).contains(v)
            || (0x2000...0x200F).contains(v) || (0x2028...0x202F).contains(v)
            || (0x205F...0x206F).contains(v) || v == 0xFEFF
            || (0xFE00...0xFE0F).contains(v) || (0xE0100...0xE01EF).contains(v) {
            return false
        }
        return true
    }

    private static func checkMissingGlyphs(
        document: Document,
        shownFlags: [Bool],
        edition: Edition,
        builtinFigures: [String: Figure],
        questionLabels: [Int: String]
    ) -> [ExportIssue] {
        // 第一趟按字体去重收集标量（直接扫文档行内内容，比遍历排版后的逐字 Op 快一个数量级）
        final class Bucket {
            var bmp = [UInt64](repeating: 0, count: 1024)
            var extra: Set<UInt32> = []
            var order: [Unicode.Scalar] = []
            @inline(__always)
            func insert(_ u: Unicode.Scalar) {
                let v = u.value
                if v < 0x10000 {
                    let i = Int(v >> 6), bit = UInt64(1) << (v & 63)
                    if bmp[i] & bit == 0 { bmp[i] |= bit; order.append(u) }
                } else if extra.insert(v).inserted {
                    order.append(u)
                }
            }
        }
        var buckets: [FontKey: Bucket] = [:]
        var lastName = "", lastBold = false, lastItalic = false
        var lastBucket: Bucket?
        let hidesAnswers = edition.hidesAnswers
        let mathSymbolFont = MathFonts().symbol

        func bucketFor(_ name: String, bold: Bool, italic: Bool) -> Bucket {
            if let b = lastBucket, name == lastName, bold == lastBold, italic == lastItalic { return b }
            let key = FontKey(TextFont(name: name, size: 12, bold: bold, italic: italic))
            let b = buckets[key] ?? {
                let fresh = Bucket()
                buckets[key] = fresh
                return fresh
            }()
            (lastName, lastBold, lastItalic, lastBucket) = (name, bold, italic, b)
            return b
        }

        func collectText(_ text: String, mode: TextMode, style: ParagraphStyle, format: TextFormat) {
            let bold = format.bold ?? style.bold
            let italic = format.italic ?? style.italic
            if mode == .math {
                let fontName = format.latinFont ?? mathSymbolFont
                let b = bucketFor(fontName, bold: bold, italic: false)
                for u in text.unicodeScalars where shouldCheckScalar(u.value) { b.insert(u) }
                return
            }
            let cjkName = format.cjkFont ?? style.cjkFont
            let latinName = format.latinFont ?? style.latinFont
            var cjkBucket: Bucket?
            var latinBucket: Bucket?
            for u in text.unicodeScalars where shouldCheckScalar(u.value) {
                if u.isCJK {
                    let b = cjkBucket ?? { let x = bucketFor(cjkName, bold: bold, italic: italic); cjkBucket = x; return x }()
                    b.insert(u)
                } else {
                    let b = latinBucket ?? { let x = bucketFor(latinName, bold: bold, italic: italic); latinBucket = x; return x }()
                    b.insert(u)
                }
            }
        }

        func collectFigure(_ name: String) {
            guard let fig = document.figures[name] ?? builtinFigures[name] else { return }
            for label in fig.labels {
                collectText(label.text, mode: .normal, style: ParagraphStyle(), format: TextFormat())
            }
            for box in fig.texts ?? [] {
                for p in box.paragraphs { collectInlines(p.content, style: p.style) }
            }
        }

        func collectInlines(_ list: [Inline], style: ParagraphStyle) {
            for inline in list {
                switch inline {
                case .text(let s, let mode):
                    collectText(s, mode: mode, style: style, format: TextFormat())
                case .styled(let s, let mode, let format):
                    collectText(s, mode: mode, style: style, format: format)
                case .function(let s):
                    collectText(s, mode: .math, style: style, format: TextFormat())
                case .choice(let ans):
                    if !hidesAnswers, !ans.isEmpty { collectText(ans, mode: .normal, style: style, format: TextFormat()) }
                case .fill(_, let ans):
                    if !hidesAnswers { collectInlines(ans, style: style) }
                case .figure(let name):
                    collectFigure(name)
                case .table(let table):
                    for p in table.cells.flatMap(\.paragraphs) {
                        if let name = p.figure { collectFigure(name) }
                        collectInlines(p.content, style: p.style)
                    }
                case .note(let note):
                    for row in note.rows { collectInlines(row, style: style) }
                case .operation(let symbol, let over, let under, let body, _):
                    collectText(symbol, mode: .math, style: style, format: TextFormat())
                    if let over { collectInlines(over, style: style) }
                    if let under { collectInlines(under, style: style) }
                    collectInlines(body, style: style)
                case .fence(let left, let right, let rows):
                    if !left.isEmpty { collectText(left, mode: .math, style: style, format: TextFormat()) }
                    if !right.isEmpty { collectText(right, mode: .math, style: style, format: TextFormat()) }
                    for row in rows { collectInlines(row, style: style) }
                default:
                    for group in inline.groups { collectInlines(group, style: style) }
                }
            }
        }

        for i in document.paragraphs.indices where shownFlags[i] {
            let p = document.paragraphs[i]
            if let name = p.figure { collectFigure(name) }
            collectInlines(p.content, style: p.style)
        }

        // 每种字体去重后分块批量问宿主，避免连字并控制耗时
        var missingByFont: [FontKey: Set<UInt32>] = [:]
        for (key, bucket) in buckets {
            let scalars = bucket.order
            var missing: Set<UInt32> = []
            let font = key.sampleFont
            var start = 0
            while start < scalars.count {
                let end = min(start + 512, scalars.count)
                var probe = ""
                probe.reserveCapacity((end - start) * 4)
                for idx in start..<end {
                    if idx > start { probe.append(" ") }
                    probe.unicodeScalars.append(scalars[idx])
                }
                let got = Host.services.missing(TextLine(probe, font))
                for u in got.unicodeScalars where shouldCheckScalar(u.value) { missing.insert(u.value) }
                start = end
            }
            if !missing.isEmpty { missingByFont[key] = missing }
        }
        guard !missingByFont.isEmpty else { return [] }

        // 第二趟仅在确实有缺字时，把缺字归集到对应段落
        var issues: [ExportIssue] = []
        for i in document.paragraphs.indices where shownFlags[i] {
            var missed: [Character] = []
            var missedSet: Set<UInt32> = []
            func scanText(_ text: String, mode: TextMode, style: ParagraphStyle, format: TextFormat) {
                let bold = format.bold ?? style.bold
                let italic = format.italic ?? style.italic
                if mode == .math {
                    let key = FontKey(TextFont(name: format.latinFont ?? mathSymbolFont, size: 12, bold: bold, italic: false))
                    guard let missing = missingByFont[key] else { return }
                    for u in text.unicodeScalars where missing.contains(u.value) && missedSet.insert(u.value).inserted { missed.append(Character(u)) }
                    return
                }
                let cjkMissing = missingByFont[FontKey(TextFont(name: format.cjkFont ?? style.cjkFont, size: 12, bold: bold, italic: italic))]
                let latinMissing = missingByFont[FontKey(TextFont(name: format.latinFont ?? style.latinFont, size: 12, bold: bold, italic: italic))]
                guard cjkMissing != nil || latinMissing != nil else { return }
                for u in text.unicodeScalars {
                    let hit = u.isCJK ? (cjkMissing?.contains(u.value) == true) : (latinMissing?.contains(u.value) == true)
                    if hit, missedSet.insert(u.value).inserted { missed.append(Character(u)) }
                }
            }
            func scanFigure(_ name: String) {
                guard let fig = document.figures[name] ?? builtinFigures[name] else { return }
                for label in fig.labels { scanText(label.text, mode: .normal, style: ParagraphStyle(), format: TextFormat()) }
                for box in fig.texts ?? [] {
                    for p in box.paragraphs { scanInlines(p.content, style: p.style) }
                }
            }
            func scanInlines(_ list: [Inline], style: ParagraphStyle) {
                for inline in list {
                    switch inline {
                    case .text(let s, let mode): scanText(s, mode: mode, style: style, format: TextFormat())
                    case .styled(let s, let mode, let format): scanText(s, mode: mode, style: style, format: format)
                    case .function(let s): scanText(s, mode: .math, style: style, format: TextFormat())
                    case .choice(let ans): if !hidesAnswers, !ans.isEmpty { scanText(ans, mode: .normal, style: style, format: TextFormat()) }
                    case .fill(_, let ans): if !hidesAnswers { scanInlines(ans, style: style) }
                    case .figure(let name): scanFigure(name)
                    case .table(let table):
                        for p in table.cells.flatMap(\.paragraphs) {
                            if let name = p.figure { scanFigure(name) }
                            scanInlines(p.content, style: p.style)
                        }
                    case .note(let note):
                        for row in note.rows { scanInlines(row, style: style) }
                    case .operation(let symbol, let over, let under, let body, _):
                        scanText(symbol, mode: .math, style: style, format: TextFormat())
                        if let over { scanInlines(over, style: style) }
                        if let under { scanInlines(under, style: style) }
                        scanInlines(body, style: style)
                    case .fence(let left, let right, let rows):
                        if !left.isEmpty { scanText(left, mode: .math, style: style, format: TextFormat()) }
                        if !right.isEmpty { scanText(right, mode: .math, style: style, format: TextFormat()) }
                        for row in rows { scanInlines(row, style: style) }
                    default:
                        for group in inline.groups { scanInlines(group, style: style) }
                    }
                }
            }
            let p = document.paragraphs[i]
            if let name = p.figure { scanFigure(name) }
            scanInlines(p.content, style: p.style)
            guard !missed.isEmpty else { continue }
            let preview = missed.prefix(8).map { c in
                // 这个字界面上也显示不出来，带上编码才知道是哪个
                "“\(c)”（" + c.unicodeScalars.map { "U+" + hex($0.value) }.joined(separator: " ") + "）"
            }.joined(separator: "、")
            let tail = missed.count > 8 ? " 等 \(missed.count) 个字" : ""
            issues.append(ExportIssue(
                kind: .missingGlyph,
                severity: .severe,
                message: "第 \(i + 1) 段有字缺少字形，印出来会变成空白或方框：\(preview)\(tail)",
                paragraph: i,
                question: questionLabels[i]
            ))
        }
        return issues
    }

    // MARK: 2. 图片与图形数据为空、读不出或宽高为零

    private static func checkBrokenPictures(
        document: Document,
        shownFlags: [Bool],
        builtinFigures: [String: Figure],
        pictureFonts: WsdMap,
        questionLabels: [Int: String]
    ) -> [ExportIssue] {
        var issues: [ExportIssue] = []
        var pictureCache: [String: String?] = [:]
        let map = document.source?.map ?? pictureFonts

        func checkPictureData(_ name: String) -> String? {
            if let cached = pictureCache[name] { return cached }
            let problem: String?
            guard let data = document.pictures[name], !data.isEmpty else {
                problem = "图片数据为空，导出后会丢失"
                pictureCache[name] = problem
                return problem
            }
            if Metafile.recognizes(data) {
                if let vector = Metafile.decode(data, map: map),
                   vector.size.width > 0, vector.size.height > 0,
                   vector.size.width.isFinite, vector.size.height.isFinite {
                    problem = nil
                } else {
                    problem = "矢量图片无法读取或宽高为零，导出后会丢失"
                }
            } else if let size = Host.services.pixels(of: data), size.width > 0, size.height > 0 {
                problem = nil
            } else {
                problem = "图片无法读取或宽高为零，导出后会丢失"
            }
            pictureCache[name] = problem
            return problem
        }

        for (i, p) in document.paragraphs.enumerated() where shownFlags[i] {
            var refs: [String] = []
            if let name = p.figure { refs.append(name) }
            refs += figureNames(in: p.content)
            var checkedInPara: Set<String> = []
            for name in refs where checkedInPara.insert(name).inserted {
                guard let figure = document.figures[name] ?? builtinFigures[name] else {
                    issues.append(ExportIssue(
                        kind: .brokenPicture,
                        severity: .severe,
                        message: "第 \(i + 1) 段的配图缺少图形数据，导出后会丢失",
                        paragraph: i,
                        question: questionLabels[i]
                    ))
                    continue
                }
                if !(figure.width > 0 && figure.height > 0 && figure.width.isFinite && figure.height.isFinite) {
                    issues.append(ExportIssue(
                        kind: .brokenPicture,
                        severity: .severe,
                        message: "第 \(i + 1) 段的图形宽高为零，导出后会看不到",
                        paragraph: i,
                        question: questionLabels[i]
                    ))
                    continue
                }
                var reportedInFigure: Set<String> = []
                for pic in figure.pictures ?? [] {
                    let key = pic.name
                    if pic.frame.count < 4 || !(pic.frame[2] > 0 && pic.frame[3] > 0 && pic.frame[2].isFinite && pic.frame[3].isFinite) {
                        if reportedInFigure.insert("size:" + key).inserted {
                            issues.append(ExportIssue(
                                kind: .brokenPicture,
                                severity: .severe,
                                message: "第 \(i + 1) 段的图片宽高为零，导出后会看不到",
                                paragraph: i,
                                question: questionLabels[i]
                            ))
                        }
                        continue
                    }
                    if let reason = checkPictureData(pic.name), reportedInFigure.insert("data:" + key).inserted {
                        issues.append(ExportIssue(
                            kind: .brokenPicture,
                            severity: .severe,
                            message: "第 \(i + 1) 段的\(reason)",
                            paragraph: i,
                            question: questionLabels[i]
                        ))
                    }
                }
            }
        }
        return issues
    }

    // MARK: 3. 模板灰字提示还在的空段

    private static func checkUnfinished(
        document: Document,
        shownFlags: [Bool],
        writingHints: Set<Int>,
        questionLabels: [Int: String]
    ) -> [ExportIssue] {
        var places: [Int] = []
        for i in document.paragraphs.indices where shownFlags[i] {
            if writingHints.contains(i) || !document.blanks(in: i).isEmpty {
                places.append(i)
            }
        }
        guard let first = places.first else { return [] }
        return [ExportIssue(
            kind: .unfinished,
            severity: .notice,
            message: "有 \(places.count) 处没填完",
            paragraph: first,
            question: questionLabels[first]
        )]
    }

    // MARK: 4. 教师卷/带答案导出缺少答案的题

    private static func isBlank(_ content: [Inline]) -> Bool {
        content.allSatisfy { $0.run.map { $0.text.allSatisfy(\.isWhitespace) } ?? false }
    }

    private static func hasInlineAnswerContent(_ list: [Inline]) -> Bool {
        for inline in list {
            switch inline {
            case .choice(let ans):
                if !ans.trimmed().isEmpty { return true }
            case .fill(_, let ans):
                if !ans.isPlaceholder && !isBlank(ans) { return true }
            case .table(let table):
                for p in table.cells.flatMap(\.paragraphs) where hasInlineAnswerContent(p.content) { return true }
            case .note(let note):
                for row in note.rows where hasInlineAnswerContent(row) { return true }
            default:
                if inline.groups.contains(where: hasInlineAnswerContent) { return true }
            }
        }
        return false
    }

    private static func checkMissingAnswers(
        document: Document,
        shownFlags: [Bool],
        numbers: [UUID: Document.Number],
        questionLabels: [Int: String]
    ) -> [ExportIssue] {
        var missing: [(paragraph: Int, label: String)] = []
        for (index, range) in document.questionRanges.enumerated() {
            var hasVisible = false
            var hasAnswer = false
            for i in range where shownFlags[i] {
                hasVisible = true
                let p = document.paragraphs[i]
                if p.kind == .answer {
                    if !document.isUnanswered(i) && (!isBlank(p.content) || p.figure != nil) {
                        hasAnswer = true
                        break
                    }
                } else if p.kind != .analysis {
                    if hasInlineAnswerContent(p.content) {
                        hasAnswer = true
                        break
                    }
                }
            }
            if hasVisible, !hasAnswer {
                let first = range.lowerBound
                let label = questionLabels[first] ?? cleanNumber(numbers[document.paragraphs[first].id]?.text ?? "")
                missing.append((first, label.isEmpty ? "\(index + 1)" : label))
            }
        }
        guard let first = missing.first else { return [] }
        let listed = missing.prefix(8).map(\.label).joined(separator: "、")
        let message = missing.count > 8 ? "第 \(listed) 等 \(missing.count) 题没有答案" : "第 \(listed) 题没有答案"
        return [ExportIssue(
            kind: .missingAnswer,
            severity: .notice,
            message: message,
            paragraph: first.paragraph,
            question: first.label
        )]
    }

    // MARK: 5. 题号重复或跳号

    private static func checkQuestionNumbers(
        document: Document,
        shownFlags: [Bool],
        numbers: [UUID: Document.Number]
    ) -> [ExportIssue] {
        var issues: [ExportIssue] = []
        var seen: Set<Int> = []
        var prev: Int?
        var afterHeading = false

        for (i, p) in document.paragraphs.enumerated() where shownFlags[i] {
            if p.kind == .bigTitle {
                seen = []
                prev = nil
                afterHeading = false
                continue
            }
            if p.question == nil, p.kind.isTitleLike, p.kind != .subtitle {
                afterHeading = true
                continue
            }
            // 只查标准阿拉伯数字主试题号；手动标题、例题、变式、子级和多级编号不算
            let format = p.style.numberFormat
            guard p.kind == .questionTitle, p.question != nil, p.item == .number, p.level == 0,
                  format.numerals == .arabic, format.prefix.isEmpty || format.prefix == "第",
                  let n = numbers[p.id]?.value else { continue }

            // 显式设置不续排且在大题标题后从 1 重数，视为分大题独立编号
            if afterHeading, n == 1, !p.continuesNumber {
                seen = []
                prev = nil
            }
            afterHeading = false

            if seen.contains(n) {
                issues.append(ExportIssue(
                    kind: .questionNumber,
                    severity: .notice,
                    message: "题号 \(n) 重复出现",
                    paragraph: i,
                    question: "\(n)"
                ))
            } else if let prev, n > prev + 1 {
                let text = n == prev + 2 ? "题号跳号：少了第 \(prev + 1) 题（从 \(prev) 跳到了 \(n)）" : "题号跳号：从 \(prev) 跳到了 \(n)"
                issues.append(ExportIssue(
                    kind: .questionNumber,
                    severity: .notice,
                    message: text,
                    paragraph: i,
                    question: "\(n)"
                ))
            } else if let prev, n < prev {
                issues.append(ExportIssue(
                    kind: .questionNumber,
                    severity: .notice,
                    message: "题号顺序异常：第 \(prev) 题后面是第 \(n) 题",
                    paragraph: i,
                    question: "\(n)"
                ))
            }
            seen.insert(n)
            prev = n
        }
        return issues
    }

    // MARK: 6. 表格、图片、文本框超出纸面

    private static func hasBoxed(_ list: [Inline]) -> Bool {
        for inline in list {
            if case .boxed = inline { return true }
            if inline.groups.contains(where: hasBoxed) { return true }
        }
        return false
    }

    private static func transformedRect(_ rect: CGRect, by t: CGAffineTransform) -> CGRect {
        let p1 = CGPoint(x: rect.minX, y: rect.minY).applying(t)
        let p2 = CGPoint(x: rect.maxX, y: rect.minY).applying(t)
        let p3 = CGPoint(x: rect.minX, y: rect.maxY).applying(t)
        let p4 = CGPoint(x: rect.maxX, y: rect.maxY).applying(t)
        let minX = min(min(p1.x, p2.x), min(p3.x, p4.x))
        let maxX = max(max(p1.x, p2.x), max(p3.x, p4.x))
        let minY = min(min(p1.y, p2.y), min(p3.y, p4.y))
        let maxY = max(max(p1.y, p2.y), max(p3.y, p4.y))
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private static func checkOverflow(
        document: Document,
        layout: DocumentLayout,
        shownFlags: [Bool],
        builtinFigures: [String: Figure],
        figureOwners: [String: Int],
        questionLabels: [Int: String]
    ) -> [ExportIssue] {
        let paper = CGRect(origin: .zero, size: layout.pageSize)
        guard paper.width > 0, paper.height > 0 else { return [] }
        let tol: CGFloat = 1.0
        func overflows(_ r: CGRect) -> Bool {
            guard r.width > 0.01, r.height > 0.01, r.minX.isFinite, r.minY.isFinite, r.maxX.isFinite, r.maxY.isFinite else { return false }
            return r.minX < -tol || r.minY < -tol || r.maxX > paper.width + tol || r.maxY > paper.height + tol
        }

        struct Hit: Hashable { var paragraph: Int; var what: String }
        var reported: Set<Hit> = []
        var issues: [ExportIssue] = []

        func add(_ paragraph: Int, _ what: String) {
            guard reported.insert(Hit(paragraph: paragraph, what: what)).inserted else { return }
            issues.append(ExportIssue(
                kind: .overflow,
                severity: .notice,
                message: "第 \(paragraph + 1) 段的\(what)超出纸面，导出后可能会被裁掉",
                paragraph: paragraph,
                question: questionLabels[paragraph]
            ))
        }

        func inspectFigure(_ name: String, frame: CGRect, paragraph pIdx: Int) {
            let figure = document.figures[name] ?? builtinFigures[name]
            let hasPics = !(figure?.pictures?.isEmpty ?? true)
            let hasTexts = !(figure?.texts?.isEmpty ?? true)
            let hasShapes = !(figure?.shapes.isEmpty ?? true)

            if overflows(frame) {
                let what = hasPics ? "图片" : (hasTexts && !hasShapes ? "文本框" : "配图")
                add(pIdx, what)
            }
            guard let figure, figure.width > 0, figure.height > 0 else { return }
            let sx = frame.width / CGFloat(figure.width)
            let sy = frame.height / CGFloat(figure.height)
            let figTransform = CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: frame.minX, ty: frame.minY)
            for pic in figure.pictures ?? [] where pic.frame.count >= 4 {
                let local = CGRect(x: 0, y: 0, width: pic.frame[2], height: pic.frame[3])
                let own = pic.transform.flatMap { t -> CGAffineTransform? in
                    t.count >= 4 ? CGAffineTransform(a: t[0], b: t[1], c: t[2], d: t[3], tx: pic.frame[0], ty: pic.frame[1]) : nil
                } ?? CGAffineTransform(translationX: pic.frame[0], y: pic.frame[1])
                if overflows(transformedRect(local, by: own.concatenating(figTransform))) {
                    add(pIdx, "图片")
                }
            }
            for box in figure.texts ?? [] where box.frame.count >= 2 {
                let local: CGRect
                if box.pin == nil, box.frame.count >= 4, box.frame[2] > 0, box.frame[3] > 0 {
                    local = CGRect(x: 0, y: 0, width: box.frame[2], height: box.frame[3])
                } else {
                    // 锚点式文字仅检锚点位置是否明显落出纸外
                    let p = CGPoint(x: box.frame[0], y: box.frame[1]).applying(figTransform)
                    if p.x < -tol || p.y < -tol || p.x > paper.width + tol || p.y > paper.height + tol {
                        add(pIdx, "文本框")
                    }
                    continue
                }
                let own = box.transform.flatMap { t -> CGAffineTransform? in
                    t.count >= 4 ? CGAffineTransform(a: t[0], b: t[1], c: t[2], d: t[3], tx: box.frame[0], ty: box.frame[1]) : nil
                } ?? CGAffineTransform(translationX: box.frame[0], y: box.frame[1])
                if overflows(transformedRect(local, by: own.concatenating(figTransform))) {
                    add(pIdx, "文本框")
                }
            }
        }

        func inspectOps(_ ops: [Op], transform: CGAffineTransform, paragraph pIdx: Int) {
            for op in ops {
                switch op {
                case .glyphs, .rule, .stroke, .fill, .shade, .slot, .mark, .hint, .piece, .pieceEnd: break
                case .figure(let name, let frame):
                    inspectFigure(name, frame: transformedRect(frame, by: transform), paragraph: pIdx)
                case .image(_, let rect), .pdf(_, let rect, _):
                    if overflows(transformedRect(rect, by: transform)) { add(pIdx, "图片") }
                case .placed(let inner, let own):
                    inspectOps(inner, transform: own.concatenating(transform), paragraph: pIdx)
                }
            }
        }

        let count = shownFlags.count
        for page in layout.pages {
            for line in page.lines {
                let pIdx = line.paragraph
                guard pIdx >= 0, pIdx < count, shownFlags[pIdx] else { continue }
                // 表格单元格坐标
                if !line.zones.isEmpty, line.zones.contains(where: { overflows($0.frame) }) {
                    add(pIdx, "表格")
                }
                // 行内图与图内图片、文本框
                if !figureOwners.isEmpty { inspectOps(line.ops, transform: .identity, paragraph: pIdx) }
                // 行内加框文字超出纸面（仅当整行框本身已超出纸面时才查段落是否含 boxed）
                if overflows(line.frame), hasBoxed(document.paragraphs[pIdx].content) {
                    add(pIdx, "文本框")
                }
            }
            for ops in page.figures {
                let name = ops.compactMap { if case .figure(let n, _) = $0 { n } else { nil } }.first
                guard let name, let pIdx = figureOwners[name], pIdx >= 0, pIdx < count, shownFlags[pIdx] else { continue }
                inspectOps(ops, transform: .identity, paragraph: pIdx)
            }
        }
        return issues
    }
}
