#if os(Linux)
import Dispatch
import Foundation
import Glibc
import TarwinArchHosted
import XCTest

private func nanosPerOperation(_ iterations: Int, _ body: () -> Void) -> Double {
  let clock = HostClock()
  var best = Double.infinity
  for _ in 0..<5 {
    let start = clock.absoluteNanos()
    for _ in 0..<iterations { body() }
    best = min(best, Double(clock.absoluteNanos() - start) / Double(iterations))
  }
  return best
}

/// Sizes differ by two orders of magnitude; an operation that scanned every
/// registration would be many times slower at the large one.
private func assertFlat(_ name: String, small: Double, large: Double) {
  print("benchmark \(name): small \(Int(small)) ns/op, large \(Int(large)) ns/op")
  XCTAssertLessThan(large, small * 8 + 2_000, "\(name) grows with registration count")
}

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

  /// The Linux eventfd-backed edge has the same completion-edge contract as
  /// the macOS kqueue user event: coalesced signals, one resetting delivery,
  /// and refusal after cancellation.
  func testUserEventSignalCoalescesAndResets() throws {
    let queue = try HostEventQueue()
    let token = try queue.registerUserEvent()
    let timer = try queue.registerTimer(deadlineNanos: HostClock().absoluteNanos() + 3_600_000_000_000)
    defer { try? queue.cancel(timer) }
    XCTAssertThrowsError(try queue.signalUserEvent(timer))
    XCTAssertTrue(try queue.wait(timeoutNanos: 0).isEmpty)
    try queue.signalUserEvent(token)
    try queue.signalUserEvent(token)
    let events = try queue.wait(timeoutNanos: 1_000_000_000)
    XCTAssertEqual(events.filter { $0.token == token }.count, 1)
    XCTAssertEqual(events.first?.token, token)
    XCTAssertEqual(events.first?.kind, .user)
    XCTAssertEqual(events.first?.data, 0)
    XCTAssertTrue(try queue.wait(timeoutNanos: 20_000_000).isEmpty)
    try queue.cancel(token)
    XCTAssertThrowsError(try queue.signalUserEvent(token))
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

  /// Registration, cancellation and readiness dispatch are queue operations:
  /// their cost is independent of how many other descriptors the queue holds.
  func testDescriptorRegistrationCostDoesNotGrowWithRegistrationCount() throws {
    func measure(count: Int) throws -> (registrationPair: Double, readyWait: Double) {
      let queue = try HostEventQueue()
      var pairs: [(read: Int32, write: Int32)] = []
      var tokens: [HostEventToken] = []
      defer {
        for (index, pair) in pairs.enumerated() {
          if index < tokens.count { try? queue.cancel(tokens[index]) }
          close(pair.read)
          close(pair.write)
        }
      }
      for _ in 0..<count {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { throw HostError("pipe", code: errno) }
        pairs.append((read: fds[0], write: fds[1]))
        tokens.append(try queue.registerFileDescriptor(fds[0]))
      }
      var spareFDs: [Int32] = [0, 0]
      guard pipe(&spareFDs) == 0 else { throw HostError("pipe", code: errno) }
      defer { close(spareFDs[0]); close(spareFDs[1]) }

      let pairCost = nanosPerOperation(1_000) {
        let token = try! queue.registerFileDescriptor(spareFDs[0])
        try! queue.cancel(token)
      }

      var byte: UInt8 = 1
      let last = pairs[count - 1]
      XCTAssertEqual(write(last.write, &byte, 1), 1)
      XCTAssertEqual(try queue.wait(timeoutNanos: 1_000_000_000).first?.token, tokens[count - 1])
      let waitCost = nanosPerOperation(10_000) {
        _ = try! queue.wait(timeoutNanos: 0)
      }
      return (pairCost, waitCost)
    }

    let small = try measure(count: 8)
    let large = try measure(count: 2_048)
    assertFlat(
      "descriptor registration+cancellation",
      small: small.registrationPair, large: large.registrationPair)
    assertFlat("ready descriptor wait", small: small.readyWait, large: large.readyWait)
  }

  /// Manual completion edges are the gate worker's alternative to polling:
  /// registration, cancellation, signal and delivery stay direct however many
  /// other registrations the queue holds.
  func testUserEventCostDoesNotGrowWithRegistrationCount() throws {
    func measure(count: Int) throws -> (registrationPair: Double, signalDelivery: Double) {
      let queue = try HostEventQueue()
      var existing: [HostEventToken] = []
      defer { for token in existing { try? queue.cancel(token) } }
      for _ in 0..<count { existing.append(try queue.registerUserEvent()) }
      let registrationPair = nanosPerOperation(1_000) {
        let token = try! queue.registerUserEvent()
        try! queue.cancel(token)
      }
      let token = try queue.registerUserEvent()
      defer { try? queue.cancel(token) }
      let signalDelivery = nanosPerOperation(1_000) {
        try! queue.signalUserEvent(token)
        if try! queue.wait(timeoutNanos: 1_000_000).isEmpty {
          XCTFail("a signalled user event produced no event")
        }
      }
      return (registrationPair, signalDelivery)
    }
    let small = try measure(count: 8)
    let large = try measure(count: 2_048)
    assertFlat(
      "user event registration+cancellation",
      small: small.registrationPair, large: large.registrationPair)
    assertFlat("user event signal+delivery", small: small.signalDelivery, large: large.signalDelivery)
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

  func testCPUTopologyIsTheProcessAffinity() throws {
    let status = try String(contentsOfFile: "/proc/self/status", encoding: .utf8)
    let line = try XCTUnwrap(status.split(separator: "\n").first { $0.hasPrefix("Cpus_allowed_list:") })
    let list = line.dropFirst("Cpus_allowed_list:".count).trimmingCharacters(in: .whitespaces)
    var expected = 0
    for part in list.split(separator: ",") {
      let ends = part.split(separator: "-", omittingEmptySubsequences: false)
      XCTAssertLessThanOrEqual(ends.count, 2)
      let first = try XCTUnwrap(Int(ends[0]))
      var last = first
      if ends.count == 2 { last = try XCTUnwrap(Int(ends[1])) }
      XCTAssertGreaterThanOrEqual(last, first)
      expected += last - first + 1
    }
    XCTAssertGreaterThan(expected, 0)
    let cpu = HostCPU()
    XCTAssertEqual(cpu.logicalCount, expected)
    XCTAssertEqual(cpu.performanceCount, expected)
  }

  func testWorkIntervalFailsClosed() {
    XCTAssertThrowsError(try HostWorkInterval(name: "tarwin.test.interval")) { error in
      guard let hostError = error as? HostError else {
        XCTFail("unexpected error: \(error)")
        return
      }
      XCTAssertEqual(hostError.code, ENOSYS)
    }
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
    XCTAssertThrowsError(try worker.apply(.realtime(periodNanos: 1, computationNanos: 2, constraintNanos: 2)))
    XCTAssertThrowsError(try worker.currentTimeConstraint()) {
      XCTAssertEqual(($0 as? HostError)?.code, ENOSYS)
    }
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
    XCTAssertThrowsError(try HostAuditIdentity(task: port)) {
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
