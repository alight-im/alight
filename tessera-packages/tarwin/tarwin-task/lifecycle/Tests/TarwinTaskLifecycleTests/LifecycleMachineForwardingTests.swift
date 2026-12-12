import TarwinCallKernel
import TarwinIPC
import TarwinIoCompletion
import TarwinKernelCalls
import TarwinLaunchKernel
import TarwinMemoryKernel
import TarwinMM
import TarwinMMVirt
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyscall
import TarwinTaskCore
import XCTest

@testable import TarwinTaskLifecycle

/// Reference-counted witness of the machine edges a lifecycle wrapper must
/// neither intercept nor drop. The base machine is otherwise intentionally
/// inert: these tests measure composition forwarding, not memory or channel
/// behavior owned by lower packages.
private final class ForwardingProbe {
  var memoryTagQueries: [UInt64] = []
  var memoryTaggingActive = true
  var reservedRegions: [(thread: UInt64, guardBytes: UInt64, stackBytes: UInt64, controlBytes: UInt64, process: UInt64)] = []
  var reserveOutcome = ThreadRegion.reserved(base: 0x40_0000)
  var releasedRegions: [(thread: UInt64, process: UInt64)] = []
  var offeredExceptions: [(exchange: UInt64, lane: ExceptionDestination, handler: UInt64, faultingAddress: UInt64)] = []
  var offerOutcome = true
  var crashRecords: [(cause: ExceptionCause, process: UInt64)] = []
  var crashReports: [(handler: UInt64, cause: ExceptionCause)] = []
  var crashReportOutcome = true
  var callerStateCalls = 0
  var callerStateObservations: [(address: UInt64, registerCount: UInt64, backtraceCount: UInt64)] = []
  var callerRegisters: [UInt64] = [0x11, 0x22, 0x33]
  var callerBacktrace: [UInt64] = [0x5100, 0x5200]
  var callerAddress: UInt64 = 0x6f00
  var crashReporterQueries: [UInt64] = []
  var permitsReporter = true
  var memoryErrorRecords: [(thread: UInt64, process: UInt64, page: UInt64)] = []
  var memoryErrorReports: [(handler: UInt64, thread: UInt64, process: UInt64, page: UInt64)] = []
  var memoryErrorReportOutcome = true
  var presenceForwards: [(number: UInt64, process: UInt64, appId: UInt64, words: [UInt64])] = []
  var presenceOutcome = PresenceOutcome.submitted
  var processPreparations: [(executable: UInt64, appId: UInt64, team: UInt64, stackBytes: UInt64)] = []
  var processPreparationOutcome: ProcessPreparation = .notFound
  var discardedProcessMaps: [UInt64] = []
  var portsQueries = 0
  var retainedPorts: [UInt64] = []
  var retainPortOutcome = true
  var launchPermissionQueries: [UInt64] = []
  var launchPermitted = true
  var launchRequestAnnouncements = 0
  var yields = 0
  var threadPointerValue: UInt64 = 0x7100
  var threadPointerWrites: [UInt64] = []
  var usageValue = ProcessUsage(startTime: 91, cpuTime: 92, residentBytes: 93, mappedBytes: 94)
  var usageQueries: [UInt64] = []
  var threadTimeQueries: [(thread: UInt64, process: UInt64)] = []
  var threadTimeValue: UInt64 = 95
  var jobTimeQueries: [UInt64] = []
  var jobTimeValue: UInt64 = 96
  var pressureDeliveries: [(state: MemoryPressureState, koid: UInt64)] = []
  var pressureDeliveryOutcome = true
  var reclamationInterruptionQueries = 0
  var reclamationInterrupted = true
  var accessCollectionCalls = 0
  var accessCollectionOutcome = true
}

/// A copyable port-owner witness whose methods record through the shared
/// probe. The launch machine contract only requires the owner by value; the
/// exact completion-port behavior remains tarwin-device's and tarwin-ipc's.
private struct ForwardingPorts: IoPorts {
  let probe: ForwardingProbe

  mutating func retainPort(_ port: UInt64) -> Bool {
    probe.retainedPorts.append(port)
    return probe.retainPortOutcome
  }

  mutating func withLockedPort(_ port: UInt64, _ visit: (inout CompletionPort) -> Void) {}
  mutating func wakePort(_ port: UInt64, count: Int) {}
  mutating func releasePort(_ port: UInt64) {}
}

private struct ForwardingBaseMachine: MemoryCallMachine, ProcessLaunchMachine, LaunchCallMachine,
  ThreadControlMachine, TaskUsageMachine, ThreadSpawnMachine, ExceptionMachine, DebugBreakMachine,
  CrashReporterMachine, MemoryErrorMachine, SystemInfoMachine, PresenceCallMachine, MemoryPressureHost,
  LifecycleTaskObjectInformationMachine
{
  typealias MemoryLock = AdmissionLock

  let probe: ForwardingProbe
  let publishedSystemInfo: PublishedSystemInfo
  let faultDirector: UnsafePointer<VirtFaultDirector>

  var copy: AdmissionCopy { AdmissionCopy() }
  var userRange: Range<UInt64> { 0x1000..<0x1_0000_0000 }
  var cpuSlot: Int { 0 }
  var threadSlot: Int { 0 }

  func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (AdmissionWaitWord) -> R) -> R? {
    nil
  }
  func critical<R>(_ body: () -> R) -> R { body() }
  func monotonic() -> UInt64 { 0 }
  func liveOwner32(encodedWord: UInt32) -> UInt64 { 0 }
  func schedule(_ event: AddressChange, deadline: UInt64) {}
  func park(_ ticket: SleepTicket) -> WaitEnd { .cancelled }
  func destroy(_ header: UnsafePointer<ObjectHeader>) {}
  func objectInfo(
    _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
    bytesAvailable: UInt64
  ) -> ObjectInfoOutcome { .unsupported }

  func objectInfo(
    _ object: UnsafePointer<ObjectHeader>, request: TaskObjectInformationRequest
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
  ) -> ThreadApplyResult { .unsupported }
  func entitlements(of process: UnsafeMutablePointer<ProcessCallState>) -> UInt64 { 0 }
  func placementEntropy() -> UInt64? { 0 }
  func acquireFileBacking(_ header: UnsafePointer<ObjectHeader>) -> MemoryFileBacking? { nil }
  func releaseFileBacking(_ backing: MemoryFileBacking) {}
  var translations: NoAddressTranslations { NoAddressTranslations() }
  var virtFaultDirector: UnsafePointer<VirtFaultDirector>? { faultDirector }

  func userMemoryTaggingActive(for process: UnsafeMutablePointer<ProcessCallState>) -> Bool {
    unsafe probe.memoryTagQueries.append(process.pointee.koid)
    return probe.memoryTaggingActive
  }

  func addressSpaceReleased(_ storage: AddressSpaceStorage, slot: Int) {}
  func invalidateDeviceTranslations(device: UInt64, pasid: UInt32, base: UInt64, size: UInt64) -> Bool {
    false
  }

  var pageBytes: UInt64 { 4096 }
  var defaultStackBytes: UInt64 { 1 << 20 }

  func reserveThreadRegion(
    for thread: UInt64, guardBytes: UInt64, stackBytes: UInt64, controlBytes: UInt64,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadRegion {
    unsafe probe.reservedRegions.append(
      (thread, guardBytes, stackBytes, controlBytes, process.pointee.koid))
    return probe.reserveOutcome
  }

  func releaseThreadRegion(
    for thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>
  ) {
    unsafe probe.releasedRegions.append((thread, process.pointee.koid))
  }

  func offerException(
    _ message: borrowing TarwinObject.ExceptionMessage, exchange: UInt64, lane: ExceptionDestination,
    to handler: UnsafePointer<ObjectHeader>
  ) -> Bool {
    probe.offeredExceptions.append(
      (exchange, lane, UInt64(UInt(bitPattern: handler)), message.faultingAddress))
    return probe.offerOutcome
  }

  func recordCrash(_ message: borrowing TarwinObject.ExceptionMessage) {
    probe.crashRecords.append((message.cause, 0))
  }

  func recordCrash(
    _ message: borrowing TarwinObject.ExceptionMessage,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) {
    unsafe probe.crashRecords.append((message.cause, process.pointee.koid))
  }

  func sendCrashReport(
    _ message: borrowing TarwinObject.ExceptionMessage, to reporter: UnsafePointer<ObjectHeader>
  ) -> Bool {
    probe.crashReports.append((UInt64(UInt(bitPattern: reporter)), message.cause))
    return probe.crashReportOutcome
  }

  func withCallerState(
    _ body: (
      _ address: UInt64, _ registers: UnsafeBufferPointer<UInt64>,
      _ backtrace: UnsafeBufferPointer<UInt64>
    ) -> Void
  ) {
    probe.callerStateCalls += 1
    probe.callerRegisters.withUnsafeBufferPointer { registers in
      probe.callerBacktrace.withUnsafeBufferPointer { backtrace in
        body(probe.callerAddress, registers, backtrace)
      }
    }
  }

  func permitsCrashReporter(of process: UnsafeMutablePointer<ProcessCallState>) -> Bool {
    unsafe probe.crashReporterQueries.append(process.pointee.koid)
    return probe.permitsReporter
  }

  func recordMemoryErrorCrash(
    _ evidence: borrowing MemoryErrorCrashEvidence,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) {
    unsafe probe.memoryErrorRecords.append(
      (evidence.threadKoid, process.pointee.koid, evidence.retiredPage))
  }

  func sendMemoryErrorReport(
    _ evidence: borrowing MemoryErrorCrashEvidence,
    to reporter: UnsafePointer<ObjectHeader>
  ) -> Bool {
    probe.memoryErrorReports.append(
      (UInt64(UInt(bitPattern: reporter)), evidence.threadKoid, evidence.processKoid,
       evidence.retiredPage))
    return probe.memoryErrorReportOutcome
  }

  var systemInfo: PublishedSystemInfo { publishedSystemInfo }

  func forwardPresence(
    _ request: PresenceForward, words: UnsafeBufferPointer<UInt64>
  ) -> PresenceOutcome {
    unsafe probe.presenceForwards.append(
      (request.number, request.process, request.appId, Array(words)))
    return probe.presenceOutcome
  }

  func prepareProcess(
    executable: UnsafePointer<ObjectHeader>, identity: TarwinObjectCalls.ProcessIdentity, stackSize: UInt64
  ) -> ProcessPreparation {
    probe.processPreparations.append(
      (UInt64(UInt(bitPattern: executable)), identity.appId, identity.team, stackSize))
    return probe.processPreparationOutcome
  }

  func discardProcess(_ image: ProcessImage) {
    probe.discardedProcessMaps.append(image.map)
  }

  func ports() -> ForwardingPorts {
    probe.portsQueries += 1
    return ForwardingPorts(probe: probe)
  }

  func permitsLaunch(of process: UnsafeMutablePointer<ProcessCallState>) -> Bool {
    probe.launchPermissionQueries.append(unsafe process.pointee.koid)
    return probe.launchPermitted
  }

  func launchRequested() {
    probe.launchRequestAnnouncements += 1
  }

  func yield() { probe.yields += 1 }
  var threadPointer: UInt64 { probe.threadPointerValue }
  func setThreadPointer(_ value: UInt64) {
    probe.threadPointerWrites.append(value)
    probe.threadPointerValue = value
  }

  func usage(ofProcess process: UnsafeMutablePointer<ProcessCallState>) -> ProcessUsage {
    probe.usageQueries.append(unsafe process.pointee.koid)
    return probe.usageValue
  }

  func cpuTime(
    ofThread thread: UnsafePointer<ObjectHeader>,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> UInt64 {
    probe.threadTimeQueries.append((unsafe thread.pointee.koid, unsafe process.pointee.koid))
    return probe.threadTimeValue
  }

  func cpuTime(ofJob job: UnsafePointer<ObjectHeader>) -> UInt64 {
    probe.jobTimeQueries.append(unsafe job.pointee.koid)
    return probe.jobTimeValue
  }

  func deliverMemoryPressure(_ state: MemoryPressureState, toProcess koid: UInt64) -> Bool {
    probe.pressureDeliveries.append((state, koid))
    return probe.pressureDeliveryOutcome
  }

  func terminateForMemory(_ koid: UInt64, reason: JetsamReason) -> Bool { false }

  func reclamationWaitInterrupted() -> Bool {
    probe.reclamationInterruptionQueries += 1
    return probe.reclamationInterrupted
  }

  func collectMemoryAccesses() -> Bool {
    probe.accessCollectionCalls += 1
    return probe.accessCollectionOutcome
  }

  func panicOnlySystemCriticalProcessesRemain() -> Never {
    fatalError("probe panic")
  }
}

private func makePublishedSystemInfo(
  page: UnsafeMutableRawBufferPointer
) -> PublishedSystemInfo {
  guard let published = PublishedSystemInfo(
    page: page,
    version: SystemVersionFacts(
      osCalVer: 26_11_01, libTesseraAbi: 1, buildId: 0xfeed, debugImage: false,
      certified: false),
    machine: SystemMachineFacts(
      arch: 0, pageSize: 4096, cpuCount: 8, performanceCpuCount: 4,
      memoryTotal: 1 << 34, cacheLineSize: 128, features: 0x31, model: 0x41),
    kernelVersion: (major: 26, minor: 11, patch: 1),
    device: SystemDeviceFacts(
      deviceClass: 1, dynamicPlatform: 0, formFactor: 2, certified: false, attested: false),
    limits: SystemLimitFacts(
      maxHandles: 1024, maxChannelMessageBytes: 4096, maxChannelHandles: 8,
      maxChannelQueueMessages: 16, maxChannelQueueBytes: 65536, maxPortUserPackets: 8,
      defaultStackSize: 1 << 20, maxPathBytes: 1024, maxNameBytes: 64,
      maxFileSize: 1 << 40, maxMappingBytes: 1 << 38, maxThreads: 256,
      maxProcessesInJob: 64, maxStreamBuffers: 32, maxLogMessageBytes: 1024))
  else { fatalError("published system-info fixture did not fit") }
  return published
}

private typealias ForwardingLifecycleMachine = LifecycleMachine<ForwardingBaseMachine, AdmissionLock>
private typealias ForwardingLifecycleLaunchMachine = LifecycleLaunchTerminationMachine<
  ForwardingBaseMachine, AdmissionLock
>

/// Pinned empty launch queue storage for composition tests. Cancellation and
/// record behavior itself is covered by the launch package; here the queue
/// only proves which machine termination edge ran.
final class EmptyLaunchSpaceFixture {
  let launches: UnsafeMutablePointer<KernelLaunchSpace>
  private var allocations: [UnsafeMutableRawPointer] = []

  init() {
    let pointer = UnsafeMutablePointer<KernelLaunchSpace>.allocate(capacity: 1)
    launches = pointer
    allocations.append(UnsafeMutableRawPointer(pointer))
    let records = UnsafeMutableBufferPointer<LaunchRecord>.allocate(capacity: 1)
    allocations.append(UnsafeMutableRawPointer(records.baseAddress!))
    records.initializeElement(at: 0, to: LaunchRecord())
    let cells = KernelLaunchSpace.handlesPerRequest
    let grants = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: cells)
    allocations.append(UnsafeMutableRawPointer(grants.baseAddress!))
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: cells * 2)
    allocations.append(UnsafeMutableRawPointer(words.baseAddress!))
    pointer.initialize(
      to: KernelLaunchSpace(records: records, grants: grants, words: words, perProcess: 1)!)
  }

  deinit {
    for allocation in allocations { allocation.deallocate() }
  }
}

/// Compile-time proof that composition over a complete machine still satisfies
/// the conditional refinements the kernel task context and exception
/// projection consume. The runtime tests below then prove each edge forwards
/// the base implementation rather than a default or transformed copy.
private func requireComposedMachineRefinements<
  M: ProcessLaunchMachine & LaunchCallMachine & ThreadControlMachine & TaskUsageMachine
    & ThreadSpawnMachine & ExceptionMachine & DebugBreakMachine & CrashReporterMachine
    & MemoryErrorMachine & SystemInfoMachine & PresenceCallMachine & MemoryPressureHost
    & LifecycleTaskObjectInformationMachine
>(_: M.Type) {}

/// The production termination order is launch settlement outside lifecycle
/// teardown, with recursive footprint and jetsam termination retaining that
/// outer machine identity. Naming the complete composed type here keeps every
/// conditional refinement necessary to express it under compile-time proof.
private func requireCompleteLaunchLifecycleComposition<
  M: MemoryCallMachine & LaunchCallMachine & ProcessLaunchMachine & ThreadControlMachine
    & TaskUsageMachine & ThreadSpawnMachine & ExceptionMachine & DebugBreakMachine
    & CrashReporterMachine & MemoryErrorMachine & SystemInfoMachine & PresenceCallMachine
    & MemoryPressureHost & LifecycleTaskObjectInformationMachine
>(_: M.Type) {}

private func withForwardingMachine<Result>(
  probe: ForwardingProbe,
  published: PublishedSystemInfo,
  director: UnsafePointer<VirtFaultDirector>,
  _ body: (
    LifecycleMachine<ForwardingBaseMachine, AdmissionLock>, AdmissionFixture
  ) -> Result
) -> Result {
  let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 1)
  return fixture.withRegistry { registry in
    withUnsafeMutablePointer(to: &registry) { registryPointer in
      let base = ForwardingBaseMachine(
        probe: probe, publishedSystemInfo: published, faultDirector: director)
      let machine = LifecycleMachine(
        base: base, registry: registryPointer, tasks: fixture.tasks)
      return body(machine, fixture)
    }
  }
}

private func reserveThroughWitness<M: ThreadSpawnMachine>(
  _ machine: M, thread: UInt64, process: UnsafeMutablePointer<ProcessCallState>
) -> ThreadRegion {
  unsafe machine.reserveThreadRegion(
    for: thread, guardBytes: 65_536, stackBytes: 1 << 20, controlBytes: 4096,
    of: process)
}

private func offerThroughWitness<M: ExceptionMachine>(
  _ machine: M, message: borrowing TarwinObject.ExceptionMessage,
  handler: UnsafePointer<ObjectHeader>
) -> Bool {
  unsafe machine.offerException(
    message, exchange: 91, lane: .process(processKoid: message.processKoid), to: handler)
}

private func forwardPresenceThroughWitness<M: PresenceCallMachine>(
  _ machine: M, request: PresenceForward, words: UnsafeBufferPointer<UInt64>
) -> PresenceOutcome {
  unsafe machine.forwardPresence(request, words: words)
}

private func copySystemInfoThroughWitness<M: SystemInfoMachine>(
  _ machine: M, topic: UInt32, into output: UnsafeMutableRawBufferPointer
) -> Bool {
  machine.systemInfo.copy(topic: topic, into: output)
}

final class LifecycleMachineForwardingTests: XCTestCase {
  func testMemoryTagDirectionAndThreadSpawnEdgesSurviveLifecycleComposition() {
    requireComposedMachineRefinements(ForwardingLifecycleMachine.self)
    requireCompleteLaunchLifecycleComposition(ForwardingLifecycleLaunchMachine.self)
    _ = LifecycleWorker<AdmissionLock, ForwardingLifecycleLaunchMachine>.self

    let probe = ForwardingProbe()
    let pageBytes = PublishedSystemInfo.byteCount
    let rawPage = UnsafeMutableRawPointer.allocate(byteCount: pageBytes, alignment: 16)
    defer { rawPage.deallocate() }
    let published = makePublishedSystemInfo(
      page: UnsafeMutableRawBufferPointer(start: rawPage, count: pageBytes))
    guard let director = UnsafePointer<VirtFaultDirector>(bitPattern: 0x2_0000) else {
      XCTFail("director fixture pointer was zero")
      return
    }

    withForwardingMachine(probe: probe, published: published, director: director) { machine, fixture in
      let process = fixture.makeProcess()
      XCTAssertTrue(machine.userMemoryTaggingActive(for: process))
      XCTAssertEqual(probe.memoryTagQueries, [process.pointee.koid])
      XCTAssertEqual(
        machine.virtFaultDirector.map { UInt(bitPattern: $0) }, UInt(bitPattern: director))

      let region = reserveThroughWitness(machine, thread: 77, process: process)
      XCTAssertEqual(region, .reserved(base: 0x40_0000))
      XCTAssertEqual(probe.reservedRegions.count, 1)
      XCTAssertEqual(probe.reservedRegions[0].thread, 77)
      XCTAssertEqual(probe.reservedRegions[0].guardBytes, 65_536)
      XCTAssertEqual(probe.reservedRegions[0].process, process.pointee.koid)

      machine.releaseThreadRegion(for: 77, of: process)
      XCTAssertEqual(probe.releasedRegions.count, 1)
      XCTAssertEqual(probe.releasedRegions[0].thread, 77)
      XCTAssertEqual(probe.releasedRegions[0].process, process.pointee.koid)
    }
  }

  func testExceptionDebugCrashAndMemoryErrorEdgesSurviveLifecycleComposition() {
    let probe = ForwardingProbe()
    let pageBytes = PublishedSystemInfo.byteCount
    let rawPage = UnsafeMutableRawPointer.allocate(byteCount: pageBytes, alignment: 16)
    defer { rawPage.deallocate() }
    let published = makePublishedSystemInfo(
      page: UnsafeMutableRawBufferPointer(start: rawPage, count: pageBytes))
    guard let director = UnsafePointer<VirtFaultDirector>(bitPattern: 0x2_0000) else {
      XCTFail("director fixture pointer was zero")
      return
    }

    withForwardingMachine(probe: probe, published: published, director: director) { machine, fixture in
      let process = fixture.makeProcess()
      let header = unsafe process.pointee.header
      var registerWords: [UInt64] = [1, 2, 3]
      var backtraceWords: [UInt64] = [0x7100]
      registerWords.withUnsafeBufferPointer { registers in
        backtraceWords.withUnsafeBufferPointer { backtrace in
          guard let message = TarwinObject.ExceptionMessage(
            cause: .breakpoint, threadKoid: 55, processKoid: process.pointee.koid,
            faultingAddress: 0x8000, registers: registers, backtrace: backtrace)
          else {
            XCTFail("exception fixture was malformed")
            return
          }

          XCTAssertTrue(offerThroughWitness(machine, message: message, handler: header))
          XCTAssertEqual(probe.offeredExceptions.count, 1)
          XCTAssertEqual(probe.offeredExceptions[0].exchange, 91)
          XCTAssertEqual(
            probe.offeredExceptions[0].lane,
            .process(processKoid: process.pointee.koid))
          XCTAssertEqual(probe.offeredExceptions[0].faultingAddress, 0x8000)

          machine.recordCrash(message, of: process)
          XCTAssertEqual(probe.crashRecords.count, 1)
          XCTAssertEqual(probe.crashRecords[0].cause, .breakpoint)
          XCTAssertEqual(probe.crashRecords[0].process, process.pointee.koid)
          XCTAssertTrue(machine.sendCrashReport(message, to: header))
          XCTAssertEqual(probe.crashReports.count, 1)
        }
      }

      machine.withCallerState { address, registers, backtrace in
        probe.callerStateObservations.append(
          (address, UInt64(registers.count), UInt64(backtrace.count)))
      }
      XCTAssertEqual(probe.callerStateCalls, 1)
      XCTAssertEqual(probe.callerStateObservations.count, 1)
      XCTAssertEqual(probe.callerStateObservations[0].address, probe.callerAddress)
      XCTAssertEqual(probe.callerStateObservations[0].registerCount, 3)
      XCTAssertEqual(probe.callerStateObservations[0].backtraceCount, 2)
      XCTAssertTrue(machine.permitsCrashReporter(of: process))
      XCTAssertEqual(probe.crashReporterQueries, [process.pointee.koid])

      let errorRegisters: [UInt64] = [9, 8]
      let errorBacktrace: [UInt64] = []
      errorRegisters.withUnsafeBufferPointer { registers in
        errorBacktrace.withUnsafeBufferPointer { backtrace in
          guard let evidence = MemoryErrorCrashEvidence(
            threadKoid: 56, processKoid: process.pointee.koid, retiredPage: 0x33000,
            registers: registers, backtrace: backtrace)
          else {
            XCTFail("memory-error fixture was malformed")
            return
          }
          machine.recordMemoryErrorCrash(evidence, of: process)
          XCTAssertTrue(machine.sendMemoryErrorReport(evidence, to: header))
        }
      }
      XCTAssertEqual(probe.memoryErrorRecords.count, 1)
      XCTAssertEqual(probe.memoryErrorRecords[0].thread, 56)
      XCTAssertEqual(probe.memoryErrorRecords[0].process, process.pointee.koid)
      XCTAssertEqual(probe.memoryErrorRecords[0].page, 0x33000)
      XCTAssertEqual(probe.memoryErrorReports.count, 1)
      XCTAssertEqual(probe.memoryErrorReports[0].process, process.pointee.koid)
    }
  }

  func testLaunchControlUsageAndPressureEdgesSurviveLifecycleComposition() {
    let probe = ForwardingProbe()
    let pageBytes = PublishedSystemInfo.byteCount
    let rawPage = UnsafeMutableRawPointer.allocate(byteCount: pageBytes, alignment: 16)
    defer { rawPage.deallocate() }
    let published = makePublishedSystemInfo(
      page: UnsafeMutableRawBufferPointer(start: rawPage, count: pageBytes))
    guard let director = UnsafePointer<VirtFaultDirector>(bitPattern: 0x2_0000) else {
      XCTFail("director fixture pointer was zero")
      return
    }

    withForwardingMachine(probe: probe, published: published, director: director) { machine, fixture in
      let process = fixture.makeProcess()
      let header = unsafe process.pointee.header

      machine.yield()
      XCTAssertEqual(probe.yields, 1)
      XCTAssertEqual(machine.threadPointer, 0x7100)
      machine.setThreadPointer(0x7200)
      XCTAssertEqual(probe.threadPointerWrites, [0x7200])
      XCTAssertEqual(machine.threadPointer, 0x7200)

      let identity = TarwinObjectCalls.ProcessIdentity(appId: 81, team: 82, signingSource: 3, isMain: true)
      switch unsafe machine.prepareProcess(executable: header, identity: identity, stackSize: 65_536) {
      case .notFound: break
      default: XCTFail("probe preparation outcome did not survive composition")
      }
      XCTAssertEqual(probe.processPreparations.count, 1)
      XCTAssertEqual(probe.processPreparations[0].executable, UInt64(UInt(bitPattern: header)))
      XCTAssertEqual(probe.processPreparations[0].appId, 81)
      XCTAssertEqual(probe.processPreparations[0].team, 82)
      XCTAssertEqual(probe.processPreparations[0].stackBytes, 65_536)

      var ports = machine.ports()
      XCTAssertTrue(ports.retainPort(61))
      XCTAssertEqual(probe.portsQueries, 1)
      XCTAssertEqual(probe.retainedPorts, [61])
      XCTAssertTrue(machine.permitsLaunch(of: process))
      XCTAssertEqual(probe.launchPermissionQueries, [process.pointee.koid])
      machine.launchRequested()
      XCTAssertEqual(probe.launchRequestAnnouncements, 1)

      XCTAssertEqual(machine.usage(ofProcess: process), probe.usageValue)
      XCTAssertEqual(probe.usageQueries, [process.pointee.koid])
      XCTAssertEqual(machine.cpuTime(ofThread: header, of: process), 95)
      XCTAssertEqual(probe.threadTimeQueries.count, 1)
      XCTAssertEqual(probe.threadTimeQueries[0].process, process.pointee.koid)
      XCTAssertEqual(machine.cpuTime(ofJob: header), 96)
      XCTAssertEqual(probe.jobTimeQueries.count, 1)

      XCTAssertTrue(machine.deliverMemoryPressure(.warning, toProcess: process.pointee.koid))
      XCTAssertEqual(probe.pressureDeliveries.count, 1)
      XCTAssertEqual(probe.pressureDeliveries[0].state, .warning)
      XCTAssertEqual(probe.pressureDeliveries[0].koid, process.pointee.koid)
      XCTAssertTrue(machine.reclamationWaitInterrupted())
      XCTAssertEqual(probe.reclamationInterruptionQueries, 1)
      XCTAssertTrue(machine.collectMemoryAccesses())
      XCTAssertEqual(probe.accessCollectionCalls, 1)
    }
  }

  func testPresenceAndSystemInfoEdgesSurviveLifecycleComposition() {
    let probe = ForwardingProbe()
    let pageBytes = PublishedSystemInfo.byteCount
    let rawPage = UnsafeMutableRawPointer.allocate(byteCount: pageBytes, alignment: 16)
    defer { rawPage.deallocate() }
    let published = makePublishedSystemInfo(
      page: UnsafeMutableRawBufferPointer(start: rawPage, count: pageBytes))
    guard let director = UnsafePointer<VirtFaultDirector>(bitPattern: 0x2_0000) else {
      XCTFail("director fixture pointer was zero")
      return
    }

    withForwardingMachine(probe: probe, published: published, director: director) { machine, _ in
      var request = PresenceForward(number: 0x1440, process: 71, appId: 72)
      request.port = 73
      let argumentWords: [UInt64] = [1, 2, 3, 4]
      argumentWords.withUnsafeBufferPointer { words in
        let outcome = forwardPresenceThroughWitness(machine, request: request, words: words)
        XCTAssertTrue(outcome == .submitted)
      }
      XCTAssertEqual(probe.presenceForwards.count, 1)
      XCTAssertEqual(probe.presenceForwards[0].number, 0x1440)
      XCTAssertEqual(probe.presenceForwards[0].process, 71)
      XCTAssertEqual(probe.presenceForwards[0].words, [1, 2, 3, 4])

      let topicBytes = Int(systemInfoTopicSize(0))
      var expected = [UInt8](repeating: 0, count: topicBytes)
      var actual = [UInt8](repeating: 0, count: topicBytes)
      expected.withUnsafeMutableBytes { expectedRaw in
        XCTAssertTrue(published.copy(topic: 0, into: expectedRaw))
      }
      actual.withUnsafeMutableBytes { actualRaw in
        XCTAssertTrue(copySystemInfoThroughWitness(machine, topic: 0, into: actualRaw))
      }
      XCTAssertEqual(actual, expected)
    }
  }

  func testOuterLaunchTerminationMachineKeepsRegistryFootprintAccounting() {
    let probe = ForwardingProbe()
    let pageBytes = PublishedSystemInfo.byteCount
    let rawPage = UnsafeMutableRawPointer.allocate(byteCount: pageBytes, alignment: 16)
    defer { rawPage.deallocate() }
    let published = makePublishedSystemInfo(
      page: UnsafeMutableRawBufferPointer(start: rawPage, count: pageBytes))
    guard let director = UnsafePointer<VirtFaultDirector>(bitPattern: 0x2_0000) else {
      XCTFail("director fixture pointer was zero")
      return
    }

    withForwardingMachine(probe: probe, published: published, director: director) { machine, fixture in
      let launchFixture = EmptyLaunchSpaceFixture()
      let outer = LifecycleLaunchTerminationMachine(
        lifecycle: machine, launches: launchFixture.launches)
      let process = fixture.makeProcess()
      guard let standing = fixture.tasks.pointee.standing(of: process) else {
        XCTFail("the created process has no standing")
        return
      }
      let map: UInt64 = 0x5a000
      switch machine.registry.pointee.admit(
        koid: process.pointee.koid, process: process, map: map, standing: standing,
        memoryFootprint: 0, backingFootprint: process.pointee.member.fixedFootprint)
      {
      case .success:
        let application = outer.memoryFootprintChanged(
          slot: 7, addressSpace: map, bytes: 128)
        XCTAssertEqual(application?.memoryBytes, 128)
        XCTAssertEqual(application?.memorySlotMatched, true)
        XCTAssertEqual(application?.jobAccountingApplied, true)
      case .failure(let failure):
        XCTFail("admission failed: \(failure)")
      }
      withExtendedLifetime(launchFixture) {}
    }
  }

  func testOuterLaunchTerminationMachinePublishesLaunchCancellation() {
    let probe = ForwardingProbe()
    let pageBytes = PublishedSystemInfo.byteCount
    let rawPage = UnsafeMutableRawPointer.allocate(byteCount: pageBytes, alignment: 16)
    defer { rawPage.deallocate() }
    let published = makePublishedSystemInfo(
      page: UnsafeMutableRawBufferPointer(start: rawPage, count: pageBytes))
    guard let director = UnsafePointer<VirtFaultDirector>(bitPattern: 0x2_0000) else {
      XCTFail("director fixture pointer was zero")
      return
    }

    withForwardingMachine(probe: probe, published: published, director: director) { machine, fixture in
      let launchFixture = EmptyLaunchSpaceFixture()
      let outer = LifecycleLaunchTerminationMachine(
        lifecycle: machine, launches: launchFixture.launches)
      let process = fixture.makeProcess()
      var ports = outer.ports()
      XCTAssertTrue(ports.retainPort(62))
      XCTAssertEqual(probe.retainedPorts, [62])
      XCTAssertTrue(outer.permitsLaunch(of: process))
      XCTAssertEqual(probe.launchPermissionQueries, [process.pointee.koid])
      outer.launchRequested()
      XCTAssertEqual(probe.launchRequestAnnouncements, 1)

      XCTAssertEqual(process.pointee.launchTermination.load(ordering: .acquiring), 0)
      _ = fixture.tasks.pointee.terminate(
        process, cause: TaskExit(.killed, code: 0), machine: outer)
      XCTAssertEqual(process.pointee.launchTermination.load(ordering: .acquiring), 1)
      withExtendedLifetime(launchFixture) {}
    }
  }
}
