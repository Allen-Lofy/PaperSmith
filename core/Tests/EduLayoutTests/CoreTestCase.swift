import HostMac
import XCTest

/// 测试前先接上 Mac 的量字和读图
class CoreTestCase: XCTestCase {
    override class func setUp() { super.setUp(); MacHost.install() }

    /// 华文仿宋、楷体这类要在“字体册”里另外下载，不是每台 Mac 都有
    func isInstalled(_ font: String) -> Bool { MacHost.shared.face(font, bold: false, italic: false).isExact }
}
