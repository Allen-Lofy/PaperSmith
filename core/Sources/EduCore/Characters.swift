import CoreBase
public extension Unicode.Scalar {
    var isCJK: Bool {
        switch value {
        case 0x2E80...0x9FFF, 0xF900...0xFAFF, 0xFF00...0xFFEF, 0x3000...0x303F, 0x2460...0x24FF: true
        // 中文语境里的引号、破折号、省略号
        case 0x2018...0x201D, 0x2014, 0x2026, 0x25CF: true
        default: false
        }
    }
}
