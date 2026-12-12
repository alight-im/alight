import Foundation
import TarwinIPC
import TarwinIPCChannels
import TarwinIPCKernel
import TarwinSched
import XCTest

/// A synchronous round trip through the service space (Service.receive
/// parks, Channel.call switches to the receiver, Service.reply switches
/// back) must cost the same whether a handful or tens of thousands of other
/// services are bound with callers blocked on them (Tarwin §16.4: nothing
/// scans the bindings, the parked receivers or the waiting callers).
final class ServiceSpaceBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one round trip of a 64-byte call and reply while
  /// `population` other services each hold a queued call: the fastest of
  /// equal batches, so a preemption on the shared host does not count.
  private func measure(population: Int) -> Double {
    let machine = ServiceMachine(
      channels: population + 4, cpus: 2, bindings: population + 4, queued: population + 4,
      messages: 2)
    machine.threads(server: 0, client: 0)
    let other = serviceWire(1, response: false)
    for index in 0..<population {
      guard case .started(.blocked, _, _) = machine.call(
        machine.channel(), other, on: 0, caller: UInt64(1_000 + index))
      else {
        XCTFail("a bystander's call was not queued")
        return .infinity
      }
    }
    XCTAssertEqual(machine.space.bindingCount, population)
    XCTAssertEqual(machine.space.queuedCount, population)

    let channel = machine.channel()
    let request = serviceWire(7, response: false, fill: 3)
    let answer = serviceWire(7, response: true, fill: 9)
    let batches = 10
    let rounds = 500
    var best = UInt64.max
    var failures = 0
    for _ in 0..<batches {
      let start = Self.nanoseconds()
      for _ in 0..<rounds {
        if machine.pick(0) != ServiceMachine.server { failures += 1 }
        if machine.receive(channel, on: 0) != .parked { failures += 1 }
        if machine.pick(0) != ServiceMachine.client { failures += 1 }
        guard case .started(.switched, _, _) = machine.call(channel, request, on: 0) else {
          failures += 1
          continue
        }
        if machine.reply(channel, answer, transaction: 7, on: 0) != .switched { failures += 1 }
      }
      best = min(best, Self.nanoseconds() - start)
    }
    XCTAssertEqual(failures, 0)
    XCTAssertEqual(Array(machine.response[0..<64]), answer)
    XCTAssertEqual(machine.space.bindingCount, population + 1)
    return Double(best) / Double(rounds)
  }

  func testARoundTripCostsTheSameHoweverManyServicesAreBound() {
    // Alternate the two sizes so a busy stretch of the host falls on both.
    var small = Double.infinity
    var large = Double.infinity
    for _ in 0..<3 {
      small = min(small, measure(population: 16))
      large = min(large, measure(population: 16_384))
    }
    print("KernelServiceSpace receive+call+reply: \(small) ns at 16 bound, \(large) ns at 16384")
    XCTAssertLessThan(large, small * 4)
  }

  /// Closing a service end costs the same however many other services are
  /// bound: the teardown reads its own binding's receivers and calls.
  private func measureClose(population: Int) -> Double {
    let rounds = 2_000
    let machine = ServiceMachine(
      channels: population + rounds + 4, cpus: 2, bindings: population + 4,
      queued: population + 4, messages: 2)
    machine.threads(server: 1, client: 0)
    let other = serviceWire(1, response: false)
    for index in 0..<population {
      guard case .started(.blocked, _, _) = machine.call(
        machine.channel(), other, on: 0, caller: UInt64(1_000 + index))
      else { return .infinity }
    }
    var best = UInt64.max
    var failures = 0
    for _ in 0..<10 {
      let start = Self.nanoseconds()
      for _ in 0..<rounds / 10 {
        // A receiver parked on CPU 1, the end closed from CPU 0: the
        // teardown crosses to CPU 1 and comes back done.
        let channel = machine.channel()
        if machine.pick(1) != ServiceMachine.server { failures += 1 }
        if machine.receive(channel, on: 1) != .parked { failures += 1 }
        machine.close(channel.b, on: 0)
        if machine.runWork(on: 1) != 1 { failures += 1 }
        machine.close(channel.a, on: 0)
      }
      best = min(best, Self.nanoseconds() - start)
    }
    XCTAssertEqual(failures, 0)
    XCTAssertEqual(machine.space.bindingCount, population)
    XCTAssertEqual(machine.host.channels.pointee.channelCount, population)
    return Double(best) / Double(rounds / 10)
  }

  func testATeardownAcrossCPUsCostsTheSameHoweverManyServicesAreBound() {
    var small = Double.infinity
    var large = Double.infinity
    for _ in 0..<3 {
      small = min(small, measureClose(population: 16))
      large = min(large, measureClose(population: 16_384))
    }
    print("KernelServiceSpace cross-CPU close: \(small) ns at 16 bound, \(large) ns at 16384")
    XCTAssertLessThan(large, small * 4)
  }

  /// One thread exit withdraws only that thread's receiver state. The
  /// bystanders are other bound services with queued calls, so the measured
  /// cost proves the exit does not scan the service population.
  private func measureThreadExit(population: Int) -> Double {
    let rounds = 48
    // Every round parks one more receiver, all of them on CPU 0, and they
    // stay parked until the measured exits: the CPU's stripe of the waiter
    // slab must hold the whole batch at once.
    let machine = ServiceMachine(
      channels: population + rounds + 4, cpus: 16, bindings: population + rounds + 4,
      queued: population + 4, messages: 2, waiters: rounds + 4)
    machine.threads(server: 0, client: 0)
    let other = serviceWire(1, response: false)
    for index in 0..<population {
      guard case .started(.blocked, _, _) = machine.call(
        machine.channel(), other, on: 0, caller: UInt64(1_000 + index))
      else {
        XCTFail("bystander \(index) of \(population) was not queued")
        return .infinity
      }
    }
    var exits: [(ServiceMachine.Channel, UInt64)] = []
    for index in 0..<rounds {
      let thread = UInt64(10_000 + index)
      machine.base[thread] = SchedClass.interactive
      XCTAssertTrue(machine.cpus[0].create(id: thread, qos: SchedClass.interactive))
      machine.now += 1
      XCTAssertTrue(machine.cpus[0].wake(thread, now: machine.now))
      // Service.receive parks the thread the CPU runs, so the round's
      // receiver must be dispatched before it can wait: yield the CPU until
      // the scheduler picks it out of the harness threads beside it.
      var spins = 0
      while machine.pick(0) != thread {
        spins += 1
        XCTAssertLessThan(spins, 64)
        if spins >= 64 { return .infinity }
      }
      let channel = machine.channel()
      let outcome = machine.receive(channel, on: 0, server: thread)
      guard outcome == .parked else {
        XCTFail("receiver \(index) parked as \(outcome)")
        return .infinity
      }
      exits.append((channel, thread))
    }
    let start = Self.nanoseconds()
    for (_, thread) in exits {
      machine.space.threadExited(
        thread, cpu: &machine.cpus[0], on: 0, now: machine.now, graph: &machine.graph.pointee,
        baseClass: { machine.base[$0] }, apply: { _, _ in true })
      machine.now += 1
    }
    let elapsed = Self.nanoseconds() - start
    for (channel, _) in exits { XCTAssertEqual(machine.parked(channel, on: 0), 0) }
    return Double(elapsed) / Double(rounds)
  }

  func testAThreadExitCostsTheSameHoweverManyServicesAreBound() {
    var small = Double.infinity
    var large = Double.infinity
    for _ in 0..<3 {
      small = min(small, measureThreadExit(population: 16))
      large = min(large, measureThreadExit(population: 16_384))
    }
    print("KernelServiceSpace thread exit: \(small) ns at 16 bound, \(large) ns at 16384")
    XCTAssertLessThan(large, small * 4)
  }
}
