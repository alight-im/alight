import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// The allocation-free session scheduler (decision NET-055) over storage
/// the test owns. `MpSchedulerTests` covers it on the wire through the
/// growing form.
final class MpSendScheduleTests: XCTestCase {
  private final class Fixture {
    var core: MpSendSchedule
    let storage: MpScheduleStorage
    init(capacity: Int = 1 << 16, maxChunks: Int = 64, subflows: Int = 4) {
      core = MpSendSchedule(idsn: 1000, capacity: capacity, maxChunks: maxChunks)!
      let words = UnsafeMutableBufferPointer<UInt64>.allocate(
        capacity: MpSendStream.storageWords(maxChunks: maxChunks)!)
      words.initialize(repeating: 0)
      let paths = UnsafeMutableBufferPointer<LiaPath>.allocate(capacity: subflows)
      paths.initialize(repeating: LiaPath())
      let flights = UnsafeMutableBufferPointer<UInt64>.allocate(
        capacity: MpScheduleStorage.flightWords(subflows: subflows))
      flights.initialize(repeating: 0)
      storage = MpScheduleStorage(
        ring: .allocate(byteCount: capacity, alignment: 1), words: words, paths: paths,
        flights: flights)
    }
    deinit {
      storage.ring.deallocate()
      storage.words.deallocate()
      storage.paths.deallocate()
      storage.flights.deallocate()
    }
    func write(_ count: Int) -> Bool {
      [UInt8](repeating: 7, count: count).withUnsafeBytes {
        core.write(PacketBytes($0), storage)
      }
    }
    func assign(_ subflow: UInt64, _ limit: Int) -> MpMapping? {
      core.assignment(subflow: subflow, limit: limit, storage)?.mapping
    }
  }

  func testOnlyRegisteredSubflowsAreGrantedData() {
    let f = Fixture()
    XCTAssertTrue(f.write(100))
    XCTAssertNil(f.assign(1, 10))
    XCTAssertTrue(f.core.addSubflow(1, mss: 1000, f.storage))
    let first = f.assign(1, 10)
    XCTAssertEqual(first?.payloadBytes, 10)
    f.core.removeSubflow(1, f.storage)
    XCTAssertNil(f.assign(1, 10))
    XCTAssertNil(f.core.coupledCwnd(1, f.storage))
    XCTAssertNil(f.core.windowAssignment(limit: 10, f.storage))
    // The removed subflow's chunk is still its own until it fails.
    XCTAssertTrue(f.core.addSubflow(2, mss: 1000, f.storage))
    XCTAssertEqual(f.assign(2, 10)?.dsn, first?.end)
    f.core.subflowFailed(1, f.storage)
    XCTAssertEqual(f.assign(2, 10)?.dsn, first?.dsn)
  }

  func testSubflowsBeyondTheStorageAreRefused() {
    let f = Fixture(subflows: 2)
    XCTAssertTrue(f.core.addSubflow(1, mss: 1000, f.storage))
    XCTAssertTrue(f.core.addSubflow(2, mss: 1000, f.storage))
    XCTAssertFalse(f.core.addSubflow(3, mss: 1000, f.storage))
    XCTAssertEqual(f.core.subflowCount, 2)
    XCTAssertNil(f.core.coupledCwnd(3, f.storage))
    XCTAssertTrue(f.core.addSubflow(2, mss: 500, f.storage))  // Known: registered anew.
    f.core.removeSubflow(1, f.storage)
    XCTAssertTrue(f.core.addSubflow(3, mss: 1000, f.storage))
    XCTAssertNotNil(f.core.coupledCwnd(2, f.storage))
    XCTAssertNotNil(f.core.coupledCwnd(3, f.storage))
  }

  func testInflightFollowsAssignmentAcknowledgmentShorteningAndFailure() {
    let f = Fixture()
    XCTAssertTrue(f.core.addSubflow(1, mss: 1000, f.storage))
    XCTAssertTrue(f.core.addSubflow(2, mss: 1000, f.storage))
    XCTAssertTrue(f.write(1000))
    let a = f.assign(1, 100)!
    let b = f.assign(1, 200)!
    let c = f.assign(2, 50)!
    XCTAssertEqual(f.core.inflight(1, f.storage), 300)
    XCTAssertEqual(f.core.inflight(2, f.storage), 50)
    // An acknowledgment counts once and only for the chunk's own subflow.
    f.core.chunkAcknowledged(dsn: a.dsn, subflow: 2, f.storage)
    XCTAssertEqual(f.core.inflight(1, f.storage), 300)
    XCTAssertEqual(f.core.inflight(2, f.storage), 50)
    f.core.chunkAcknowledged(dsn: a.dsn, subflow: 1, f.storage)
    f.core.chunkAcknowledged(dsn: a.dsn, subflow: 1, f.storage)
    XCTAssertEqual(f.core.inflight(1, f.storage), 200)
    XCTAssertTrue(f.core.canShortenUnsent(b, to: 80, f.storage))
    XCTAssertEqual(f.core.shortenUnsent(b, to: 80, f.storage)?.payloadBytes, 80)
    XCTAssertEqual(f.core.inflight(1, f.storage), 80)
    f.core.subflowFailed(1, f.storage)
    XCTAssertEqual(f.core.inflight(1, f.storage), 0)
    XCTAssertEqual(f.core.inflight(2, f.storage), 50)
    XCTAssertNil(f.core.inflight(9, f.storage))
    // The failed subflow's data and the shortened tail owe scheduling.
    XCTAssertEqual(f.assign(2, 1000)?.dsn, a.dsn)
    _ = c
  }

  func testWindowAssignmentGoesToTheMostRoomAndStopsWhenNoneIsLeft() {
    let f = Fixture()
    XCTAssertTrue(f.core.addSubflow(1, mss: 1000, f.storage))
    XCTAssertTrue(f.core.addSubflow(2, mss: 1000, f.storage))
    XCTAssertTrue(f.write(60_000))
    // Subflow 2 grows a larger window.
    for _ in 0..<4 { f.core.subflowAcknowledged(2, bytes: 1000, f.storage) }
    let cwnd1 = f.core.coupledCwnd(1, f.storage)!
    let cwnd2 = f.core.coupledCwnd(2, f.storage)!
    XCTAssertGreaterThan(cwnd2, cwnd1)
    XCTAssertEqual(f.core.windowAssignment(limit: 100, f.storage)?.subflow, 2)
    var granted: [UInt64: UInt64] = [2: 100]
    while let (subflow, mapping, payload) = f.core.windowAssignment(limit: 700, f.storage) {
      XCTAssertEqual(mapping.payloadBytes, payload.count)
      granted[subflow, default: 0] += UInt64(payload.count)
    }
    // Every window is used to its last byte and never exceeded.
    XCTAssertEqual(granted[1], cwnd1)
    XCTAssertEqual(granted[2], cwnd2)
    XCTAssertGreaterThan(f.core.bufferedBytes, Int(cwnd1 + cwnd2))
  }

  func testBackupCarriesDataOnlyWhenNoPrimaryHasRoom() {
    let f = Fixture()
    XCTAssertFalse(f.core.setBackup(2, true, f.storage))  // Not registered yet.
    XCTAssertTrue(f.core.addSubflow(1, mss: 1000, f.storage))
    XCTAssertTrue(f.core.addSubflow(2, mss: 1000, f.storage))
    XCTAssertTrue(f.core.setBackup(2, true, f.storage))
    for _ in 0..<4 { f.core.subflowAcknowledged(2, bytes: 1000, f.storage) }
    XCTAssertTrue(f.write(60_000))
    var order: [UInt64] = []
    while let (subflow, _, _) = f.core.windowAssignment(limit: 500, f.storage) {
      order.append(subflow)
    }
    let firstBackup = order.firstIndex(of: 2)!
    XCTAssertGreaterThan(firstBackup, 0)
    XCTAssertFalse(order[firstBackup...].contains(1))
    // The marking survives registering the subflow anew and inflight
    // accounting, and goes with the subflow.
    XCTAssertTrue(f.core.addSubflow(2, mss: 1000, f.storage))
    XCTAssertTrue(f.core.isBackup(2, f.storage))
    XCTAssertEqual(f.core.inflight(2, f.storage), 0)
    XCTAssertTrue(f.core.setBackup(2, false, f.storage))
    XCTAssertFalse(f.core.isBackup(2, f.storage))
    XCTAssertTrue(f.core.setBackup(2, true, f.storage))
    f.core.removeSubflow(2, f.storage)
    XCTAssertTrue(f.core.addSubflow(2, mss: 1000, f.storage))
    XCTAssertFalse(f.core.isBackup(2, f.storage))
  }

  func testMovingTheStreamKeepsSubflowsAndData() {
    let f = Fixture(capacity: 64, maxChunks: 2)
    XCTAssertTrue(f.core.addSubflow(1, mss: 1000, f.storage))
    XCTAssertTrue(f.write(64))
    let a = f.assign(1, 10)!
    _ = f.assign(1, 10)!
    XCTAssertNil(f.assign(1, 10))  // Chunk list full.
    XCTAssertFalse(f.write(1))  // Ring full.
    let ring = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 1)
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: MpSendStream.storageWords(maxChunks: 8)!)
    defer {
      ring.deallocate()
      words.deallocate()
    }
    var core = f.core
    XCTAssertTrue(core.moveStream(from: f.storage, into: ring, words, capacity: 256, maxChunks: 8))
    let moved = MpScheduleStorage(
      ring: ring, words: words, paths: f.storage.paths, flights: f.storage.flights)
    XCTAssertEqual(core.inflight(1, moved), 20)
    XCTAssertEqual(core.assignment(subflow: 1, limit: 10, moved)?.mapping.dsn, a.dsn + 20)
    XCTAssertTrue([UInt8](repeating: 1, count: 100).withUnsafeBytes { core.write(PacketBytes($0), moved) })
    core.chunkAcknowledged(dsn: a.dsn, subflow: 1, moved)
    XCTAssertEqual(core.inflight(1, moved), 20)
    XCTAssertTrue(core.dataAck(a.end, moved))
    XCTAssertEqual(core.bufferedBytes, 154)
  }

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) * 1_000_000_000 + UInt64(ts.tv_nsec)
  }

  /// Benchmark: a window-aware assignment and the settling of the oldest
  /// chunk cost the same with tens of thousands of chunks outstanding as
  /// with a few.
  func testAssignmentCostDoesNotGrowWithOutstandingChunks() {
    func measure(outstanding: Int) -> Double {
      let segment = 64
      let f = Fixture(capacity: (outstanding + 2) * segment, maxChunks: outstanding + 2, subflows: 8)
      for id in 1...UInt64(8) {
        // A segment size that makes every window larger than the test's flight.
        XCTAssertTrue(f.core.addSubflow(id, mss: 1 << 30, f.storage))
      }
      let data = [UInt8](repeating: 3, count: segment)
      var oldest: [(dsn: UInt64, subflow: UInt64)] = []
      oldest.reserveCapacity(outstanding + 200_001)
      for index in 0..<outstanding {
        XCTAssertTrue(f.write(segment))
        let subflow = UInt64(1 + index % 8)
        oldest.append((f.assign(subflow, segment)!.dsn, subflow))
      }
      let iterations = 200_000
      var next = 0
      var assigned = 0
      let start = Self.nanoseconds()
      for _ in 0..<iterations {
        let issued = data.withUnsafeBytes { bytes -> (UInt64, MpMapping)? in
          guard f.core.write(PacketBytes(bytes), f.storage),
            let (subflow, mapping, _) = f.core.windowAssignment(limit: segment, f.storage)
          else { return nil }
          return (subflow, mapping)
        }
        guard let (subflow, mapping) = issued else { continue }
        assigned += 1
        oldest.append((mapping.dsn, subflow))
        let settle = oldest[next]
        next += 1
        f.core.chunkAcknowledged(dsn: settle.dsn, subflow: settle.subflow, f.storage)
        f.core.dataAck(oldest[next].dsn, f.storage)
      }
      let elapsed = Self.nanoseconds() - start
      XCTAssertEqual(assigned, iterations)
      return Double(elapsed) / Double(iterations)
    }
    let small = measure(outstanding: 8)
    let large = measure(outstanding: 60_000)
    print("mptcp schedule write + window assignment + settle: \(small) ns at 8 chunks outstanding, \(large) ns at 60000")
    XCTAssertLessThan(large, small * 20 + 2_000)
  }
}
