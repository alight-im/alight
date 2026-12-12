import TarwinCallKernel
import TarwinChannelCalls
import TarwinDiagnosticsKernel
import TarwinIPC
import TarwinIPCChannels
import TarwinIoCompletion
import TarwinKernelCalls
import TarwinLaunchKernel
import TarwinObject
import TarwinObjectCalls
import TarwinSched
import TarwinStreamKernel
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import TarwinTime
import TarwinTimeKernel
import TarwinWaitDonation
import TarwinWorkIntervalKernel
import XCTest

private struct DonationTestCopy: UserCopyPrimitive {
  func loadUserByte(from address: UInt64) -> UInt8? { nil }
  func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool { false }
  func loadUserWord(from address: UInt64) -> UInt64? { nil }
  func storeUserWord(_ value: UInt64, to address: UInt64) -> Bool { false }
  func loadUserBytes(from address: UInt64, into destination: UnsafeMutableRawBufferPointer) -> Bool {
    false
  }
  func storeUserBytes(_ source: UnsafeRawBufferPointer, to address: UInt64) -> Bool { false }
}

private struct DonationTestWord: PinnedWaitWord {
  var physical: WaitAddress { WaitAddress(frame: 0, offset: 0) }
  func load() -> UInt64? { nil }
}

/// A donation graph in genuinely pinned test storage, matching the lifetime
/// contract of the production composition rather than borrowing a temporary
/// address of a stored property.
private final class PinnedDonation {
  let value: UnsafeMutablePointer<WaitDonation>
  private let state: UnsafeMutablePointer<WaitDonationState>
  private let frees: [() -> Void]

  init?(threads: Int) {
    var frees: [() -> Void] = []
    func buffer<T: ~Copyable>(_ count: Int, _ make: () -> T) -> UnsafeMutableBufferPointer<T> {
      let memory = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
      for index in 0..<count { (memory.baseAddress! + index).initialize(to: make()) }
      frees.append { memory.deallocate() }
      return memory
    }
    var index = 1
    while index < threads { index <<= 1 }
    state = UnsafeMutablePointer<WaitDonationState>.allocate(capacity: 1)
    value = UnsafeMutablePointer<WaitDonation>.allocate(capacity: 1)
    guard let donation = WaitDonation(
      state: state,
      edges: buffer(threads) { WaitPropagationSlot() },
      waiterIndex: buffer(index) { -1 },
      ownerIndex: buffer(index) { -1 },
      threads: buffer(threads) { UInt64(0) })
    else {
      state.deallocate()
      value.deallocate()
      for free in frees { free() }
      return nil
    }
    value.initialize(to: donation)
    self.frees = frees
  }

  deinit {
    value.deinitialize(count: 1)
    value.deallocate()
    state.deinitialize(count: 1)
    state.deallocate()
    for free in frees { free() }
  }
}

private class RecordingCallMachine: CallMachine {
  typealias Copy = DonationTestCopy
  typealias Word = DonationTestWord

  var scheduled: [AddressChange] = []
  var deadlines: [UInt64] = []
  var forwardedDestroy = 0
  var applyResult: ThreadApplyResult = .unsupported
  var applySideEffect: (() -> Void)?

  var copy: DonationTestCopy { DonationTestCopy() }
  var userRange: Range<UInt64> { 0x1000..<0x0000_7fff_ffff_0000 }
  var cpuSlot: Int { 0 }
  var threadSlot: Int { 3 }

  func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (DonationTestWord) -> R) -> R? {
    nil
  }
  func critical<R>(_ body: () -> R) -> R { body() }
  func monotonic() -> UInt64 { 0 }
  func liveOwner32(encodedWord: UInt32) -> UInt64 { UInt64(encodedWord & 0x7fff_ffff) }
  func schedule(_ event: AddressChange, deadline: UInt64) {
    scheduled.append(event)
    deadlines.append(deadline)
  }
  func park(_ ticket: SleepTicket) -> WaitEnd { .woken }
  func destroy(_ header: UnsafePointer<ObjectHeader>) { forwardedDestroy += 1 }
  func objectInfo(
    _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
    bytesAvailable: UInt64
  ) -> ObjectInfoOutcome { .unsupported }
  func lastHandleClosed(koid: UInt64, kind: UInt32) {}
  func invalidated(process: UInt64, name: UInt64) {}
  func signalsChanged(_ object: UnsafePointer<ObjectHeader>) {}
  func kick(process: UnsafeMutablePointer<ProcessCallState>) {}
  func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
  func exitCurrentThread(code: Int64) {}
  func terminated(process: UnsafeMutablePointer<ProcessCallState>) {}
  func prepareThread(
    _ thread: UnsafePointer<ObjectHeader>, launch: ThreadLaunch,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadPreparation { .invalidArgument }
  func discardThread(_ thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
  func started(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
  func apply(
    _ policy: ThreadPolicy, toThread thread: UInt64,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadApplyResult {
    applySideEffect?()
    return applyResult
  }
}

private class RecordingThreadControlMachine: RecordingCallMachine, ThreadControlMachine {
  var yields = 0
  var pointer: UInt64 = 99
  var assignedPointers: [UInt64] = []

  func yield() { yields += 1 }
  var threadPointer: UInt64 { pointer }
  func setThreadPointer(_ value: UInt64) {
    pointer = value
    assignedPointers.append(value)
  }
}

/// One base with every provider refinement the adapter must preserve. Most
/// requirements are recorded rather than given fixture behavior; the generic
/// constraint in the test below is what proves the conditional conformances
/// remain visible through the wrapper.
private class RecordingProviderMachine: RecordingThreadControlMachine,
  CrashReporterMachine, PresenceCallMachine, ProcessLaunchMachine, SystemInfoMachine,
  TaskUsageMachine, ThreadSpawnMachine, DebugBreakMachine, MemoryErrorMachine
{
  var crashPermissionCalls = 0
  var presenceCalls = 0
  var usageCalls = 0
  var reservedThreads: [UInt64] = []
  var releasedThreads: [UInt64] = []
  var callerStateCalls = 0

  func permitsCrashReporter(of process: UnsafeMutablePointer<ProcessCallState>) -> Bool {
    crashPermissionCalls += 1
    return true
  }

  func offerException(
    _ message: borrowing ExceptionMessage, exchange: UInt64, lane: ExceptionDestination,
    to handler: UnsafePointer<ObjectHeader>
  ) -> Bool { true }
  func recordCrash(_ message: borrowing ExceptionMessage) {}
  func recordCrash(
    _ message: borrowing ExceptionMessage,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) {}
  func sendCrashReport(
    _ message: borrowing ExceptionMessage, to reporter: UnsafePointer<ObjectHeader>
  ) -> Bool { true }

  func forwardPresence(_ request: PresenceForward, words: UnsafeBufferPointer<UInt64>)
    -> PresenceOutcome
  {
    presenceCalls += 1
    return .submitted
  }

  func prepareProcess(
    executable: UnsafePointer<ObjectHeader>, identity: ProcessIdentity, stackSize: UInt64
  ) -> ProcessPreparation { .outOfMemory }
  func discardProcess(_ image: ProcessImage) {}

  var systemInfo: PublishedSystemInfo { fatalError("the conformance test does not read the page") }

  func usage(ofProcess process: UnsafeMutablePointer<ProcessCallState>) -> ProcessUsage {
    usageCalls += 1
    return ProcessUsage(startTime: 1, cpuTime: 2, residentBytes: 3, mappedBytes: 4)
  }
  func cpuTime(
    ofThread thread: UnsafePointer<ObjectHeader>,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> UInt64 { 5 }
  func cpuTime(ofJob job: UnsafePointer<ObjectHeader>) -> UInt64 { 6 }

  var pageBytes: UInt64 { 4096 }
  var defaultStackBytes: UInt64 { 65_536 }
  func reserveThreadRegion(
    for thread: UInt64, guardBytes: UInt64, stackBytes: UInt64, controlBytes: UInt64,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadRegion {
    reservedThreads.append(thread)
    return .reserved(base: 0x5000)
  }
  func releaseThreadRegion(
    for thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>
  ) {
    releasedThreads.append(thread)
  }

  func withCallerState(
    _ body: (
      _ address: UInt64, _ registers: UnsafeBufferPointer<UInt64>,
      _ backtrace: UnsafeBufferPointer<UInt64>
    ) -> Void
  ) {
    callerStateCalls += 1
  }

  func recordMemoryErrorCrash(
    _ evidence: borrowing MemoryErrorCrashEvidence,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) {}
  func sendMemoryErrorReport(
    _ evidence: borrowing MemoryErrorCrashEvidence,
    to reporter: UnsafePointer<ObjectHeader>
  ) -> Bool { true }
}

private func requireProviderMachineRefinements<Machine>(
  _ machine: Machine
) where Machine: CrashReporterMachine, Machine: PresenceCallMachine, Machine: ProcessLaunchMachine,
  Machine: SystemInfoMachine, Machine: TaskUsageMachine, Machine: ThreadSpawnMachine,
  Machine: DebugBreakMachine, Machine: MemoryErrorMachine
{}

final class DonationCallMachineTests: XCTestCase {
  /// The adapter is the production join, not merely a second manual call:
  /// arming and finishing a real wait-table sleeper produces one scheduler
  /// event while the owner receives and then loses exactly the waiter's loan.
  func testAdapterPublishesDonationAndSchedulerStateAsOneEdge() {
    let rig = Rig(threads: 8)
    let cpu = OneCPU()
    cpu.add(1, SchedClass.background, runnable: false)
    cpu.add(2, SchedClass.normal)
    cpu.add(3, SchedClass.interactive, runnable: false)
    let base = RecordingCallMachine()

    guard let pinned = PinnedDonation(threads: 8) else {
      XCTFail("the donation graph storage could not be initialized")
      return
    }
    let machine = DonationCallMachine(
      base: base, donation: UnsafePointer(pinned.value), scheduler: cpu, waiter: 3)
    let armed = rig.queue.arm(
      slot: 3, key: Rig.word(7), width: 4, expected: 1, deadline: 4321, owner: 1,
      load: { 1 }, now: { 0 },
      change: { machine.schedule($0, deadline: 4321) })
    guard case .blocked(let ticket) = armed else {
      XCTFail("the wait was not queued: \(armed)")
      return
    }
    XCTAssertEqual(cpu.lent[1], SchedClass.interactive)
    XCTAssertEqual(base.scheduled.count, 1)
    XCTAssertEqual(base.deadlines, [4321])
    guard case .block(let blockedTicket, key: let key, owner: let owner) = base.scheduled[0]
    else {
      XCTFail("the base machine did not receive the block edge")
      return
    }
    XCTAssertEqual(blockedTicket, ticket)
    XCTAssertEqual(key, Rig.word(7))
    XCTAssertEqual(owner, 1)

    XCTAssertTrue(
      rig.queue.finish(ticket, reason: .cancelled) {
        machine.schedule($0, deadline: 4321)
      })
    XCTAssertNil(cpu.lent[1])
    XCTAssertEqual(base.scheduled.count, 2)
    guard case .ready(_, from: let readyKey, owner: let readyOwner, reason: let reason) =
      base.scheduled[1]
    else {
      XCTFail("the base machine did not receive the completion edge")
      return
    }
    XCTAssertEqual(readyKey, Rig.word(7))
    XCTAssertEqual(readyOwner, 1)
    XCTAssertEqual(reason, .cancelled)
  }

  /// A moved PI waiter retargets its loan inside the adapter's single
  /// forwarding edge, exactly as the wait table's requeue publication requires.
  func testAdapterRetargetsDonationOnRequeueBeforeForwarding() {
    let rig = Rig(threads: 8)
    let cpu = OneCPU()
    cpu.add(1, SchedClass.background, runnable: false)
    cpu.add(4, SchedClass.background, runnable: false)
    cpu.add(3, SchedClass.interactive, runnable: false)
    let base = RecordingCallMachine()

    guard let pinned = PinnedDonation(threads: 8) else {
      XCTFail("the donation graph storage could not be initialized")
      return
    }
    let machine = DonationCallMachine(
      base: base, donation: UnsafePointer(pinned.value), scheduler: cpu, waiter: 3)
    let armed = rig.queue.arm(
      slot: 3, key: Rig.word(7), width: 4, expected: 1, deadline: 99, owner: 1,
      load: { 1 }, now: { 0 },
      change: { machine.schedule($0, deadline: 99) })
    guard case .blocked = armed else {
      XCTFail("the wait was not queued: \(armed)")
      return
    }
    let moved = rig.queue.requeue(
      from: Rig.word(7), wake: 0, to: Rig.word(9), move: 1, newOwner: { 4 },
      change: { machine.schedule($0, deadline: 99) })
    XCTAssertEqual(moved?.moved, 1)
    XCTAssertNil(cpu.lent[1])
    XCTAssertEqual(cpu.lent[4], SchedClass.interactive)
    XCTAssertEqual(base.scheduled.count, 2)
    guard case .move(_, from: let from, to: let target, oldOwner: let old, newOwner: let new) =
      base.scheduled[1]
    else {
      XCTFail("the base machine did not receive the move edge")
      return
    }
    XCTAssertEqual(from, Rig.word(7))
    XCTAssertEqual(target, Rig.word(9))
    XCTAssertEqual(old, 1)
    XCTAssertEqual(new, 4)
  }

  /// A class replacement committed by the base scheduler reclassifies the
  /// donor while its wait edge is active. A scheduler refusal performs no
  /// donation mutation: a speculatively lowered or raised loan would otherwise
  /// contradict the class the thread still owns.
  func testCommittedPolicyReplacementReclassifiesAnActiveDonation() {
    let rig = Rig(threads: 8)
    let cpu = OneCPU()
    cpu.add(1, SchedClass.background, runnable: false)
    cpu.add(3, SchedClass.interactive, runnable: false)
    let base = RecordingCallMachine()
    base.applyResult = .ok
    base.applySideEffect = { cpu.classes[3] = SchedClass.utility }

    guard let pinned = PinnedDonation(threads: 8) else {
      XCTFail("the donation graph storage could not be initialized")
      return
    }
    let machine = DonationCallMachine(
      base: base, donation: UnsafePointer(pinned.value), scheduler: cpu, waiter: 3)
    let armed = rig.queue.arm(
      slot: 3, key: Rig.word(7), width: 4, expected: 1, deadline: 99, owner: 1,
      load: { 1 }, now: { 0 },
      change: { machine.schedule($0, deadline: 99) })
    guard case .blocked = armed else {
      XCTFail("the wait was not queued: \(armed)")
      return
    }
    XCTAssertEqual(cpu.lent[1], SchedClass.interactive)

    let process = UnsafeMutablePointer<ProcessCallState>.allocate(capacity: 1)
    defer { process.deallocate() }
    XCTAssertEqual(
      machine.apply(.qos(SchedClass.utility), toThread: 3, of: process), .ok)
    XCTAssertEqual(cpu.lent[1], SchedClass.utility)

    base.applyResult = .unsupported
    base.applySideEffect = nil
    XCTAssertEqual(
      machine.apply(.qos(SchedClass.interactive), toThread: 3, of: process), .unsupported)
    XCTAssertEqual(cpu.lent[1], SchedClass.utility)
  }

  /// The conditional refinement is not erased by the adapter: a base with
  /// thread-control requirements remains usable as a thread-control machine.
  func testThreadControlMachineRequirementsAreForwardedWhenBaseHasThem() {
    let cpu = OneCPU()
    let base = RecordingThreadControlMachine()
    guard let pinned = PinnedDonation(threads: 8) else {
      XCTFail("the donation graph storage could not be initialized")
      return
    }
    let machine = DonationCallMachine(
      base: base, donation: UnsafePointer(pinned.value), scheduler: cpu, waiter: 3)
    machine.yield()
    XCTAssertEqual(base.yields, 1)
    XCTAssertEqual(machine.threadPointer, 99)
    machine.setThreadPointer(123)
    XCTAssertEqual(base.assignedPointers, [123])
    XCTAssertEqual(machine.threadPointer, 123)
  }

  /// Provider refinements are part of the machine contract a production
  /// composition relies on. The wrapper must expose them when its base does;
  /// the generic constraint is a compile-time proof, and the simple methods
  /// below prove the forwarding is exact rather than a stub.
  func testProviderMachineRefinementsSurviveComposition() {
    let cpu = OneCPU()
    let base = RecordingProviderMachine()
    guard let pinned = PinnedDonation(threads: 8) else {
      XCTFail("the donation graph storage could not be initialized")
      return
    }
    let machine = DonationCallMachine(
      base: base, donation: UnsafePointer(pinned.value), scheduler: cpu, waiter: 3)
    requireProviderMachineRefinements(machine)

    let process = UnsafeMutablePointer<ProcessCallState>.allocate(capacity: 1)
    defer { process.deallocate() }
    XCTAssertTrue(machine.permitsCrashReporter(of: process))
    XCTAssertEqual(base.crashPermissionCalls, 1)

    let request = PresenceForward(number: 1, process: 2, appId: 3)
    let outcome = machine.forwardPresence(request, words: UnsafeBufferPointer(start: nil, count: 0))
    guard case .submitted = outcome else {
      XCTFail("presence forwarding changed the outcome")
      return
    }
    XCTAssertEqual(base.presenceCalls, 1)

    XCTAssertEqual(
      machine.usage(ofProcess: process),
      ProcessUsage(startTime: 1, cpuTime: 2, residentBytes: 3, mappedBytes: 4))
    XCTAssertEqual(machine.pageBytes, 4096)
    XCTAssertEqual(machine.defaultStackBytes, 65_536)
    XCTAssertEqual(
      machine.reserveThreadRegion(
        for: 8, guardBytes: 4096, stackBytes: 65_536, controlBytes: 4096, of: process),
      .reserved(base: 0x5000))
    machine.releaseThreadRegion(for: 8, of: process)
    XCTAssertEqual(base.reservedThreads, [8])
    XCTAssertEqual(base.releasedThreads, [8])

    machine.withCallerState { _, _, _ in }
    XCTAssertEqual(base.callerStateCalls, 1)
  }

  func testEveryUnrelatedMachineRequirementIsForwardedUnchanged() {
    let cpu = OneCPU()
    let base = RecordingCallMachine()
    guard let pinned = PinnedDonation(threads: 8) else {
      XCTFail("the donation graph storage could not be initialized")
      return
    }
    let machine = DonationCallMachine(
      base: base, donation: UnsafePointer(pinned.value), scheduler: cpu, waiter: 3)
    XCTAssertEqual(machine.userRange, base.userRange)
    XCTAssertEqual(machine.cpuSlot, base.cpuSlot)
    XCTAssertEqual(machine.threadSlot, base.threadSlot)
    XCTAssertEqual(machine.monotonic(), 0)
    XCTAssertEqual(machine.liveOwner32(encodedWord: 42), 42)
    XCTAssertEqual(machine.critical { 77 }, 77)
  }

  /// The refinements owned by the syscall layer's composition packages
  /// survive the adapter exactly as the provider refinements do: the generic
  /// constraint is the compile-time proof and each recording method shows
  /// the witness reaches the base machine rather than a stub.
  func testCompositionMachineRefinementsSurviveComposition() {
    let cpu = OneCPU()
    let base = RecordingCompositionMachine()
    guard let pinned = PinnedDonation(threads: 8) else {
      XCTFail("the donation graph storage could not be initialized")
      return
    }
    let machine = DonationCallMachine(
      base: base, donation: UnsafePointer(pinned.value), scheduler: cpu, waiter: 3)
    requireCompositionMachineRefinements(machine)

    XCTAssertTrue(machine.callerMayTrace)
    machine.wakeLogReader()
    machine.wakeTraceReader()
    XCTAssertEqual(base.callerMayTraceReads, 1)
    XCTAssertEqual(base.logReaderWakes, 1)
    XCTAssertEqual(base.traceReaderWakes, 1)
    XCTAssertEqual(machine.crashReports, base.crashReports)
    machine.wakeCrashReportReader()
    machine.persistCrashReportStore()
    XCTAssertEqual(base.crashReportPointerReads, 2)
    XCTAssertEqual(base.crashReportReaderWakes, 1)
    XCTAssertEqual(base.crashReportPersists, 1)

    XCTAssertEqual(machine.clockCounter(), 12_345)
    XCTAssertEqual(machine.cpuTimeOfCurrentThread(), 678)
    XCTAssertEqual(base.counterReads, 1)
    XCTAssertEqual(base.currentThreadTimeReads, 1)
    guard let clocks = SystemClocks(frequency: 1_000_000_000, counter: 0) else {
      XCTFail("the test clock shape is valid")
      return
    }
    machine.clocksChanged(clocks, counter: 5)
    XCTAssertEqual(base.clockChangeNotices, 1)

    XCTAssertEqual(machine.withScheduler { 41 }, 41)
    XCTAssertEqual(base.schedulerCriticals, 1)
    XCTAssertTrue(machine.isScheduled(thread: 7))
    XCTAssertFalse(machine.isScheduled(thread: 8))
    XCTAssertEqual(base.scheduledLookups, [7, 8])
    machine.memberLeft(thread: 9, now: 10)
    XCTAssertEqual(base.memberDepartures, [9])

    let memberStorage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 4)
    memberStorage.initialize(repeating: 0)
    defer { memberStorage.deallocate() }
    guard let interval = WorkInterval(
      owner: 1, referenceCapacity: 1000, members: memberStorage)
    else {
      XCTFail("the test interval shape is valid")
      return
    }
    machine.intervalChanged(interval, now: 11)
    XCTAssertEqual(base.intervalChangeNotices, 1)

    let process = UnsafeMutablePointer<ProcessCallState>.allocate(capacity: 1)
    defer { process.deallocate() }
    XCTAssertTrue(machine.permitsLaunch(of: process))
    XCTAssertEqual(base.launchPermissionCalls, 1)
    machine.launchRequested()
    XCTAssertEqual(base.launchNotices, 1)

    let header = UnsafePointer<ObjectHeader>(bitPattern: 0x1000)!
    XCTAssertTrue(machine.streamBuffer(header, bytes: 4096))
    XCTAssertFalse(machine.streamBuffer(header, bytes: 131_072))
    XCTAssertEqual(base.streamBufferQueries, [4096, 131_072])
    let outcome = machine.forwardStream(
      number: 3, words: UnsafeBufferPointer(start: nil, count: 0), process: 4, stream: 5, port: 6)
    guard case .submitted = outcome else {
      XCTFail("stream forwarding changed the outcome")
      return
    }
    XCTAssertEqual(base.streamForwards, [3])

    XCTAssertNil(machine.withExceptionChannel(header) { _, _, _ in 1 })
    XCTAssertEqual(base.channelOffers, 1)
    XCTAssertEqual(machine.exceptionScratch.count, 0)
  }

  /// The launch and stream refinements both name the composition's ports
  /// through one `ports()` witness of the base machine; each protocol's own
  /// view of the wrapped machine reaches exactly that owner.
  func testLaunchAndStreamPortsAreTheBasePortsThroughEachProtocol() {
    let cpu = OneCPU()
    let base = RecordingCompositionMachine()
    guard let pinned = PinnedDonation(threads: 8) else {
      XCTFail("the donation graph storage could not be initialized")
      return
    }
    let machine = DonationCallMachine(
      base: base, donation: UnsafePointer(pinned.value), scheduler: cpu, waiter: 3)
    XCTAssertTrue(launchPortsOf(machine) === base.stubPorts)
    XCTAssertTrue(streamPortsOf(machine) === base.stubPorts)
    XCTAssertEqual(base.portsReads, 2)
  }
}

/// The smallest ports owner the launch and stream refinements can name.
private final class StubPorts: IoPorts {
  var retained: [UInt64] = []
  var released: [UInt64] = []
  func retainPort(_ port: UInt64) -> Bool {
    retained.append(port)
    return true
  }
  func withLockedPort(_ port: UInt64, _ visit: (inout CompletionPort) -> Void) {}
  func wakePort(_ port: UInt64, count: Int) {}
  func releasePort(_ port: UInt64) {
    released.append(port)
  }
}

/// One base with the remaining syscall-layer refinements the adapter must
/// preserve: the time, work-interval, launch, stream and exception-channel
/// machine contracts.
private final class RecordingCompositionMachine: RecordingProviderMachine,
  TimeCallMachine, WorkIntervalMachine, LaunchCallMachine, StreamCallMachine,
  ExceptionChannelMachine, DiagnosticsMachine, KernelCrashReportMachine
{
  private let crashReportStorage: UnsafeMutableRawBufferPointer
  private let crashReportCursor: UnsafeMutablePointer<KernelCrashReportCursor>
  private let crashReportSpace: UnsafeMutablePointer<KernelCrashReportSpace>
  let stubPorts = StubPorts()
  var counterReads = 0
  var currentThreadTimeReads = 0
  var clockChangeNotices = 0
  var schedulerCriticals = 0
  var scheduledLookups: [UInt64] = []
  var intervalChangeNotices = 0
  var memberDepartures: [UInt64] = []
  var portsReads = 0
  var launchPermissionCalls = 0
  var launchNotices = 0
  var streamBufferQueries: [UInt64] = []
  var streamForwards: [UInt64] = []
  var channelOffers = 0
  var callerMayTraceReads = 0
  var logReaderWakes = 0
  var traceReaderWakes = 0
  var crashReportReaderWakes = 0
  var crashReportPersists = 0
  var crashReportPointerReads = 0

  override init() {
    let bytes = KernelCrashReportLayout.regionBytes(slots: 2, payloadBytes: 256)!
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 4096)
    let cursor = UnsafeMutablePointer<KernelCrashReportCursor>.allocate(capacity: 1)
    cursor.initialize(to: KernelCrashReportCursor())
    let reportSpace = UnsafeMutablePointer<KernelCrashReportSpace>.allocate(capacity: 1)
    crashReportStorage = storage
    crashReportCursor = cursor
    crashReportSpace = reportSpace
    super.init()
    guard let space = KernelCrashReportSpace(
      storage: storage, slots: 2, payloadBytes: 256, cursor: cursor)
    else {
      fatalError("the test crash-report geometry is valid")
    }
    reportSpace.initialize(to: space)
  }

  deinit {
    crashReportSpace.deinitialize(count: 1)
    crashReportSpace.deallocate()
    crashReportCursor.deinitialize(count: 1)
    crashReportCursor.deallocate()
    crashReportStorage.deallocate()
  }

  func clockCounter() -> UInt64 {
    counterReads += 1
    return 12_345
  }

  func cpuTimeOfCurrentThread() -> UInt64 {
    currentThreadTimeReads += 1
    return 678
  }

  func clocksChanged(_ clocks: SystemClocks, counter: UInt64) {
    clockChangeNotices += 1
  }

  func withScheduler<R>(_ body: () -> R) -> R {
    schedulerCriticals += 1
    return body()
  }

  func isScheduled(thread: UInt64) -> Bool {
    scheduledLookups.append(thread)
    return thread == 7
  }

  func intervalChanged(_ interval: borrowing WorkInterval, now: UInt64) {
    intervalChangeNotices += 1
  }

  func memberLeft(thread: UInt64, now: UInt64) {
    memberDepartures.append(thread)
  }

  func ports() -> StubPorts {
    portsReads += 1
    return stubPorts
  }

  func permitsLaunch(of process: UnsafeMutablePointer<ProcessCallState>) -> Bool {
    launchPermissionCalls += 1
    return true
  }

  func launchRequested() {
    launchNotices += 1
  }

  func streamBuffer(_ memory: UnsafePointer<ObjectHeader>, bytes: UInt64) -> Bool {
    streamBufferQueries.append(bytes)
    return bytes <= 65_536
  }

  func forwardStream(
    number: UInt64, words: UnsafeBufferPointer<UInt64>, process: UInt64, stream: UInt64,
    port: UInt64
  ) -> StreamOutcome {
    streamForwards.append(number)
    return .submitted
  }

  var callerMayTrace: Bool {
    callerMayTraceReads += 1
    return true
  }

  func wakeLogReader() {
    logReaderWakes += 1
  }

  func wakeTraceReader() {
    traceReaderWakes += 1
  }

  var crashReports: UnsafePointer<KernelCrashReportSpace> {
    crashReportPointerReads += 1
    return UnsafePointer(crashReportSpace)
  }

  func wakeCrashReportReader() {
    crashReportReaderWakes += 1
  }

  func persistCrashReportStore() {
    crashReportPersists += 1
  }

  var exceptionScratch: UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(start: nil, count: 0)
  }

  func withExceptionChannel<R>(
    _ handler: UnsafePointer<ObjectHeader>,
    _ body: (inout ChannelPair, inout HandleTable, (UnsafePointer<ObjectHeader>) -> Void) -> R
  ) -> R? {
    channelOffers += 1
    return nil
  }
}

private func requireCompositionMachineRefinements<Machine>(
  _ machine: Machine
) where Machine: TimeCallMachine, Machine: WorkIntervalMachine, Machine: LaunchCallMachine,
  Machine: StreamCallMachine, Machine: ExceptionChannelMachine, Machine: DiagnosticsMachine,
  Machine: KernelCrashReportMachine
{}

private func launchPortsOf<Machine: LaunchCallMachine>(_ machine: Machine) -> Machine.Ports {
  machine.ports()
}

private func streamPortsOf<Machine: StreamCallMachine>(_ machine: Machine) -> Machine.Ports {
  machine.ports()
}
