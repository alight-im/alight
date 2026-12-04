import TarwinSched
import XCTest

final class BootstrapTests: XCTestCase {
  /// The owner asks before it builds: admitted storage yields a queue that
  /// hosts one thread per inline slot and per extension element, and storage
  /// whose slot numbers would not fit is refused without building anything.
  func testExtensionIsAdmittedBeforeTheQueueIsBuiltInPlace() {
    XCTAssertTrue(BootstrapCPU.canExtend(by: 0))
    XCTAssertFalse(BootstrapCPU.canExtend(by: Int(UInt32.max)))
    XCTAssertFalse(BootstrapCPU.canExtend(by: Int.max))
    let storage = UnsafeMutableBufferPointer<SchedulerQueueSlot>.allocate(capacity: 3)
    defer { storage.deallocate() }
    XCTAssertTrue(BootstrapCPU.canExtend(by: storage.count))
    var cpu = BootstrapCPU(now: 0, identity: 1, extending: storage)
    let inline = BootstrapCPU(now: 0, identity: 2).capacity
    XCTAssertEqual(cpu.capacity, inline + storage.count)
    for id in 1...UInt64(cpu.capacity) { XCTAssertTrue(cpu.create(id: id, qos: SchedClass.normal)) }
    XCTAssertFalse(cpu.create(id: UInt64(cpu.capacity) + 1, qos: SchedClass.normal))
    var seen = 0
    cpu.forEachOccupiedSlot { _ in seen += 1 }
    XCTAssertEqual(seen, cpu.capacity)
  }

  func testSlotStorageBytesExposesOccupiedStrideAndOccupancyOutlivesWaitState() {
    XCTAssertGreaterThan(BootstrapCPU.slotStorageBytes, 0)
    var cpu = BootstrapCPU(now: 0, identity: 3)
    func occupied() -> [UInt64] {
      var ids: [UInt64] = []
      cpu.forEachOccupiedSlot { ids.append($0) }
      return ids
    }
    XCTAssertEqual(occupied(), [])
    XCTAssertTrue(cpu.create(id: 5, qos: SchedClass.normal))
    XCTAssertEqual(cpu.residence(of: 5), .suspended)
    XCTAssertEqual(occupied(), [5])
    XCTAssertTrue(cpu.wake(5, now: 0))
    XCTAssertEqual(cpu.residence(of: 5), .ready)
    XCTAssertEqual(occupied(), [5])
    XCTAssertTrue(cpu.sleep(5, now: 0))
    XCTAssertEqual(cpu.residence(of: 5), .sleeping)
    XCTAssertEqual(occupied(), [5])
    XCTAssertTrue(cpu.remove(5, now: 1))
    XCTAssertEqual(cpu.residence(of: 5), .absent)
    XCTAssertEqual(occupied(), [])
  }

  func testThreadIdentityLookupSurvivesHashChainsChurnAndMigration() throws {
    func mixed(_ value: UInt64) -> UInt64 {
      var x = value
      x ^= x >> 33
      x = x &* 0xff51_afd7_ed55_8ccd
      x ^= x >> 33
      x = x &* 0xc4ce_b9fe_1a85_ec53
      x ^= x >> 33
      return x
    }
    func bucket(_ value: UInt64) -> UInt64 { mixed(value) & 127 }

    let chainedBucket = bucket(1)
    var chained: [UInt64] = []
    for candidate: UInt64 in 1...4096 where bucket(candidate) == chainedBucket {
      chained.append(candidate)
      if chained.count == 12 { break }
    }
    XCTAssertEqual(chained.count, 12)

    var cpu = BootstrapCPU(now: 0, identity: 9)
    for id in chained {
      XCTAssertTrue(cpu.create(id: id, qos: SchedClass.normal))
    }
    for id in chained {
      XCTAssertEqual(cpu.residence(of: id), .suspended)
      XCTAssertFalse(cpu.create(id: id, qos: SchedClass.normal))
    }

    for id in chained.dropFirst() {
      XCTAssertTrue(cpu.remove(id, now: 0))
      XCTAssertEqual(cpu.residence(of: id), .absent)
      XCTAssertEqual(cpu.residence(of: chained[0]), .suspended)
    }
    XCTAssertFalse(cpu.remove(chained[1], now: 0))
    for id in chained.dropFirst() {
      XCTAssertTrue(cpu.create(id: id, qos: SchedClass.normal))
    }

    var destination = BootstrapCPU(now: 0, identity: 10)
    let migration = try XCTUnwrap(cpu.migrationSnapshot(chained[0], now: 0))
    XCTAssertTrue(cpu.exportMigration(migration, now: 0))
    XCTAssertEqual(cpu.residence(of: chained[0]), .absent)
    for id in chained.dropFirst() {
      XCTAssertEqual(cpu.residence(of: id), .suspended)
    }
    XCTAssertTrue(destination.importMigration(
      migration, now: 0, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertEqual(destination.residence(of: chained[0]), .suspended)
  }

  func testDirectSwitchPreservesCallerSliceAndRevokesWhilePreempted() throws {
    var cpu = BootstrapCPU(now: 0, identity: 7)
    for (id, qos) in [
      (1, SchedClass.normal), (2, SchedClass.background),
      (3, SchedClass.interactive),
    ] {
      XCTAssertTrue(cpu.create(id: UInt64(id), qos: qos, slice: 1_000_000))
    }
    XCTAssertTrue(cpu.wake(2, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 2)
    let wait = try XCTUnwrap(cpu.waitForService(10, now: 0))
    XCTAssertFalse(cpu.wake(2, now: 0))
    XCTAssertTrue(cpu.wake(1, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 1)
    XCTAssertNil(
      cpu.call(11, waiting: wait, now: 100) {
        XCTFail()
        return true
      })
    XCTAssertNil(cpu.call(10, waiting: wait, now: 100) { false })
    let loan = try XCTUnwrap(cpu.call(10, waiting: wait, now: 100) { true })
    XCTAssertEqual(cpu.running, 2)
    XCTAssertEqual(cpu.charging, 1)
    XCTAssertNil(cpu.waitForService(12, now: 101))
    XCTAssertFalse(cpu.sleep(1, now: 101))
    XCTAssertFalse(cpu.remove(1, now: 101))
    XCTAssertFalse(cpu.remove(2, now: 101))
    XCTAssertTrue(cpu.wake(3, now: 200))
    XCTAssertEqual(cpu.nextSliceEnd(now: 200), 200)
    XCTAssertEqual(cpu.select(now: 200), 3)
    XCTAssertFalse(
      cpu.reply(loan, now: 201) {
        XCTFail()
        return true
      })
    XCTAssertTrue(cpu.revoke(loan, now: 202))
    XCTAssertEqual(cpu.running, 3)
    XCTAssertFalse(cpu.revoke(loan, now: 202))
    XCTAssertTrue(cpu.sleepRunning(now: 202))
    XCTAssertEqual(cpu.select(now: 202), 1)
    XCTAssertEqual(cpu.nextSliceEnd(now: 202), 1_000_002)
    XCTAssertFalse(
      cpu.reply(loan, now: 203) {
        XCTFail()
        return true
      })
    XCTAssertNil(
      cpu.call(10, waiting: wait, now: 203) {
        XCTFail()
        return true
      })
  }

  func testDonatedServerMachineThreadCanBlockAndWakeByServerID() throws {
    var cpu = BootstrapCPU(now: 0, identity: 9)
    XCTAssertTrue(cpu.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(cpu.create(id: 2, qos: SchedClass.normal))
    XCTAssertTrue(cpu.wake(2, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 2)
    let waiting = try XCTUnwrap(cpu.waitForService(44, now: 0))
    XCTAssertTrue(cpu.wake(1, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 1)
    let loan = try XCTUnwrap(cpu.call(44, waiting: waiting, now: 0) { true })
    XCTAssertEqual(cpu.running, 2)
    XCTAssertEqual(cpu.charging, 1)

    XCTAssertTrue(cpu.sleep(2, now: 100))
    XCTAssertEqual(cpu.running, 0)
    XCTAssertTrue(cpu.wake(2, now: 200))
    XCTAssertEqual(cpu.select(now: 200), 2)
    XCTAssertEqual(cpu.running, 2)
    XCTAssertEqual(cpu.charging, 1)
    XCTAssertTrue(cpu.reply(loan, now: 300) { true })
    XCTAssertEqual(cpu.running, 1)
    XCTAssertEqual(cpu.charging, 1)
  }

  func testReceiverCannotCrossCPUOrLaterReceive() throws {
    func ready(_ id: UInt64) -> BootstrapCPU {
      var cpu = BootstrapCPU(now: 0, identity: id)
      for thread: UInt64 in [1, 2] {
        XCTAssertTrue(cpu.create(id: thread, qos: SchedClass.normal))
        XCTAssertTrue(cpu.wake(thread, now: 0))
      }
      XCTAssertEqual(cpu.select(now: 0), 1)
      return cpu
    }
    var a = ready(41)
    var b = ready(42)
    let old = try XCTUnwrap(a.waitForService(7, now: 0))
    let wrongCPU = try XCTUnwrap(b.waitForService(7, now: 0))
    XCTAssertEqual(a.select(now: 0), 2)
    XCTAssertNil(
      a.call(7, waiting: wrongCPU, now: 0) {
        XCTFail()
        return true
      })
    XCTAssertTrue(a.withdraw(old, now: 0))
    XCTAssertTrue(a.sleepRunning(now: 0))
    XCTAssertEqual(a.select(now: 0), 1)
    let fresh = try XCTUnwrap(a.waitForService(7, now: 0))
    XCTAssertTrue(a.wake(2, now: 0))
    XCTAssertEqual(a.select(now: 0), 2)
    XCTAssertFalse(a.withdraw(old, now: 0))
    XCTAssertNil(
      a.call(7, waiting: old, now: 0) {
        XCTFail()
        return true
      })
    let loan = try XCTUnwrap(a.call(7, waiting: fresh, now: 0) { true })
    XCTAssertFalse(a.reply(loan, now: 0) { false })
    XCTAssertEqual(a.running, 1)
    XCTAssertTrue(a.reply(loan, now: 0) { true })
    XCTAssertEqual(a.running, 2)
    XCTAssertFalse(
      a.reply(loan, now: 0) {
        XCTFail()
        return true
      })
  }
  func testBootWakePreemptBlockAndTicklessIdle() {
    var cpu = BootstrapCPU(now: 0)
    XCTAssertEqual(cpu.select(now: 0), 0)
    XCTAssertTrue(cpu.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(cpu.create(id: 2, qos: SchedClass.interactive))
    XCTAssertTrue(cpu.wake(1, now: 0))
    XCTAssertFalse(cpu.wake(1, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 1)
    XCTAssertNil(cpu.nextSliceEnd(now: 0))
    XCTAssertTrue(cpu.wake(2, now: 1_000_000))
    XCTAssertEqual(cpu.select(now: 1_000_000), 2)
    XCTAssertEqual(cpu.nextSliceEnd(now: 2_000_000), 4_000_000)
    XCTAssertTrue(cpu.sleepRunning(now: 3_000_000))
    XCTAssertEqual(cpu.select(now: 3_000_000), 1)
    XCTAssertNil(cpu.nextSliceEnd(now: 3_000_000))
    XCTAssertTrue(cpu.remove(1, now: 3_000_001))
    XCTAssertEqual(cpu.select(now: 3_000_001), 0)
    XCTAssertFalse(cpu.wake(2, now: 2_000_000))
    XCTAssertTrue(cpu.wake(2, now: 3_000_002))
    XCTAssertEqual(cpu.select(now: 3_000_002), 2)
  }

  func testSleepFreezesPositiveEEVDFLagInsteadOfErasingIt() {
    var cpu = BootstrapCPU(now: 0)
    for id: UInt64 in [1, 2] {
      XCTAssertTrue(cpu.create(id: id, qos: SchedClass.normal, slice: 10_000_000))
      XCTAssertTrue(cpu.wake(id, now: 0))
    }
    XCTAssertTrue(cpu.create(id: 3, qos: SchedClass.normal, slice: 12_000_000))
    XCTAssertEqual(cpu.select(now: 0), 1)
    // Thread 1 uses its first whole slice. Thread 2 then uses only half of
    // the service needed to balance it, so it blocks with positive lag.
    XCTAssertEqual(cpu.select(now: 10_000_000), 2)
    XCTAssertEqual(cpu.select(now: 15_000_000), 2)
    XCTAssertTrue(cpu.sleepRunning(now: 15_000_000))
    XCTAssertEqual(cpu.select(now: 15_000_000), 1)
    // Stop thread 1 at the same instant and run a fresh 12 ms-slice thread.
    // Its virtual deadline is 22 ms in class time. At 18 ms thread 2's frozen
    // positive lag gives it a fresh deadline before 22 ms; clamping that lag
    // away would put its deadline after 22 ms and incorrectly keep thread 3.
    XCTAssertTrue(cpu.sleepRunning(now: 15_000_000))
    XCTAssertTrue(cpu.wake(3, now: 15_000_000))
    XCTAssertEqual(cpu.select(now: 15_000_000), 3)
    XCTAssertTrue(cpu.wake(2, now: 18_000_000))
    XCTAssertEqual(cpu.select(now: 18_000_000), 2)
  }

  func testMigrationPreservesFrozenPositiveEEVDFLag() throws {
    var source = BootstrapCPU(now: 0, identity: 1)
    for id: UInt64 in [1, 2] {
      XCTAssertTrue(source.create(id: id, qos: SchedClass.normal, slice: 10_000_000))
      XCTAssertTrue(source.wake(id, now: 0))
    }
    XCTAssertEqual(source.select(now: 0), 1)
    XCTAssertEqual(source.select(now: 10_000_000), 2)
    XCTAssertEqual(source.select(now: 15_000_000), 2)
    XCTAssertTrue(source.sleepRunning(now: 15_000_000))
    let migration = try XCTUnwrap(source.migrationSnapshot(2, now: 15_000_000))
    XCTAssertTrue(source.exportMigration(migration, now: 15_000_000))

    var destination = BootstrapCPU(now: 0, identity: 2)
    // Establish a destination class clock independent of the source clock.
    XCTAssertTrue(destination.create(id: 4, qos: SchedClass.normal, slice: 20_000_000))
    XCTAssertTrue(destination.wake(4, now: 0))
    XCTAssertEqual(destination.select(now: 0), 4)
    XCTAssertTrue(destination.sleepRunning(now: 15_000_000))
    XCTAssertTrue(destination.importMigration(
      migration, now: 15_000_000, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000,
      entitled: true))

    // A fresh 9 ms request has virtual deadline 24 ms in class time. After
    // one millisecond the migrated thread's frozen 2.5 ms of positive lag
    // gives it deadline 23.5 ms; without that lag its deadline would be 26 ms.
    XCTAssertTrue(destination.create(id: 3, qos: SchedClass.normal, slice: 9_000_000))
    XCTAssertTrue(destination.wake(3, now: 15_000_000))
    XCTAssertEqual(destination.select(now: 15_000_000), 3)
    XCTAssertTrue(destination.wake(2, now: 16_000_000))
    XCTAssertEqual(destination.select(now: 16_000_000), 2)
  }

  func testWeightedServiceForContinuouslyRunnablePeers() {
    var cpu = BootstrapCPU(now: 0)
    for (id, priority) in [(1, -1), (2, 15)] {
      XCTAssertTrue(
        cpu.create(id: UInt64(id), qos: SchedClass.normal, priority: priority, slice: 1_000_000))
      XCTAssertTrue(cpu.wake(UInt64(id), now: 0))
    }
    var share = 0
    for tick in 0..<300 {
      let id = cpu.select(now: UInt64(tick) * 1_000_000)
      if id == 2 { share += 1 } else { XCTAssertEqual(id, 1) }
    }
    XCTAssertTrue((199...201).contains(share), "double weight got \(share)/300")
  }

  func testExhaustedDeadlineSharesInteractiveQueue() {
    var cpu = BootstrapCPU(now: 0)
    for id: UInt64 in [1, 2] {
      XCTAssertTrue(cpu.create(id: id, qos: SchedClass.interactive, slice: 1_000_000))
      XCTAssertTrue(cpu.wake(id, now: 0))
    }
    XCTAssertTrue(cpu.createDeadline(
      id: 3, budget: 1_000_000, period: 10_000_000_000, deadline: 10_000_000_000,
      slice: 1_000_000, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertTrue(cpu.wake(3, now: 0))
    var counts = [Int](repeating: 0, count: 4)
    for tick in 0..<300 {
      let selected = cpu.select(now: UInt64(tick) * 1_000_000)
      XCTAssertTrue((1...3).contains(selected))
      counts[Int(selected)] += 1
    }
    for id in 1...3 {
      XCTAssertTrue((98...102).contains(counts[id]), "thread \(id) got \(counts[id])/300")
    }
  }

  func testExhaustedDeadlineJoinsCurrentInteractiveVirtualTime() {
    var cpu = BootstrapCPU(now: 0)
    XCTAssertTrue(cpu.create(id: 1, qos: SchedClass.interactive, slice: 1_000_000))
    XCTAssertTrue(cpu.wake(1, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 1)
    XCTAssertEqual(cpu.select(now: 30_000_000), 1)
    XCTAssertTrue(cpu.createDeadline(
      id: 2, budget: 1_000_000, period: 1_000_000_000, deadline: 1_000_000_000,
      slice: 1_000_000, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertTrue(cpu.wake(2, now: 30_000_000))
    XCTAssertEqual(cpu.select(now: 30_000_000), 2)
    var interactiveQuanta = 0
    for tick in 31..<51 {
      if cpu.select(now: UInt64(tick) * 1_000_000) == 1 {
        interactiveQuanta += 1
      }
    }
    XCTAssertTrue((8...12).contains(interactiveQuanta), "interactive got \(interactiveQuanta)/20")
  }

  func testExhaustedDeadlineKeepsItsInteractiveWeight() {
    var cpu = BootstrapCPU(now: 0)
    for id: UInt64 in [1, 2] {
      XCTAssertTrue(cpu.create(
        id: id, qos: SchedClass.interactive, priority: -1, slice: 1_000_000))
      XCTAssertTrue(cpu.wake(id, now: 0))
    }
    XCTAssertTrue(cpu.createDeadline(
      id: 3, budget: 1_000_000, period: 10_000_000_000, deadline: 10_000_000_000,
      priority: 15, slice: 1_000_000,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertTrue(cpu.wake(3, now: 0))
    var counts = [Int](repeating: 0, count: 4)
    for tick in 0..<300 {
      let selected = cpu.select(now: UInt64(tick) * 1_000_000)
      XCTAssertTrue((1...3).contains(selected))
      counts[Int(selected)] += 1
    }
    XCTAssertTrue((148...152).contains(counts[3]), "deadline got \(counts[3])/300")
    XCTAssertTrue((73...77).contains(counts[1]), "first peer got \(counts[1])/300")
    XCTAssertTrue((73...77).contains(counts[2]), "second peer got \(counts[2])/300")
  }

  func testDeadlineInteractiveAccountingDoesNotDependOnObservationProbes() {
    for (budget, period, priority, slice): (UInt64, UInt64, Int, UInt64) in [
      (997, 4_097, -16, 1_000_001),
      (1_013, 5_009, 15, 1_000_003),
    ] {
      func makeCPU() -> BootstrapCPU {
        var cpu = BootstrapCPU(now: 0)
        XCTAssertTrue(cpu.create(id: 1, qos: SchedClass.interactive, priority: -1, slice: 1_000_001))
        XCTAssertTrue(cpu.createDeadline(
          id: 2, budget: budget, period: period, deadline: period,
          priority: priority, slice: slice,
          jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
        XCTAssertTrue(cpu.wake(1, now: 0))
        XCTAssertTrue(cpu.wake(2, now: 0))
        XCTAssertEqual(cpu.select(now: 0), 2)
        return cpu
      }
      var probed = makeCPU()
      var unprobed = makeCPU()
      for step in 1...80 {
        let now = UInt64(step) * 499
        _ = probed.serviceTime(2, now: now - 199)
        XCTAssertEqual(probed.select(now: now), unprobed.select(now: now))
        XCTAssertEqual(probed.nextSliceEnd(now: now), unprobed.nextSliceEnd(now: now))
      }
      XCTAssertEqual(probed.serviceTime(2, now: 39_921), unprobed.serviceTime(2, now: 39_921))
    }

    var random: UInt64 = 0x9e37_79b9_7f4a_7c15
    func next(_ limit: UInt64) -> UInt64 {
      random ^= random << 13
      random ^= random >> 7
      random ^= random << 17
      return random % limit
    }
    for _ in 0..<40 {
      let period = 2_000 + next(18_000)
      let budget = 1 + next(period * 4 / 5)
      let priority = Int(next(32)) - 16
      let peerPriority = Int(next(32)) - 16
      let slice = 1_000_000 + next(19_000_000)
      func makeCPU() -> BootstrapCPU {
        var cpu = BootstrapCPU(now: 0)
        XCTAssertTrue(cpu.create(
          id: 1, qos: SchedClass.interactive, priority: peerPriority, slice: 1_000_001))
        XCTAssertTrue(cpu.createDeadline(
          id: 2, budget: budget, period: period, deadline: period,
          priority: priority, slice: slice,
          jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
        XCTAssertTrue(cpu.wake(1, now: 0))
        XCTAssertTrue(cpu.wake(2, now: 0))
        XCTAssertEqual(cpu.select(now: 0), 2)
        return cpu
      }
      var probed = makeCPU()
      var unprobed = makeCPU()
      var now = UInt64(0)
      for _ in 1...60 {
        let previous = now
        now += 100 + next(1_400)
        _ = probed.serviceTime(2, now: previous + (now - previous) / 2)
        XCTAssertEqual(probed.select(now: now), unprobed.select(now: now))
        XCTAssertEqual(probed.nextSliceEnd(now: now), unprobed.nextSliceEnd(now: now))
      }
    }
  }

  func testDeadlineAccountingMatchesRegularObservationAcrossPeriods() {
    func makeCPU() -> BootstrapCPU {
      var cpu = BootstrapCPU(now: 0)
      XCTAssertTrue(cpu.create(id: 1, qos: SchedClass.interactive, slice: 1_000_000))
      XCTAssertTrue(cpu.createDeadline(
        id: 2, budget: 1_000_000, period: 4_000_000, deadline: 4_000_000,
        slice: 1_000_000, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
      XCTAssertTrue(cpu.wake(1, now: 0))
      XCTAssertTrue(cpu.wake(2, now: 0))
      XCTAssertEqual(cpu.select(now: 0), 2)
      return cpu
    }
    var incremental = makeCPU()
    var delayed = makeCPU()
    for step in 1...47 {
      let now = UInt64(step) * 500_000
      XCTAssertEqual(incremental.serviceTime(2, now: now), now)
    }
    let now: UInt64 = 23_500_000
    XCTAssertEqual(delayed.serviceTime(2, now: now), now)
    for step in 0...20 {
      let instant = now + UInt64(step) * 500_000
      XCTAssertEqual(delayed.select(now: instant), incremental.select(now: instant))
      XCTAssertEqual(delayed.nextSliceEnd(now: instant), incremental.nextSliceEnd(now: instant))
    }
  }

  func testCompressedDeadlineAccountingMatchesIncrementalObservationAtAwkwardWeights() {
    var random: UInt64 = 0x243f_6a88_85a3_08d3
    func next(_ limit: UInt64) -> UInt64 {
      random ^= random << 13
      random ^= random >> 7
      random ^= random << 17
      return random % limit
    }
    for _ in 0..<20 {
      let period = 2_000 + next(18_000)
      let budget = 1 + next(period * 4 / 5)
      let priority = Int(next(32)) - 16
      let peerPriority = Int(next(32)) - 16
      func makeCPU() -> BootstrapCPU {
        var cpu = BootstrapCPU(now: 0)
        XCTAssertTrue(cpu.create(
          id: 1, qos: SchedClass.interactive, priority: peerPriority, slice: 1_000_001))
        XCTAssertTrue(cpu.createDeadline(
          id: 2, budget: budget, period: period, deadline: period,
          priority: priority, slice: 1_000_001,
          jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
        XCTAssertTrue(cpu.wake(1, now: 0))
        XCTAssertTrue(cpu.wake(2, now: 0))
        XCTAssertEqual(cpu.select(now: 0), 2)
        return cpu
      }
      var incremental = makeCPU()
      var delayed = makeCPU()
      let horizon = period * 5 + 997
      for step in 1...40 {
        let instant = UInt64(step) * (horizon / 40) + UInt64(step % 3)
        if instant < horizon { _ = incremental.serviceTime(2, now: instant) }
      }
      XCTAssertEqual(delayed.serviceTime(2, now: horizon), incremental.serviceTime(2, now: horizon))
      for step in 0...12 {
        let instant = horizon + UInt64(step) * 499
        XCTAssertEqual(delayed.select(now: instant), incremental.select(now: instant))
        XCTAssertEqual(delayed.nextSliceEnd(now: instant), incremental.nextSliceEnd(now: instant))
      }
    }
  }

  func testLateAccountingReplenishesWaitingDeadlineWeightsAtTheirReleases() {
    func makeCPU() -> BootstrapCPU {
      var cpu = BootstrapCPU(now: 0)
      XCTAssertTrue(cpu.create(id: 1, qos: SchedClass.interactive, slice: 1_000_000))
      for (id, period): (UInt64, UInt64) in [(2, 8_000_000), (3, 12_000_000)] {
        XCTAssertTrue(cpu.createDeadline(
          id: id, budget: 1_000_000, period: period, deadline: period,
          slice: 1_000_000, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
      }
      for id: UInt64 in [1, 2, 3] { XCTAssertTrue(cpu.wake(id, now: 0)) }
      XCTAssertEqual(cpu.select(now: 0), 2)
      XCTAssertEqual(cpu.select(now: 1_000_000), 3)
      XCTAssertEqual(cpu.select(now: 2_000_000), 1)
      return cpu
    }
    var incremental = makeCPU()
    var delayed = makeCPU()
    for step in 5...40 {
      let instant = UInt64(step) * 500_000
      XCTAssertEqual(incremental.serviceTime(1, now: instant), instant - 2_000_000)
    }
    let now: UInt64 = 20_000_000
    XCTAssertEqual(delayed.serviceTime(1, now: now), now - 2_000_000)
    for step in 0...20 {
      let instant = now + UInt64(step) * 500_000
      XCTAssertEqual(delayed.select(now: instant), incremental.select(now: instant))
      XCTAssertEqual(delayed.nextSliceEnd(now: instant), incremental.nextSliceEnd(now: instant))
    }
  }

  func testDeadlineAccountingAtMaximumTimestamp() {
    var cpu = BootstrapCPU(now: 0)
    XCTAssertTrue(cpu.createDeadline(
      id: 1, budget: 4, period: 10, deadline: 10,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertTrue(cpu.wake(1, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 1)
    XCTAssertEqual(cpu.serviceTime(1, now: .max), .max)
    XCTAssertEqual(cpu.select(now: .max), 1)
    XCTAssertNil(cpu.nextSliceEnd(now: .max))
  }

  func testStarvationBoundIsStrictlyExceeded() {
    var exact = BootstrapCPU(now: 0)
    XCTAssertTrue(exact.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(exact.create(id: 2, qos: SchedClass.interactive))
    XCTAssertTrue(exact.wake(1, now: 0))
    XCTAssertTrue(exact.wake(2, now: 0))
    XCTAssertEqual(exact.select(now: 0), 2)
    XCTAssertEqual(exact.select(now: 100_000_000), 2)

    var beyond = BootstrapCPU(now: 0)
    XCTAssertTrue(beyond.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(beyond.create(id: 2, qos: SchedClass.interactive))
    XCTAssertTrue(beyond.wake(1, now: 0))
    XCTAssertTrue(beyond.wake(2, now: 0))
    XCTAssertEqual(beyond.select(now: 0), 2)
    XCTAssertEqual(beyond.select(now: 100_000_001), 1)
  }

  func testStarvedDefaultGetsAQuantumDespiteInterveningWake() {
    var cpu = BootstrapCPU(now: 0)
    for (id, qos) in [
      (1, SchedClass.normal), (2, SchedClass.interactive), (3, SchedClass.initiated),
    ] {
      XCTAssertTrue(cpu.create(id: UInt64(id), qos: qos))
    }
    XCTAssertTrue(cpu.wake(1, now: 0))
    XCTAssertTrue(cpu.wake(2, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 2)
    XCTAssertEqual(cpu.select(now: 100_000_001), 1)
    XCTAssertTrue(cpu.wake(3, now: 101_000_000))
    XCTAssertEqual(cpu.select(now: 101_000_000), 1)
    XCTAssertEqual(cpu.select(now: 103_000_001), 2)
  }

  func testWaitPropagationIsTransitiveTemporaryAndCycleSafe() {
    withWaitPropagation(capacity: 4) { propagation in
      XCTAssertEqual(
        propagation.begin(
          .mutex, waiter: 1, owner: 2,
          waiterClass: SchedClass.interactive, ownerClass: SchedClass.background),
        SchedClass.interactive)
      XCTAssertEqual(
        propagation.begin(
          .waitOnAddress, waiter: 2, owner: 3,
          waiterClass: SchedClass.background, ownerClass: SchedClass.utility),
        SchedClass.interactive)
      XCTAssertEqual(
        propagation.propagatedClass(for: 3, baseClass: SchedClass.utility),
        SchedClass.interactive)
      XCTAssertTrue(propagation.reclassify(waiter: 1, to: SchedClass.utility))
      XCTAssertEqual(
        propagation.propagatedClass(for: 3, baseClass: SchedClass.utility),
        SchedClass.utility)
      XCTAssertTrue(propagation.reclassify(waiter: 1, to: SchedClass.interactive))
      XCTAssertFalse(propagation.reclassify(waiter: 9, to: SchedClass.interactive))
      XCTAssertEqual(
        propagation.propagatedClass(for: 3, baseClass: SchedClass.utility),
        SchedClass.interactive)
      XCTAssertNil(
        propagation.begin(
          .portCompletion, waiter: 3, owner: 3,
          waiterClass: SchedClass.normal, ownerClass: SchedClass.normal))
      XCTAssertTrue(propagation.end(.mutex, waiter: 1, owner: 2))
      XCTAssertEqual(
        propagation.propagatedClass(for: 3, baseClass: SchedClass.utility),
        SchedClass.utility)
      XCTAssertTrue(propagation.end(.waitOnAddress, waiter: 2, owner: 3))
      XCTAssertEqual(
        propagation.propagatedClass(for: 3, baseClass: SchedClass.utility),
        SchedClass.utility)
    }
  }

  func testWaitPropagationCascadeReachesLateUpstreamChainExactlyOnce() {
    withWaitPropagation(capacity: 4) { propagation in
      // The downstream edge exists before the interactive waiter arrives.
      // Beginning the upstream edge must recompute both the direct owner and
      // every downstream owner; otherwise the second owner remains background.
      XCTAssertNotNil(propagation.begin(
        .waitOnAddress, waiter: 2, owner: 3,
        waiterClass: SchedClass.background, ownerClass: SchedClass.utility))
      XCTAssertNotNil(propagation.begin(
        .mutex, waiter: 1, owner: 2,
        waiterClass: SchedClass.interactive, ownerClass: SchedClass.background))

      var visits: [UInt64: Int] = [:]
      var classes: [UInt64: UInt8] = [:]
      XCTAssertTrue(propagation.forEachPropagationUpdate(
        from: 2,
        baseClass: { owner in owner == 3 ? SchedClass.utility : SchedClass.background },
        body: { owner, propagated in
          visits[owner, default: 0] += 1
          classes[owner] = propagated
          return true
        }))
      XCTAssertEqual(visits, [2: 1, 3: 1])
      XCTAssertEqual(classes[2], SchedClass.interactive)
      XCTAssertEqual(classes[3], SchedClass.interactive)
    }
  }

  func testWaitPropagationCascadeCycleValidationAndEarlyStopCleanup() {
    withWaitPropagation(capacity: 3) { propagation in
      XCTAssertNotNil(propagation.begin(
        .mutex, waiter: 1, owner: 2,
        waiterClass: SchedClass.interactive, ownerClass: SchedClass.background))
      XCTAssertNotNil(propagation.begin(
        .mutex, waiter: 2, owner: 3,
        waiterClass: SchedClass.normal, ownerClass: SchedClass.background))
      XCTAssertNotNil(propagation.begin(
        .mutex, waiter: 3, owner: 2,
        waiterClass: SchedClass.utility, ownerClass: SchedClass.background))

      var visits: [UInt64: Int] = [:]
      XCTAssertTrue(propagation.forEachPropagationUpdate(
        from: 2,
        baseClass: { _ in SchedClass.background },
        body: { owner, propagated in
          visits[owner, default: 0] += 1
          XCTAssertEqual(propagated, SchedClass.interactive)
          return true
        }))
      XCTAssertEqual(visits, [2: 1, 3: 1])

      var applied = 0
      XCTAssertFalse(propagation.forEachPropagationUpdate(
        from: 2,
        baseClass: { _ in SchedClass.background },
        body: { _, _ in
          applied += 1
          return false
        }))
      XCTAssertEqual(applied, 1)
      // Both failed and stopped cascades leave every scratch mark clear, so
      // ordinary reverse queries and a later cascade still see the full graph.
      XCTAssertEqual(
        propagation.propagatedClass(for: 3, baseClass: SchedClass.background),
        SchedClass.interactive)
      var retried = 0
      XCTAssertTrue(propagation.forEachPropagationUpdate(
        from: 2,
        baseClass: { _ in SchedClass.background },
        body: { _, _ in
          retried += 1
          return true
        }))
      XCTAssertEqual(retried, 2)

      XCTAssertFalse(propagation.forEachPropagationUpdate(
        from: 2,
        baseClass: { owner in owner == 3 ? nil : SchedClass.background },
        body: { _, _ in
          applied += 1
          return true
        }))
      XCTAssertEqual(applied, 1)
    }
  }

  func testWaitPropagationCascadeAfterEdgeEndRecomputesDownstreamOwners() {
    withWaitPropagation(capacity: 2) { propagation in
      XCTAssertNotNil(propagation.begin(
        .mutex, waiter: 1, owner: 2,
        waiterClass: SchedClass.interactive, ownerClass: SchedClass.background))
      XCTAssertNotNil(propagation.begin(
        .mutex, waiter: 2, owner: 3,
        waiterClass: SchedClass.normal, ownerClass: SchedClass.background))
      XCTAssertTrue(propagation.end(.mutex, waiter: 1, owner: 2))

      var classes: [UInt64: UInt8] = [:]
      XCTAssertTrue(propagation.forEachPropagationUpdate(
        from: 2,
        baseClass: { _ in SchedClass.background },
        body: { owner, propagated in
          classes[owner] = propagated
          return true
        }))
      XCTAssertEqual(classes, [2: SchedClass.background, 3: SchedClass.normal])
    }
  }

  func testWaitPropagationCascadeMatchesReferenceAcrossRandomGraph() {
    withWaitPropagation(capacity: 24) { propagation in
      var model: [UInt64: (owner: UInt64, qos: UInt8)] = [:]
      var randomState = UInt64(0x243f_6a88_85a3_08d3)
      func random() -> UInt64 {
        randomState = randomState &* 6364_1362_2384_6793 &+ 1442_6950_4088_9665
        return randomState >> 11
      }
      func baseClass(_ thread: UInt64) -> UInt8 {
        UInt8(SchedClass.background + UInt8(thread % 3))
      }
      func reference(target: UInt64) -> UInt8 {
        var result = baseClass(target)
        for edge in model.values {
          var node = edge.owner
          var seen: Set<UInt64> = []
          var reaches = node == target
          while !reaches && seen.insert(node).inserted {
            guard let next = model[node]?.owner else { break }
            reaches = next == target
            node = next
          }
          if reaches, edge.qos > result { result = edge.qos }
        }
        return result
      }
      func referenceOwners(from start: UInt64) -> [UInt64] {
        var result = [start]
        var seen: Set<UInt64> = [start]
        var node = start
        while let edge = model[node] {
          let next = edge.owner
          guard seen.insert(next).inserted else { break }
          result.append(next)
          node = next
        }
        return result
      }

      // Build a graph with chains, branching fan-in, replacements and cycles.
      for step in 0..<72 {
        let waiter = UInt64(1 + random() % 16)
        var owner = UInt64(1 + random() % 16)
        if owner == waiter { owner = owner == 16 ? 1 : owner + 1 }
        let qos = UInt8(SchedClass.background + UInt8(random() % 5))
        let channel: WaitPropagationChannel = step % 2 == 0 ? .mutex : .waitOnAddress
        XCTAssertNotNil(propagation.begin(
          channel, waiter: waiter, owner: owner,
          waiterClass: qos, ownerClass: baseClass(owner)))
        model[waiter] = (owner, qos)
      }

      for start in UInt64(1)...UInt64(16) {
        var updates: [UInt64: UInt8] = [:]
        XCTAssertTrue(propagation.forEachPropagationUpdate(
          from: start,
          baseClass: { baseClass($0) },
          body: { owner, propagated in
            XCTAssertNil(updates[owner])
            updates[owner] = propagated
            return true
          }))
        let expectedOwners = referenceOwners(from: start)
        XCTAssertEqual(Set(updates.keys), Set(expectedOwners))
        for owner in expectedOwners {
          XCTAssertEqual(updates[owner], reference(target: owner))
        }
      }
    }
  }

  func testWaitPropagationMatchesReferenceAcrossRandomMutation() {
    withWaitPropagation(capacity: 20) { propagation in
      var model: [UInt64: (owner: UInt64, qos: UInt8, channel: WaitPropagationChannel)] = [:]
      var randomState = UInt64(0x9e37_79b9_7f4a_7c15)
      func random() -> UInt64 {
        randomState = randomState &* 6364_1362_2384_6793 &+ 1442_6950_4088_9665
        return randomState >> 11
      }
      func qos() -> UInt8 { UInt8(1 + random() % 5) }
      func channel() -> WaitPropagationChannel {
        switch random() % 4 {
        case 0: return .ipc
        case 1: return .mutex
        case 2: return .waitOnAddress
        default: return .portCompletion
        }
      }
      func reference(target: UInt64, base: UInt8) -> UInt8 {
        var result = base
        for edge in model.values {
          var node = edge.owner
          var seen: Set<UInt64> = []
          var reaches = node == target
          while !reaches && seen.insert(node).inserted {
            guard let next = model[node]?.owner else { break }
            reaches = next == target
            node = next
          }
          if reaches, edge.qos > result { result = edge.qos }
        }
        return result
      }
      func checkQueries() {
        for target in UInt64(1)...UInt64(4) {
          let base = UInt8(1 + (target % 3))
          XCTAssertEqual(
            propagation.propagatedClass(for: target + 3, baseClass: base),
            reference(target: target + 3, base: base))
        }
      }

      for step in 0..<240 {
        let waiter = UInt64(1 + random() % 12)
        switch step % 3 {
        case 0:
          var owner = UInt64(1 + random() % 12)
          if owner == waiter { owner = owner == 12 ? 1 : owner + 1 }
          let edgeChannel = channel()
          let edgeQos = qos()
          XCTAssertNotNil(propagation.begin(
            edgeChannel, waiter: waiter, owner: owner,
            waiterClass: edgeQos, ownerClass: SchedClass.background))
          model[waiter] = (owner, edgeQos, edgeChannel)
        case 1:
          if var edge = model[waiter] {
            let changed = qos()
            XCTAssertTrue(propagation.reclassify(waiter: waiter, to: changed))
            edge.qos = changed
            model[waiter] = edge
          }
        default:
          if let edge = model[waiter] {
            XCTAssertTrue(propagation.end(edge.channel, waiter: waiter, owner: edge.owner))
            model.removeValue(forKey: waiter)
          }
        }
        checkQueries()
      }
    }
  }

  func testWaitPropagationReplacementSucceedsInFullStorageAndFailedInsertIsAtomic() {
    withWaitPropagation(capacity: 2) { propagation in
      XCTAssertNotNil(propagation.begin(
        .mutex, waiter: 1, owner: 2,
        waiterClass: SchedClass.interactive, ownerClass: SchedClass.normal))
      XCTAssertNotNil(propagation.begin(
        .mutex, waiter: 2, owner: 1,
        waiterClass: SchedClass.utility, ownerClass: SchedClass.interactive))
      XCTAssertNil(propagation.begin(
        .mutex, waiter: 3, owner: 1,
        waiterClass: SchedClass.normal, ownerClass: SchedClass.interactive))
      XCTAssertTrue(propagation.end(.mutex, waiter: 1, owner: 2))
      XCTAssertTrue(propagation.end(.mutex, waiter: 2, owner: 1))
      XCTAssertNotNil(propagation.begin(
        .mutex, waiter: 1, owner: 2,
        waiterClass: SchedClass.interactive, ownerClass: SchedClass.normal))
      XCTAssertNotNil(propagation.begin(
        .mutex, waiter: 2, owner: 1,
        waiterClass: SchedClass.utility, ownerClass: SchedClass.interactive))
      XCTAssertNotNil(propagation.begin(
        .portCompletion, waiter: 1, owner: 3,
        waiterClass: SchedClass.normal, ownerClass: SchedClass.background))
      XCTAssertFalse(propagation.end(.mutex, waiter: 1, owner: 2))
      XCTAssertTrue(propagation.end(.portCompletion, waiter: 1, owner: 3))
      XCTAssertTrue(propagation.end(.mutex, waiter: 2, owner: 1))
    }
  }

  func testWaitPropagationRejectsUndersizedIndexStorage() {
    var slots = [WaitPropagationSlot](repeating: WaitPropagationSlot(), count: 2)
    var waiterIndex = [Int](repeating: -1, count: 1)
    var ownerIndex = [Int](repeating: -1, count: 1)
    slots.withUnsafeMutableBufferPointer { storage in
      waiterIndex.withUnsafeMutableBufferPointer { waiters in
        ownerIndex.withUnsafeMutableBufferPointer { owners in
          var propagation = WaitPropagation(
            storage: storage, waiterIndex: waiters, ownerIndex: owners)
          XCTAssertNil(propagation.begin(
            .mutex, waiter: 1, owner: 2,
            waiterClass: SchedClass.interactive, ownerClass: SchedClass.background))
          XCTAssertFalse(propagation.reclassify(waiter: 1, to: SchedClass.normal))
          XCTAssertFalse(propagation.end(.mutex, waiter: 1, owner: 2))
          var visited = 0
          propagation.forEachActiveWaiter { _ in visited += 1 }
          XCTAssertEqual(visited, 0)
          XCTAssertEqual(
            propagation.propagatedClass(for: 2, baseClass: SchedClass.background),
            SchedClass.background)
        }
      }
    }
  }

  func testForEachActiveWaiterVisitsExactlyTheLiveEdges() {
    withWaitPropagation(capacity: 3) { propagation in
      func waiters() -> [UInt64] {
        var ids: [UInt64] = []
        propagation.forEachActiveWaiter { ids.append($0) }
        return ids.sorted()
      }
      XCTAssertEqual(waiters(), [])
      XCTAssertNotNil(
        propagation.begin(
          .mutex, waiter: 1, owner: 2,
          waiterClass: SchedClass.interactive, ownerClass: SchedClass.background))
      XCTAssertNotNil(
        propagation.begin(
          .waitOnAddress, waiter: 2, owner: 3,
          waiterClass: SchedClass.normal, ownerClass: SchedClass.background))
      XCTAssertEqual(waiters(), [1, 2])
      XCTAssertTrue(propagation.end(.mutex, waiter: 1, owner: 2))
      XCTAssertEqual(waiters(), [2])
      XCTAssertTrue(propagation.end(.waitOnAddress, waiter: 2, owner: 3))
      XCTAssertEqual(waiters(), [])
    }
  }

  func testWaitPropagationCyclesAndSingleWaiterReplacementStayBounded() {
    withWaitPropagation(capacity: 3) { propagation in
      XCTAssertEqual(
        propagation.begin(
          .mutex, waiter: 1, owner: 2,
          waiterClass: SchedClass.interactive, ownerClass: SchedClass.normal),
        SchedClass.interactive)
      XCTAssertNotNil(
        propagation.begin(
          .mutex, waiter: 2, owner: 1,
          waiterClass: SchedClass.utility, ownerClass: SchedClass.interactive))
      XCTAssertEqual(
        propagation.propagatedClass(for: 1, baseClass: SchedClass.background),
        SchedClass.interactive)
      XCTAssertNotNil(
        propagation.begin(
          .portCompletion, waiter: 1, owner: 3,
          waiterClass: SchedClass.normal, ownerClass: SchedClass.background))
      XCTAssertTrue(propagation.end(.portCompletion, waiter: 1, owner: 3))
      XCTAssertFalse(propagation.end(.mutex, waiter: 1, owner: 2))
      XCTAssertEqual(
        propagation.propagatedClass(for: 2, baseClass: SchedClass.background),
        SchedClass.background)
    }
  }

  func testPropagatedQoSRaisesOwnerUntilWaitEnds() {
    var cpu = BootstrapCPU(now: 0)
    XCTAssertTrue(cpu.create(id: 1, qos: SchedClass.initiated, slice: 1_000_000))
    XCTAssertTrue(cpu.create(id: 2, qos: SchedClass.background, slice: 1_000_000))
    XCTAssertTrue(cpu.wake(1, now: 0))
    XCTAssertTrue(cpu.wake(2, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 1)
    XCTAssertTrue(cpu.sleepRunning(now: 0))
    XCTAssertEqual(cpu.select(now: 0), 2)
    XCTAssertFalse(cpu.propagateQoS(2, to: SchedClass.deadline, now: 0))
    XCTAssertTrue(cpu.propagateQoS(2, to: SchedClass.interactive, now: 0))
    XCTAssertTrue(cpu.wake(1, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 2)
    XCTAssertTrue(cpu.propagateQoS(2, to: nil, now: 1_000))
    XCTAssertEqual(cpu.select(now: 1_000), 1)
    XCTAssertFalse(cpu.propagateQoS(99, to: SchedClass.interactive, now: 1_000))
  }

  func testDeadlineAdmissionBudgetExhaustionAndReplenishment() {
    var cpu = BootstrapCPU(now: 0)
    XCTAssertFalse(
      cpu.createDeadline(
        id: 2, budget: 1_000_000, period: 4_000_000, deadline: 2_000_000,
        jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: false))
    XCTAssertFalse(
      cpu.createDeadline(
        id: 2, budget: 3_000_000, period: 4_000_000, deadline: 2_000_000,
        jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertTrue(
      cpu.createDeadline(
        id: 2, budget: 1_000_000, period: 4_000_000, deadline: 2_000_000,
        jobUsedPpb: 0, jobLimitPpb: 250_000_000, entitled: true))
    XCTAssertEqual(cpu.deadlineUsedPpb, 250_000_000)
    XCTAssertFalse(
      cpu.createDeadline(
        id: 3, budget: 2_800_000, period: 4_000_000, deadline: 4_000_000,
        jobUsedPpb: 250_000_000, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertFalse(
      cpu.createDeadline(
        id: 3, budget: 100_000, period: 4_000_000, deadline: 4_000_000,
        jobUsedPpb: 250_000_000, jobLimitPpb: 250_000_000, entitled: true))
    XCTAssertTrue(cpu.create(id: 1, qos: SchedClass.interactive))
    XCTAssertTrue(cpu.wake(1, now: 0))
    XCTAssertTrue(cpu.wake(2, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 2)
    XCTAssertEqual(cpu.nextSliceEnd(now: 0), 1_000_000)
    XCTAssertEqual(cpu.select(now: 1_000_000), 1)
    XCTAssertEqual(cpu.select(now: 4_000_000), 2)
    XCTAssertTrue(cpu.remove(2, now: 4_000_000))
    XCTAssertEqual(cpu.deadlineUsedPpb, 0)
  }

  func testDeadlineAfterPeriodIsAdmittedAndOrderedByAbsoluteDeadline() {
    var cpu = BootstrapCPU(now: 0)
    XCTAssertTrue(
      cpu.createDeadline(
        id: 1, budget: 1_000_000, period: 4_000_000, deadline: 8_000_000,
        jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertTrue(
      cpu.createDeadline(
        id: 2, budget: 1_000_000, period: 4_000_000, deadline: 6_000_000,
        jobUsedPpb: 250_000_000, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertFalse(
      cpu.createDeadline(
        id: 3, budget: 5_000_000, period: 4_000_000, deadline: 8_000_000,
        jobUsedPpb: 500_000_000, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertTrue(cpu.wake(1, now: 0))
    XCTAssertTrue(cpu.wake(2, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 2)
  }

  func testCapacityIsAnExplicitBootLimitAndSlotsRecycle() {
    var cpu = BootstrapCPU(now: 0)
    XCTAssertFalse(cpu.create(id: 0, qos: SchedClass.normal))
    XCTAssertFalse(cpu.create(id: 1, qos: SchedClass.deadline))
    XCTAssertFalse(cpu.create(id: 1, qos: SchedClass.idle))
    XCTAssertTrue(cpu.create(id: 1, qos: SchedClass.background))
    XCTAssertFalse(cpu.canReclassify(1, qos: SchedClass.idle, now: 0))
    XCTAssertFalse(cpu.reclassify(1, qos: SchedClass.idle, now: 0))
    XCTAssertTrue(cpu.remove(1, now: 0))
    for i in 1...64 { XCTAssertTrue(cpu.create(id: UInt64(i), qos: SchedClass.normal)) }
    XCTAssertFalse(cpu.create(id: 65, qos: SchedClass.normal))
    XCTAssertTrue(cpu.remove(1, now: 0))
    XCTAssertTrue(cpu.create(id: 65, qos: SchedClass.normal))
  }

  func testStarvationBoostAppliesOnlyBelowRunnableClass() {
    for higherBlocks in [false, true] {
      var cpu = BootstrapCPU(now: 0)
      XCTAssertTrue(cpu.create(id: 1, qos: SchedClass.normal, priority: -16, slice: 20_000_000))
      XCTAssertTrue(cpu.create(id: 2, qos: SchedClass.normal, priority: 15, slice: 1_000_000))
      XCTAssertTrue(cpu.create(id: 3, qos: SchedClass.interactive))
      XCTAssertTrue(cpu.wake(3, now: 0))
      XCTAssertEqual(cpu.select(now: 0), 3)
      XCTAssertTrue(cpu.wake(1, now: 0))
      XCTAssertTrue(cpu.wake(2, now: 10_000_000))
      if higherBlocks { XCTAssertTrue(cpu.sleep(3, now: 200_000_000)) }
      XCTAssertEqual(cpu.select(now: 200_000_000), higherBlocks ? 2 : 1)
    }
  }

  func testLivePriorityAndSliceChangesReorderEEVDFRequests() {
    for change in [false, true] {
      var cpu = BootstrapCPU(now: 0)
      XCTAssertTrue(cpu.create(id: 1, qos: SchedClass.normal, priority: 15, slice: 3_000_000))
      XCTAssertTrue(cpu.create(id: 2, qos: SchedClass.normal, priority: 0, slice: 3_000_000))
      XCTAssertTrue(cpu.wake(1, now: 0))
      XCTAssertTrue(cpu.wake(2, now: 0))
      if change {
        XCTAssertTrue(cpu.canSetPriorityAndSlice(1, priority: -16, slice: 3_000_000, now: 0))
        XCTAssertTrue(cpu.setPriorityAndSlice(1, priority: -16, slice: 3_000_000, now: 0))
      }
      XCTAssertEqual(cpu.select(now: 0), change ? 2 : 1)
    }

    for change in [false, true] {
      var cpu = BootstrapCPU(now: 0)
      XCTAssertTrue(cpu.create(id: 1, qos: SchedClass.normal, priority: 0, slice: 1_000_000))
      XCTAssertTrue(cpu.create(id: 2, qos: SchedClass.normal, priority: 0, slice: 3_000_000))
      XCTAssertTrue(cpu.wake(1, now: 0))
      XCTAssertTrue(cpu.wake(2, now: 0))
      if change {
        XCTAssertTrue(cpu.setPriorityAndSlice(1, priority: 0, slice: 20_000_000, now: 0))
      }
      XCTAssertEqual(cpu.select(now: 0), change ? 2 : 1)
    }
  }

  func testPriorityAndSliceMutationRejectsInvalidRequestsAtomically() {
    var cpu = BootstrapCPU(now: 10)
    XCTAssertTrue(cpu.create(id: 1, qos: SchedClass.normal, priority: 0, slice: 3_000_000))
    XCTAssertFalse(cpu.canSetPriorityAndSlice(1, priority: -17, slice: 3_000_000, now: 10))
    XCTAssertFalse(cpu.canSetPriorityAndSlice(1, priority: 16, slice: 3_000_000, now: 10))
    XCTAssertFalse(cpu.canSetPriorityAndSlice(1, priority: 0, slice: 999_999, now: 10))
    XCTAssertFalse(cpu.canSetPriorityAndSlice(1, priority: 0, slice: 20_000_001, now: 10))
    XCTAssertFalse(cpu.canSetPriorityAndSlice(2, priority: 0, slice: 3_000_000, now: 10))
    XCTAssertFalse(cpu.canSetPriorityAndSlice(1, priority: 0, slice: 3_000_000, now: 9))
    XCTAssertFalse(cpu.setPriorityAndSlice(1, priority: 16, slice: 3_000_000, now: 10))
    XCTAssertTrue(cpu.wake(1, now: 10))
    XCTAssertTrue(cpu.create(id: 2, qos: SchedClass.normal, priority: 0, slice: 3_000_000))
    XCTAssertTrue(cpu.wake(2, now: 10))
    XCTAssertEqual(cpu.select(now: 10), 1)
  }

  func testPriorityAndSliceMutationSurvivesMigration() {
    var source = BootstrapCPU(now: 0, identity: 1)
    var destination = BootstrapCPU(now: 0, identity: 2)
    XCTAssertTrue(source.create(id: 1, qos: SchedClass.normal, priority: 15, slice: 3_000_000))
    XCTAssertTrue(source.setPriorityAndSlice(1, priority: -16, slice: 3_000_000, now: 0))
    guard let migration = source.migrationSnapshot(1, now: 0) else { return XCTFail() }
    XCTAssertTrue(
      destination.canImportMigration(
        migration, now: 0, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: false))
    XCTAssertTrue(source.exportMigration(migration, now: 0))
    XCTAssertTrue(
      destination.importMigration(
        migration, now: 0, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: false))
    XCTAssertTrue(destination.create(id: 2, qos: SchedClass.normal, priority: 0, slice: 3_000_000))
    XCTAssertTrue(destination.wake(1, now: 0))
    XCTAssertTrue(destination.wake(2, now: 0))
    XCTAssertEqual(destination.select(now: 0), 2)
  }
}
