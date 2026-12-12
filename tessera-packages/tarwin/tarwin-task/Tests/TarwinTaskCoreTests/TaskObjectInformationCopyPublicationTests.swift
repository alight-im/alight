import TarwinTaskCore
import Testing

private enum CopyPublicationTestFailure: Error {
  case construction
}

private func copyPublicationKeys() -> ProcessKeySet {
  func key(_ low: UInt64) -> ProcessKey128 { ProcessKey128(low: low, high: low + 1) }
  return ProcessKeySet(
    ia: key(101), ib: key(201), da: key(301), db: key(401), ga: key(501))
}

private func copyPublicationLaunch() -> ProcessLaunchContract {
  ProcessLaunchContract(
    isa: .aarch64,
    identity: ProcessIdentity(
      application: 3, process: 44, team: 5, signingSource: .tessera, developerMode: false,
      isMain: true),
    entitlements: 0, entitlementCeiling: .max, keys: copyPublicationKeys(),
    memoryTagging: .disabled,
    machineMemoryTaggingPresent: false, memoryTaggingSubject: .application, vscale: 0,
    shadowStackConfiguration: ProcessShadowStackConfiguration(
      isa: .aarch64, hardwareShadowStackPresent: true)!,
    syscallRange: SyscallRange(lowerBound: 0x1000, upperBound: 0x2000)!,
    bootstrapChannel: 9, startupHandles: 0, launchResource: 10,
    addressSpace: 11, handleTable: 12, processHandle: 13, launcherChannel: 14,
    requiredIsaFeatures: 0, initialMainThreadQoS: 2, startSuspended: false)!
}

private func copyPublicationThread(id: UInt64) -> ThreadCreateContract {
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

private func copyPublicationRuntime(id: UInt64) -> ThreadRuntimeState {
  let page = TaskISA.aarch64.pageSize
  let base = page * (32 + id * 16)
  let top = base + page * 8
  return ThreadRuntimeState(
    isa: .aarch64, tcb: top + page,
    availableUnits: .architecturallyPossible(for: .aarch64))!
}

private func copyPublicationPolicy(maxThreads: UInt32 = 8) -> JobPolicy {
  JobPolicy(
    memoryLimit: .max, jetsamBand: 0, qosCeiling: 5,
    cpuLimitPpb: 1_000_000_000, cpuWindowNS: 1_000_000,
    ioCeiling: .max, maximumProcesses: 64,
    maximumThreadsPerProcess: maxThreads, maximumHandlesPerProcess: 1_024,
    entitlementCeiling: .max, killOnClose: false)!
}

private func withCopyPublicationLifecycle<T>(
  _ body: (inout ProcessExecutionLifecycle) throws -> T
) throws -> T {
  var threadStorage = [ThreadExecutionSlot](repeating: ThreadExecutionSlot(), count: 4)
  var jobStorage = [JobSlot](repeating: JobSlot(), count: 4)
  return try jobStorage.withUnsafeMutableBufferPointer { jobBuffer in
    var jobs = JobTable(storage: jobBuffer)
    guard jobs.createRoot(id: 1, policy: copyPublicationPolicy()),
      jobs.createJob(parent: 1, id: 2, policy: copyPublicationPolicy())
    else { throw CopyPublicationTestFailure.construction }
    return try threadStorage.withUnsafeMutableBufferPointer { threadBuffer in
      guard var lifecycle = ProcessExecutionLifecycle(
        threadStorage: threadBuffer,
        launch: copyPublicationLaunch(),
        job: 2,
        processObjectKoid: 77,
        jobs: jobs,
        startTime: 123_456,
        initialResidentBytes: 128 * 1024,
        initialMappedBytes: 256 * 1024,
        mainThreadID: 1,
        mainThreadContract: copyPublicationThread(id: 1),
        mainThreadRuntime: copyPublicationRuntime(id: 1))
      else { throw CopyPublicationTestFailure.construction }
      return try body(&lifecycle)
    }
  }
}

private func copyPublicationJobs<T>(_ body: (inout JobTable) throws -> T) rethrows -> T {
  var storage = [JobSlot](repeating: JobSlot(), count: 4)
  return try storage.withUnsafeMutableBufferPointer { buffer in
    var jobs = JobTable(storage: buffer)
    guard jobs.createRoot(id: 1, policy: copyPublicationPolicy()),
      jobs.createJob(parent: 1, id: 2, policy: copyPublicationPolicy())
    else { fatalError("job-table construction failed") }
    return try body(&jobs)
  }
}

private func copyPublicationRequest(
  topic: TaskObjectInformationTopic,
  capacity: UInt64,
  address: UInt64 = 0x2000,
  object: UInt64 = 1
) -> TaskObjectInformationRequest? {
  guard case .valid(let scalar) = TaskObjectInformationScalarContract.assess(
    object: object,
    topicWord: UInt64(topic.rawValue),
    versionWord: 1,
    outputAddress: address,
    outputCapacity: capacity,
    userRange: 0x1000..<0x3000)
  else { return nil }
  guard case .valid(let request) = scalar.taskRequest() else { return nil }
  return request
}

@Test func processInformationCopyPublicationCopiesOnlyTheCompleteCanonicalPrefix() throws {
  try withCopyPublicationLifecycle { lifecycle in
    guard let request = copyPublicationRequest(topic: .process, capacity: 128) else {
      Issue.record("request construction failed")
      return
    }
    var scratchBytes = [UInt8](repeating: 0xA5, count: 128)
    var copiedBytes: [UInt8] = []
    var copiedAddress: UInt64 = 0
    var copyCalls = 0
    let outcome = scratchBytes.withUnsafeMutableBytes { scratch in
      TaskObjectInformationCopyPublication.publishProcess(
        lifecycle,
        request: request,
        scratch: scratch,
        copyToUser: { address, bytes in
          copiedAddress = address
          copiedBytes = Array(bytes)
          copyCalls += 1
          return true
        })
    }

    #expect(outcome == .written(byteCount: 96))
    #expect(copiedAddress == 0x2000)
    #expect(copyCalls == 1)
    #expect(copiedBytes.count == ProcessInformationWire.byteCount)
    #expect(scratchBytes[96...].allSatisfy { $0 == 0xA5 })
    let parsed = copiedBytes.withUnsafeBytes { ProcessInformationWire.parse($0) }
    guard case .valid(let information) = parsed else {
      Issue.record("copied process record did not parse: \(parsed)")
      return
    }
    #expect(information.processId == 44)
    #expect(information.jobId == 2)
    #expect(information.appId == 3)
    #expect(information.state == .created)
    #expect(information.isMain)
    #expect(information.startTime == 123_456)
    #expect(information.threadCount == 1)
    #expect(information.handleCount == 1)
    #expect(information.residentBytes == 128 * 1024)
    #expect(information.mappedBytes == 256 * 1024)
  }
}

@Test func objectInformationCopyPublicationAnswersSizingBeforeObjectLookupOrCopy() throws {
  try withCopyPublicationLifecycle { lifecycle in
    guard let request = copyPublicationRequest(
      topic: .process, capacity: 95, address: 0x2000)
    else {
      Issue.record("request construction failed")
      return
    }
    var scratchBytes = [UInt8](repeating: 0xA5, count: 128)
    var copyCalls = 0
    let outcome = scratchBytes.withUnsafeMutableBytes { scratch in
      TaskObjectInformationCopyPublication.publishProcess(
        lifecycle,
        request: request,
        scratch: scratch,
        copyToUser: { _, _ in
          copyCalls += 1
          return true
        })
    }
    #expect(outcome == .outputTooSmall(required: 96))
    #expect(copyCalls == 0)
    #expect(scratchBytes.allSatisfy { $0 == 0xA5 })

    var tinyScratch = [UInt8](repeating: 0xA5, count: 1)
    let shortBeforeScratch = tinyScratch.withUnsafeMutableBytes { scratch in
      TaskObjectInformationCopyPublication.publishProcess(
        lifecycle,
        request: request,
        scratch: scratch,
        copyToUser: { _, _ in
          copyCalls += 1
          return true
        })
    }
    #expect(shortBeforeScratch == .outputTooSmall(required: 96))
    #expect(copyCalls == 0)
  }
}

@Test func objectInformationCopyPublicationPreservesZeroCapacityNoAccessSemantics() throws {
  try withCopyPublicationLifecycle { lifecycle in
    guard case .valid(let scalar) = TaskObjectInformationScalarContract.assess(
      object: 1,
      topicWord: UInt64(TaskObjectInformationTopic.process.rawValue),
      versionWord: 1,
      outputAddress: UInt64.max,
      outputCapacity: 0,
      userRange: 0x1000..<0x3000),
      case .valid(let request) = scalar.taskRequest()
    else {
      Issue.record("zero-capacity request construction failed")
      return
    }
    var scratchBytes = [UInt8](repeating: 0xA5, count: 128)
    var copyCalls = 0
    let outcome = scratchBytes.withUnsafeMutableBytes { scratch in
      TaskObjectInformationCopyPublication.publishProcess(
        lifecycle,
        request: request,
        scratch: scratch,
        copyToUser: { _, _ in
          copyCalls += 1
          return true
        })
    }
    #expect(outcome == .outputTooSmall(required: 96))
    #expect(copyCalls == 0)
    #expect(scratchBytes.allSatisfy { $0 == 0xA5 })
  }
}

@Test func objectInformationCopyPublicationDistinguishesCopyFaultFromPublication() throws {
  try withCopyPublicationLifecycle { lifecycle in
    guard let request = copyPublicationRequest(topic: .process, capacity: 96) else {
      Issue.record("request construction failed")
      return
    }
    var scratchBytes = [UInt8](repeating: 0, count: 128)
    var observedCount = 0
    let outcome = scratchBytes.withUnsafeMutableBytes { scratch in
      TaskObjectInformationCopyPublication.publishProcess(
        lifecycle,
        request: request,
        scratch: scratch,
        copyToUser: { _, bytes in
          observedCount = bytes.count
          return false
        })
    }
    #expect(outcome == .copyFault(byteCount: 96))
    #expect(observedCount == 96)
  }
}

@Test func objectInformationCopyPublicationRefusesBadMachineEvidenceBeforeCopy() throws {
  try withCopyPublicationLifecycle { lifecycle in
    guard let processRequest = copyPublicationRequest(topic: .process, capacity: 96)
    else {
      Issue.record("request construction failed")
      return
    }
    var scratchBytes = [UInt8](repeating: 0xA5, count: 95)
    var copyCalls = 0
    let shortScratch = scratchBytes.withUnsafeMutableBytes { scratch in
      TaskObjectInformationCopyPublication.publishProcess(
        lifecycle,
        request: processRequest,
        scratch: scratch,
        copyToUser: { _, _ in
          copyCalls += 1
          return true
        })
    }
    #expect(shortScratch == .scratchTooSmall(required: 96, actual: 95))

    scratchBytes = [UInt8](repeating: 0xA5, count: 96)
    let wrongTopic = scratchBytes.withUnsafeMutableBytes { scratch in
      TaskObjectInformationCopyPublication.publishThread(
        lifecycle,
        token: lifecycle.mainThread,
        request: processRequest,
        scratch: scratch,
        copyToUser: { _, _ in
          copyCalls += 1
          return true
        })
    }
    #expect(wrongTopic == .topicMismatch(expected: .thread, actual: .process))
    #expect(copyCalls == 0)
    #expect(scratchBytes.allSatisfy { $0 == 0xA5 })
  }
}

@Test func threadInformationCopyPublicationUsesExactGenerationAndCopiesItsRecord() throws {
  try withCopyPublicationLifecycle { lifecycle in
    guard let request = copyPublicationRequest(topic: .thread, capacity: 64) else {
      Issue.record("request construction failed")
      return
    }
    var scratchBytes = [UInt8](repeating: 0, count: 96)
    var copiedBytes: [UInt8] = []
    let outcome = scratchBytes.withUnsafeMutableBytes { scratch in
      TaskObjectInformationCopyPublication.publishThread(
        lifecycle,
        token: lifecycle.mainThread,
        request: request,
        scratch: scratch,
        copyToUser: { _, bytes in
          copiedBytes = Array(bytes)
          return true
        })
    }
    #expect(outcome == .written(byteCount: 48))
    #expect(copiedBytes.count == ThreadInformationWire.byteCount)
    let parsed = copiedBytes.withUnsafeBytes { ThreadInformationWire.parse($0) }
    guard case .valid(let information) = parsed else {
      Issue.record("copied thread record did not parse: \(parsed)")
      return
    }
    #expect(information.threadId == lifecycle.mainThread.id)
    #expect(information.processId == 44)
    #expect(information.state == .created)
    #expect(information.qos == 2)

    guard let stale = ThreadExecutionToken(
      id: lifecycle.mainThread.id,
      generation: lifecycle.mainThread.generation &+ 1)
    else {
      Issue.record("stale token construction failed")
      return
    }
    var copyCalls = 0
    let unknown = scratchBytes.withUnsafeMutableBytes { scratch in
      TaskObjectInformationCopyPublication.publishThread(
        lifecycle,
        token: stale,
        request: request,
        scratch: scratch,
        copyToUser: { _, _ in
          copyCalls += 1
          return true
        })
    }
    #expect(unknown == .unknownObject)
    #expect(copyCalls == 0)
  }
}

@Test func jobInformationCopyPublicationUsesExactLiveJobAndCopiesItsRecord() throws {
  copyPublicationJobs { jobs in
    guard let request = copyPublicationRequest(topic: .job, capacity: 64) else {
      Issue.record("request construction failed")
      return
    }
    var scratchBytes = [UInt8](repeating: 0, count: 64)
    var copiedBytes: [UInt8] = []
    let outcome = scratchBytes.withUnsafeMutableBytes { scratch in
      TaskObjectInformationCopyPublication.publishJob(
        jobs,
        job: 2,
        request: request,
        scratch: scratch,
        copyToUser: { _, bytes in
          copiedBytes = Array(bytes)
          return true
        })
    }
    #expect(outcome == .written(byteCount: 48))
    let parsed = copiedBytes.withUnsafeBytes { JobInformationWire.parse($0) }
    guard case .valid(let information) = parsed else {
      Issue.record("copied job record did not parse: \(parsed)")
      return
    }
    #expect(information.jobId == 2)
    #expect(information.parentJobId == 1)
    #expect(information.state == .active)

    var copyCalls = 0
    let unknown = scratchBytes.withUnsafeMutableBytes { scratch in
      TaskObjectInformationCopyPublication.publishJob(
        jobs,
        job: 99,
        request: request,
        scratch: scratch,
        copyToUser: { _, _ in
          copyCalls += 1
          return true
        })
    }
    #expect(unknown == .unknownObject)
    #expect(copyCalls == 0)
  }
}
