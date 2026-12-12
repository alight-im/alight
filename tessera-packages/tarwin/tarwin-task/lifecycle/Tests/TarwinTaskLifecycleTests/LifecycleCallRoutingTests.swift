import TarwinCallKernel
import TarwinIPC
import TarwinIoCompletion
import TarwinKernelCalls
import TarwinLaunchKernel
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyscall
import TarwinTaskCore
import XCTest

@testable import TarwinTaskLifecycle

private final class LifecycleTaskContext {
  var yields = 0
  var exitedCodes: [Int64] = []
  var crashReporters: [UInt64] = []
  var debuggerAttachedResult = false
  var debuggerBreaks = 0
  var exceptionBinds: [(resource: UInt64, subject: UInt64, channel: UInt64)] = []
  var exceptionUnbinds: [(resource: UInt64, subject: UInt64)] = []
  var exceptionAnswers: [(channel: UInt64, thread: UInt64, exchange: UInt64, response: UInt64)] = []
  var objectInfoCalls:
    [(object: UInt64, topic: UInt32, version: UInt32, address: UInt64, bytesAvailable: UInt64)] = []
  var objectInfoResult: ObjectLookup<ObjectInfoOutcome> = .value(.written(96))
}

extension LifecycleTaskContext: CurrentProcessContext {
  func withCaller<R>(_ body: (inout ProcessExecution, borrowing JobTree) -> R) -> R? { nil }
}

extension LifecycleTaskContext: ExitingProcessContext {
  func withExitingCaller(
    _ body: (inout ProcessExecution, borrowing JobTree, (UInt64) -> Void) -> Bool
  ) -> Bool? { nil }
}

extension LifecycleTaskContext: ProcessControlContext {
  func withProcess<R>(
    named: UInt64, need: UInt64,
    _ body: (inout ProcessExecution, borrowing JobTree, (UInt64) -> Void) -> R
  ) -> ObjectLookup<R> { .invalidHandle }
}

extension LifecycleTaskContext: ProcessCreationContext {
  var userRange: Range<UInt64> { 0..<UInt64.max }
  func readWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool { true }
  func preflight(launch: UInt64, job: UInt64) -> ProcessCreateOutcome? { nil }
  func createProcess(_ request: ProcessCreateRequest) -> ProcessCreateOutcome { .outOfMemory }
  func startProcess(named: UInt64) -> ProcessStartOutcome { .badState }
}

extension LifecycleTaskContext: JobControlContext {
  func withJob<R>(
    named: UInt64, need: UInt64,
    _ body: (JobKey, inout JobTree, inout HandleTable, (ProcessKey) -> Void) -> R
  ) -> ObjectLookup<R> { .invalidHandle }
  func mintJob(ownerJob: UInt64) -> UnsafePointer<ObjectHeader>? { nil }
  func unmint(_ header: UnsafePointer<ObjectHeader>) {}
}

extension LifecycleTaskContext: CurrentThreadContext {
  func withCaller<R>(
    _ body: (inout ProcessExecution, borrowing JobTree, UInt64) -> R
  ) -> R? { nil }
}

extension LifecycleTaskContext: ThreadExitContext {
  func exitCurrentThread(code: Int64) { exitedCodes.append(code) }
}

extension LifecycleTaskContext: CrashReporterContext {
  func registerCrashReporter(named: UInt64) -> CrashReporterLookup {
    crashReporters.append(named)
    return .registered
  }
}

extension LifecycleTaskContext: ThreadCreationContext {
  func createThread(_ launch: ThreadLaunch) -> ThreadCreateOutcome { .badState }
  func startThread(named: UInt64) -> TarwinObjectCalls.ThreadStartOutcome { .badState }
}

extension LifecycleTaskContext: ThreadManagementContext {
  func applyThread(named: UInt64, need: UInt64, operation: ThreadOperation) -> ThreadApplyLookup {
    .invalidHandle
  }
}

extension LifecycleTaskContext: ThreadControlContext {
  func yieldNow() { yields += 1 }
  func sleep(until deadline: UInt64) -> Bool { false }
  func tlsBase() -> UInt64 { 0 }
  func setTlsBase(_ base: UInt64) {}
}

extension LifecycleTaskContext: ThreadSpawnContext {
  func readBytes(from: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool { true }
  func spawn(
    entry: UInt64, argument: UInt64, stackSize: UInt64, guardSize: UInt64,
    qos: UInt32, detached: Bool, name: UnsafeRawBufferPointer
  ) -> ThreadSpawnOutcome { .badState }
}

extension LifecycleTaskContext: DebugCallContext {
  func breakIntoDebugger() { debuggerBreaks += 1 }
  func debuggerAttached() -> Bool { debuggerAttachedResult }
}

extension LifecycleTaskContext: ExceptionControlContext {
  func bindException(resource: UInt64, subject: UInt64, channel: UInt64)
    -> ExceptionControlOutcome
  {
    exceptionBinds.append((resource, subject, channel))
    return .bound
  }

  func unbindException(resource: UInt64, subject: UInt64) -> ExceptionControlOutcome {
    exceptionUnbinds.append((resource, subject))
    return .unbound
  }

  func answerException(
    channel: UInt64, thread: UInt64, exchange: UInt64, response: UInt64
  ) -> ExceptionControlOutcome {
    exceptionAnswers.append((channel, thread, exchange, response))
    return .answered
  }
}

extension LifecycleTaskContext: LifecycleObjectInformationContext {
  func writeBytes(to: UInt64, from: UnsafeRawBufferPointer) -> Bool { true }
  func checkObject(named: UInt64, need: UInt64) -> ObjectLookup<Void> { .value(()) }
  func withObject<R>(
    named: UInt64, need: UInt64, _ body: (UnsafePointer<ObjectHeader>) -> R
  ) -> ObjectLookup<R> { .invalidHandle }
  func objectInfo(
    named: UInt64, topic: UInt32, version: UInt32,
    address: UInt64, bytesAvailable: UInt64
  ) -> ObjectLookup<ObjectInfoOutcome> {
    objectInfoCalls.append((named, topic, version, address, bytesAvailable))
    return objectInfoResult
  }

  func taskObjectInfo(
    request: TaskObjectInformationRequest
  ) -> ObjectLookup<ObjectInfoOutcome> {
    objectInfoCalls.append((
      request.scalar.object, request.scalar.topic, request.scalar.version,
      request.scalar.outputAddress, request.scalar.outputCapacity))
    return objectInfoResult
  }
}

private struct LifecycleThreadObjects: ThreadObjectContext {
  func withThread<R>(
    named: UInt64, need: UInt64, _ body: (UnsafePointer<ObjectHeader>) -> R
  ) -> ObjectLookup<R> { .invalidHandle }
}

private final class LifecycleLaunchContext {
  var preflights: [(executable: UInt64, job: UInt64, port: UInt64)] = []
  var launches = 0
}

extension LifecycleLaunchContext: ProcessLaunchContext {
  var userRange: Range<UInt64> { 0..<UInt64.max }
  func readBytes(from: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool { true }
  func preflight(executable: UInt64, job: UInt64, port: UInt64) -> ProcessLaunchOutcome? {
    preflights.append((executable, job, port))
    return nil
  }
  func launch(
    executable: UInt64, name: UnsafeRawBufferPointer, arguments: UInt64,
    initialEntries: UnsafeRawBufferPointer, initialCount: UInt32, flags: UInt32, job: UInt64,
    stackSize: UInt64, port: UInt64, key: UInt64
  ) -> ProcessLaunchOutcome {
    launches += 1
    return .submitted
  }
}

private struct LaunchRoutingPorts: IoPorts {
  mutating func retainPort(_ port: UInt64) -> Bool { false }
  mutating func withLockedPort(_ port: UInt64, _ visit: (inout CompletionPort) -> Void) {}
  mutating func wakePort(_ port: UInt64, count: Int) {}
  mutating func releasePort(_ port: UInt64) {}
}

/// A minimal launch machine for routing tests. The invalid-resource cases
/// end before scheduling, memory or completion-port behavior is reached; the
/// real object and task spaces remain production storage rather than mocks.
private struct LaunchRoutingMachine: LaunchCallMachine {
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

  func ports() -> LaunchRoutingPorts { LaunchRoutingPorts() }
  func permitsLaunch(of process: UnsafeMutablePointer<ProcessCallState>) -> Bool { true }
  func launchRequested() {}
}

extension LaunchRoutingMachine: LifecycleTaskObjectInformationMachine {}

private final class LaunchServiceRoutingFixture {
  let admission = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 1)
  let launches: UnsafeMutablePointer<KernelLaunchSpace>
  private var allocations: [UnsafeMutableRawPointer] = []

  private func slab<T: ~Copyable>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
    let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
    allocations.append(UnsafeMutableRawPointer(buffer.baseAddress!))
    return buffer
  }

  init() {
    let launchPointer = UnsafeMutablePointer<KernelLaunchSpace>.allocate(capacity: 1)
    launches = launchPointer
    allocations.append(UnsafeMutableRawPointer(launchPointer))
    let records = slab(LaunchRecord.self, 1)
    records.initializeElement(at: 0, to: LaunchRecord())
    let cells = KernelLaunchSpace.handlesPerRequest
    launches.initialize(
      to: KernelLaunchSpace(
        records: records, grants: slab(ObjectGrant.self, cells),
        words: slab(UInt64.self, cells * 2), perProcess: 1)!)
  }

  deinit {
    for allocation in allocations { allocation.deallocate() }
  }
}

final class LifecycleCallRoutingTests: XCTestCase {
  private func makeCalls() -> (
    LifecycleCalls<LifecycleTaskContext, LifecycleThreadObjects, LifecycleLaunchContext>,
    LifecycleTaskContext, LifecycleLaunchContext
  ) {
    let task = LifecycleTaskContext()
    let launch = LifecycleLaunchContext()
    return (
      LifecycleCalls(
        task: task,
        object: LifecycleThreadObjects(),
        launch: launch,
        processDefaultStackSize: 1024 * 1024,
        threadSpawnISA: .aarch64), task, launch)
  }

  func testThreadYieldReachesTheTaskContext() {
    var (calls, task, _) = makeCalls()
    let words: [UInt64] = []
    let result = words.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.threadYield, words: buffer)
    }
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(task.yields, 1)
  }

  func testProcessLaunchIsPartOfTheLifecycleSurface() {
    var (calls, _, launch) = makeCalls()
    let words: [UInt64] = [11, 0, 22, 33]
    let result = words.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.processLaunch, words: buffer)
    }
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(launch.launches, 1)
    XCTAssertEqual(launch.preflights.count, 2)
    XCTAssertEqual(launch.preflights.first?.executable, 11)
    XCTAssertEqual(launch.preflights.first?.port, 22)
  }


  func testEveryLifecycleCallNumberHasExactlyOneRoutedProvider() {
    let (calls, _, _) = makeCalls()
    let numbers: [UInt64] = [
      TarwinCall.crashSetReporter,
      TarwinCall.debugAnswerException, TarwinCall.debugBindException,
      TarwinCall.debugBreak, TarwinCall.debugIsAttached, TarwinCall.debugUnbindException,
      TarwinCall.objectInfo,
      TarwinCall.jobCreate, TarwinCall.jobKill, TarwinCall.jobSetPolicy,
      TarwinCall.jobFreeze, TarwinCall.jobThaw,
      TarwinCall.processCurrent, TarwinCall.processExit, TarwinCall.processKill,
      TarwinCall.processLaunch, TarwinCall.processResume, TarwinCall.processSuspend,
      TarwinCall.processCreate, TarwinCall.processStart,
      TarwinCall.threadCurrent, TarwinCall.threadExit, TarwinCall.threadId,
      TarwinCall.threadKill, TarwinCall.threadSetQos, TarwinCall.threadSetRealtime,
      TarwinCall.threadSetTlsBase, TarwinCall.threadSleep, TarwinCall.threadSpawn,
      TarwinCall.threadTlsBase, TarwinCall.threadYield,
      TarwinCall.threadCreate, TarwinCall.threadStart,
    ]
    for number in numbers {
      XCTAssertNotNil(calls.argumentCount(for: number), "unrouted lifecycle call \(number)")
    }
  }

  func testCrashReporterIsPartOfTheLifecycleSurface() {
    var (calls, task, _) = makeCalls()
    let words: [UInt64] = [77]
    let result = words.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.crashSetReporter, words: buffer)
    }
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(task.crashReporters, [77])
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.crashSetReporter), 1)
  }


  func testDebugCallsArePartOfTheLifecycleSurface() {
    var (calls, task, _) = makeCalls()
    task.debuggerAttachedResult = true
    let noWords: [UInt64] = []
    let attached = noWords.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.debugIsAttached, words: buffer)
    }
    XCTAssertEqual(attached.status, 0)
    XCTAssertEqual(attached.first, 1)

    let breakResult = noWords.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.debugBreak, words: buffer)
    }
    XCTAssertEqual(breakResult.status, 0)
    XCTAssertEqual(task.debuggerBreaks, 1)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.debugBreak), 0)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.debugIsAttached), 0)
  }

  func testExceptionControlCallsReachTheTaskContextExactly() {
    var (calls, task, _) = makeCalls()
    let bindWords: [UInt64] = [7, 41, 99]
    let bound = bindWords.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.debugBindException, words: buffer)
    }
    XCTAssertEqual(bound.status, 0)
    XCTAssertEqual(task.exceptionBinds.count, 1)
    XCTAssertEqual(task.exceptionBinds.first?.resource, 7)
    XCTAssertEqual(task.exceptionBinds.first?.subject, 41)
    XCTAssertEqual(task.exceptionBinds.first?.channel, 99)

    let unbindWords: [UInt64] = [7, 41]
    let unbound = unbindWords.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.debugUnbindException, words: buffer)
    }
    XCTAssertEqual(unbound.status, 0)
    XCTAssertEqual(task.exceptionUnbinds.count, 1)
    XCTAssertEqual(task.exceptionUnbinds.first?.resource, 7)
    XCTAssertEqual(task.exceptionUnbinds.first?.subject, 41)

    let answerWords: [UInt64] = [99, 41, 77, 1]
    let answered = answerWords.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.debugAnswerException, words: buffer)
    }
    XCTAssertEqual(answered.status, 0)
    XCTAssertEqual(task.exceptionAnswers.count, 1)
    XCTAssertEqual(task.exceptionAnswers.first?.channel, 99)
    XCTAssertEqual(task.exceptionAnswers.first?.thread, 41)
    XCTAssertEqual(task.exceptionAnswers.first?.exchange, 77)
    XCTAssertEqual(task.exceptionAnswers.first?.response, 1)

    XCTAssertEqual(calls.argumentCount(for: TarwinCall.debugBindException), 3)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.debugUnbindException), 2)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.debugAnswerException), 4)
  }

  func testMalformedExceptionAnswerDoesNotReachTheTaskContext() {
    var (calls, task, _) = makeCalls()
    let answerWords: [UInt64] = [99, 41, 77, 3]
    let result = answerWords.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.debugAnswerException, words: buffer)
    }
    XCTAssertNotEqual(result.status, 0)
    XCTAssertTrue(task.exceptionAnswers.isEmpty)
  }

  func testUnownedNumberFailsClosedWithoutTouchingContexts() {
    var (calls, task, launch) = makeCalls()
    let words: [UInt64] = [1, 2, 3, 4]
    let result = words.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.memoryCreate, words: buffer)
    }
    XCTAssertNotEqual(result.status, 0)
    XCTAssertEqual(task.yields, 0)
    XCTAssertEqual(launch.launches, 0)
    XCTAssertTrue(launch.preflights.isEmpty)
    XCTAssertTrue(task.crashReporters.isEmpty)
    XCTAssertTrue(task.exceptionBinds.isEmpty)
    XCTAssertTrue(task.exceptionUnbinds.isEmpty)
    XCTAssertTrue(task.exceptionAnswers.isEmpty)
    XCTAssertEqual(task.debuggerBreaks, 0)
    XCTAssertTrue(task.objectInfoCalls.isEmpty)
  }

  func testObjectInfoIsPartOfTheLifecycleSurface() {
    var (calls, task, _) = makeCalls()
    // object, topic, version, output address, output capacity: valid scalar
    // geometry reaches the object owner verbatim, including a foreign topic.
    let words: [UInt64] = [55, 1, 1, 0x8000, 128]
    let result = words.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.objectInfo, words: buffer)
    }
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 96)
    XCTAssertEqual(task.objectInfoCalls.count, 1)
    XCTAssertEqual(task.objectInfoCalls.first?.object, 55)
    XCTAssertEqual(task.objectInfoCalls.first?.topic, 1)
    XCTAssertEqual(task.objectInfoCalls.first?.version, 1)
    XCTAssertEqual(task.objectInfoCalls.first?.address, 0x8000)
    XCTAssertEqual(task.objectInfoCalls.first?.bytesAvailable, 128)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.objectInfo), 5)
  }

  func testKernelCallContextCarriesCanonicalTaskObjectInformationEvidence() {
    let fixture = LaunchServiceRoutingFixture()
    let process = fixture.admission.makeProcess(handleCapacity: 4)
    var context = KernelCallContext(
      space: UnsafePointer(fixture.admission.objectSpace), process: process,
      machine: LaunchRoutingMachine())
    guard case .valid(let scalar) = TaskObjectInformationScalarContract.assess(
      object: 77,
      topicWord: UInt64(TaskObjectInformationTopic.process.rawValue),
      versionWord: 1,
      outputAddress: 0x2000,
      outputCapacity: 96,
      userRange: 0x1000..<0x1_0000_0000),
      case .valid(let request) = scalar.taskRequest()
    else {
      XCTFail("request construction failed")
      return
    }

    let lookup = context.taskObjectInfo(request: request)
    guard case .invalidHandle = lookup else {
      XCTFail("unused handle must remain object-authority evidence")
      return
    }
  }

  func testMalformedObjectInfoGeometryIsRefusedBeforeObjectAuthority() {
    var (calls, task, _) = makeCalls()
    // A nonzero-capacity output whose extent leaves the user range is
    // malformed wire input: the object owner is never consulted.
    let words: [UInt64] = [55, 1, 1, UInt64.max - 8, 128]
    let result = words.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.objectInfo, words: buffer)
    }
    XCTAssertNotEqual(result.status, 0)
    XCTAssertTrue(task.objectInfoCalls.isEmpty)

    // Wrong scalar widths are unowned-width input and likewise cannot reach
    // object authority.
    let short: [UInt64] = [55, 1, 1, 0x8000]
    let shortResult = short.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.objectInfo, words: buffer)
    }
    XCTAssertNotEqual(shortResult.status, 0)
    XCTAssertTrue(task.objectInfoCalls.isEmpty)
  }

  func testObjectInfoOutcomeMappingIsPreservedThroughTheLifecycleSurface() {
    var (calls, task, _) = makeCalls()
    task.objectInfoResult = .value(.bufferTooSmall(96))
    let words: [UInt64] = [55, 1, 1, 0x8000, 16]
    let result = words.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.objectInfo, words: buffer)
    }
    XCTAssertEqual(result.status, syscallStatus(7, 1))
    XCTAssertEqual(result.detail, 96)
    XCTAssertEqual(task.objectInfoCalls.count, 1)

    task.objectInfoResult = .invalidHandle
    let invalid = words.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.objectInfo, words: buffer)
    }
    XCTAssertEqual(invalid.status, syscallStatus(2, 1))
  }

  private func makeLaunchServiceCalls() -> (
    LifecycleLaunchCalls<LifecycleTaskContext, LifecycleThreadObjects, LaunchRoutingMachine>,
    LaunchServiceRoutingFixture
  ) {
    let fixture = LaunchServiceRoutingFixture()
    let process = fixture.admission.makeProcess(handleCapacity: 4)
    let machine = LaunchRoutingMachine()
    let calls = KernelCallContext(
      space: UnsafePointer(fixture.admission.objectSpace), process: process, machine: machine)
    let launch = KernelLaunchContext(
      calls: calls, tasks: fixture.admission.tasks, launches: fixture.launches)
    return (
      LifecycleLaunchCalls(
        task: LifecycleTaskContext(), object: LifecycleThreadObjects(), launch: launch,
        processDefaultStackSize: 1024 * 1024, threadSpawnISA: .aarch64), fixture)
  }

  func testLauncherServiceNumbersArePartOfTheCompleteLifecycleSurface() {
    let (calls, fixture) = makeLaunchServiceCalls()

    XCTAssertEqual(calls.argumentCount(for: TarwinCall.processLaunch), 4)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.launchNext), 3)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.launchComplete), 5)
    let (plain, _, _) = makeCalls()
    XCTAssertNil(plain.argumentCount(for: TarwinCall.launchNext))
    XCTAssertNil(plain.argumentCount(for: TarwinCall.launchComplete))
    withExtendedLifetime(fixture) {}
  }

  func testLaunchNextRejectsAnInvalidResourceHandle() {
    var (calls, fixture) = makeLaunchServiceCalls()
    let invalidResource: UInt64 = 99
    let nextWords: [UInt64] = [
      invalidResource, 0x1000, UInt64(KernelLaunchSpace.maximumRequestBytes),
    ]
    let next = nextWords.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.launchNext, words: buffer)
    }
    XCTAssertEqual(next.status, syscallStatus(2, 1))
    withExtendedLifetime(fixture) {}
  }

  func testLaunchCompleteRejectsAnInvalidResourceHandle() {
    var (calls, fixture) = makeLaunchServiceCalls()
    let invalidResource: UInt64 = 99
    let completeWords: [UInt64] = [invalidResource, 1, 1, 0, 0]
    let complete = completeWords.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.launchComplete, words: buffer)
    }
    XCTAssertEqual(complete.status, syscallStatus(2, 1))
    withExtendedLifetime(fixture) {}
  }

  func testMalformedLaunchNextScalarGeometryIsRefusedBeforeLaunchAuthority() {
    var (calls, fixture) = makeLaunchServiceCalls()
    let invalidResource: UInt64 = 99
    XCTAssertEqual(
      UInt64(KernelLaunchSpace.maximumRequestBytes),
      UInt64(LaunchRequestWire.maximumByteCount),
      "the launch queue and canonical wire maximums diverged")
    let maximum = UInt64(KernelLaunchSpace.maximumRequestBytes)
    let malformed: [[UInt64]] = [
      // Short capacity cannot hold the canonical largest request.
      [invalidResource, 0x1000, maximum - 1],
      // The byte buffer starts below this machine's user range.
      [invalidResource, 0xfff, maximum],
      // The complete claimed capacity crosses the user-range end.
      [invalidResource, 0x1_0000_0000 - maximum + 1, maximum],
      // Wrong scalar widths are malformed before resource authority as well.
      [invalidResource, 0x1000],
      [invalidResource, 0x1000, maximum, 0],
    ]

    for words in malformed {
      let result = words.withUnsafeBufferPointer { buffer in
        calls.invoke(number: TarwinCall.launchNext, words: buffer)
      }
      XCTAssertEqual(result.status, syscallStatus(1, 1), "malformed input \(words)")
    }
    withExtendedLifetime(fixture) {}
  }

  func testLaunchNextHandleRemainsOpaqueObjectEvidenceAfterValidScalarGeometry() {
    var (calls, fixture) = makeLaunchServiceCalls()
    let maximum = UInt64(KernelLaunchSpace.maximumRequestBytes)
    let zeroResource: [UInt64] = [0, 0x1000, maximum]
    let zeroResult = zeroResource.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.launchNext, words: buffer)
    }
    XCTAssertEqual(zeroResult.status, syscallStatus(2, 1))

    let byteGranular: [UInt64] = [99, 0x1001, maximum]
    let byteResult = byteGranular.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.launchNext, words: buffer)
    }
    XCTAssertEqual(byteResult.status, syscallStatus(2, 1))
    withExtendedLifetime(fixture) {}
  }

  func testMalformedLaunchCompletionIsRefusedBeforeLaunchAuthority() {
    var (calls, fixture) = makeLaunchServiceCalls()
    let invalidResource: UInt64 = 99
    let failureWithProcess: [UInt64] = [invalidResource, 1, 1, 7, 0]
    let failureResult = failureWithProcess.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.launchComplete, words: buffer)
    }
    XCTAssertEqual(failureResult.status, syscallStatus(1, 1))

    let successWithoutChannel: [UInt64] = [invalidResource, 1, 0, 7, 0]
    let successResult = successWithoutChannel.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.launchComplete, words: buffer)
    }
    XCTAssertEqual(successResult.status, syscallStatus(1, 1))

    for words in [[invalidResource, 1, 1, 0], [invalidResource, 1, 1, 0, 0, 0]] {
      let result = words.withUnsafeBufferPointer { buffer in
        calls.invoke(number: TarwinCall.launchComplete, words: buffer)
      }
      XCTAssertEqual(result.status, syscallStatus(1, 1), "malformed width \(words.count)")
    }
    withExtendedLifetime(fixture) {}
  }
}
