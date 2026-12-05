#if os(macOS)
import Darwin
import Foundation
import TarwinArchHosted
import XCTest

/// Benchmarks the hosted event queue and the gate transport beneath it. The
/// queue's contract is that registration, cancellation and readiness dispatch
/// cost what the one registration costs no matter how many registrations the
/// queue holds, and the gate budget of TarwinHosted.md section 6 (one gate
/// call within 3 microseconds round trip) rests on the combined send and
/// receive measured here. Each operation is timed at a small and a large
/// size; the printed values are the evidence, the bounds catch a scan.
final class HostEventQueueBenchmarks: XCTestCase {
  private func nanosPerOperation(_ iterations: Int, _ body: () throws -> Void) rethrows -> Double {
    let clock = HostClock()
    var best = Double.infinity
    for _ in 0..<5 {
      let start = clock.monotonicNanos()
      for _ in 0..<iterations { try body() }
      best = min(best, Double(clock.monotonicNanos() - start) / Double(iterations))
    }
    return best
  }

  /// One-shot timers far in the future: registrations whose kernel cost is
  /// one kevent each and which never fire during the measurement.
  private func makeExistingTimers(_ queue: HostEventQueue, count: Int) throws -> [HostEventToken] {
    let far = HostClock().absoluteNanos() + 3_600_000_000_000
    var tokens: [HostEventToken] = []
    for _ in 0..<count {
      tokens.append(try queue.registerTimer(deadlineNanos: far))
    }
    return tokens
  }

  private func cancelAll(_ queue: HostEventQueue, _ tokens: [HostEventToken]) {
    for token in tokens { try? queue.cancel(token) }
  }

  func testTimerRegistrationAndCancellationDoNotGrowWithRegistrationCount() throws {
    func measure(existingCount: Int) throws -> Double {
      let queue = try HostEventQueue()
      let existing = try makeExistingTimers(queue, count: existingCount)
      defer { cancelAll(queue, existing) }
      let far = HostClock().absoluteNanos() + 3_600_000_000_000
      return try nanosPerOperation(200) {
        let token = try queue.registerTimer(deadlineNanos: far)
        try queue.cancel(token)
      }
    }
    let small = try measure(existingCount: 8)
    let large = try measure(existingCount: 512)
    print("benchmark timer register+cancel: small \(Int(small)) ns/op, large \(Int(large)) ns/op")
    XCTAssertLessThan(large, small * 8 + 10_000, "timer registration grows with registration count")
  }

  func testReadinessDispatchDoesNotGrowWithRegistrationCount() throws {
    func measure(existingCount: Int) throws -> Double {
      let queue = try HostEventQueue()
      let existing = try makeExistingTimers(queue, count: existingCount)
      defer { cancelAll(queue, existing) }
      var fds: [Int32] = [0, 0]
      guard pipe(&fds) == 0 else { throw HostError("pipe", code: errno) }
      defer { close(fds[0]); close(fds[1]) }
      let token = try queue.registerFileDescriptor(fds[0])
      defer { try? queue.cancel(token) }
      return try nanosPerOperation(100) {
        var byte: UInt8 = 1
        _ = write(fds[1], &byte, 1)
        let events = try queue.wait(timeoutNanos: 1_000_000)
        _ = read(fds[0], &byte, 1)
        if events.isEmpty { XCTFail("a ready pipe produced no event") }
      }
    }
    let small = try measure(existingCount: 8)
    let large = try measure(existingCount: 512)
    print("benchmark readiness dispatch: small \(Int(small)) ns/op, large \(Int(large)) ns/op")
    XCTAssertLessThan(large, small * 8 + 10_000, "readiness dispatch grows with registration count")
  }

  /// Manual completion edges are the gate worker's alternative to polling:
  /// registration, cancellation, signal and delivery must stay direct however
  /// many other registrations the queue holds.
  func testUserEventCostDoesNotGrowWithRegistrationCount() throws {
    func measure(existingCount: Int) throws -> (registrationPair: Double, signalDelivery: Double) {
      let queue = try HostEventQueue()
      var existing: [HostEventToken] = []
      for _ in 0..<existingCount { existing.append(try queue.registerUserEvent()) }
      defer { cancelAll(queue, existing) }
      let registrationPair = try nanosPerOperation(200) {
        let token = try queue.registerUserEvent()
        try queue.cancel(token)
      }
      let token = try queue.registerUserEvent()
      defer { try? queue.cancel(token) }
      let signalDelivery = try nanosPerOperation(200) {
        try queue.signalUserEvent(token)
        let events = try queue.wait(timeoutNanos: 1_000_000)
        if events.isEmpty { XCTFail("a signalled user event produced no event") }
      }
      return (registrationPair, signalDelivery)
    }
    let small = try measure(existingCount: 8)
    let large = try measure(existingCount: 512)
    print("benchmark user event register+cancel: small \(Int(small.registrationPair)) ns/op, large \(Int(large.registrationPair)) ns/op")
    print("benchmark user event signal+delivery: small \(Int(small.signalDelivery)) ns/op, large \(Int(large.signalDelivery)) ns/op")
    XCTAssertLessThan(large.registrationPair, small.registrationPair * 8 + 10_000,
      "user event registration grows with registration count")
    XCTAssertLessThan(large.signalDelivery, small.signalDelivery * 8 + 10_000,
      "user event delivery grows with registration count")
  }

  func testMachPortRegistrationAndCancellationDoNotGrowWithRegistrationCount() throws {
    func measure(existingCount: Int) throws -> Double {
      let queue = try HostEventQueue()
      let existing = try makeExistingTimers(queue, count: existingCount)
      defer { cancelAll(queue, existing) }
      return try nanosPerOperation(50) {
        let port = try HostPort.receive()
        let token = try queue.registerMachPort(port)
        try queue.cancel(token)
      }
    }
    let small = try measure(existingCount: 8)
    let large = try measure(existingCount: 128)
    print("benchmark mach port register+cancel: small \(Int(small)) ns/op, large \(Int(large)) ns/op")
    XCTAssertLessThan(large, small * 8 + 10_000, "mach port registration grows with registration count")
  }

  /// The echo worker behind the round-trip measurement: a receive loop over
  /// the gate's port set answering every request through its reply right
  /// until the measurement releases it.
  private final class EchoState: @unchecked Sendable {
    let lock = NSLock()
    var stopped = false
    func isStopped() -> Bool {
      lock.lock()
      defer { lock.unlock() }
      return stopped
    }
    func stop() {
      lock.lock()
      stopped = true
      lock.unlock()
    }
  }

  /// One combined send and receive against an answering worker, in the shape
  /// of TarwinHosted.md section 6's gate call. The printed best cost is the
  /// hosted evidence for the 3 microsecond gate budget; unrelated messages
  /// queued on other ports must not change it, because a gate port's cost
  /// cannot follow the rest of the system's traffic.
  func testGateRoundTripDoesNotGrowWithUnrelatedQueuedMessages() throws {
    func measure(unrelatedMessages: Int) throws -> Double {
      let gate = try HostPort.receive()
      let gateSend = try gate.makeSend()
      let requests = try HostPortSet()
      try requests.insert(gate)
      let state = EchoState()
      let worker = try HostCPU().startWorker(name: "tarwin.echo-benchmark") {
        while !state.isStopped() {
          guard let request = try? requests.receiveSimple(
            maximumPayloadBytes: 64, timeoutMilliseconds: 20) else { continue }
          guard let reply = request.reply else { continue }
          // The transport carries no separate payload length, so payloads
          // keep the whole message on Mach's four-byte wire granularity.
          let response: [UInt8] = [1, 1, 1, 1]
          response.withUnsafeBytes {
            try? reply.sendSimple(payload: $0, id: request.id, timeoutMilliseconds: 100)
          }
        }
      }
      // The unrelated traffic is raw Mach noise on ports the measurement
      // owns directly: one queued message per port, never received.
      var noise: [mach_port_t] = []
      for index in 0..<unrelatedMessages {
        var name: mach_port_t = 0
        guard mach_port_allocate(mach_task_self_, MACH_PORT_RIGHT_RECEIVE, &name) == KERN_SUCCESS,
          mach_port_insert_right(mach_task_self_, name, name, mach_msg_type_name_t(MACH_MSG_TYPE_MAKE_SEND))
            == KERN_SUCCESS
        else { throw HostError("noise port", code: KERN_FAILURE) }
        var header = mach_msg_header_t()
        header.msgh_bits = UInt32(MACH_MSG_TYPE_COPY_SEND)
        header.msgh_size = mach_msg_size_t(MemoryLayout.size(ofValue: header))
        header.msgh_remote_port = name
        header.msgh_id = Int32(index)
        guard mach_msg(&header, MACH_SEND_MSG, header.msgh_size, 0, 0, 0, 0) == KERN_SUCCESS else {
          throw HostError("noise message", code: KERN_FAILURE)
        }
        noise.append(name)
      }
      defer {
        state.stop()
        worker.waitUntilFinished()
        for name in noise {
          _ = mach_port_deallocate(mach_task_self_, name)
          _ = mach_port_mod_refs(mach_task_self_, name, MACH_PORT_RIGHT_RECEIVE, -1)
        }
      }
      let replyPort = try HostPort.receive()
      let request: [UInt8] = [7, 7, 7, 7]
      return try nanosPerOperation(100) {
        _ = try request.withUnsafeBytes {
          try HostMachTransport.callSimple(
            requestPayload: $0, id: 1, to: gateSend, replyOn: replyPort,
            maximumReplyPayloadBytes: 64, timeoutMilliseconds: 1_000)
        }
      }
    }
    let small = try measure(unrelatedMessages: 0)
    let large = try measure(unrelatedMessages: 128)
    print("benchmark gate round trip: idle \(Int(small)) ns/op, beside queued traffic \(Int(large)) ns/op")
    XCTAssertLessThan(large, small * 8 + 10_000, "a gate round trip follows unrelated queued traffic")
    XCTAssertLessThan(small, 100_000, "a gate round trip over one mach_msg regressed beyond any scheduling noise")
  }
}
#endif
