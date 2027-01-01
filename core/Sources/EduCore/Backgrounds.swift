import CoreBase
/// 改页面背景里的图形（母版页）。背景属于母版，几节用同一个母版时在 EE 里总是一起变，
/// 所以这里改一节的背景时，背景一样的几节一起改。
extension Document {
    /// 背景里的哪一份
    public enum Backing: String, Sendable, CaseIterable {
        case every, first, even
        public var title: String { switch self { case .every: "每页都有"; case .first: "首页"; case .even: "偶数页" } }
        var path: WritableKeyPath<PageSection, [String]?> {
            switch self { case .every: \.everyList; case .first: \.first; case .even: \.even }
        }
    }
    public func backing(_ part: Backing, at index: Int) -> [String]? { (section(at: index) ?? PageSection())[keyPath: part.path] }

    /// 和这一节背景一样的几节，从哪一段开始
    private func peers(of index: Int) -> [Int] {
        func look(_ i: Int) -> [[Figure?]?] { let s = section(at: i) ?? PageSection(); return [s.every, s.first, s.even].map { $0?.map { figures[$0] } } }
        let mine = look(index)
        return sectionStarts.filter { look($0) == mine }
    }
    private mutating func changeBacking(at index: Int, _ change: (inout PageSection) -> Void) {
        for start in peers(of: index) { changeSection(at: start, change) }
    }

    /// 放进背景。figure 的坐标从版心左上角算起
    public mutating func addBacking(_ figure: Figure, _ part: Backing, at index: Int) {
        var n = 1
        while figures["背景\(n)"] != nil { n += 1 }
        let name = "背景\(n)"
        figures[name] = figure
        changeBacking(at: index) { s in
            if part == .every { s.first?.append(name); s.even?.append(name) }
            s[keyPath: part.path] = (s[keyPath: part.path] ?? s.every) + [name]
        }
    }
    /// 去掉背景里的第几个。首页、偶数页单独的那份里同样的图不动
    public mutating func removeBacking(_ part: Backing, _ item: Int, at index: Int) {
        changeBacking(at: index) { s in if s[keyPath: part.path]?.indices.contains(item) == true { s[keyPath: part.path]!.remove(at: item) } }
    }
    /// 首页的背景单独一份，先和平常的一样；关掉时回到平常的
    public mutating func separateFirst(_ on: Bool, at index: Int) { changeBacking(at: index) { $0.first = on ? $0.first ?? $0.every : nil } }
}

extension PageSection {
    fileprivate var everyList: [String]? { get { every } set { every = newValue ?? [] } }
}
