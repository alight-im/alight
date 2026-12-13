import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import TarwinTaskCore
import XCTest

@testable import TarwinTaskLifecycle

private enum PublicationAdapterTestFailure: Error {
  case construction
}

private func publicationKeys() -> ProcessKeySet {
  func key(_ low: UInt64) -> ProcessKey128 { ProcessKey128(low: low, high: low + 1) }
  return ProcessKeySet(
    ia: key(101), ib: key(201), da: key(301), db: key(401), ga: key(501))
}

private func publicationLaunch() -> ProcessLaunchContract {
  ProcessLaunchContract(
    isa: .aarch64,
    identity: TarwinTaskCore.ProcessIdentity(
      application: 3, process: 44, team: 5, signingSource: .tessera, developerMode: false,
      isMain: true),
    entitlements: 0, entitlementCeiling: .max, keys: publicationKeys(),
    memoryTagging: .disabled,
    machineMemoryTaggingPresent: false, memoryTaggingSubject: .application, vscale: 0,
    shadowStackConfiguration: ProcessShadowStackConfiguration(
      isa: .aarch64, hardwareShadowStackPresent: true)!,
    syscallRange: SyscallRange(lowerBound: 0x1000, upperBound: 0x2000)!,
    bootstrapChannel: 9, startupHandles: 0, launchResource: 10,
    addressSpace: 11, handleTable: 12, processHandle: 13, launcherChannel: 14,
    requiredIsaFeatures: 0, initialMainThreadQoS: 2, startSuspended: false)!
}

private func publicationThread(id: UInt64) -> ThreadCreateContract {
  let page = TaskISA.aarch64.pageSize
  let base = page * (32 + id * 16)
  let bytes = page * 8
  let top = base + bytes
  let shadow = ThreadCreateContract.requiredShadowStackBytes(forStack: bytes, isa: .aarch64)!
  return ThreadCreateContract(
    isa: .aarch64, entry: 0x1100, argument: 0, stackPointer: top, tcb: top + page,
    userStackBase: base, userStackBytes: bytes, userGuardBytes: 64 * 1024,
    userGuardBelow: true, shadowStackBytes: shadow, shadowGuardBelow: true,
    shadowGuardAbove: true, userShadowStackPrivate: true,
    kernelStackBytes: ThreadCreateContract.requiredKernelStackBytes(for: .aarch64),
    kernelGuardBelow: true, kernelShadowStackBytes: page)!
}

private func publicationRuntime(id: UInt64) -> ThreadRuntimeState {
  let page = TaskISA.aarch64.pageSize
  let base = page * (32 + id * 16)
  let top = base + page * 8
  return ThreadRuntimeState(
    isa: .aarch64, tcb: top + page,
    availableUnits: .architecturallyPossible(for: .aarch64))!
}

private func publicationPolicy(maxThreads: UInt32 = 8) -> JobPolicy {
  JobPolicy(
    memoryLimit: .max, jetsamBand: 0, qosCeiling: 5,
    cpuLimitPpb: 1_000_000_000, cpuWindowNS: 1_000_000,
    ioCeiling: .max, maximumProcesses: 64,
    maximumThreadsPerProcess: maxThreads, maximumHandlesPerProcess: 1_024,
    entitlementCeiling: .max, killOnClose: false)!
}

private func withPublicationLifecycle<T>(
  _ body: (inout ProcessExecutionLifecycle) throws -> T
) throws -> T {
  var threadStorage = [ThreadExecutionSlot](repeating: ThreadExecutionSlot(), count: 4)
  var jobStorage = [JobSlot](repeating: JobSlot(), count: 4)
  return try jobStorage.withUnsafeMutableBufferPointer { jobBuffer in
    var jobs = JobTable(storage: jobBuffer)
    guard jobs.createRoot(id: 1, policy: publicationPolicy()),
      jobs.createJob(parent: 1, id: 2, policy: publicationPolicy())
    else { throw PublicationAdapterTestFailure.construction }
    return try threadStorage.withUnsafeMutableBufferPointer { threadBuffer in
      guard var lifecycle = ProcessExecutionLifecycle(
        threadStorage: threadBuffer,
        launch: publicationLaunch(),
        job: 2,
        processObjectKoid: 77,
        jobs: jobs,
        startTime: 123_456,
        initialResidentBytes: 128 * 1024,
        initialMappedBytes: 256 * 1024,
        mainThreadID: 1,
        mainThreadContract: publicationThread(id: 1),
        mainThreadRuntime: publicationRuntime(id: 1))
      else { throw PublicationAdapterTestFailure.construction }
      return try body(&lifecycle)
    }
  }
}

private func withPublicationJobs<T>(_ body: (inout JobTable) throws -> T) rethrows -> T {
  var storage = [JobSlot](repeating: JobSlot(), count: 4)
  return try storage.withUnsafeMutableBufferPointer { buffer in
    var jobs = JobTable(storage: buffer)
    guard jobs.createRoot(id: 1, policy: publicationPolicy()),
      jobs.createJob(parent: 1, id: 2, policy: publicationPolicy())
    else { fatalError("job-table construction failed") }
    return try body(&jobs)
  }
}

/// Construct object headers first and use their issued never-reused koids as
/// the identities in the job table and process execution owner. That mirrors
/// the production edge: the execution owner does not choose object identity,
/// it records the identity the object owner minted.
private func withPublicationObjectEvidence<T>(
  _ body: (
    inout ProcessExecutionLifecycle, inout JobTable,
    UnsafePointer<ObjectHeader>, UnsafePointer<ObjectHeader>, UnsafePointer<ObjectHeader>,
    UnsafePointer<ObjectHeader>
  ) throws -> T
) throws -> T {
  let sourceStorage = UnsafeMutablePointer<KoidSource>.allocate(capacity: 1)
  sourceStorage.initialize(to: KoidSource())
  let objects = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 5)
  var initializedObjects = 0
  defer {
    for index in 0..<initializedObjects { (objects + index).deinitialize(count: 1) }
    objects.deallocate()
    sourceStorage.deinitialize(count: 1)
    sourceStorage.deallocate()
  }

  (objects + 0).initialize(to: ObjectHeader(
    source: sourceStorage.pointee, ownerJob: 0, kind: TarwinKind.job,
    maximumRights: TarwinObjectRights.jobCreated)!)
  initializedObjects += 1
  (objects + 1).initialize(to: ObjectHeader(
    source: sourceStorage.pointee, ownerJob: objects[0].koid, kind: TarwinKind.process,
    maximumRights: TarwinObjectRights.processObjectCeiling)!)
  initializedObjects += 1
  (objects + 2).initialize(to: ObjectHeader(
    source: sourceStorage.pointee, ownerJob: objects[0].koid, kind: TarwinKind.thread,
    maximumRights: TarwinObjectRights.threadCreated)!)
  initializedObjects += 1
  (objects + 3).initialize(to: ObjectHeader(
    source: sourceStorage.pointee, ownerJob: objects[0].koid, kind: TarwinKind.job,
    maximumRights: TarwinObjectRights.jobCreated)!)
  initializedObjects += 1
  (objects + 4).initialize(to: ObjectHeader(
    source: sourceStorage.pointee, ownerJob: objects[0].koid, kind: TarwinKind.process,
    maximumRights: TarwinObjectRights.processObjectCeiling)!)
  initializedObjects += 1

  let rootJob = objects[0].koid
  let processKoid = objects[1].koid
  let threadKoid = objects[2].koid
  let childJob = objects[3].koid
  var threadStorage = [ThreadExecutionSlot](repeating: ThreadExecutionSlot(), count: 4)
  var jobStorage = [JobSlot](repeating: JobSlot(), count: 4)
  return try threadStorage.withUnsafeMutableBufferPointer { threadBuffer in
    try jobStorage.withUnsafeMutableBufferPointer { jobBuffer in
      var jobs = JobTable(storage: jobBuffer)
      guard jobs.createRoot(id: rootJob, policy: publicationPolicy()),
        jobs.createJob(parent: rootJob, id: childJob, policy: publicationPolicy())
      else { throw PublicationAdapterTestFailure.construction }
      guard var lifecycle = ProcessExecutionLifecycle(
        threadStorage: threadBuffer,
        launch: publicationLaunch(),
        job: childJob,
        processObjectKoid: processKoid,
        jobs: jobs,
        startTime: 123_456,
        initialResidentBytes: 128 * 1024,
        initialMappedBytes: 256 * 1024,
        mainThreadID: threadKoid,
        mainThreadContract: publicationThread(id: threadKoid),
        mainThreadRuntime: publicationRuntime(id: threadKoid))
      else { throw PublicationAdapterTestFailure.construction }
      return try body(
        &lifecycle, &jobs, UnsafePointer(objects + 1), UnsafePointer(objects + 2),
        UnsafePointer(objects + 3), UnsafePointer(objects + 4))
    }
  }
}

private func publicationRequest(
  topic: TaskObjectInformationTopic,
  capacity: UInt64,
  address: UInt64 = 0x2000
) -> TaskObjectInformationRequest? {
  guard case .valid(let scalar) = TaskObjectInformationScalarContract.assess(
    object: 77,
    topicWord: UInt64(topic.rawValue),
    versionWord: 1,
    outputAddress: address,
    outputCapacity: capacity,
    userRange: 0x1000..<0x3000)
  else { return nil }
  guard case .valid(let request) = scalar.taskRequest() else { return nil }
  return request
}

/// Test backing that models the production ownership boundary without
/// involving a scheduler or handle table. The active counters are semantic
/// instrumentation: a user copy must never observe process or job owner
/// serialization still held, even though this single-threaded test does not
/// use a real lock object.
private final class ResolutionBacking: LifecycleTaskExecutionBacking {
  let lifecyclePointer: UnsafeMutablePointer<ProcessExecutionLifecycle>
  let jobsPointer: UnsafeMutablePointer<JobTable>
  var processEntries = 0
  var processExits = 0
  var jobEntries = 0
  var jobExits = 0
  var activeProcessLookups = 0
  var activeJobLookups = 0

  init(
    lifecycle: UnsafeMutablePointer<ProcessExecutionLifecycle>,
    jobs: UnsafeMutablePointer<JobTable>
  ) {
    lifecyclePointer = lifecycle
    jobsPointer = jobs
  }

  var activeOwnerCriticalSections: Int { activeProcessLookups + activeJobLookups }

  func withProcessLifecycle<R>(
    owner: UInt32,
    _ body: (borrowing ProcessExecutionLifecycle) -> R
  ) -> R? {
    guard owner == 7 || owner == 8 else { return nil }
    processEntries += 1
    activeProcessLookups += 1
    defer {
      activeProcessLookups -= 1
      processExits += 1
    }
    return body(lifecyclePointer.pointee)
  }

  func withJobTable<R>(
    _ body: (borrowing JobTable) -> R
  ) -> R {
    jobEntries += 1
    activeJobLookups += 1
    defer {
      activeJobLookups -= 1
      jobExits += 1
    }
    return body(jobsPointer.pointee)
  }
}

/// User-copy test primitive backed by ordinary host memory at the same fake
/// user range as the canonical request. It records whether a copy overlapped
/// owner serialization; the architectural unprivileged-access behavior being
/// modeled is only the complete fault-recoverable byte copy.
private final class ResolutionCopyPrimitive: UserCopyPrimitive {
  let base: UInt64
  var memory: [UInt8]
  let backing: ResolutionBacking
  var failStores = false
  var storeCalls = 0
  var copiedWhileOwnerActive = false

  init(base: UInt64, byteCount: Int, backing: ResolutionBacking) {
    self.base = base
    memory = [UInt8](repeating: 0, count: byteCount)
    self.backing = backing
  }

  func loadUserByte(from address: UInt64) -> UInt8? { nil }
  func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool { false }
  func loadUserBytes(from address: UInt64, into destination: UnsafeMutableRawBufferPointer) -> Bool {
    false
  }

  func storeUserBytes(_ source: UnsafeRawBufferPointer, to address: UInt64) -> Bool {
    storeCalls += 1
    if backing.activeOwnerCriticalSections != 0 { copiedWhileOwnerActive = true }
    guard !failStores, address >= base else { return false }
    let start = Int(address - base)
    guard start <= memory.count, source.count <= memory.count - start else { return false }
    for (offset, byte) in source.enumerated() { memory[start + offset] = byte }
    return true
  }
}

final class LifecycleObjectInformationPublicationTests: XCTestCase {
  private func captureCopy(
    into output: inout [UInt8], base: UInt64, address: UInt64, bytes: UnsafeRawBufferPointer
  ) {
    let start = Int(address - base)
    for (offset, byte) in bytes.enumerated() { output[start + offset] = byte }
  }

  func testProcessPublicationUsesFixedScratchAndCopiesTheCanonicalRecord() throws {
    try withPublicationLifecycle { lifecycle in
      guard let request = publicationRequest(topic: .process, capacity: 128) else {
        XCTFail("scalar construction failed")
        return
      }
      var output = [UInt8](repeating: 0xA5, count: 128)
      var copyCalls = 0
      let outcome = LifecycleObjectInformationPublication.publishProcess(
        lifecycle,
        request: request,
        copyToUser: { address, bytes in
          copyCalls += 1
          captureCopy(into: &output, base: 0x2000, address: address, bytes: bytes)
          return true
        })

      guard case .written(let byteCount) = outcome else {
        XCTFail("expected written outcome, got \(outcome)")
        return
      }
      XCTAssertEqual(byteCount, 96)
      XCTAssertEqual(copyCalls, 1)
      XCTAssertEqual(output[96...].allSatisfy { $0 == 0xA5 }, true)
      var expected = [UInt8](repeating: 0, count: 96)
      expected.withUnsafeMutableBytes { raw in
        XCTAssertEqual(ProcessInformationWire.write(lifecycle.information, into: raw), .written)
      }
      XCTAssertEqual(Array(output[..<96]), expected)
    }
  }

  func testThreadPublicationUsesTheExecutionTokenAndCanonicalRecord() throws {
    try withPublicationLifecycle { lifecycle in
      guard let request = publicationRequest(topic: .thread, capacity: 48) else {
        XCTFail("scalar construction failed")
        return
      }
      var output = [UInt8](repeating: 0, count: 48)
      let outcome = LifecycleObjectInformationPublication.publishThread(
        lifecycle,
        token: lifecycle.mainThread,
        request: request,
        copyToUser: { address, bytes in
          captureCopy(into: &output, base: 0x2000, address: address, bytes: bytes)
          return true
        })

      guard case .written(let byteCount) = outcome else {
        XCTFail("expected written outcome, got \(outcome)")
        return
      }
      XCTAssertEqual(byteCount, 48)
      var expected = [UInt8](repeating: 0, count: 48)
      expected.withUnsafeMutableBytes { raw in
        guard let information = lifecycle.threadInformation(of: lifecycle.mainThread) else {
          XCTFail("main thread information missing")
          return
        }
        XCTAssertEqual(ThreadInformationWire.write(information, into: raw), .written)
      }
      XCTAssertEqual(output, expected)
    }
  }

  func testJobPublicationUsesTheCanonicalRecord() throws {
    withPublicationJobs { jobs in
      guard let request = publicationRequest(topic: .job, capacity: 48) else {
        XCTFail("scalar construction failed")
        return
      }
      var output = [UInt8](repeating: 0, count: 48)
      let outcome = LifecycleObjectInformationPublication.publishJob(
        jobs,
        job: 2,
        request: request,
        copyToUser: { address, bytes in
          captureCopy(into: &output, base: 0x2000, address: address, bytes: bytes)
          return true
        })

      guard case .written(let byteCount) = outcome else {
        XCTFail("expected written outcome, got \(outcome)")
        return
      }
      XCTAssertEqual(byteCount, 48)
      var expected = [UInt8](repeating: 0, count: 48)
      expected.withUnsafeMutableBytes { raw in
        XCTAssertEqual(jobs.writeInformation(of: 2, into: raw), .written)
      }
      XCTAssertEqual(output, expected)
    }
  }

  func testOutputSizingIsAnsweredBeforeAnyUserCopy() throws {
    try withPublicationLifecycle { lifecycle in
      guard let request = publicationRequest(topic: .process, capacity: 95) else {
        XCTFail("scalar construction failed")
        return
      }
      var copyCalls = 0
      let outcome = LifecycleObjectInformationPublication.publishProcess(
        lifecycle,
        request: request,
        copyToUser: { _, _ in
          copyCalls += 1
          return true
        })

      guard case .bufferTooSmall(let required) = outcome else {
        XCTFail("expected bufferTooSmall, got \(outcome)")
        return
      }
      XCTAssertEqual(required, 96)
      XCTAssertEqual(copyCalls, 0)
    }
  }

  func testZeroCapacityKeepsNoAccessSemanticsAndReportsCompleteSize() throws {
    withPublicationJobs { jobs in
      guard let request = publicationRequest(
        topic: .job, capacity: 0, address: UInt64.max
      ) else {
        XCTFail("scalar construction failed")
        return
      }
      var copyCalls = 0
      let outcome = LifecycleObjectInformationPublication.publishJob(
        jobs,
        job: 2,
        request: request,
        copyToUser: { _, _ in
          copyCalls += 1
          return true
        })

      guard case .bufferTooSmall(let required) = outcome else {
        XCTFail("expected bufferTooSmall, got \(outcome)")
        return
      }
      XCTAssertEqual(required, 48)
      XCTAssertEqual(copyCalls, 0)
    }
  }

  func testCopyFailureIsTheUserMemoryFaultOutcome() throws {
    try withPublicationLifecycle { lifecycle in
      guard let request = publicationRequest(topic: .thread, capacity: 48) else {
        XCTFail("scalar construction failed")
        return
      }
      let outcome = LifecycleObjectInformationPublication.publishThread(
        lifecycle,
        token: lifecycle.mainThread,
        request: request,
        copyToUser: { _, _ in false })

      guard case .fault = outcome else {
        XCTFail("expected fault outcome, got \(outcome)")
        return
      }
    }
  }

  func testObjectPinnedPublicationUsesExactProcessThreadAndJobEvidence() throws {
    try withPublicationObjectEvidence { lifecycle, jobs, processObject, threadObject, jobObject, _ in
      guard let processRequest = publicationRequest(topic: .process, capacity: 96),
        let threadRequest = publicationRequest(topic: .thread, capacity: 48),
        let jobRequest = publicationRequest(topic: .job, capacity: 48)
      else {
        XCTFail("request construction failed")
        return
      }

      var processOutput = [UInt8](repeating: 0, count: 96)
      let processOutcome = LifecycleObjectInformationPublication.publishProcessObject(
        lifecycle,
        object: processObject,
        request: processRequest,
        copyToUser: { address, bytes in
          captureCopy(into: &processOutput, base: 0x2000, address: address, bytes: bytes)
          return true
        })
      guard case .written(let processBytes) = processOutcome else {
        XCTFail("expected process write, got \(processOutcome)")
        return
      }
      XCTAssertEqual(processBytes, 96)
      var expectedProcess = [UInt8](repeating: 0, count: 96)
      expectedProcess.withUnsafeMutableBytes { raw in
        XCTAssertEqual(ProcessInformationWire.write(lifecycle.information, into: raw), .written)
      }
      XCTAssertEqual(processOutput, expectedProcess)

      var threadOutput = [UInt8](repeating: 0, count: 48)
      let threadOutcome = LifecycleObjectInformationPublication.publishThreadObject(
        lifecycle,
        object: threadObject,
        request: threadRequest,
        copyToUser: { address, bytes in
          captureCopy(into: &threadOutput, base: 0x2000, address: address, bytes: bytes)
          return true
        })
      guard case .written(let threadBytes) = threadOutcome,
        let threadInformation = lifecycle.threadInformation(of: lifecycle.mainThread)
      else {
        XCTFail("expected thread write, got \(threadOutcome)")
        return
      }
      XCTAssertEqual(threadBytes, 48)
      var expectedThread = [UInt8](repeating: 0, count: 48)
      expectedThread.withUnsafeMutableBytes { raw in
        XCTAssertEqual(ThreadInformationWire.write(threadInformation, into: raw), .written)
      }
      XCTAssertEqual(threadOutput, expectedThread)

      var jobOutput = [UInt8](repeating: 0, count: 48)
      let jobOutcome = LifecycleObjectInformationPublication.publishJobObject(
        jobs,
        object: jobObject,
        request: jobRequest,
        copyToUser: { address, bytes in
          captureCopy(into: &jobOutput, base: 0x2000, address: address, bytes: bytes)
          return true
        })
      guard case .written(let jobBytes) = jobOutcome else {
        XCTFail("expected job write, got \(jobOutcome)")
        return
      }
      XCTAssertEqual(jobBytes, 48)
      var expectedJob = [UInt8](repeating: 0, count: 48)
      expectedJob.withUnsafeMutableBytes { raw in
        XCTAssertEqual(jobs.writeInformation(of: jobObject.pointee.koid, into: raw), .written)
      }
      XCTAssertEqual(jobOutput, expectedJob)
    }
  }

  func testObjectPinnedPublicationRejectsMismatchedObjectEvidenceBeforeCopy() throws {
    try withPublicationObjectEvidence { lifecycle, jobs, processObject, threadObject, jobObject, foreignProcess in
      guard let processRequest = publicationRequest(topic: .process, capacity: 96),
        let threadRequest = publicationRequest(topic: .thread, capacity: 48),
        let jobRequest = publicationRequest(topic: .job, capacity: 48)
      else {
        XCTFail("request construction failed")
        return
      }
      var copyCalls = 0
      let copy = { (_: UInt64, _: UnsafeRawBufferPointer) in
        copyCalls += 1
        return true
      }

      let foreignOutcome = LifecycleObjectInformationPublication.publishProcessObject(
        lifecycle,
        object: foreignProcess,
        request: processRequest,
        copyToUser: copy)
      let wrongThreadKind = LifecycleObjectInformationPublication.publishThreadObject(
        lifecycle,
        object: processObject,
        request: threadRequest,
        copyToUser: copy)
      let wrongJobKind = LifecycleObjectInformationPublication.publishJobObject(
        jobs,
        object: processObject,
        request: jobRequest,
        copyToUser: copy)
      let wrongProcessKind = LifecycleObjectInformationPublication.publishProcessObject(
        lifecycle,
        object: threadObject,
        request: processRequest,
        copyToUser: copy)

      guard case .unsupported = foreignOutcome,
        case .unsupported = wrongThreadKind,
        case .unsupported = wrongJobKind,
        case .unsupported = wrongProcessKind
      else {
        XCTFail("mismatched object evidence was accepted")
        return
      }
      XCTAssertEqual(copyCalls, 0)
    }
  }

  func testObjectPinnedThreadPublicationStopsAfterGenerationRetirement() throws {
    try withPublicationObjectEvidence { lifecycle, jobs, _, threadObject, jobObject, _ in
      guard let request = publicationRequest(topic: .thread, capacity: 48),
        let resources = ProcessResourceSummary(
          handlesToClose: 1, memoryBytesToRelease: 128 * 1024,
          observersToNotify: 0, job: jobObject.pointee.koid)
      else {
        XCTFail("evidence construction failed")
        return
      }
      guard case .started = lifecycle.startThread(lifecycle.mainThread) else {
        XCTFail("main thread start refused")
        return
      }
      let end = lifecycle.threadExited(
        lifecycle.mainThread, code: 0, resources: resources, jobs: &jobs)
      guard case .ended = end else {
        XCTFail("thread exit refused: \(end)")
        return
      }
      let drain = lifecycle.drainEndedThreads(maximum: 1) { _ in true }
      XCTAssertEqual(drain.retired, 1)

      var copyCalls = 0
      let outcome = LifecycleObjectInformationPublication.publishThreadObject(
        lifecycle,
        object: threadObject,
        request: request,
        copyToUser: { _, _ in
          copyCalls += 1
          return true
        })
      guard case .unsupported = outcome else {
        XCTFail("retired generation produced an information answer")
        return
      }
      XCTAssertEqual(copyCalls, 0)
    }
  }

  func testWrongTopicIsUnsupportedMachineComposition() throws {
    try withPublicationLifecycle { lifecycle in
      guard let processRequest = publicationRequest(topic: .process, capacity: 96) else {
        XCTFail("request construction failed")
        return
      }
      let wrongTopic = LifecycleObjectInformationPublication.publishThread(
        lifecycle,
        token: lifecycle.mainThread,
        request: processRequest,
        copyToUser: { _, _ in true })

      guard case .unsupported = wrongTopic else {
        XCTFail("expected unsupported wrong-topic outcome, got \(wrongTopic)")
        return
      }
    }
  }

  func testUnknownJobStateIsUnsupportedAtTheMachineBoundary() throws {
    withPublicationJobs { jobs in
      guard let request = publicationRequest(topic: .job, capacity: 48) else {
        XCTFail("scalar construction failed")
        return
      }
      let outcome = LifecycleObjectInformationPublication.publishJob(
        jobs,
        job: 99,
        request: request,
        copyToUser: { _, _ in true })
      guard case .unsupported = outcome else {
        XCTFail("expected unsupported outcome, got \(outcome)")
        return
      }
    }
  }

  func testResolutionCopiesCanonicalRecordsAfterOwnerSerializationIsReleased() throws {
    try withPublicationObjectEvidence { lifecycle, jobs, processObject, threadObject, jobObject, foreignProcess in
      guard let processRequest = publicationRequest(topic: .process, capacity: 96),
        let shortProcessRequest = publicationRequest(topic: .process, capacity: 95),
        let threadRequest = publicationRequest(topic: .thread, capacity: 48),
        let jobRequest = publicationRequest(topic: .job, capacity: 48)
      else {
        XCTFail("request construction failed")
        return
      }

      var associationStorage = [TaskExecutionObjectAssociationSlot](
        repeating: TaskExecutionObjectAssociationSlot(), count: 4)
      associationStorage.withUnsafeMutableBufferPointer { associationBuffer in
        var directory = TaskExecutionObjectDirectory(storage: associationBuffer)
        XCTAssertEqual(
          directory.associateProcess(objectKoid: processObject.pointee.koid, owner: 7),
          .associated)
        XCTAssertEqual(
          directory.associateThread(
            objectKoid: threadObject.pointee.koid,
            ownerProcessKoid: processObject.pointee.koid),
          .associated)

        withUnsafeMutablePointer(to: &lifecycle) { lifecyclePointer in
          withUnsafeMutablePointer(to: &jobs) { jobsPointer in
            let backing = ResolutionBacking(lifecycle: lifecyclePointer, jobs: jobsPointer)
            let primitive = ResolutionCopyPrimitive(
              base: 0x2000, byteCount: 256, backing: backing)
            let userRange: Range<UInt64> = 0x1000..<0x3000

            let shortOutcome = LifecycleTaskObjectInformationResolution.objectInfo(
              directory: directory,
              backing: backing,
              copy: primitive,
              userRange: userRange,
              object: processObject,
              request: shortProcessRequest)
            guard case .bufferTooSmall(let shortRequired) = shortOutcome else {
              XCTFail("short output did not produce the sizing answer")
              return
            }
            XCTAssertEqual(shortRequired, 96)
            XCTAssertEqual(backing.processEntries, 0)
            XCTAssertEqual(primitive.storeCalls, 0)

            let foreignOutcome = LifecycleTaskObjectInformationResolution.objectInfo(
              directory: directory,
              backing: backing,
              copy: primitive,
              userRange: userRange,
              object: foreignProcess,
              request: processRequest)
            guard case .unsupported = foreignOutcome else {
              XCTFail("unassociated process object resolved")
              return
            }
            XCTAssertEqual(backing.processEntries, 0)
            XCTAssertEqual(primitive.storeCalls, 0)

            XCTAssertEqual(
              directory.associateProcess(objectKoid: foreignProcess.pointee.koid, owner: 8),
              .associated)

            let processOutcome = LifecycleTaskObjectInformationResolution.objectInfo(
              directory: directory,
              backing: backing,
              copy: primitive,
              userRange: userRange,
              object: processObject,
              request: processRequest)
            guard case .written(let processBytes) = processOutcome else {
              XCTFail("expected process write, got \(processOutcome)")
              return
            }
            XCTAssertEqual(processBytes, 96)
            var expectedProcess = [UInt8](repeating: 0, count: 96)
            expectedProcess.withUnsafeMutableBytes { raw in
              XCTAssertEqual(
                ProcessInformationWire.write(lifecyclePointer.pointee.information, into: raw),
                .written)
            }
            XCTAssertEqual(Array(primitive.memory[..<96]), expectedProcess)

            let threadOutcome = LifecycleTaskObjectInformationResolution.objectInfo(
              directory: directory,
              backing: backing,
              copy: primitive,
              userRange: userRange,
              object: threadObject,
              request: threadRequest)
            guard case .written(let threadBytes) = threadOutcome,
              let threadInformation = lifecyclePointer.pointee.threadInformation(
                of: lifecyclePointer.pointee.mainThread)
            else {
              XCTFail("expected thread write, got \(threadOutcome)")
              return
            }
            XCTAssertEqual(threadBytes, 48)
            var expectedThread = [UInt8](repeating: 0, count: 48)
            expectedThread.withUnsafeMutableBytes { raw in
              XCTAssertEqual(ThreadInformationWire.write(threadInformation, into: raw), .written)
            }
            XCTAssertEqual(Array(primitive.memory[..<48]), expectedThread)

            let jobOutcome = LifecycleTaskObjectInformationResolution.objectInfo(
              directory: directory,
              backing: backing,
              copy: primitive,
              userRange: userRange,
              object: jobObject,
              request: jobRequest)
            guard case .written(let jobBytes) = jobOutcome else {
              XCTFail("expected job write, got \(jobOutcome)")
              return
            }
            XCTAssertEqual(jobBytes, 48)
            var expectedJob = [UInt8](repeating: 0, count: 48)
            expectedJob.withUnsafeMutableBytes { raw in
              XCTAssertEqual(
                jobsPointer.pointee.writeInformation(of: jobObject.pointee.koid, into: raw),
                .written)
            }
            XCTAssertEqual(Array(primitive.memory[..<48]), expectedJob)

            XCTAssertEqual(backing.processEntries, 2)
            XCTAssertEqual(backing.processExits, 2)
            XCTAssertEqual(backing.jobEntries, 1)
            XCTAssertEqual(backing.jobExits, 1)
            XCTAssertEqual(primitive.storeCalls, 3)
            XCTAssertFalse(primitive.copiedWhileOwnerActive)

            XCTAssertEqual(
              directory.dissociateThread(
                objectKoid: threadObject.pointee.koid,
                ownerProcessKoid: processObject.pointee.koid),
              .removed)
            XCTAssertEqual(
              directory.associateThread(
                objectKoid: threadObject.pointee.koid,
                ownerProcessKoid: foreignProcess.pointee.koid),
              .associated)
            let mismatchedThreadOutcome = LifecycleTaskObjectInformationResolution.objectInfo(
              directory: directory,
              backing: backing,
              copy: primitive,
              userRange: userRange,
              object: threadObject,
              request: threadRequest)
            guard case .unsupported = mismatchedThreadOutcome else {
              XCTFail("thread resolved through the wrong process lifecycle")
              return
            }
            XCTAssertEqual(backing.processEntries, 3)
            XCTAssertEqual(backing.processExits, 3)
            XCTAssertEqual(primitive.storeCalls, 3)

            primitive.failStores = true
            let faultOutcome = LifecycleTaskObjectInformationResolution.objectInfo(
              directory: directory,
              backing: backing,
              copy: primitive,
              userRange: userRange,
              object: processObject,
              request: processRequest)
            guard case .fault = faultOutcome else {
              XCTFail("expected user-copy fault, got \(faultOutcome)")
              return
            }
            XCTAssertEqual(backing.processEntries, backing.processExits)
            XCTAssertFalse(primitive.copiedWhileOwnerActive)
          }
        }
      }
    }
  }
}
