import Foundation
import TarwinABI
import TarwinIPC
import TarwinIPCChannels
import TarwinIPCKernel
import TarwinObject
import TarwinSched
import XCTest

/// A synchronous round trip through the kernel's service context, system
/// call to system call (Service.receive parks, Channel.call switches to the
/// receiver, Service.reply switches back, each copying through the thread's
/// message area), must cost the same whether a handful or thousands of
/// other services are bound with a caller waiting on each (Tarwin §16.4).
/// The CPU here is two host threads handing a baton, so the figure is the
/// host's thread switch, not the reference devices' 0.6 µs; what is
/// measured is that it does not grow.
final class ServiceContextBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func measure(population: Int, handle: Bool = false, combined: Bool = false) -> Double {
    let world = ServiceWorld(
      channels: population + 4, bindings: population + 4, queued: population + 4)
    let rig = world.rig
    guard rig.bystanders(population) else {
      XCTFail("a bystander's call was not queued")
      return .infinity
    }
    XCTAssertEqual(rig.services.pointee.bindingCount, population)
    let channel = world.channel()
    // With `handle`, one handle travels with every request and comes back
    // with its reply, in transit through the message areas.
    let gift = handle ? world.channel(world.client, world.client).b : 0
    let request = serviceWire(7, response: false, fill: 3)
    let answer = serviceWire(7, response: true, fill: 9)
    let rounds = 2_000
    let serving = rig.thread(0, on: 0, qos: SchedClass.interactive) { () -> (Int, Int) in
      var thread = ServiceThread(rig, world.server, slot: 0)
      var failures = 0
      var donated = 0
      var got = thread.receive(channel.b)
      for round in 0..<rounds {
        if rig.cpus[0].charging == 2 { donated += 1 }
        if got.bytes != request { failures += 1 }
        if got.names.count != (handle ? 1 : 0) { failures += 1 }
        if round == rounds - 1 || !combined {
          if thread.reply(channel.b, transaction: got.transaction, answer, handles: got.names) != 0
          {
            failures += 1
          }
          if round < rounds - 1 { got = thread.receive(channel.b) }
        } else {
          // One system call answers this request and brings the next.
          let next = thread.replyAndReceive(
            channel.b, transaction: got.transaction, answer, handles: got.names)
          if next.waited != 0 { failures += 1 }
          got = next.request
        }
      }
      return (failures, donated)
    }
    let calling = rig.thread(1, on: 0, qos: SchedClass.background) { () -> (Int, UInt64) in
      var thread = ServiceThread(rig, world.client, slot: 1)
      var failures = 0
      var best = UInt64.max
      var carried = handle ? [gift] : []
      for _ in 0..<10 {
        let start = Self.nanoseconds()
        for _ in 0..<rounds / 10 {
          let reply = thread.call(channel.a, request, handles: carried)
          if reply.bytes != answer || reply.names.count != carried.count { failures += 1 }
          carried = reply.names
        }
        best = min(best, Self.nanoseconds() - start)
      }
      return (failures, best)
    }
    guard let served = serving.result(), let called = calling.result() else { return .infinity }
    XCTAssertEqual(served.0, 0)
    XCTAssertEqual(called.0, 0)
    // Every round was a direct switch onto the caller's scheduling context.
    XCTAssertEqual(served.1, rounds)
    XCTAssertEqual(rig.services.pointee.bindingCount, population + 1)
    // Nothing went through a channel's queue.
    XCTAssertEqual(rig.services.pointee.queuedCount, population)
    return Double(called.1) / Double(rounds / 10)
  }

  func testARoundTripThroughTheCallsCostsTheSameHoweverManyServicesAreBound() {
    var small = Double.infinity
    var large = Double.infinity
    for _ in 0..<3 {
      small = min(small, measure(population: 16))
      large = min(large, measure(population: 8_192))
    }
    print("KernelServiceContext call+receive+reply: \(small) ns at 16 bound, \(large) ns at 8192")
    XCTAssertLessThan(large, small * 4)
  }

  /// The same round trip carrying a handle each way (Tarwin §16.4 rule 3):
  /// still a direct switch, at a cost that does not grow.
  func testARoundTripCarryingAHandleCostsTheSameHoweverManyServicesAreBound() {
    var small = Double.infinity
    var large = Double.infinity
    for _ in 0..<3 {
      small = min(small, measure(population: 16, handle: true))
      large = min(large, measure(population: 8_192, handle: true))
    }
    print(
      "KernelServiceContext call+receive+reply with a handle: \(small) ns at 16 bound, "
        + "\(large) ns at 8192")
    XCTAssertLessThan(large, small * 4)
  }

  /// The round trip with the server answering and waiting in one system call
  /// (Service.reply's waiting form): one kernel entry fewer per request,
  /// at a cost that does not grow with what else is bound.
  func testARoundTripWhoseReplyWaitsCostsTheSameHoweverManyServicesAreBound() {
    var small = Double.infinity
    var large = Double.infinity
    var separate = Double.infinity
    for _ in 0..<3 {
      small = min(small, measure(population: 16, combined: true))
      large = min(large, measure(population: 8_192, combined: true))
      separate = min(separate, measure(population: 16))
    }
    print(
      "KernelServiceContext call+reply-and-receive: \(small) ns at 16 bound, \(large) ns at 8192; "
        + "with a separate receive \(separate) ns at 16")
    XCTAssertLessThan(large, small * 4)
  }
}
