@testable import CoreAPI
import HostMac
import XCTest

/// 测试前先接上 Mac 的量字和读图
class CoreTestCase: XCTestCase {
    override class func setUp() {
        super.setUp()
        MacHost.install()
        // 命令表第一次用时就定下来，空白题的模板要先读好
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        XCTAssertTrue(Settings.shared.load("questions", (try? Data(contentsOf: root.appendingPathComponent("qt/resources/questions.json"))) ?? Data()))
    }
}
