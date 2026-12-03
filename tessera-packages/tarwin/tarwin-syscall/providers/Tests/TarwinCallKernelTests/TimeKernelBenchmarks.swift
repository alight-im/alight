import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinObject
import TarwinSyscall
import TarwinTimeKernel
import XCTest

private func cpuNanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

private func perOperation(_ operations: Int, _ body: () -> Void) -> Double {
  var best = UInt64.max
  for _ in 0..<5 {
    let start = cpuNanoseconds()
    body()
    best = min(best, cpuNanoseconds() - start)
  }
  return Double(best) / Double(operations)
}

/// The time calls at scale: reading a clock and setting UTC must not cost
/// more as the time service's handle table, or the history of adjustments,
/// grows.
final class TimeKernelBenchmarks: XCTestCase {
  /// A time service that holds `live` other handles and has already made
  /// `live` adjustments.
  private func populated(_ live: Int) -> ClockFixture {
    let host = Host(events: 4, threads: 2)
    let fixture = ClockFixture(host: host, utc: 1_800_000_000_000_000_000, handles: live + 16)
    let object = host.make(TarwinKind.node, rights: TarwinRights.genericMask)
    for _ in 0..<live {
      XCTAssertNotEqual(host.install(object, rights: TarwinRights.inspect, in: fixture.service), 0)
    }
    var kernel = fixture.calls()
    for round in 0..<live {
      host.counter += 1_000
      let slew = UInt64(bitPattern: Int64(round % 7) - 3)
      XCTAssertEqual(kernel.call(TarwinCall.clockSlew, [fixture.clock, slew, 0, 1]).status, 0)
    }
    host.replans.removeAll()
    return fixture
  }

  func testTimeReadBesideManyHandlesAndAdjustmentsBenchmark() {
    var costs: [Double] = []
    for live in [100, 50_000] {
      let fixture = populated(live)
      var kernel = fixture.calls()
      let rounds = 200_000
      var sum: UInt64 = 0
      costs.append(
        perOperation(rounds) {
          for round in 0..<rounds {
            fixture.host.counter &+= 17
            sum &+= kernel.call(TarwinCall.timeRead, [UInt64(round % 3)]).first
          }
        })
      XCTAssertNotEqual(sum, 0)
      print("TimeKernelBenchmarks.timeRead beside \(live) handles: \(costs.last!) ns per call")
    }
    XCTAssertLessThan(costs[1], costs[0] * 3)
  }

  func testClockSlewBesideManyHandlesAndAdjustmentsBenchmark() {
    var costs: [Double] = []
    for live in [100, 50_000] {
      let fixture = populated(live)
      var kernel = fixture.calls()
      let rounds = 50_000
      var refused = 0
      costs.append(
        perOperation(rounds) {
          fixture.host.replans.removeAll(keepingCapacity: true)
          for round in 0..<rounds {
            fixture.host.counter &+= 1_000
            let slew = UInt64(bitPattern: Int64(round % 5) - 2)
            if kernel.call(TarwinCall.clockSlew, [fixture.clock, slew, 0, 1]).status != 0 {
              refused += 1
            }
          }
        })
      XCTAssertEqual(refused, 0)
      print("TimeKernelBenchmarks.clockSlew beside \(live) handles: \(costs.last!) ns per call")
    }
    XCTAssertLessThan(costs[1], costs[0] * 3)
  }

  func testRealtimeDetailsBesideManyHandlesAndAdjustmentsBenchmark() {
    var costs: [Double] = []
    for live in [100, 50_000] {
      let fixture = populated(live)
      let rounds = 100_000
      var failed = 0
      costs.append(
        perOperation(rounds) {
          for _ in 0..<rounds {
            fixture.host.counter &+= 17
            if fixture.details().status != 0 { failed += 1 }
          }
        })
      XCTAssertEqual(failed, 0)
      print("TimeKernelBenchmarks.realtimeDetails beside \(live) handles: \(costs.last!) ns per call")
    }
    XCTAssertLessThan(costs[1], costs[0] * 3)
  }
}
