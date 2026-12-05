import TarwinArchAarch64
import TarwinSched
import TarwinSchedPorts
import XCTest

/// Pinned backing for one hosted bank. The arrays and bytes are stable for
/// the fixture's life, as kernel pinned storage would be; the bank borrows
/// them for the test and never outlives the fixture.
private final class BankBacking {
  let plan: LazyVectorAreaPlan
  private let bytes: UnsafeMutableRawBufferPointer
  private var areas: [LazyVectorArea]
  private var records: [LazyVectorAreaRecord]
  private var bankState = LazyVectorAreaBankState()
  private var lent = false

  init(bytes: Int, alignment: Int, slots: Int) {
    plan = LazyVectorAreaPlan(bytes: bytes, alignment: alignment, slots: slots)!
    self.bytes = UnsafeMutableRawBufferPointer.allocate(
      byteCount: plan.totalBytes, alignment: alignment)
    self.bytes.initializeMemory(as: UInt8.self, repeating: 0xa5)
    areas = [LazyVectorArea](repeating: LazyVectorArea(address: 0, count: 0), count: slots)
    records = [LazyVectorAreaRecord](repeating: LazyVectorAreaRecord(), count: slots)
    let base = UInt64(UInt(bitPattern: self.bytes.baseAddress!))
    let populated = areas.withUnsafeMutableBufferPointer { output in
      unsafe plan.populate(base: base, into: output)
    }
    precondition(populated)
  }

  deinit { bytes.deallocate() }

  func makeBank(minimumBytes: Int? = nil, alignment: Int? = nil) -> LazyVectorUnitBank? {
    precondition(!lent)
    lent = true
    return withUnsafeMutablePointer(to: &bankState) { state in
      areas.withUnsafeBufferPointer { areaStorage in
        records.withUnsafeMutableBufferPointer { recordStorage in
          unsafe LazyVectorUnitBank(
            state: state, areas: areaStorage, records: recordStorage,
            minimumBytes: minimumBytes ?? plan.bytes,
            alignment: alignment ?? plan.alignment)
        }
      }
    }
  }

  func bank(minimumBytes: Int? = nil, alignment: Int? = nil) -> LazyVectorUnitBank {
    guard let bank = makeBank(minimumBytes: minimumBytes, alignment: alignment)
    else { fatalError("valid test backing refused") }
    return bank
  }

  func fill(_ area: LazyVectorArea, _ value: UInt8) {
    let base = UnsafeMutableRawPointer(bitPattern: UInt(area.address))!
    for offset in 0..<area.count {
      base.storeBytes(of: value, toByteOffset: offset, as: UInt8.self)
    }
  }

  func isZero(_ area: LazyVectorArea) -> Bool {
    let base = UnsafeRawPointer(bitPattern: UInt(area.address))!
    for offset in 0..<area.count {
      if base.load(fromByteOffset: offset, as: UInt8.self) != 0 { return false }
    }
    return true
  }

  func corruptFirstArea(address: UInt64? = nil, count: Int? = nil) {
    areas[0] = LazyVectorArea(
      address: address ?? areas[0].address, count: count ?? areas[0].count)
  }
}

/// Section 12.10 storage mechanics: every lazy unit has fixed per-thread
/// pinned memory, found by thread identity on a switch and recycled only at
/// thread teardown.
final class LazyVectorAreaTests: XCTestCase {
  func testTheSlabPlanRoundsEveryAreaToTheUnitAlignment() {
    let plan = LazyVectorAreaPlan(bytes: 65, alignment: 16, slots: 3)!
    var descriptors = [LazyVectorArea](repeating: LazyVectorArea(address: 0, count: 0), count: 3)
    let memory = UnsafeMutableRawBufferPointer.allocate(
      byteCount: plan.totalBytes, alignment: plan.alignment)
    defer { memory.deallocate() }
    let base = UInt64(UInt(bitPattern: memory.baseAddress!))

    XCTAssertTrue(descriptors.withUnsafeMutableBufferPointer {
      unsafe plan.populate(base: base, into: $0)
    })
    XCTAssertEqual(Set(descriptors.map(\.address)).count, 3)
    for descriptor in descriptors {
      XCTAssertEqual(descriptor.address % 16, 0)
      XCTAssertGreaterThanOrEqual(descriptor.count, 65)
    }
    XCTAssertFalse(descriptors.withUnsafeMutableBufferPointer {
      unsafe plan.populate(base: base + 8, into: $0)
    })
    XCTAssertNil(LazyVectorAreaPlan(bytes: 65, alignment: 24, slots: 3))
    XCTAssertNil(LazyVectorAreaPlan(bytes: Int.max - 8, alignment: 16, slots: 2))
  }

  func testBackingThatCannotHoldTheUnitImageIsRefused() {
    let badAddress = BankBacking(bytes: 128, alignment: 16, slots: 1)
    badAddress.corruptFirstArea(address: 0)
    XCTAssertNil(badAddress.makeBank())

    let short = BankBacking(bytes: 128, alignment: 16, slots: 1)
    short.corruptFirstArea(count: 8)
    XCTAssertNil(short.makeBank())
  }

  func testAssignmentsAreFixedDistinctAndFailClosedAtCapacity() {
    let backing = BankBacking(bytes: 128, alignment: 16, slots: 2)
    var bank = backing.bank()

    let first = bank.prepareArea(thread: 1)
    XCTAssertEqual(bank.area(thread: 1), first)
    let second = bank.prepareArea(thread: 2)
    XCTAssertNotNil(second)
    XCTAssertNotEqual(first?.address, second?.address)
    XCTAssertNil(bank.prepareArea(thread: 3))
    XCTAssertNil(bank.prepareArea(thread: 0))
    XCTAssertEqual(bank.liveCount, 2)

    XCTAssertTrue(bank.release(thread: 2))
    XCTAssertFalse(bank.release(thread: 2))
    XCTAssertEqual(bank.liveCount, 1)
    XCTAssertNil(bank.area(thread: 3))
    XCTAssertEqual(bank.prepareArea(thread: 3), second)
  }

  func testSequentialAndHighKoidsSurviveInterleavedTeardownAndReuse() {
    let count = 96
    let backing = BankBacking(bytes: 96, alignment: 16, slots: count)
    var bank = backing.bank()
    var live = [UInt64: UInt64]()

    for thread in UInt64(1)...UInt64(count) {
      guard let area = bank.prepareArea(thread: thread) else {
        XCTFail("capacity refused a live thread")
        return
      }
      XCTAssertNil(live[thread])
      live[thread] = area.address
    }
    XCTAssertEqual(Set(live.values).count, count)

    for thread in live.keys.sorted() where thread % 3 == 0 {
      XCTAssertTrue(bank.release(thread: thread))
      live.removeValue(forKey: thread)
    }
    for offset in UInt64(0)..<UInt64(count / 3) {
      let thread = (UInt64(1) << 40) | (offset &* 65_537 &+ 17)
      guard let area = bank.prepareArea(thread: thread) else {
        XCTFail("reused capacity refused a new thread")
        return
      }
      XCTAssertFalse(live.values.contains(area.address))
      live[thread] = area.address
    }
    for (thread, address) in live {
      XCTAssertTrue(bank.owns(thread: thread))
      XCTAssertEqual(bank.area(thread: thread)?.address, address)
    }
    for thread in live.keys { XCTAssertTrue(bank.release(thread: thread)) }
    XCTAssertEqual(bank.liveCount, 0)
  }

  func testTheKoidIndexTracksInterleavedLifetimesExactly() {
    let capacity = 64
    let backing = BankBacking(bytes: 96, alignment: 16, slots: capacity)
    var bank = backing.bank()
    var live = [UInt64: UInt64]()
    var next = UInt64(1) << 40
    var random = UInt64(0x9e37_79b9_7f4a_7c15)

    for step in 0..<4_000 {
      random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      if live.count < capacity && (live.isEmpty || random & 1 == 0) {
        let thread = next
        next += 1
        guard let area = bank.prepareArea(thread: thread) else {
          XCTFail("capacity was available but first use was refused")
          return
        }
        XCTAssertFalse(live.values.contains(area.address))
        live[thread] = area.address
      } else if !live.isEmpty {
        let victims = live.keys.sorted()
        let victim = victims[Int((random >> 32) % UInt64(victims.count))]
        XCTAssertTrue(bank.release(thread: victim))
        live.removeValue(forKey: victim)
      }
      XCTAssertEqual(bank.liveCount, live.count)
      if step % 127 == 0 {
        for (thread, address) in live {
          XCTAssertEqual(bank.area(thread: thread)?.address, address)
        }
      }
    }
    for (thread, address) in live {
      XCTAssertEqual(bank.area(thread: thread)?.address, address)
      XCTAssertTrue(bank.release(thread: thread))
    }
    XCTAssertEqual(bank.liveCount, 0)
  }

  func testRecycledMemoryIsClearedBeforeAnotherThreadFirstUsesIt() {
    let backing = BankBacking(bytes: 128, alignment: 16, slots: 1)
    var bank = backing.bank()
    let first = bank.prepareArea(thread: 1)!
    XCTAssertTrue(backing.isZero(first))
    backing.fill(first, 0xf7)
    XCTAssertFalse(backing.isZero(first))

    XCTAssertTrue(bank.release(thread: 1))
    XCTAssertNil(bank.area(thread: 2))
    let recycled = bank.prepareArea(thread: 2)!
    XCTAssertEqual(recycled, first)
    XCTAssertTrue(backing.isZero(recycled))
  }

  func testTheMultiUnitStoreKeepsIndependentBanksAndReleasesThemTogether() {
    let sveBacking = BankBacking(bytes: 128, alignment: 16, slots: 1)
    let amxBacking = BankBacking(bytes: 1_024, alignment: 64, slots: 1)
    var store = LazyVectorAreas(sve: sveBacking.bank(), amx: amxBacking.bank())

    XCTAssertNil(store.prepareArea(of: .sme, thread: 7))
    let sve = store.prepareArea(of: .sve, thread: 7)
    let amx = store.prepareArea(of: .amx, thread: 7)
    XCTAssertNotNil(sve)
    XCTAssertNotNil(amx)
    XCTAssertNotEqual(sve?.address, amx?.address)
    XCTAssertEqual(
      store.ownedUnitMask(thread: 7),
      ExtendedVectorUnit.sve.bit | ExtendedVectorUnit.amx.bit)

    XCTAssertEqual(
      store.release(thread: 7),
      ExtendedVectorUnit.sve.bit | ExtendedVectorUnit.amx.bit)
    XCTAssertEqual(store.ownedUnitMask(thread: 7), 0)
    XCTAssertEqual(store.release(thread: 7), 0)
  }

  func testTheArmPortUsesBankStorageAcrossFirstUseAndSwitches() {
    let cpu = ArmCPU(sveBytes: 64, streamingBytes: 0)
    let lengths = ArmLazyVectorLengths(sveBytes: 64, streamingBytes: 0)!
    let backing = BankBacking(
      bytes: lengths.areaBytes(of: .sve)!,
      alignment: ArmLazyVectorLengths.areaAlignment,
      slots: 2)
    let storage = LazyVectorAreas(sve: backing.bank())
    var heart = SchedulerHeart(
      now: 0, identity: 1,
      machine: LazyVectorMachine(
        machine: OrdinaryMachine(),
        port: ArmLazyVectors(hardware: cpu, storage: storage, lengths: lengths)))
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.normal))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(heart.wake(2, now: 0), .unchanged(thread: 1))

    XCTAssertEqual(heart.extendedVectorFirstUse(.sve, thread: 1, now: 0), .enabled)
    XCTAssertTrue(cpu.userFillScalable(0x31))
    let first = cpu.userScalable()!
    var now = tick
    while heart.running != 2 {
      now += tick
      _ = heart.dispatch(now: now, yield: true)
    }
    XCTAssertEqual(heart.extendedVectorFirstUse(.sve, thread: 2, now: now), .enabled)
    XCTAssertTrue(cpu.userFillScalable(0x67))
    let second = cpu.userScalable()!
    XCTAssertNotEqual(first, second)

    while heart.running != 1 {
      now += tick
      _ = heart.dispatch(now: now, yield: true)
    }
    XCTAssertEqual(cpu.userScalable(), first)
    XCTAssertEqual(storage.ownedUnitMask(thread: 1), ExtendedVectorUnit.sve.bit)

    // Permanent scheduler removal reaches the architecture port through the
    // machine adapter and returns the thread's pinned slot; migration does
    // not, as the scheduler-level tests prove separately.
    XCTAssertNotNil(heart.remove(1, now: now + tick))
    XCTAssertEqual(storage.ownedUnitMask(thread: 1), 0)
    XCTAssertFalse(heart.machine.port.stateLost)
  }

  /// Recycling a full resident bank is the teardown path the scheduler now
  /// takes for every lazy-unit user. Measure deletion and first-use
  /// reassignment together so the pinned pool does not grow a scan as the
  /// resident set grows.
  func testReleaseAndReassignmentBenchmarkAtFullResidentCapacity() {
    let count = 256
    let backing = BankBacking(bytes: 128, alignment: 16, slots: count)
    var bank = backing.bank()
    for thread in UInt64(1)...UInt64(count) {
      XCTAssertNotNil(bank.prepareArea(thread: thread))
    }
    var released = true
    var reassigned = true
    measureOperations {
      for _ in 0..<32 {
        for thread in UInt64(1)...UInt64(count) {
          released = released && bank.release(thread: thread)
          reassigned = reassigned && bank.prepareArea(thread: thread) != nil
        }
      }
    }
    XCTAssertTrue(released)
    XCTAssertTrue(reassigned)
    XCTAssertEqual(bank.liveCount, count)
  }

  /// At full resident capacity every switch lookup follows the koid index;
  /// this benchmark keeps the cost visible as the resident set grows.
  func testAreaLookupBenchmarkAtFullResidentCapacity() {
    let count = 256
    let backing = BankBacking(bytes: 128, alignment: 16, slots: count)
    var bank = backing.bank()
    for thread in UInt64(1)...UInt64(count) {
      XCTAssertNotNil(bank.prepareArea(thread: thread))
    }
    var observed: UInt64 = 0
    measureOperations {
      for round in UInt64(0)..<UInt64(64) {
        for thread in UInt64(1)...UInt64(count) {
          observed &+= bank.area(thread: thread)?.address ?? round
        }
      }
    }
    XCTAssertNotEqual(observed, 0)
  }
}
