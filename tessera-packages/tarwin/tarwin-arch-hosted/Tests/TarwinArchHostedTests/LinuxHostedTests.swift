#if os(Linux)
import Dispatch
import Foundation
import Glibc
import TarwinArchHosted
import XCTest

final class LinuxHostedTests: XCTestCase {
  func testClock() {
    let clock = HostClock()
    XCTAssertGreaterThan(clock.counterFrequency, 0)
    var previous = clock.monotonicNanos()
    for _ in 0..<1000 {
      let next = clock.monotonicNanos()
      XCTAssertGreaterThanOrEqual(next, previous)
      previous = next
    }
    XCTAssertGreaterThan(clock.absoluteNanos(), 0)
  }

  func testTimerDeadlineRepeatingAndCancellation() throws {
    let queue = try HostEventQueue()
    XCTAssertTrue(try queue.wait(timeoutNanos: 0).isEmpty)
    let clock = HostClock()
    let deadline = clock.absoluteNanos() + 20_000_000
    let token = try queue.registerTimer(deadlineNanos: deadline)
    let events = try queue.wait(timeoutNanos: 1_000_000_000)
    XCTAssertEqual(events.map(\.token), [token])
    XCTAssertEqual(events.first?.kind, .timer)
    XCTAssertGreaterThanOrEqual(clock.absoluteNanos(), deadline)
    try queue.cancel(token)

    let repeating = try queue.registerTimer(
      deadlineNanos: clock.absoluteNanos() + 5_000_000, repeatingNanos: 5_000_000)
    for _ in 0..<2 {
      XCTAssertEqual(try queue.wait(timeoutNanos: 1_000_000_000).first?.token, repeating)
    }
    try queue.cancel(repeating)
    try queue.cancel(repeating)
    XCTAssertTrue(try queue.wait(timeoutNanos: 20_000_000).isEmpty)
    XCTAssertThrowsError(try queue.registerTimer(deadlineNanos: 0, repeatingNanos: 0))
  }

  func testPipeReadWriteAndErrors() throws {
    var fds: [Int32] = [0, 0]
    XCTAssertEqual(pipe(&fds), 0)
    defer { close(fds[0]); close(fds[1]) }
    let queue = try HostEventQueue()
    XCTAssertThrowsError(try queue.registerFileDescriptor(-1))
    let readToken = try queue.registerFileDescriptor(fds[0])
    XCTAssertThrowsError(try queue.registerFileDescriptor(fds[0]))
    let writeToken = try queue.registerFileDescriptor(fds[1], write: true)
    XCTAssertEqual(try queue.wait(timeoutNanos: 1_000_000_000).first?.token, writeToken)
    try queue.cancel(writeToken)
    var byte: UInt8 = 42
    XCTAssertEqual(write(fds[1], &byte, 1), 1)
    let ready = try queue.wait(timeoutNanos: 1_000_000_000)
    XCTAssertEqual(ready.first?.token, readToken)
    XCTAssertEqual(ready.first?.kind, .read)
    XCTAssertEqual(ready.first?.data, 1)
    XCTAssertEqual(read(fds[0], &byte, 1), 1)
    try queue.cancel(readToken)
  }

  func testProcessExit() throws {
    var pid = pid_t()
    let path = strdup("/usr/bin/true")!
    defer { free(path) }
    var argv: [UnsafeMutablePointer<CChar>?] = [path, nil]
    XCTAssertEqual(posix_spawn(&pid, path, nil, nil, &argv, environ), 0)
    defer {
      var status: Int32 = 0
      waitpid(pid, &status, 0)
    }
    let queue = try HostEventQueue()
    let token = try queue.registerProcessExit(pid)
    let events = try queue.wait(timeoutNanos: 2_000_000_000)
    XCTAssertEqual(events.first?.token, token)
    XCTAssertEqual(events.first?.kind, .processExit)
    XCTAssertThrowsError(try queue.registerProcessExit(-1))
  }

  func testWorkerPolicy() throws {
    let cpu = HostCPU()
    XCTAssertGreaterThan(cpu.logicalCount, 0)
    XCTAssertGreaterThan(cpu.performanceCount, 0)
    let started = DispatchSemaphore(value: 0)
    let finish = DispatchSemaphore(value: 0)
    let worker = try cpu.startWorker(name: "tarwin.test", qos: .background) {
      started.signal()
      finish.wait()
    }
    defer { finish.signal(); worker.waitUntilFinished() }
    XCTAssertEqual(started.wait(timeout: .now() + 2), .success)
    try worker.apply(.interactive)
    try worker.apply(.default)
    XCTAssertThrowsError(try worker.apply(.realtime(periodNanos: 1, computationNanos: 2)))
  }

  func testMachSurfaceFailsClosedAndPlatformRegistryWorks() throws {
    do {
      _ = try HostPort.receive()
      XCTFail("Mach receive right unexpectedly opened on Linux")
    } catch {
      XCTAssertEqual((error as? HostError)?.code, ENOSYS)
    }
    let queue = try HostEventQueue()
    let port = HostPort(adopting: 1, kind: .receive)
    XCTAssertThrowsError(try queue.registerMachPort(port)) {
      XCTAssertEqual(($0 as? HostError)?.code, ENOSYS)
    }
    final class Device: HostDeviceProvider {
      let kind = "test-device"
      func open(slot: UInt32) throws -> HostPort {
        guard slot == 7 else { throw HostError("slot", code: EINVAL) }
        return HostPort(adopting: 1, kind: .send)
      }
    }
    let platform = try HostPlatform.current()
    platform.devices.register(Device())
    let provider = try XCTUnwrap(platform.devices.lookup(kind: "test-device"))
    let opened = try provider.open(slot: 7)
    XCTAssertEqual(opened.kind, .send)
    do {
      _ = try provider.open(slot: 8)
      XCTFail("invalid slot unexpectedly opened")
    } catch {}
  }
}
#endif
