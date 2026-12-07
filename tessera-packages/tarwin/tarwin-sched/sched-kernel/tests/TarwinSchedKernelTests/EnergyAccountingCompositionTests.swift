import TarwinSched
import TarwinSchedEnergy
import TarwinSchedKernel
import TarwinTime
import XCTest

private final class EnergyPortWorld: @unchecked Sendable {
  static let shared = EnergyPortWorld()

  var now = UInt64(100)
  var frequencyHz = UInt64(1_000_000_000)
  var account: SchedulerEnergyAccount?
  let records = UnsafeMutablePointer<KernelSchedulerThread>.allocate(capacity: 2)

  private init() {
    records.initialize(repeating: KernelSchedulerThread(), count: 2)
  }
}

private struct EnergyPortMachine: SchedulerMachine {
  mutating func save(thread: UInt64) {}
  mutating func restore(thread: UInt64) {}
  mutating func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  mutating func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  mutating func enterIdle() {}
  mutating func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  mutating func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
}

private enum EnergyPortPlatform: KernelSchedulerPlatform {
  typealias Machine = SchedulerEnergyAccountingMachine<
    EnergyPortMachine, KernelSchedulerEnergyBinding<EnergyPortPlatform>
  >

  static func counterTicks() -> UInt64 { EnergyPortWorld.shared.now }
  static func maskInterrupts() -> UInt64 { 0 }
  static func restoreInterrupts(_ state: UInt64) {}
  static func enableInterrupts() {}
  static func currentCPU() -> Int { 0 }
  static func setDeadline(_ monotonic: UInt64?) -> Bool { true }
  static func switchThread(from: UInt64, to: UInt64, on cpu: Int) {}
  static func sendReschedule(to cpu: Int) -> Bool { true }
  static func spinHint() {}
  static func waitForInterrupt() {}
  static func record(of thread: UInt64) -> UnsafeMutablePointer<KernelSchedulerThread>? {
    guard thread == 1 else { return nil }
    return unsafe EnergyPortWorld.shared.records.advanced(by: 1)
  }
  static func placement(of thread: UInt64) -> SchedulerThreadPlacement {
    SchedulerThreadPlacement(
      job: 1, requiredFeatures: 0, demand: 0, jobUsedPpb: 0,
      jobLimitPpb: 1_000_000_000, entitled: true)
  }
  static func energyAccount(thread: UInt64) -> SchedulerEnergyAccount? {
    thread == 7 ? EnergyPortWorld.shared.account : nil
  }
  static func energyFrequencyHz(on cpu: Int) -> UInt64 {
    cpu == 0 ? EnergyPortWorld.shared.frequencyHz : 0
  }
  static func fault(_ fault: KernelSchedulerFault) -> Never {
    fatalError("energy port test fault: \(fault)")
  }
}

final class EnergyAccountingCompositionTests: XCTestCase {
  func testKernelEnergyMachineUsesSchedulerClockAndDonationSubject() throws {
    let world = EnergyPortWorld.shared
    world.now = 100
    world.frequencyHz = 1_000_000_000

    let bytes = try XCTUnwrap(SchedulerEnergyRunBook.byteCount(accountCount: 1, cpuCount: 1))
    let memory = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 64)
    defer { memory.deallocate() }
    let book = try XCTUnwrap(SchedulerEnergyRunBook(
      id: 3, memory: UnsafeMutableRawBufferPointer(start: memory, count: bytes),
      accountCount: 1, cpuCount: 1))
    let account = try XCTUnwrap(book.openAccount(slot: 0, generation: 4))
    world.account = account

    let points = [
      try XCTUnwrap(SchedulerCPUEnergyPoint(frequencyHz: 1_000_000_000, powerMicrowatts: 500)),
    ]
    let ranges = [SchedulerCPUEnergyRange(offset: 0, count: 1)]
    var clocks = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
    try points.withUnsafeBufferPointer { pointBuffer in
      try ranges.withUnsafeBufferPointer { rangeBuffer in
        let model = try XCTUnwrap(SchedulerCPUEnergyAccountingModel(
          points: pointBuffer, ranges: rangeBuffer))
        withUnsafePointer(to: &clocks) { clockPointer in
          var machine: EnergyPortPlatform.Machine = unsafe makeKernelSchedulerEnergyMachine(
            platform: EnergyPortPlatform.self, machine: EnergyPortMachine(), cpu: 0,
            clocks: clockPointer, runs: book, model: model)
          machine.beginCPUAccounting(executing: 9, charging: 7)
          world.now = 200
          machine.endCPUAccounting(executing: 9, charging: 7)
          XCTAssertFalse(machine.energyAccountingFailed)
        }
      }
    }

    let delta = try XCTUnwrap(book.drainAccount(slot: 0))
    XCTAssertEqual(delta.runtimeNs, 100)
    XCTAssertEqual(delta.unmodelledNs, 0)
    XCTAssertEqual(delta.femtojoules, 50_000)
  }


  /// Accepted control-point evidence, not a later re-read, splits one run at
  /// its exact frequencies. The bookkeeping is energy arithmetic rather than
  /// queue policy: runtime is continuous across the boundary while each half
  /// is charged at the only certified frequency power that covered it.
  func testAcceptedFrequencyWriteSplitsEnergyAtExactBoundary() throws {
    let world = EnergyPortWorld.shared
    world.now = 100
    world.frequencyHz = 1_000_000_000

    let bytes = try XCTUnwrap(SchedulerEnergyRunBook.byteCount(accountCount: 1, cpuCount: 1))
    let memory = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 64)
    defer { memory.deallocate() }
    let book = try XCTUnwrap(SchedulerEnergyRunBook(
      id: 19, memory: UnsafeMutableRawBufferPointer(start: memory, count: bytes),
      accountCount: 1, cpuCount: 1))
    let account = try XCTUnwrap(book.openAccount(slot: 0, generation: 8))
    world.account = account

    let points = [
      try XCTUnwrap(SchedulerCPUEnergyPoint(
        frequencyHz: 1_000_000_000, powerMicrowatts: 500)),
      try XCTUnwrap(SchedulerCPUEnergyPoint(
        frequencyHz: 2_000_000_000, powerMicrowatts: 1_000)),
    ]
    let ranges = [SchedulerCPUEnergyRange(offset: 0, count: 2)]
    var clocks = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
    try points.withUnsafeBufferPointer { pointBuffer in
      try ranges.withUnsafeBufferPointer { rangeBuffer in
        let model = try XCTUnwrap(SchedulerCPUEnergyAccountingModel(
          points: pointBuffer, ranges: rangeBuffer))
        withUnsafePointer(to: &clocks) { clockPointer in
          var machine: EnergyPortPlatform.Machine = unsafe makeKernelSchedulerEnergyMachine(
            platform: EnergyPortPlatform.self, machine: EnergyPortMachine(), cpu: 0,
            clocks: clockPointer, runs: book, model: model)
          machine.beginCPUAccounting(executing: 9, charging: 7)
          world.now = 200
          machine.frequencyWriteAccepted(cpu: 0, hz: 2_000_000_000)
          world.frequencyHz = 2_000_000_000
          world.now = 300
          machine.endCPUAccounting(executing: 9, charging: 7)
          XCTAssertFalse(machine.energyAccountingFailed)
        }
      }
    }

    let delta = try XCTUnwrap(book.drainAccount(slot: 0))
    XCTAssertEqual(delta.runtimeNs, 200)
    XCTAssertEqual(delta.unmodelledNs, 0)
    // 100 ns at 500 µW plus 100 ns at 1 mW; one nanosecond-microwatt is
    // one femtojoule, so the split is exact integer energy evidence.
    XCTAssertEqual(delta.femtojoules, 150_000)
  }

  /// The battery owner and dispatch CPUs meet only through atomic cells, so
  /// exact same-instant sampling needs kernel serialization around both the
  /// clock read and the inverse-CPU projection. This composition-level test
  /// runs that path through the scheduler lock itself: the open interval is
  /// visible in the sample and page, yet remains uncommitted until its real
  /// CPU boundary.
  func testSchedulerLockSerializesExactInstantOwnerSamplingAndPaging() throws {
    let world = EnergyPortWorld.shared
    world.now = 100
    world.frequencyHz = 1_000_000_000

    let bytes = try XCTUnwrap(SchedulerEnergyRunBook.byteCount(accountCount: 1, cpuCount: 1))
    let runMemory = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 64)
    let book = try XCTUnwrap(SchedulerEnergyRunBook(
      id: 23, memory: UnsafeMutableRawBufferPointer(start: runMemory, count: bytes),
      accountCount: 1, cpuCount: 1))
    let accountSlots = UnsafeMutablePointer<SchedulerEnergyOwnerAccountSlot>.allocate(capacity: 1)
    accountSlots.initialize(repeating: SchedulerEnergyOwnerAccountSlot(), count: 1)
    let counterSlots = UnsafeMutablePointer<SchedulerEnergyCounterSlot>.allocate(capacity: 1)
    counterSlots.initialize(repeating: SchedulerEnergyCounterSlot(), count: 1)
    guard var owner = SchedulerEnergyAccountOwner(
      id: 23,
      accounts: UnsafeMutableBufferPointer(start: accountSlots, count: 1),
      counters: UnsafeMutableBufferPointer(start: counterSlots, count: 1),
      runs: book)
    else {
      XCTFail("owner composition refused fresh fixed storage")
      return
    }
    let account = try XCTUnwrap(owner.openProcess(at: 0))
    world.account = account

    let pointStorage = UnsafeMutablePointer<SchedulerCPUEnergyPoint>.allocate(capacity: 1)
    pointStorage.initialize(to: try XCTUnwrap(SchedulerCPUEnergyPoint(
      frequencyHz: 1_000_000_000, powerMicrowatts: 500)))
    let rangeStorage = UnsafeMutablePointer<SchedulerCPUEnergyRange>.allocate(capacity: 1)
    rangeStorage.initialize(to: SchedulerCPUEnergyRange(offset: 0, count: 1))
    let model = try XCTUnwrap(SchedulerCPUEnergyAccountingModel(
      points: UnsafeBufferPointer(start: UnsafePointer(pointStorage), count: 1),
      ranges: UnsafeBufferPointer(start: UnsafePointer(rangeStorage), count: 1)))

    let clockStorage = UnsafeMutablePointer<SystemClocks>.allocate(capacity: 1)
    clockStorage.initialize(to: try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0)))
    let schedulerBytes = try XCTUnwrap(KernelScheduler<EnergyPortPlatform>.storageBytes(
      cpus: 1, threadsPerCPU: 2, timerSlots: 2))
    let schedulerMemory = UnsafeMutableRawPointer.allocate(byteCount: schedulerBytes, alignment: 64)
    let described = [KernelSchedulerCPU(
      cluster: 0, features: .max, capacity: 1_000, energy: 1,
      efficiency: false, core: 0, vulnerableToSiblingLeak: false)]
    let scheduler = try XCTUnwrap(described.withUnsafeBufferPointer { cpus in
      unsafe KernelScheduler<EnergyPortPlatform>.compose(
        in: UnsafeMutableRawBufferPointer(start: schedulerMemory, count: schedulerBytes),
        cpus: cpus, clocks: UnsafePointer(clockStorage), threadsPerCPU: 2, timerSlots: 2,
        now: 100,
        machine: { cpu in
          unsafe makeKernelSchedulerEnergyMachine(
            platform: EnergyPortPlatform.self, machine: EnergyPortMachine(), cpu: cpu,
            clocks: UnsafePointer(clockStorage), runs: book, model: model)
        })
    })

    XCTAssertTrue(book.switchCPU(
      0, at: 100, to: account, frequencyHz: 1_000_000_000,
      model: { cpu, hz in model.powerMicrowatts(cpu: cpu, frequencyHz: hz) }))
    world.now = 200
    let sample = try XCTUnwrap(scheduler.sampleEnergyAccount(account, from: &owner))
    XCTAssertFalse(sample.unavailable)
    XCTAssertEqual(sample.usage.runtimeNs, 100)
    XCTAssertEqual(sample.usage.cpuFemtojoules, 50_000)
    XCTAssertEqual(book.drainAccount(slot: 0), SchedulerEnergyAccountDelta(
      runtimeNs: 0, unmodelledNs: 0, microjoules: 0, femtojoules: 0),
      "the serialized projection must remain read-only")

    var rows: [SchedulerEnergyAccountReport] = []
    let end = try XCTUnwrap(scheduler.energyAccountPage(
      from: &owner, after: 0, limit: 1, yield: { rows.append($0) }))
    XCTAssertEqual(end, 0)
    XCTAssertEqual(rows.count, 1)
    XCTAssertEqual(rows[0].usage.runtimeNs, 100)
    XCTAssertFalse(rows[0].unavailable)

    XCTAssertTrue(book.switchCPU(
      0, at: 200, to: nil, frequencyHz: 0,
      model: { cpu, hz in model.powerMicrowatts(cpu: cpu, frequencyHz: hz) }))
    let final = try XCTUnwrap(owner.close(account))
    XCTAssertEqual(final.runtimeNs, 100)
    XCTAssertEqual(final.cpuFemtojoules, 50_000)
  }
}
