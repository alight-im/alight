#if os(macOS)
import Darwin
import Dispatch
import Foundation
@testable import TarwinArchHosted
import XCTest

final class HostedTests: XCTestCase {
  /// A nanosecond deadline becomes the first host tick that does not start
  /// before it: exact ticks stay exact, and any fraction rounds up, so a
  /// timer can never fire ahead of its deadline whatever the timebase.
  func testTimerDeadlineConversionRoundsUpAndNeverEarly() {
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    let numer = UInt128(info.numer)
    let denom = UInt128(info.denom)
    let clock = HostClock()
    let probes: [UInt64] = [0, 1, 2, 41, 42, 43, 124, 125, 126, 127, 1_000, 30_000_000,
      1_000_000_000, 1_000_000_001, 4_000_000_000_000, UInt64.max - 1, .max]
    for ns in probes {
      let product = UInt128(ns) * denom
      var expected = product / numer
      if expected * numer != product { expected += 1 }
      if expected > UInt128(UInt64.max) { expected = UInt128(UInt64.max) }
      XCTAssertEqual(clock.ticks(ns), UInt64(truncatingIfNeeded: expected), "ns \(ns)")
    }
  }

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

  func testTimerDeadlineAndCancellation() throws {
    let queue = try HostEventQueue()
    XCTAssertTrue(try queue.wait(timeoutNanos: 0).isEmpty)
    let clock = HostClock()
    let deadline = clock.absoluteNanos() + 30_000_000
    let token = try queue.registerTimer(deadlineNanos: deadline)
    let events = try queue.wait(timeoutNanos: 1_000_000_000)
    let now = clock.absoluteNanos()
    XCTAssertEqual(events.map(\.token), [token])
    XCTAssertEqual(events.first?.kind, .timer)
    XCTAssertGreaterThanOrEqual(now, deadline)
    XCTAssertLessThan(now - deadline, 20_000_000)
    try queue.cancel(token)
    let cancelled = try queue.registerTimer(deadlineNanos: clock.absoluteNanos() + 10_000_000)
    try queue.cancel(cancelled)
    try queue.cancel(cancelled)
    XCTAssertTrue(try queue.wait(timeoutNanos: 30_000_000).isEmpty)
    XCTAssertThrowsError(try queue.registerTimer(deadlineNanos: 0, repeatingNanos: 0))
  }

  func testRepeatingTimer() throws {
    let queue = try HostEventQueue()
    let token = try queue.registerTimer(deadlineNanos: HostClock().absoluteNanos() + 5_000_000, repeatingNanos: 5_000_000)
    for _ in 0..<3 {
      XCTAssertEqual(try queue.wait(timeoutNanos: 1_000_000_000).first?.token, token)
    }
    try queue.cancel(token)
    XCTAssertTrue(try queue.wait(timeoutNanos: 20_000_000).isEmpty)
  }

  /// A user event is the completion edge beneath hosted kernel work: a
  /// signal is delivered without a message, signals already pending coalesce,
  /// delivery resets the edge, and a cancelled edge cannot be signalled again.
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

  func testMachPortMessageAndOwnership() throws {
    let receive = try HostPort.receive()
    let name = receive.rawName
    do {
      let send = try receive.makeSend()
      XCTAssertEqual(send.kind, .send)
      let queue = try HostEventQueue()
      let token = try queue.registerMachPort(receive)
      XCTAssertThrowsError(try queue.registerMachPort(send))
      var header = mach_msg_header_t()
      header.msgh_bits = UInt32(MACH_MSG_TYPE_COPY_SEND)
      header.msgh_size = mach_msg_size_t(MemoryLayout.size(ofValue: header))
      header.msgh_remote_port = send.rawName
      XCTAssertEqual(mach_msg(&header, MACH_SEND_MSG, header.msgh_size, 0, 0, 0, 0), KERN_SUCCESS)
      let events = try queue.wait(timeoutNanos: 1_000_000_000)
      XCTAssertEqual(events.first?.token, token)
      XCTAssertEqual(events.first?.kind, .machPort)
      try queue.cancel(token)
      var buffer = [UInt8](repeating: 0, count: 256)
      let result = buffer.withUnsafeMutableBytes {
        mach_msg($0.baseAddress!.assumingMemoryBound(to: mach_msg_header_t.self), MACH_RCV_MSG | MACH_RCV_TIMEOUT,
          0, UInt32($0.count), name, 100, 0)
      }
      XCTAssertEqual(result, KERN_SUCCESS)
    }
    var refs: mach_port_urefs_t = 99
    XCTAssertEqual(mach_port_get_refs(mach_task_self_, name, MACH_PORT_RIGHT_SEND, &refs), KERN_SUCCESS)
    XCTAssertEqual(refs, 0)
  }

  func testProcessExit() throws {
    var attributes: posix_spawnattr_t?
    XCTAssertEqual(posix_spawnattr_init(&attributes), 0)
    defer { posix_spawnattr_destroy(&attributes) }
    XCTAssertEqual(posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_START_SUSPENDED)), 0)
    var pid: pid_t = 0
    let path = strdup("/usr/bin/true")!
    defer { free(path) }
    var argv: [UnsafeMutablePointer<CChar>?] = [path, nil]
    XCTAssertEqual(posix_spawn(&pid, path, nil, &attributes, &argv, environ), 0)
    defer {
      kill(pid, SIGKILL)
      var status: Int32 = 0
      waitpid(pid, &status, 0)
    }
    let queue = try HostEventQueue()
    let token = try queue.registerProcessExit(pid)
    XCTAssertEqual(kill(pid, SIGCONT), 0)
    let events = try queue.wait(timeoutNanos: 2_000_000_000)
    XCTAssertEqual(events.first?.token, token)
    XCTAssertEqual(events.first?.kind, .processExit)
    XCTAssertThrowsError(try queue.registerProcessExit(-1))
  }

  /// A hosted task launch is exact before user code runs: no inherited file
  /// descriptors, an empty environment, a bootstrap send right installed as
  /// the child's special port, and an exit edge registered before resumption.
  func testHostProcessLaunchBootstrapAndExit() throws {
    var descriptors: [Int32] = [0, 0]
    XCTAssertEqual(pipe(&descriptors), 0)
    defer { close(descriptors[0]); close(descriptors[1]) }
    let inheritedFD = fcntl(descriptors[0], F_DUPFD, 200)
    guard inheritedFD >= 0 else { XCTFail("could not duplicate a descriptor"); return }
    defer { close(inheritedFD) }
    XCTAssertEqual(fcntl(inheritedFD, F_SETFD, 0), 0)

    let binary = Bundle(for: HostedTests.self).bundleURL.deletingLastPathComponent()
      .appendingPathComponent("HostedExceptionProbe")
    let bootstrap = try HostPort.receive()
    let bootstrapSend = try bootstrap.makeSend()
    let process = try HostProcess.spawn(
      executable: binary.path,
      arguments: ["--hosted-launch-probe", String(inheritedFD), "941"],
      bootstrapPort: bootstrapSend)
    let queue = try HostEventQueue()
    let exitToken = try process.registerExit(on: queue)
    try process.resume()

    let message = try HostMachTransport.receiveSimple(
      on: bootstrap, maximumPayloadBytes: 0, timeoutMilliseconds: 2_000)
    XCTAssertEqual(message.id, 941)
    XCTAssertTrue(message.payload.isEmpty)
    let events = try queue.wait(timeoutNanos: 2_000_000_000)
    XCTAssertEqual(events.first?.token, exitToken)
    XCTAssertEqual(events.first?.kind, .processExit)
    let exit = try XCTUnwrap(process.reap())
    XCTAssertEqual(exit.exitCode, 0)
    XCTAssertNil(exit.terminatingSignal)
    XCTAssertEqual(try process.reap()?.exitCode, 0)
  }

  /// Reaping is also the process's final accounting edge: the owner receives
  /// the CPU time and resident high-water mark XNU returned with that exact
  /// wait status, and repeating the nonblocking reap returns the cached edge
  /// rather than consulting a reusable process number.
  func testHostProcessExitResources() throws {
    let binary = Bundle(for: HostedTests.self).bundleURL.deletingLastPathComponent()
      .appendingPathComponent("HostedExceptionProbe")
    let bootstrap = try HostPort.receive()
    let bootstrapSend = try bootstrap.makeSend()
    let process = try HostProcess.spawn(
      executable: binary.path, arguments: ["--usage-probe"], bootstrapPort: bootstrapSend)
    let queue = try HostEventQueue()
    let exitToken = try process.registerExit(on: queue)
    try process.resume()
    let events = try queue.wait(timeoutNanos: 2_000_000_000)
    XCTAssertEqual(events.first?.token, exitToken)
    let exit = try XCTUnwrap(process.reap())
    XCTAssertEqual(exit.exitCode, 0)
    XCTAssertGreaterThan(exit.resources.userTimeNanoseconds, 0)
    XCTAssertGreaterThanOrEqual(exit.resources.maximumResidentSetBytes, 2 * 1024 * 1024)
    let cached = try XCTUnwrap(process.reap())
    XCTAssertEqual(cached.rawStatus, exit.rawStatus)
    XCTAssertEqual(cached.resources.userTimeNanoseconds, exit.resources.userTimeNanoseconds)
    XCTAssertEqual(cached.resources.systemTimeNanoseconds, exit.resources.systemTimeNanoseconds)
    XCTAssertEqual(cached.resources.maximumResidentSetBytes, exit.resources.maximumResidentSetBytes)
  }

  func testHostProcessTerminationAndValidation() throws {
    let bootstrap = try HostPort.receive()
    let bootstrapSend = try bootstrap.makeSend()
    let process = try HostProcess.spawn(executable: "/usr/bin/true", bootstrapPort: bootstrapSend)
    let queue = try HostEventQueue()
    let exitToken = try process.registerExit(on: queue)
    try process.terminate()
    let events = try queue.wait(timeoutNanos: 2_000_000_000)
    XCTAssertEqual(events.first?.token, exitToken)
    let exit = try XCTUnwrap(process.reap())
    XCTAssertEqual(exit.terminatingSignal, SIGKILL)
    XCTAssertNil(exit.exitCode)
    try process.terminate()
    XCTAssertThrowsError(try process.registerExit(on: queue))

    let receive = try HostPort.receive()
    XCTAssertThrowsError(try HostProcess.spawn(
      executable: "/usr/bin/true", bootstrapPort: receive))
    XCTAssertThrowsError(try HostProcess.spawn(
      executable: "/usr/bin/true", arguments: ["BAD\u{0}ARGUMENT"], bootstrapPort: bootstrapSend))
    XCTAssertThrowsError(try HostProcess.spawn(
      executable: "/usr/bin/true", bootstrapPort: bootstrapSend, exceptionPort: receive))
    XCTAssertThrowsError(try HostProcess.spawn(
      executable: "/usr/bin/true", bootstrapPort: bootstrapSend, exceptionPort: bootstrapSend,
      exceptionMask: 0))
  }

  /// A task host's exception handler exists before its first user instruction:
  /// the spawn itself installs the exception port, so a fault at the child's
  /// entry reaches the parent handler rather than escaping through the window
  /// a post-launch installation command would have.
  func testHostProcessSpawnInstallsExceptionPortBeforeEntry() throws {
    final class Sink: HostExceptionSink, @unchecked Sendable {
      let fault = DispatchSemaphore(value: 0)
      func handle(_ exception: HostException) -> HostExceptionDisposition {
        guard exception.kind == .badAccess, exception.faultAddress == 0x1000,
          exception.handlingError == KERN_SUCCESS
        else { return .terminate }
        fault.signal()
        var resumed = exception.state
        resumed.pc += 4
        return .resume(resumed)
      }
      func taskTerminationFinished(_ exception: HostException, status: Int32) {}
    }

    let sink = Sink()
    let exceptions = try HostExceptionPort(sink: sink)
    try withExtendedLifetime(exceptions) {
      let exceptionSend = try exceptions.makeSend()
      let bootstrap = try HostPort.receive()
      let bootstrapSend = try bootstrap.makeSend()
      let binary = Bundle(for: HostedTests.self).bundleURL.deletingLastPathComponent()
        .appendingPathComponent("HostedExceptionProbe")
      let process = try HostProcess.spawn(
        executable: binary.path, arguments: ["--fault-only"],
        bootstrapPort: bootstrapSend, exceptionPort: exceptionSend)
      let queue = try HostEventQueue()
      let exitToken = try process.registerExit(on: queue)
      try process.resume()
      XCTAssertEqual(sink.fault.wait(timeout: .now() + 2), .success)
      let events = try queue.wait(timeoutNanos: 2_000_000_000)
      XCTAssertEqual(events.first?.token, exitToken)
      let exit = try XCTUnwrap(process.reap())
      XCTAssertEqual(exit.exitCode, 7)
      XCTAssertNil(exit.terminatingSignal)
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
    XCTAssertNil(try worker.currentTimeConstraint())
    try worker.apply(.interactive)
    try worker.apply(.default)
    try worker.apply(.realtime(periodNanos: 10_000_000, computationNanos: 1_000_000, constraintNanos: 5_000_000))
    let realtime = try XCTUnwrap(worker.currentTimeConstraint())
    XCTAssertGreaterThanOrEqual(realtime.constraintNanos, realtime.computationNanos)
    XCTAssertGreaterThan(realtime.periodNanos, realtime.constraintNanos)
    try worker.apply(.background)
    XCTAssertNil(try worker.currentTimeConstraint())
    XCTAssertThrowsError(try worker.apply(.realtime(periodNanos: 1, computationNanos: 2, constraintNanos: 2)))
    XCTAssertThrowsError(try worker.apply(.realtime(periodNanos: 2, computationNanos: 1, constraintNanos: 3)))
  }

  /// XNU's repeatable interval ordering is observable without asserting a
  /// private errno value: a member can start, update and finish the same
  /// instance, a repeated start is rejected, and a later instance can start.
  /// The same operations outside membership are rejected rather than treated
  /// as workload progress.
  func testWorkIntervalLifecycleAndMembership() throws {
    let interval = try HostWorkInterval(name: "tarwin.test.interval")
    let clock = HostClock()
    var ranBody = false
    try interval.withMembership {
      ranBody = true
      let start = clock.absoluteNanos()
      let futureStart = start + 20_000_000
      XCTAssertThrowsError(try interval.start(startNanos: futureStart, deadlineNanos: futureStart + 10_000_000))
      try interval.start(startNanos: start, deadlineNanos: start + 10_000_000)
      XCTAssertThrowsError(try interval.start(startNanos: start, deadlineNanos: start + 10_000_000))
      try interval.update(deadlineNanos: start + 20_000_000)
      try interval.finish()
      let nextStart = clock.absoluteNanos()
      try interval.start(startNanos: nextStart, deadlineNanos: nextStart + 10_000_000)
      try interval.finish()
    }
    XCTAssertTrue(ranBody)
    XCTAssertThrowsError(try interval.finish())
    XCTAssertThrowsError(try interval.update(deadlineNanos: 20))
    XCTAssertThrowsError(try interval.start(startNanos: 20, deadlineNanos: 10))
    interval.cancel()
    XCTAssertTrue(interval.isCancelled)
    XCTAssertThrowsError(try interval.withMembership {})
  }

  /// A membership is the calling thread's token, not ownership of the whole
  /// owner: two participating threads can join independently and either one
  /// can report progress for the shared interval.
  func testWorkIntervalMembershipAcrossThreads() throws {
    let interval = try HostWorkInterval(name: "tarwin.test.interval.threads")
    let clock = HostClock()
    let start = clock.absoluteNanos()
    try interval.withMembership {
      try interval.start(startNanos: start, deadlineNanos: start + 30_000_000)
    }
    let joined = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let worker = try HostCPU().startWorker(name: "tarwin.test.interval-member") {
      do {
        try interval.withMembership {
          joined.signal()
          release.wait()
          try interval.finish()
        }
      } catch {
        XCTFail("worker interval membership failed: \(error)")
        joined.signal()
      }
    }
    XCTAssertEqual(joined.wait(timeout: .now() + 2), .success)
    release.signal()
    worker.waitUntilFinished()
  }

  func testExceptionDeliveryAndResume() throws {
    let result = try exceptionProbe(arguments: [])
    XCTAssertEqual(result.status, 0, result.output)
    XCTAssertTrue(result.output.contains("EXC_BAD_ACCESS faultAddress=0x1000 registers=29"), result.output)
    XCTAssertTrue(result.output.contains("resumed after fault"), result.output)
  }

  func testExceptionTermination() throws {
    let result = try exceptionProbe(arguments: ["--terminate"])
    XCTAssertEqual(result.reason, .uncaughtSignal, result.output)
    XCTAssertNotEqual(result.status, 0, result.output)
    XCTAssertTrue(result.output.contains("faultAddress=0x1000"), result.output)
    XCTAssertFalse(result.output.contains("resumed after fault"), result.output)
  }

  func testRemoteExceptionTerminationCallback() throws {
    let result = try exceptionProbe(arguments: ["--remote-terminate"])
    XCTAssertEqual(result.status, 0, result.output)
    XCTAssertEqual(result.reason, .exit, result.output)
    XCTAssertTrue(result.output.contains("remote task termination confirmed"), result.output)
  }

  func testExceptionInstallationRestoresPreviousHandler() throws {
    let result = try exceptionProbe(arguments: ["--restore"])
    XCTAssertEqual(result.status, 0, result.output)
    XCTAssertEqual(result.reason, .exit, result.output)
    XCTAssertTrue(result.output.contains("exception port restoration confirmed"), result.output)
  }

  func testExceptionReleaseDrainsAcceptedFaults() throws {
    let result = try exceptionProbe(arguments: ["--drain-release"])
    XCTAssertEqual(result.status, 0, result.output)
    XCTAssertEqual(result.reason, .exit, result.output)
    XCTAssertTrue(result.output.contains("exception release drain confirmed"), result.output)
  }

  private func exceptionProbe(arguments: [String]) throws -> (status: Int32, reason: Process.TerminationReason, output: String) {
    let binary = Bundle(for: HostedTests.self).bundleURL.deletingLastPathComponent().appendingPathComponent("HostedExceptionProbe")
    let process = Process()
    process.executableURL = binary
    process.arguments = arguments
    let output = Pipe()
    process.standardOutput = output
    process.standardError = output
    try process.run()
    let deadline = Date().addingTimeInterval(5)
    while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
    if process.isRunning {
      kill(process.processIdentifier, SIGKILL)
      XCTFail("exception worker failed to handle the fault within five seconds")
    }
    process.waitUntilExit()
    return (process.terminationStatus, process.terminationReason,
      String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
  }

  func testDeviceRegistryAndPlatform() throws {
    final class Device: HostDeviceProvider {
      let kind = "test-device"
      let receive: HostPort
      init() throws { receive = try HostPort.receive() }
      func open(slot: UInt32) throws -> HostPort {
        guard slot == 7 else { throw HostError("slot", code: EINVAL) }
        return try receive.makeSend()
      }
    }
    let platform = try HostPlatform.current()
    XCTAssertNil(platform.devices.lookup(kind: "test-device"))
    platform.devices.register(try Device())
    let provider = try XCTUnwrap(platform.devices.lookup(kind: "test-device"))
    XCTAssertEqual(provider.kind, "test-device")
    let port = try provider.open(slot: 7)
    XCTAssertEqual(port.kind, .send)
    do {
      let unexpected = try provider.open(slot: 8)
      XCTFail("invalid slot opened: \(unexpected.rawName)")
    } catch {}
  }
}
#endif
