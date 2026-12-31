import HostMac
import XCTest

/// 测试前先接上 Mac 的量字和读图
class CoreTestCase: XCTestCase {
    override class func setUp() { super.setUp(); MacHost.install() }
}
