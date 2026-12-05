import Foundation
import Synchronization
import TarwinGPU
import TarwinObject
import TarwinSyscall
import XCTest

final class FenceCallsScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }
  private let rights = TarwinRights.signal | TarwinRights.wait

  /// A world with `population` live fences of device slot 1 and their words.
  private func world(population: Int, threads: Int) -> (
    FenceWorld, FenceProcess, UnsafeMutableBufferPointer<Atomic<UInt64>>
  ) {
    let world = FenceWorld(fences: 4100, waiters: 2, threads: threads)
    nonisolated(unsafe) let words = UnsafeMutableBufferPointer<Atomic<UInt64>>.allocate(capacity: 4100)
    for i in 0..<4100 { (words.baseAddress! + i).initialize(to: Atomic(0)) }
    addTeardownBlock { words.deallocate() }
    let m = world.machine(thread: 0)
    XCTAssertTrue(world.fences.open(owner: 0, machine: m))
    XCTAssertTrue(world.fences.open(owner: 1, machine: m))
    let process = FenceProcess(handles: 8, salt: 9)
    for i in 0..<population {
      // Bystanders stay alive on the reference their creator holds.
      XCTAssertNotNil(
        world.fences.create(
          owner: 1, job: 2, rights: rights, word: words.baseAddress! + i, initialValue: 0,
          machine: m))
    }
    return (world, process, words)
  }

  func testACallCostsTheSameBesideFewAndManyFences() {
    func measure(population: Int, threads: Int) -> (UInt64, UInt64, UInt64) {
      let (world, process, words) = world(population: population, threads: threads)
      let m = world.machine(thread: 0)
      let word = words.baseAddress! + 4099
      var sleep = UInt64.max, signal = UInt64.max, life = UInt64.max
      for _ in 0..<300 {
        var start = Self.nanoseconds()
        guard
          let header = world.fences.create(
            owner: 0, job: 2, rights: rights, word: word, initialValue: 0, machine: m)
        else {
          XCTFail("no fence")
          return (0, 0, 0)
        }
        let name = process.install(header, rights: rights)
        _ = header.pointee.release()
        var lifetime = Self.nanoseconds() - start

        // A wait that sleeps, is signalled while asleep, and returns.
        world.whileParked = {
          XCTAssertEqual(process.call(world, TarwinCall.fenceSignal, name, 1).status, 0)
        }
        start = Self.nanoseconds()
        let waited = process.call(world, TarwinCall.fenceWait, name, 1, thread: threads - 1)
        sleep = min(sleep, Self.nanoseconds() - start)
        world.whileParked = nil
        XCTAssertEqual(waited.status, 0)

        start = Self.nanoseconds()
        let signalled = process.call(world, TarwinCall.fenceSignal, name, 2)
        signal = min(signal, Self.nanoseconds() - start)
        XCTAssertEqual(signalled.status, 0)

        start = Self.nanoseconds()
        XCTAssertTrue(process.table.close(name, retire: { m.retire($0) }))
        lifetime += Self.nanoseconds() - start
        life = min(life, lifetime)
      }
      XCTAssertEqual(world.fences.count, population)
      return (sleep, signal, life)
    }
    let small = measure(population: 2, threads: 4)
    let large = measure(population: 4096, threads: 8192)
    print(
      "fence calls beside 2 / 4096 fences: sleeping wait with its signal \(small.0) / "
        + "\(large.0) ns, signal \(small.1) / \(large.1) ns, create with destroy "
        + "\(small.2) / \(large.2) ns")
    XCTAssertLessThanOrEqual(large.0, max(small.0, 500) * 4)
    XCTAssertLessThanOrEqual(large.1, max(small.1, 500) * 4)
    XCTAssertLessThanOrEqual(large.2, max(small.2, 500) * 4)
  }

  func testRevokingASlotCostsItsOwnFencesOnly() {
    func measure(population: Int) -> UInt64 {
      let (world, _, words) = world(population: population, threads: 4)
      let m = world.machine(thread: 0)
      var best = UInt64.max
      for _ in 0..<300 {
        XCTAssertTrue(world.fences.open(owner: 0, machine: m) || world.fences.count > 0)
        var made: [UnsafePointer<ObjectHeader>] = []
        for i in 0..<2 {
          made.append(
            world.fences.create(
              owner: 0, job: 2, rights: rights, word: words.baseAddress! + 4098 + i,
              initialValue: 0, machine: m)!)
        }
        let start = Self.nanoseconds()
        world.fences.disconnect(owner: 0, machine: m)
        best = min(best, Self.nanoseconds() - start)
        for h in made {
          XCTAssertEqual(h.pointee.release(), .destroy)
          m.retire(h)
        }
      }
      XCTAssertEqual(world.fences.count, population)
      return best
    }
    let small = measure(population: 2)
    let large = measure(population: 4096)
    print("revoking a slot with 2 fences: \(small) ns beside 2, \(large) ns beside 4096")
    XCTAssertLessThanOrEqual(large, max(small, 500) * 4)
  }
}
