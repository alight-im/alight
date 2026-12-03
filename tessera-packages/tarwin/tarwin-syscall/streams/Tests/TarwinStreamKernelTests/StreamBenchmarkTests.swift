import Foundation
import TarwinABI
import TarwinSyscall
import XCTest

/// A stream call resolves a name, finds the stream by its header's address
/// and moves one slot along its own chains; creation takes a pool record and
/// closing returns it. None of it may cost more when thousands of other
/// streams exist (nothing walks the streams).
final class StreamBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one buffer's round trip (enqueue, hand to the device,
  /// complete, take the completion) on a standing stream, and for one
  /// stream's create + start + close of both ends + reclaim, while
  /// `population` other streams stand with a slot enqueued: the fastest of
  /// equal batches, so a preemption on the shared host does not count.
  private func measure(population: Int) -> (trip: Double, life: Double) {
    let host = Host(streams: population + 2, handles: population * 4 + 64, portSlots: population + 16)
    var caller = Caller(host)
    for _ in 0..<population {
      let other = caller.stream(count: 2)
      XCTAssertEqual(caller.code(TarwinCall.streamStart, [other.client, 0, 0]), 0)
      caller.enqueue(other.client, 0)
    }
    let stream = caller.stream(count: 4)
    XCTAssertEqual(caller.code(TarwinCall.streamStart, [stream.client, 0, 0]), 0)
    _ = caller.next(stream.device)
    let packet = caller.put([0, 0, 0, 0], at: 512)
    let out = caller.address(1024)
    let per = 2_000
    var trip = UInt64.max
    var life = UInt64.max
    var good = true
    for _ in 0..<5 {
      var start = Self.nanoseconds()
      for round in 0..<per {
        let slot = UInt64(round & 3)
        good = good
          && caller.call(TarwinCall.streamEnqueue, [stream.client, slot, packet, caller.port, 1])
            .status == 0
          && caller.call(TarwinCall.streamNext, [stream.device, out]).first == 1
          && caller.call(TarwinCall.streamComplete, [stream.device, slot, packet, 0]).status == 0
          && caller.take() != nil
      }
      trip = min(trip, Self.nanoseconds() - start)
      let ring = caller.ring(count: 2, bytes: 4096, at: 3200)
      let descriptor = caller.descriptor(class: Device.audioOutput, count: 2, size: 4096, at: 128)
      start = Self.nanoseconds()
      for _ in 0..<per / 10 {
        let made = caller.call(TarwinCall.streamCreate, [descriptor, ring.address])
        good = good && made.status == 0
          && caller.call(TarwinCall.streamStart, [made.second, 0, 0]).status == 0
          && caller.close(made.second) && caller.close(made.first)
        var back = 0
        for _ in 0..<4 where back == 0 { back = host.reclaim() }
        good = good && back == 1
      }
      life = min(life, (Self.nanoseconds() - start) * 10)
      for name in ring.names { good = good && caller.close(name) }
    }
    XCTAssertTrue(good)
    return (Double(trip) / Double(per), Double(life) / Double(per))
  }

  func testAStreamCostsTheSameHoweverManyStreamsExist() {
    _ = measure(population: 16)
    let small = measure(population: 16)
    let large = measure(population: 4_000)
    print("KernelStreamSpace buffer round trip: \(small.trip) ns at 16 streams, \(large.trip) ns at 4000")
    print(
      "KernelStreamSpace create+start+close+reclaim: \(small.life) ns at 16 streams, \(large.life) ns at 4000"
    )
    XCTAssertLessThan(large.trip, small.trip * 4)
    XCTAssertLessThan(large.life, small.life * 4)
  }
}
