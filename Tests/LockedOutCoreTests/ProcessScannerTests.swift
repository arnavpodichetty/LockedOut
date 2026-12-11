import XCTest
@testable import LockedOutCore

final class ProcessScannerTests: XCTestCase {
    func testFindsOwnProcessWithPath() {
        let scanner = ProcessScanner()
        let procs = scanner.scan(uid: getuid())
        XCTAssertGreaterThan(procs.count, 1)
        let me = procs.first { $0.pid == getpid() }
        XCTAssertNotNil(me)
        XCTAssertEqual(me?.executablePath, ProcessScanner.path(of: getpid()))
        XCTAssertTrue(procs.allSatisfy { $0.uid == getuid() })
    }

    func testRepeatedScansAreCheap() {
        let scanner = ProcessScanner()
        _ = scanner.scan()
        measure { _ = scanner.scan() }   // steady state: one sysctl, cached paths
    }

    func testRecordResolvesBundle() {
        let r = ProcessScanner().record(pid: 1, uid: 0, path: "/System/Applications/Calculator.app/Contents/MacOS/Calculator")
        XCTAssertEqual(r.appPath, "/System/Applications/Calculator.app")
        XCTAssertEqual(r.bundleID, "com.apple.calculator")
        XCTAssertTrue(r.isMainExecutable)
        let helper = ProcessScanner().record(pid: 1, uid: 0, path: "/System/Applications/Calculator.app/Contents/XPCServices/x.xpc/Contents/MacOS/x")
        XCTAssertFalse(helper.isMainExecutable)
        XCTAssertEqual(helper.bundleID, "com.apple.calculator")
    }

    func testIsAlive() {
        XCTAssertTrue(ProcessScanner.isAlive(getpid()))
        XCTAssertTrue(ProcessScanner.isAlive(1))        // launchd: EPERM still means alive
    }
}
