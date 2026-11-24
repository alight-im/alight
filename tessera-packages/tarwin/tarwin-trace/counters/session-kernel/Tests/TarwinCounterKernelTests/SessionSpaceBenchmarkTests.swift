import Foundation
import TarwinABI
import TarwinCounters
import TarwinSyscall
import XCTest

/// A performance-session call resolves one handle, finds its object by
/// address and reads one group of the counters' table; a session's life
/// takes and returns one pool slot. None of it may cost more when
/// thousands of other sessions exist and count.
final class SessionSpaceBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one session's create + start + stop + close +
  /// reclaim and for one read of a started session, while `population`
  /// other sessions are started on threads of their own: the fastest of
  /// equal batches, so a preemption on the shared host does not count.
  private func measure(population: Int) -> (life: Double, read: Double) {
    let failed = (Double.infinity, Double.infinity)
    let host = Host(sessions: population + 8, started: 65_536, cpuCount: 1)
    var client = Client(host, handles: population * 2 + 64)
    let selection = CounterSelection(event: .instructions)!
    for index in 0..<population {
      let thread = client.thread()
      let made = client.create(scope: 1, target: thread.name)
      guard made.status == 0, client.start(made.first, selection) == 0 else {
        XCTFail("the standing population could not be built: \(index)")
        return failed
      }
    }
    let thread = client.thread()
    host.run(thread: thread.koid, process: client.koid, on: 0)
    let standing = client.create(scope: 1, target: thread.name).first
    guard client.start(standing, selection) == 0 else {
      XCTFail("the read session could not be started")
      return failed
    }
    let batches = 12
    let rounds = 400
    var life = UInt64.max
    var read = UInt64.max
    var total: UInt64 = 0
    for _ in 0..<batches {
      var start = Self.nanoseconds()
      for _ in 0..<rounds {
        let made = client.create(scope: 1, target: thread.name)
        guard made.status == 0, client.start(made.first, selection) == 0,
          client.stop(made.first) == 0,
          client.handles.call(TarwinCall.handleClose, [made.first]).status == 0
        else {
          XCTFail("the session's life failed")
          return failed
        }
        host.counters.pointee.settle(machine: host.machine())
        host.counters.pointee.reclaim()
        host.counters.pointee.reclaim()
      }
      life = min(life, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for _ in 0..<rounds {
        host.events(3, on: 0)
        total = client.read(standing).first
      }
      read = min(read, Self.nanoseconds() - start)
    }
    XCTAssertEqual(total, UInt64(batches * rounds * 3))
    print(
      "sessions \(population): life \(Double(life) / Double(rounds)) ns, "
        + "read \(Double(read) / Double(rounds)) ns")
    return (Double(life) / Double(rounds), Double(read) / Double(rounds))
  }

  func testACallCostsTheSameAmongThousandsOfSessions() {
    let few = measure(population: 16)
    let many = measure(population: 16_384)
    // Constant work: a thousand times the sessions may cost cache misses,
    // never a multiple of the work.
    XCTAssertLessThan(many.life, few.life * 4 + 500)
    XCTAssertLessThan(many.read, few.read * 4 + 500)
  }
}
