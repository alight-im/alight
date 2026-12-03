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

  private func measure(population: Int) -> Double {
    let world = ServiceWorld(
      channels: population + 4, bindings: population + 4, queued: population + 4)
    let rig = world.rig
    guard rig.bystanders(population) else {
      XCTFail("a bystander's call was not queued")
      return .infinity
    }
    XCTAssertEqual(rig.services.pointee.bindingCount, population)
    let channel = world.channel()
    let request = serviceWire(7, response: false, fill: 3)
    let answer = serviceWire(7, response: true, fill: 9)
    let rounds = 2_000
    let serving = rig.thread(0, on: 0, qos: SchedClass.interactive) { () -> (Int, Int) in
      var thread = ServiceThread(rig, world.server, slot: 0)
      var failures = 0
      var donated = 0
      for _ in 0..<rounds {
        let got = thread.receive(channel.b)
        if rig.cpus[0].charging == 2 { donated += 1 }
        if got.bytes != request { failures += 1 }
        if thread.reply(channel.b, transaction: got.transaction, answer) != 0 { failures += 1 }
      }
      return (failures, donated)
    }
    let calling = rig.thread(1, on: 0, qos: SchedClass.background) { () -> (Int, UInt64) in
      var thread = ServiceThread(rig, world.client, slot: 1)
      var failures = 0
      var best = UInt64.max
      for _ in 0..<10 {
        let start = Self.nanoseconds()
        for _ in 0..<rounds / 10 where thread.call(channel.a, request).bytes != answer {
          failures += 1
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
}
