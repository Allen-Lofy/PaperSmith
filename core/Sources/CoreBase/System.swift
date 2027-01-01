// 系统差别都收在这个模块里，上面的代码只写 import CoreBase。
// Mac 上用系统自带的 Foundation，不占体积；编 Windows 版时用 windows/Essentials 里自己写的几样（Data、UUID、JSON）。
// 有没有多用，编译成 wasm 时会报错，见 core/README.md
#if EDU_SMALL
@_exported import Essentials
#else
@_exported import Foundation
#endif
#if canImport(CoreGraphics) && !EDU_SMALL
@_exported import CoreGraphics
#endif
#if canImport(WASILibc)
@_exported import WASILibc
#elseif canImport(ucrt)
@_exported import ucrt
#elseif canImport(Glibc)
@_exported import Glibc
#elseif EDU_SMALL
@_exported import Darwin
#endif

#if EDU_SMALL || !canImport(Darwin)
#if os(Windows)
import WinSDK
/// Windows 的轻量锁
public final class Lock: @unchecked Sendable {
    private let handle = UnsafeMutablePointer<SRWLOCK>.allocate(capacity: 1)
    public init() { InitializeSRWLock(handle) }
    deinit { handle.deallocate() }
    public func lock() { AcquireSRWLockExclusive(handle) }
    public func unlock() { ReleaseSRWLockExclusive(handle) }
}
#else
public final class Lock: @unchecked Sendable { public init() {}; public func lock() {}; public func unlock() {} }
#endif
#else
public typealias Lock = NSLock
#endif

/// 依次发出 1、2、3……
final class Counter: @unchecked Sendable {
    private var last = 0
    private let lock = Lock()
    func next() -> Int { lock.lock(); defer { lock.unlock() }; last += 1; return last }
}
