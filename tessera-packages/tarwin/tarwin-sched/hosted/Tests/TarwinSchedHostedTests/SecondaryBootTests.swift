import Dispatch
import XCTest

@testable import TarwinSchedHosted
import TarwinArchHostedMachine
import TarwinSched
import TarwinSchedKernel
import TarwinTime
import TarwinTimeDeep

// Each boot test owns its machine through its own owner type: a CPU that
// enters the scheduler's idle loop never leaves it for the machine's
// lifetime, exactly as on hardware, so no two tests may share the machine
// one of them started a real CPU on. The forwarding is the same object
// graph the platform fixture tests use; only the machine's lifetime differs.

private enum HostedBootSuccessOwner: HostedKernelSchedulerOwner {
  static let fixture = HostedKernelPlatformFixture()
  static var machine: HostedMachine { fixture.machine }
  static var schedulerTables: HostedKernelSchedulerTables { fixture.tables }

  static func record(of thread: UInt64) -> UnsafeMutablePointer<KernelSchedulerThread>? {
    guard thread < UInt64(fixture.records.count) else { return nil }
    return fixture.records.baseAddress!.advanced(by: Int(thread))
  }

  static func placement(of thread: UInt64) -> SchedulerThreadPlacement {
    SchedulerThreadPlacement(
      job: 1, requiredFeatures: 0, demand: 0, jobUsedPpb: 0,
      jobLimitPpb: 1_000_000_000, entitled: true)
  }

  static func thermalCeilingHz(cluster: UInt32) -> UInt64 { .max }
  static func workIntervalDemandPpb(cluster: UInt32, at now: UInt64) -> UInt32 { 0 }
  static func workIntervalSlice(
    thread: UInt64, fromCounter: UInt64, toCounter: UInt64, cpu: Int, capacity: UInt32
  ) {}
  static func workIntervalThreadExited(_ thread: UInt64) {}

  static func beginCPUAccountingRun(thread: UInt64, cpu: Int, counter: UInt64) -> CPUTimeRun? {
    guard thread > 0, thread < UInt64(fixture.records.count) else { return nil }
    return fixture.processClock.pointee.begin(
      &fixture.threadClocks[Int(thread)], on: cpu, counter: counter)
  }

  static func endCPUAccountingRun(_ run: CPUTimeRun, counter: UInt64) -> Bool {
    guard run.thread > 0, run.thread < UInt64(fixture.records.count) else { return false }
    return fixture.processClock.pointee.end(
      run, thread: &fixture.threadClocks[Int(run.thread)], counter: counter)
  }

  static func preemptionWindowClosed(_ window: PreemptionWindow, on cpu: Int) {}
  static func timerObjectsWake(on cpu: Int, at now: SystemTime) -> TimerWakePlan { .none }
  static func fireTimerObjects(on cpu: Int, at now: SystemTime) {}
  static func deepTimerLane(on cpu: Int) -> UnsafeMutablePointer<DeepTimerLane>? {
    fixture.timerLanes.lane(on: cpu)
  }

  static func deepTimerSchedulerSource(on cpu: Int) -> DeepDeadlineKey? {
    fixture.timerLanes.schedulerSource(on: cpu)
  }

  static func deepTimerClocks() -> UnsafePointer<SystemClocks>? {
    UnsafePointer(fixture.clockStorage)
  }

  static func targetMeter(on cpu: Int) -> SchedulerTargetMeter? {
    guard cpu >= 0, cpu < fixture.targetMeters.count else { return nil }
    return fixture.targetMeters[cpu]
  }

  static func targetSharesProcess(_ from: UInt64, _ to: UInt64) -> Bool { false }

  static func directWaitExpired<Platform: KernelSchedulerPlatform>(
    _ thread: UInt64, on queue: inout KernelDirectCPU<Platform>
  ) {
    fatalError("the boot fixture composes no direct waits")
  }

  static func fault(_ fault: KernelSchedulerFault) -> Never {
    fatalError("hosted scheduler fault \(fault)")
  }
}

private enum HostedBootNoFirmwareOwner: HostedKernelSchedulerOwner {
  static let fixture = HostedKernelPlatformFixture()
  static var machine: HostedMachine { fixture.machine }
  static var schedulerTables: HostedKernelSchedulerTables { fixture.tables }

  static func record(of thread: UInt64) -> UnsafeMutablePointer<KernelSchedulerThread>? {
    guard thread < UInt64(fixture.records.count) else { return nil }
    return fixture.records.baseAddress!.advanced(by: Int(thread))
  }

  static func placement(of thread: UInt64) -> SchedulerThreadPlacement {
    SchedulerThreadPlacement(
      job: 1, requiredFeatures: 0, demand: 0, jobUsedPpb: 0,
      jobLimitPpb: 1_000_000_000, entitled: true)
  }

  static func thermalCeilingHz(cluster: UInt32) -> UInt64 { .max }
  static func workIntervalDemandPpb(cluster: UInt32, at now: UInt64) -> UInt32 { 0 }
  static func workIntervalSlice(
    thread: UInt64, fromCounter: UInt64, toCounter: UInt64, cpu: Int, capacity: UInt32
  ) {}
  static func workIntervalThreadExited(_ thread: UInt64) {}

  static func beginCPUAccountingRun(thread: UInt64, cpu: Int, counter: UInt64) -> CPUTimeRun? {
    guard thread > 0, thread < UInt64(fixture.records.count) else { return nil }
    return fixture.processClock.pointee.begin(
      &fixture.threadClocks[Int(thread)], on: cpu, counter: counter)
  }

  static func endCPUAccountingRun(_ run: CPUTimeRun, counter: UInt64) -> Bool {
    guard run.thread > 0, run.thread < UInt64(fixture.records.count) else { return false }
    return fixture.processClock.pointee.end(
      run, thread: &fixture.threadClocks[Int(run.thread)], counter: counter)
  }

  static func preemptionWindowClosed(_ window: PreemptionWindow, on cpu: Int) {}
  static func timerObjectsWake(on cpu: Int, at now: SystemTime) -> TimerWakePlan { .none }
  static func fireTimerObjects(on cpu: Int, at now: SystemTime) {}
  static func deepTimerLane(on cpu: Int) -> UnsafeMutablePointer<DeepTimerLane>? {
    fixture.timerLanes.lane(on: cpu)
  }

  static func deepTimerSchedulerSource(on cpu: Int) -> DeepDeadlineKey? {
    fixture.timerLanes.schedulerSource(on: cpu)
  }

  static func deepTimerClocks() -> UnsafePointer<SystemClocks>? {
    UnsafePointer(fixture.clockStorage)
  }

  static func targetMeter(on cpu: Int) -> SchedulerTargetMeter? {
    guard cpu >= 0, cpu < fixture.targetMeters.count else { return nil }
    return fixture.targetMeters[cpu]
  }

  static func targetSharesProcess(_ from: UInt64, _ to: UInt64) -> Bool { false }

  static func directWaitExpired<Platform: KernelSchedulerPlatform>(
    _ thread: UInt64, on queue: inout KernelDirectCPU<Platform>
  ) {
    fatalError("the boot fixture composes no direct waits")
  }

  static func fault(_ fault: KernelSchedulerFault) -> Never {
    fatalError("hosted scheduler fault \(fault)")
  }
}

private enum HostedBootNeverArrivesOwner: HostedKernelSchedulerOwner {
  static let fixture = HostedKernelPlatformFixture()
  static var machine: HostedMachine { fixture.machine }
  static var schedulerTables: HostedKernelSchedulerTables { fixture.tables }

  static func record(of thread: UInt64) -> UnsafeMutablePointer<KernelSchedulerThread>? {
    guard thread < UInt64(fixture.records.count) else { return nil }
    return fixture.records.baseAddress!.advanced(by: Int(thread))
  }

  static func placement(of thread: UInt64) -> SchedulerThreadPlacement {
    SchedulerThreadPlacement(
      job: 1, requiredFeatures: 0, demand: 0, jobUsedPpb: 0,
      jobLimitPpb: 1_000_000_000, entitled: true)
  }

  static func thermalCeilingHz(cluster: UInt32) -> UInt64 { .max }
  static func workIntervalDemandPpb(cluster: UInt32, at now: UInt64) -> UInt32 { 0 }
  static func workIntervalSlice(
    thread: UInt64, fromCounter: UInt64, toCounter: UInt64, cpu: Int, capacity: UInt32
  ) {}
  static func workIntervalThreadExited(_ thread: UInt64) {}

  static func beginCPUAccountingRun(thread: UInt64, cpu: Int, counter: UInt64) -> CPUTimeRun? {
    guard thread > 0, thread < UInt64(fixture.records.count) else { return nil }
    return fixture.processClock.pointee.begin(
      &fixture.threadClocks[Int(thread)], on: cpu, counter: counter)
  }

  static func endCPUAccountingRun(_ run: CPUTimeRun, counter: UInt64) -> Bool {
    guard run.thread > 0, run.thread < UInt64(fixture.records.count) else { return false }
    return fixture.processClock.pointee.end(
      run, thread: &fixture.threadClocks[Int(run.thread)], counter: counter)
  }

  static func preemptionWindowClosed(_ window: PreemptionWindow, on cpu: Int) {}
  static func timerObjectsWake(on cpu: Int, at now: SystemTime) -> TimerWakePlan { .none }
  static func fireTimerObjects(on cpu: Int, at now: SystemTime) {}
  static func deepTimerLane(on cpu: Int) -> UnsafeMutablePointer<DeepTimerLane>? {
    fixture.timerLanes.lane(on: cpu)
  }

  static func deepTimerSchedulerSource(on cpu: Int) -> DeepDeadlineKey? {
    fixture.timerLanes.schedulerSource(on: cpu)
  }

  static func deepTimerClocks() -> UnsafePointer<SystemClocks>? {
    UnsafePointer(fixture.clockStorage)
  }

  static func targetMeter(on cpu: Int) -> SchedulerTargetMeter? {
    guard cpu >= 0, cpu < fixture.targetMeters.count else { return nil }
    return fixture.targetMeters[cpu]
  }

  static func targetSharesProcess(_ from: UInt64, _ to: UInt64) -> Bool { false }

  static func directWaitExpired<Platform: KernelSchedulerPlatform>(
    _ thread: UInt64, on queue: inout KernelDirectCPU<Platform>
  ) {
    fatalError("the boot fixture composes no direct waits")
  }

  static func fault(_ fault: KernelSchedulerFault) -> Never {
    fatalError("hosted scheduler fault \(fault)")
  }
}

/// A locked slot for the evidence a waiting boot thread produces.
private final class HostedBootEvidenceBox: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: SecondaryArrivalEvidence?

  var evidence: SecondaryArrivalEvidence? {
    lock.lock()
    defer { lock.unlock() }
    return storage
  }

  func record(_ evidence: SecondaryArrivalEvidence) {
    lock.lock()
    storage = evidence
    lock.unlock()
  }
}

final class SecondaryBootTests: XCTestCase {
  /// Firmware-exact secondary startup: the start call answers before the
  /// CPU has executed one kernel instruction, the CPU is start-pending
  /// until its latency elapses, and arrival is the CPU's own rendezvous
  /// write at the kernel entry, never the firmware answer. Once the
  /// counter passes the start latency the CPU arrives, records itself and
  /// becomes the scheduler's idle context for the rest of the machine's
  /// life, exactly as a hardware secondary does.
  func testSecondaryStartIsAsynchronousAndArrivalIsTheRendezvousWrite() throws {
    typealias Composition = HostedKernelSchedulerComposition<HostedBootSuccessOwner>
    let fixture = HostedBootSuccessOwner.fixture
    let machine = fixture.machine
    XCTAssertTrue(machine.installStartFirmware(HostedCPUStartFirmware(startLatency: 500)))

    let clocks = UnsafePointer(fixture.clockStorage)
    let composition = try XCTUnwrap(Composition(
      threadsPerCPU: 8, timerSlotsPerCPU: 8, features: [.max, .max],
      efficiency: [false, false], clocks: clocks))

    let starts = try XCTUnwrap(machine.run(cpu: 0) { composition.startSecondaryCPUs() })
    XCTAssertEqual(starts, [SecondaryCPUStart(cpu: 1, status: .success)])

    // Asynchrony is exact: the firmware answer came back while the CPU is
    // still on its way, and nothing has recorded an arrival.
    XCTAssertEqual(machine.cpuPowerState(1), .onPending)
    let notYet = composition.awaitSecondaryArrivals(deadline: 999)
    XCTAssertEqual(notYet, SecondaryArrivalEvidence(arrivalOrder: [], missing: [1], expired: true))

    // The start latency elapsing is what brings the CPU to the entry.
    XCTAssertTrue(machine.advanceCounter(by: 500))
    let box = HostedBootEvidenceBox()
    let done = DispatchSemaphore(value: 0)
    let waiter = Thread {
      box.record(composition.awaitSecondaryArrivals(deadline: .max))
      done.signal()
    }
    waiter.start()
    XCTAssertEqual(done.wait(timeout: .now() + 10), .success)
    let evidence = try XCTUnwrap(box.evidence)
    XCTAssertEqual(evidence.arrivalOrder, [1])
    XCTAssertEqual(evidence.missing, [])
    XCTAssertFalse(evidence.expired)
    let entry = try XCTUnwrap(evidence.entries.first)
    XCTAssertEqual(entry.cpu, 1)
    XCTAssertEqual(entry.executionControls, .all)
    XCTAssertTrue(entry.pointerKeysInstalled)
    XCTAssertNotEqual(entry.perCPUBase, 0)
    XCTAssertEqual(entry.perCPUBase % 64, 0)
    XCTAssertEqual(composition.perCPUProcessorNumber(forCPU: 1), 1)
    XCTAssertEqual(machine.cpuPowerState(1), .on)
    XCTAssertEqual(machine.cpuStartCount(cpu: 1), 1)
  }

  /// The boot processor runs the same entry sequence as a firmware-started
  /// secondary before it becomes the boot idle context: keys from the
  /// machine entropy instruction, every execution control and then its own
  /// per-CPU base. Validation stops before `scheduler.idle()`, the point
  /// after which the CPU never returns.
  func testBootCPUEntryInstallsKeysControlsAndPerCPUBaseBeforeIdle() throws {
    typealias Composition = HostedKernelSchedulerComposition<HostedBootNoFirmwareOwner>
    let fixture = HostedBootNoFirmwareOwner.fixture
    let machine = fixture.machine

    let clocks = UnsafePointer(fixture.clockStorage)
    let composition = try XCTUnwrap(Composition(
      threadsPerCPU: 8, timerSlotsPerCPU: 8, features: [.max, .max],
      efficiency: [false, false], clocks: clocks))

    let record = try XCTUnwrap(machine.run(cpu: 0) {
      let entropyBefore = machine.entropyWordCount
      let record = composition.performBootKernelEntry()
      XCTAssertEqual(machine.entropyWordCount, entropyBefore + 8)
      XCTAssertEqual(machine.executionControls, .all)
      XCTAssertNotNil(machine.pointerKeys)
      XCTAssertEqual(UInt64(machine.perCPUBase()), record.perCPUBase)
      return record
    })
    XCTAssertEqual(record.cpu, 0)
    XCTAssertEqual(record.executionControls, .all)
    XCTAssertTrue(record.pointerKeysInstalled)
    XCTAssertNotEqual(record.perCPUBase, 0)
    XCTAssertEqual(record.perCPUBase % 64, 0)
    XCTAssertEqual(composition.perCPUProcessorNumber(forCPU: 0), 0)
  }

  /// A machine without start firmware answers every start with firmware's
  /// own refusal: nothing is expected of the rendezvous, so the arrival
  /// wait has nothing to wait for and cannot expire.
  func testSecondaryStartWithoutFirmwareIsExactRefusal() throws {
    typealias Composition = HostedKernelSchedulerComposition<HostedBootNoFirmwareOwner>
    let fixture = HostedBootNoFirmwareOwner.fixture
    let machine = fixture.machine

    let clocks = UnsafePointer(fixture.clockStorage)
    let composition = try XCTUnwrap(Composition(
      threadsPerCPU: 8, timerSlotsPerCPU: 8, features: [.max, .max],
      efficiency: [false, false], clocks: clocks))

    let starts = try XCTUnwrap(machine.run(cpu: 0) { composition.startSecondaryCPUs() })
    XCTAssertEqual(starts, [SecondaryCPUStart(cpu: 1, status: .notSupported)])
    XCTAssertEqual(machine.cpuPowerState(1), .off)

    let arrivals = composition.awaitSecondaryArrivals(deadline: .max)
    XCTAssertEqual(arrivals, SecondaryArrivalEvidence(arrivalOrder: [], missing: [], expired: false))
  }

  /// A CPU firmware accepted but which never reaches the entry is exact
  /// evidence once the deadline passes: the wait ends expired, the missing
  /// list names the CPU, and the acceptance is never mistaken for an
  /// arrival. The counter is the wait's only clock: it is advanced here
  /// while the boot wait is in progress, as a hardware counter advances
  /// under a spinning boot CPU.
  func testSecondaryThatNeverArrivesIsNamedByTheDeadlineEvidence() throws {
    typealias Composition = HostedKernelSchedulerComposition<HostedBootNeverArrivesOwner>
    let fixture = HostedBootNeverArrivesOwner.fixture
    let machine = fixture.machine
    XCTAssertTrue(machine.installStartFirmware(HostedCPUStartFirmware(startLatency: 0)))
    XCTAssertTrue(machine.setCPUStartFault(.neverArrives, cpu: 1))

    let clocks = UnsafePointer(fixture.clockStorage)
    let composition = try XCTUnwrap(Composition(
      threadsPerCPU: 8, timerSlotsPerCPU: 8, features: [.max, .max],
      efficiency: [false, false], clocks: clocks))

    let starts = try XCTUnwrap(machine.run(cpu: 0) { composition.startSecondaryCPUs() })
    XCTAssertEqual(starts, [SecondaryCPUStart(cpu: 1, status: .success)])
    XCTAssertEqual(machine.cpuPowerState(1), .onPending)

    let box = HostedBootEvidenceBox()
    let done = DispatchSemaphore(value: 0)
    let waiter = Thread {
      box.record(composition.awaitSecondaryArrivals(deadline: 2_000))
      done.signal()
    }
    waiter.start()
    XCTAssertTrue(machine.advanceCounter(by: 1_500))
    XCTAssertEqual(done.wait(timeout: .now() + 5), .success)

    XCTAssertEqual(box.evidence, SecondaryArrivalEvidence(
      arrivalOrder: [], missing: [1], expired: true))
  }

  /// The composition pins the machine wake-alarm multiplex in the same boot
  /// operation that composes the scheduler: it targets this machine's
  /// processors, no wake is registered before the first idle entry, and a
  /// registration/withdrawal round trip through the vendored object keeps
  /// the exact earliest-wake evidence without boot wiring anything else.
  func testCompositionVendsTheMachineWakeAlarmMultiplex() throws {
    typealias Composition = HostedKernelSchedulerComposition<HostedBootNoFirmwareOwner>
    let fixture = HostedBootNoFirmwareOwner.fixture
    let machine = fixture.machine

    let clocks = UnsafePointer(fixture.clockStorage)
    let composition = try XCTUnwrap(Composition(
      threadsPerCPU: 8, timerSlotsPerCPU: 8, features: [.max, .max],
      efficiency: [false, false], clocks: clocks))

    let alarm = composition.idleWakeAlarm
    XCTAssertTrue(alarm.machine === machine)
    XCTAssertEqual(alarm.cpuCount, machine.cpuCount)
    XCTAssertNil(alarm.earliestWake(), "vending the alarm programs nothing")

    let deadline = machine.counter() + 5_000
    XCTAssertTrue(alarm.enteringIdle(on: 1, wakeAt: deadline))
    let earliest = try XCTUnwrap(alarm.earliestWake())
    XCTAssertEqual(earliest.cpu, 1)
    XCTAssertEqual(earliest.deadline, deadline)

    alarm.leftIdle(on: 1)
    XCTAssertNil(alarm.earliestWake())
  }
}
