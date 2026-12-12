import TarwinTaskCore
import XCTest

private func benchmarkPolicy() -> JobPolicy {
  JobPolicy(
    memoryLimit: .max, jetsamBand: 6, qosCeiling: 5,
    cpuLimitPpb: 1_000_000_000, cpuWindowNS: 1_000,
    ioCeiling: 7, maximumProcesses: 1_000_000,
    maximumThreadsPerProcess: 65_536, maximumHandlesPerProcess: 1_048_576,
    entitlementCeiling: .max, killOnClose: false)!
}

final class JobTablePerformanceTests: XCTestCase {
  private func withTable<T>(_ capacity: Int, _ body: (inout JobTable) throws -> T) rethrows -> T {
    var storage = [JobSlot](repeating: JobSlot(), count: capacity)
    return try storage.withUnsafeMutableBufferPointer { buffer in
      var table = JobTable(storage: buffer)
      return try body(&table)
    }
  }

  func testSubtreeVisitsOnlyLiveBranchInWideTree() {
    let count = withTable(512) { table -> Int in
      let policy = benchmarkPolicy()
      XCTAssertTrue(table.createRoot(id: 1, policy: policy))
      for id in 2...UInt64(511) {
        XCTAssertTrue(table.createJob(parent: id / 2, id: id, policy: policy))
      }
      var visited: [UInt64] = []
      XCTAssertTrue(table.forEachJobInSubtree(2) { visited.append($0) })
      XCTAssertEqual(visited.count, 255)
      XCTAssertEqual(Set(visited).count, visited.count)
      for id in visited {
        var cursor = id
        var inBranch = false
        while cursor != 0 {
          if cursor == 2 { inBranch = true }
          cursor /= 2
        }
        XCTAssertTrue(inBranch)
      }
      visited.removeAll()
      XCTAssertTrue(table.forEachJobInSubtree(300) { visited.append($0) })
      return visited.count
    }
    // Node 300 in this binary-indexed tree has exactly one child, 600, but
    // 600 is outside the 511-job population; only the node itself is live.
    XCTAssertEqual(count, 1)
  }

  /// Lookup, admission checks and accounting all resolve job ids before
  /// walking only the ancestry. With a large sibling population these hot
  /// paths must use the intrusive koid index rather than scan table capacity.
  func testJobLookupAndAdmissionBenchmarkAtScale() {
    withTable(2048) { table in
      let policy = benchmarkPolicy()
      XCTAssertTrue(table.createRoot(id: 1, policy: policy))
      for id in 2...UInt64(1800) {
        XCTAssertTrue(table.createJob(parent: 1 + (id - 1) / 32, id: id, policy: policy))
      }
      var random: UInt64 = 0x9E37_79B9_7F4A_7C15
      var failed = false
      measureKernelOperations {
        for _ in 0..<4096 {
          random ^= random << 13
          random ^= random >> 7
          random ^= random << 17
          let id = 1 + random % 1800
          if table.policy(of: id) == nil || table.cpuTime(of: id) == nil
            || table.jobInformation(of: id) == nil
            || !table.canCreateThread(in: id, existingThreadsInProcess: 0)
            || !table.chargeKernelMemory(in: id, bytes: 1)
            || !table.unchargeKernelMemory(in: id, bytes: 1)
          {
            failed = true
          }
        }
      }
      XCTAssertFalse(failed)
    }
  }

  /// Destruction must be indexed slot surgery as well. Repeating leaf
  /// removal in a populated table exercises treap demotion, sibling unlinking
  /// and free-chain reuse without scanning unrelated job capacity.
  func testJobRemovalBenchmarkAtScale() {
    withTable(2048) { table in
      let policy = benchmarkPolicy()
      XCTAssertTrue(table.createRoot(id: 1, policy: policy))
      for id in 2...UInt64(1800) {
        XCTAssertTrue(table.createJob(parent: 1 + (id - 1) / 32, id: id, policy: policy))
      }
      var nextId: UInt64 = 1801
      var failed = false
      measureKernelOperations {
        for _ in 0..<256 {
          let id = nextId
          nextId += 1
          if !table.createJob(parent: 1800, id: id, policy: policy)
            || table.closeHandle(to: id) != .closedWithoutKill
            || !table.removeJob(id)
          {
            failed = true
          }
        }
      }
      XCTAssertFalse(failed)
    }
  }

  /// Thread freeze state is consulted on every kernel entry and user return.
  /// Resolve resident threads through the intrusive thread-id treap rather
  /// than scanning caller-pinned freeze slots.
  func testJobFreezeThreadLookupBenchmarkAtScale() {
    withTable(2) { table in
      XCTAssertTrue(table.createRoot(id: 1, policy: benchmarkPolicy()))
      var freezeStorage = [JobFreezeSlot](repeating: JobFreezeSlot(), count: 2048)
      freezeStorage.withUnsafeMutableBufferPointer { buffer in
        var controller = JobFreezeController(storage: buffer)
        for thread in 1...UInt64(1800) {
          XCTAssertTrue(controller.addThread(thread, to: 1, in: table))
        }
        var random: UInt64 = 0x9E37_79B9_7F4A_7C15
        var failed = false
        measureKernelOperations {
          for _ in 0..<4096 {
            random ^= random << 13
            random ^= random >> 7
            random ^= random << 17
            let thread = 1 + random % 1800
            if controller.location(of: thread) == nil {
              failed = true
            }
          }
        }
        XCTAssertFalse(failed)
      }
    }
  }

  /// A thaw has to visit exactly the threads committed to a user-return stop.
  /// Resident threads still running outside the kernel, and empty backing
  /// capacity, are not release candidates and must not enlarge the walk.
  func testJobFreezeThawBenchmarkAtScale() {
    withTable(2) { table in
      XCTAssertTrue(table.createRoot(id: 1, policy: benchmarkPolicy()))
      var freezeStorage = [JobFreezeSlot](repeating: JobFreezeSlot(), count: 768)
      freezeStorage.withUnsafeMutableBufferPointer { buffer in
        var controller = JobFreezeController(storage: buffer)
        for thread in 1...UInt64(512) {
          XCTAssertTrue(controller.addThread(thread, to: 1, in: table))
        }
        var failed = false
        measureKernelOperations {
          if !controller.freeze(1, in: &table) {
            failed = true
            return
          }
          for thread in 1...UInt64(128) {
            if !controller.enterKernel(thread, in: table)
              || controller.returnToUser(thread, in: table) != .stoppedByFreeze
            {
              failed = true
            }
          }
          if controller.thaw(1, in: &table, releaseStop: { _ in true })
            != .complete(released: 128)
          {
            failed = true
          }
        }
        XCTAssertFalse(failed)
      }
    }
  }

  /// Job kill and death publication are real subtree work, but exactly that
  /// work: ten independent 128-job chains are condemned and drained without
  /// scanning the spare table capacity or re-visiting already published slots.
  func testJobKillAndDeathPublicationBenchmarkAtScale() {
    withTable(1400) { table in
      let policy = benchmarkPolicy()
      XCTAssertTrue(table.createRoot(id: 1, policy: policy))
      for branch in 0..<10 {
        let base = UInt64(10 + branch * 128)
        XCTAssertTrue(table.createJob(parent: 1, id: base, policy: policy))
        for offset in 1..<UInt64(128) {
          XCTAssertTrue(table.createJob(parent: base + offset - 1, id: base + offset, policy: policy))
        }
      }

      var branch = 0
      var condemned = 0
      var published = 0
      var failed = false
      measureKernelOperations {
        let base = UInt64(10 + branch * 128)
        if table.kill(base, condemnProcessesInJob: { _ in condemned += 1 }) != .changed {
          failed = true
        }
        while true {
          let drain = table.drainDeadJobPublications(maximum: 32) { _ in published += 1 }
          if !drain.remaining { break }
        }
        branch += 1
      }
      XCTAssertFalse(failed)
      XCTAssertEqual(condemned, 1_280)
      XCTAssertEqual(published, 1_280)
      XCTAssertEqual(table.pendingDeadJobCount, 0)
    }
  }

  /// CPU admission and settlement are proportional to the authority chain
  /// they validate. Spare fixed-table capacity and unrelated job population
  /// must not participate in the measurement.
  func testCPUAdmissionSettlementBenchmarkAtScale() {
    withTable(1_500) { table in
      XCTAssertTrue(table.createRoot(id: 1, policy: benchmarkPolicy()))
      for id in 2...UInt64(1_024) {
        XCTAssertTrue(table.createJob(parent: id - 1, id: id, policy: benchmarkPolicy()))
      }
      var now: UInt64 = 0
      var failed = false
      measureKernelOperations {
        now += 1
        switch table.admitCPU(in: 1_024, runtime: 1, now: now) {
        case .admitted(let admission):
          if table.settleCPU(admission, consumed: 1) != .settled {
            failed = true
          }
        default:
          failed = true
        }
      }
      XCTAssertFalse(failed)
    }
  }

  /// Realtime validation, foreign mutation and commit are one bounded
  /// ancestry walk. In a wide live population the cost must remain the depth
  /// of the authority chain rather than sibling jobs or spare fixed capacity.
  func testRealtimeTransactionBenchmarkAtScale() {
    withTable(2_048) { table in
      let policy = benchmarkPolicy()
      XCTAssertTrue(table.createRoot(id: 1, policy: policy))
      for id in 2...UInt64(1_800) {
        XCTAssertTrue(table.createJob(parent: 1 + (id - 1) / 32, id: id, policy: policy))
      }
      var failed = false
      measureKernelOperations {
        for _ in 0..<512 {
          let committed = table.transactRealtimeReservation(
            in: 1_800, old: 0, with: 1
          ) {
            (result: true, commit: true)
          }
          if committed != true || table.realtimeAdmissionTerms(in: 1_800, replacing: 1) == nil
            || !table.replaceRealtimeReservation(in: 1_800, old: 1, with: 0)
          {
            failed = true
          }
        }
      }
      XCTAssertFalse(failed)
      XCTAssertEqual(table.realtimeUsedPpb(for: 1_800), 0)
    }
  }
}
