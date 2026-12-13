import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import TarwinTaskCore
import XCTest

@testable import TarwinTaskLifecycle

private enum BackingStoreTestFailure: Error {
  case construction
}

private func backingKeys() -> ProcessKeySet {
  func key(_ low: UInt64) -> ProcessKey128 { ProcessKey128(low: low, high: low + 1) }
  return ProcessKeySet(
    ia: key(11), ib: key(21), da: key(31), db: key(41), ga: key(51))
}

private func backingLaunch(entitlements: UInt64 = 0) -> ProcessLaunchContract {
  ProcessLaunchContract(
    isa: .aarch64,
    identity: TarwinTaskCore.ProcessIdentity(
      application: 3, process: 44, team: 5, signingSource: .tessera, developerMode: false,
      isMain: true),
    entitlements: entitlements, entitlementCeiling: .max, keys: backingKeys(),
    memoryTagging: .disabled,
    machineMemoryTaggingPresent: false, memoryTaggingSubject: .application, vscale: 0,
    shadowStackConfiguration: ProcessShadowStackConfiguration(
      isa: .aarch64, hardwareShadowStackPresent: true)!,
    syscallRange: SyscallRange(lowerBound: 0x1000, upperBound: 0x2000)!,
    bootstrapChannel: 9, startupHandles: 0, launchResource: 10,
    addressSpace: 11, handleTable: 12, processHandle: 13, launcherChannel: 14,
    requiredIsaFeatures: 0, initialMainThreadQoS: 2, startSuspended: false)!
}

private func backingThreadContract(id: UInt64) -> ThreadCreateContract {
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

private func backingRuntime(id: UInt64) -> ThreadRuntimeState {
  let page = TaskISA.aarch64.pageSize
  let base = page * (32 + id * 16)
  let top = base + page * 8
  return ThreadRuntimeState(
    isa: .aarch64, tcb: top + page,
    availableUnits: .architecturallyPossible(for: .aarch64))!
}

private func backingPolicy() -> JobPolicy {
  JobPolicy(
    memoryLimit: .max, jetsamBand: 0, qosCeiling: 5,
    cpuLimitPpb: 1_000_000_000, cpuWindowNS: 1_000_000,
    ioCeiling: .max, maximumProcesses: 64,
    maximumThreadsPerProcess: 8, maximumHandlesPerProcess: 1_024,
    entitlementCeiling: .max, killOnClose: false)!
}

private func backingRequest(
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

/// User-copy test primitive writing into host memory inside the canonical
/// request's fake user range.
private final class BackingCopyPrimitive: UserCopyPrimitive {
  let base: UInt64
  var memory: [UInt8]
  var storeCalls = 0
  var failStores = false

  init(base: UInt64, byteCount: Int) {
    self.base = base
    memory = [UInt8](repeating: 0, count: byteCount)
  }

  func loadUserByte(from address: UInt64) -> UInt8? { nil }
  func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool { false }
  func loadUserBytes(
    from address: UInt64, into destination: UnsafeMutableRawBufferPointer
  ) -> Bool { false }

  func storeUserBytes(_ source: UnsafeRawBufferPointer, to address: UInt64) -> Bool {
    storeCalls += 1
    guard !failStores, address >= base else { return false }
    let start = Int(address - base)
    guard start <= memory.count, source.count <= memory.count - start else { return false }
    for (offset, byte) in source.enumerated() { memory[start + offset] = byte }
    return true
  }
}

/// Pinned backing-store fixture. Object headers are minted first so the
/// never-reused koids they issue are the identities carried by the job table,
/// the lifecycle and the association store — the production ordering in
/// which the execution owner records object identity rather than choosing it.
final class BackingStoreFixture {
  let sourceStorage = UnsafeMutablePointer<KoidSource>.allocate(capacity: 1)
  let objects = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 4)
  var initializedObjects = 0
  var threadStorage = [ThreadExecutionSlot](repeating: ThreadExecutionSlot(), count: 4)
  var secondThreadStorage = [ThreadExecutionSlot](repeating: ThreadExecutionSlot(), count: 4)
  var jobStorage = [JobSlot](repeating: JobSlot(), count: 4)
  var slotStorage = [LifecycleTaskExecutionBackingSlot](
    repeating: LifecycleTaskExecutionBackingSlot(), count: 1)
  var associationStorage = [TaskExecutionObjectAssociationSlot](
    repeating: TaskExecutionObjectAssociationSlot(), count: 8)

  var processKoid: UInt64 { objects[1].koid }
  var threadKoid: UInt64 { objects[2].koid }
  var secondProcessKoid: UInt64 { objects[3].koid }
  var processObject: UnsafePointer<ObjectHeader> { UnsafePointer(objects + 1) }
  var threadObject: UnsafePointer<ObjectHeader> { UnsafePointer(objects + 2) }

  init() throws {
    sourceStorage.initialize(to: KoidSource())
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
      source: sourceStorage.pointee, ownerJob: objects[0].koid, kind: TarwinKind.process,
      maximumRights: TarwinObjectRights.processObjectCeiling)!)
    initializedObjects += 1
  }

  deinit {
    for index in 0..<initializedObjects { (objects + index).deinitialize(count: 1) }
    objects.deallocate()
    sourceStorage.deinitialize(count: 1)
    sourceStorage.deallocate()
  }

  /// Run `body` with the pinned job table, process lifecycle, directory and
  /// backing storage all live and stable in address. The job koids are the
  /// minted object identities, so job-object information resolution exercises
  /// the real indexed job-table edge.
  func withStore<T>(
    entitlements: UInt64 = 0,
    _ body: (
      UnsafeMutablePointer<ProcessExecutionLifecycle>,
      UnsafeMutablePointer<ProcessExecutionLifecycle>,
      UnsafeMutablePointer<JobTable>,
      UnsafeMutablePointer<TaskExecutionObjectDirectory>,
      UnsafeMutablePointer<LifecycleTaskExecutionBackingStorage>
    ) throws -> T
  ) throws -> T {
    try jobStorage.withUnsafeMutableBufferPointer { jobBuffer in
      try threadStorage.withUnsafeMutableBufferPointer { threadBuffer in
        try secondThreadStorage.withUnsafeMutableBufferPointer { secondThreadBuffer in
          try slotStorage.withUnsafeMutableBufferPointer { slotBuffer in
            try associationStorage.withUnsafeMutableBufferPointer { associationBuffer in
              var jobs = JobTable(storage: jobBuffer)
              guard jobs.createRoot(id: objects[0].koid, policy: backingPolicy())
              else { throw BackingStoreTestFailure.construction }
              guard var lifecycle = ProcessExecutionLifecycle(
                threadStorage: threadBuffer,
                launch: backingLaunch(entitlements: entitlements),
                job: objects[0].koid,
                processObjectKoid: processKoid,
                jobs: jobs,
                startTime: 123_456,
                initialResidentBytes: 128 * 1024,
                initialMappedBytes: 256 * 1024,
                mainThreadID: threadKoid,
                mainThreadContract: backingThreadContract(id: threadKoid),
                mainThreadRuntime: backingRuntime(id: threadKoid)),
                var secondLifecycle = ProcessExecutionLifecycle(
                  threadStorage: secondThreadBuffer,
                  launch: backingLaunch(entitlements: entitlements),
                  job: objects[0].koid,
                  processObjectKoid: secondProcessKoid,
                  jobs: jobs,
                  startTime: 223_456,
                  initialResidentBytes: 64 * 1024,
                  initialMappedBytes: 128 * 1024,
                  mainThreadID: threadKoid,
                  mainThreadContract: backingThreadContract(id: threadKoid),
                  mainThreadRuntime: backingRuntime(id: threadKoid))
              else { throw BackingStoreTestFailure.construction }
              var directory = TaskExecutionObjectDirectory(storage: associationBuffer)
              return try withUnsafeMutablePointer(to: &jobs) { jobsPointer in
                try withUnsafeMutablePointer(to: &lifecycle) { lifecyclePointer in
                  try withUnsafeMutablePointer(to: &secondLifecycle) { secondLifecyclePointer in
                    try withUnsafeMutablePointer(to: &directory) { directoryPointer in
                      var storage = LifecycleTaskExecutionBackingStorage(
                        slotStorage: slotBuffer,
                        directory: directoryPointer,
                        jobs: jobsPointer)
                      return try withUnsafeMutablePointer(to: &storage) { storagePointer in
                        try body(
                          lifecyclePointer, secondLifecyclePointer, jobsPointer,
                          directoryPointer, storagePointer)
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}

final class LifecycleExecutionBackingStoreTests: XCTestCase {
  func testProcessAdmissionResolvesTheExactLifecycleThroughTheCapability() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, _, directory, storage in
      guard case .admitted(let owner) = storage.pointee.admitProcess(
        objectKoid: fixture.processKoid, lifecycle: lifecycle)
      else {
        XCTFail("process admission refused")
        return
      }
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)
      let resolved = backing.withProcessLifecycle(owner: owner) { candidate in
        candidate.processObjectKoid
      }
      XCTAssertEqual(resolved, fixture.processKoid)
      XCTAssertEqual(
        directory.pointee.owner(forProcessObjectKoid: fixture.processKoid), owner)
    }
  }

  func testAdmissionRefusalsAreExactAndCapacityRecyclesAfterWithdrawal() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, _, _, storage in
      XCTAssertEqual(
        storage.pointee.admitProcess(objectKoid: 0, lifecycle: lifecycle), .invalidObject)

      guard case .admitted(let firstOwner) = storage.pointee.admitProcess(
        objectKoid: fixture.processKoid, lifecycle: lifecycle)
      else {
        XCTFail("first admission refused")
        return
      }
      XCTAssertEqual(
        storage.pointee.admitProcess(objectKoid: fixture.processKoid, lifecycle: lifecycle),
        .duplicateObject)

      // Exact withdrawal recycles the owner token: the readmission of the
      // same association must reuse the withdrawn slot rather than consuming
      // the remaining free one.
      XCTAssertEqual(
        storage.pointee.withdrawProcess(objectKoid: fixture.processKoid, owner: firstOwner + 1),
        .ownerMismatch)
      XCTAssertEqual(
        storage.pointee.withdrawProcess(objectKoid: fixture.processKoid, owner: firstOwner),
        .removed)
      guard case .admitted(let recycledOwner) = storage.pointee.admitProcess(
        objectKoid: fixture.processKoid, lifecycle: lifecycle)
      else {
        XCTFail("readmission after exact withdrawal refused")
        return
      }
      XCTAssertEqual(recycledOwner, firstOwner)
    }
  }

  func testLifecycleObjectMismatchIsRefusedBeforeAssociation() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, _, directory, storage in
      XCTAssertEqual(
        storage.pointee.admitProcess(objectKoid: fixture.processKoid + 100, lifecycle: lifecycle),
        .lifecycleObjectMismatch)
      XCTAssertNil(directory.pointee.owner(forProcessObjectKoid: fixture.processKoid + 100))
    }
  }

  func testThreadAssociationOrderingAndWithdrawalEvidence() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, _, directory, storage in
      XCTAssertEqual(
        storage.pointee.admitThread(
          objectKoid: fixture.threadKoid, ownerProcessKoid: fixture.processKoid),
        .unknownProcessOwner)

      guard case .admitted(let owner) = storage.pointee.admitProcess(
        objectKoid: fixture.processKoid, lifecycle: lifecycle)
      else {
        XCTFail("process admission refused")
        return
      }
      XCTAssertEqual(
        storage.pointee.admitThread(
          objectKoid: fixture.threadKoid, ownerProcessKoid: fixture.processKoid),
        .admitted)
      XCTAssertEqual(
        storage.pointee.admitThread(
          objectKoid: fixture.threadKoid, ownerProcessKoid: fixture.processKoid),
        .duplicateObject)

      let evidence = directory.pointee.ownerEvidence(forThreadObjectKoid: fixture.threadKoid)
      XCTAssertEqual(evidence?.owner, owner)
      XCTAssertEqual(evidence?.processObjectKoid, fixture.processKoid)

      XCTAssertEqual(
        storage.pointee.withdrawProcess(objectKoid: fixture.processKoid, owner: owner),
        .threadsRemain)
      XCTAssertEqual(
        storage.pointee.withdrawThread(
          objectKoid: fixture.threadKoid, ownerProcessKoid: fixture.processKoid + 100),
        .ownerMismatch)
      XCTAssertEqual(
        storage.pointee.withdrawThread(
          objectKoid: fixture.threadKoid, ownerProcessKoid: fixture.processKoid),
        .removed)
      XCTAssertEqual(
        storage.pointee.withdrawProcess(objectKoid: fixture.processKoid, owner: owner),
        .removed)
    }
  }

  func testResolutionPublishesCanonicalRecordsThroughTheBackingStore() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, _, directory, storage in
      guard let processRequest = backingRequest(topic: .process, capacity: 96),
        let shortRequest = backingRequest(topic: .process, capacity: 95)
      else {
        XCTFail("request construction failed")
        return
      }
      guard case .admitted = storage.pointee.admitProcess(
        objectKoid: fixture.processKoid, lifecycle: lifecycle)
      else {
        XCTFail("process admission refused")
        return
      }
      XCTAssertEqual(
        storage.pointee.admitThread(
          objectKoid: fixture.threadKoid, ownerProcessKoid: fixture.processKoid),
        .admitted)

      let backing = LifecycleTaskExecutionBackingStore(storage: storage)
      let primitive = BackingCopyPrimitive(base: 0x2000, byteCount: 256)
      let userRange: Range<UInt64> = 0x1000..<0x3000

      let shortOutcome = LifecycleTaskObjectInformationResolution.objectInfo(
        directory: directory.pointee,
        backing: backing,
        copy: primitive,
        userRange: userRange,
        object: fixture.processObject,
        request: shortRequest)
      guard case .bufferTooSmall = shortOutcome else {
        XCTFail("short output did not produce the sizing answer")
        return
      }
      XCTAssertEqual(primitive.storeCalls, 0)

      let outcome = LifecycleTaskObjectInformationResolution.objectInfo(
        directory: directory.pointee,
        backing: backing,
        copy: primitive,
        userRange: userRange,
        object: fixture.processObject,
        request: processRequest)
      guard case .written(let written) = outcome else {
        XCTFail("expected process write, got \(outcome)")
        return
      }
      XCTAssertEqual(written, 96)
      var expected = [UInt8](repeating: 0, count: 96)
      expected.withUnsafeMutableBytes { raw in
        XCTAssertEqual(
          ProcessInformationWire.write(lifecycle.pointee.information, into: raw), .written)
      }
      XCTAssertEqual(Array(primitive.memory[..<96]), expected)
    }
  }

  func testCapacityExhaustionRefusesBeforeAssociationAndRecyclesExactly() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, secondLifecycle, _, directory, storage in
      guard case .admitted(let firstOwner) = storage.pointee.admitProcess(
        objectKoid: fixture.processKoid, lifecycle: lifecycle)
      else {
        XCTFail("first admission refused")
        return
      }
      // The single backing slot is live; a second distinct process cannot
      // admit and must not acquire any directory association.
      XCTAssertEqual(
        storage.pointee.admitProcess(
          objectKoid: fixture.secondProcessKoid, lifecycle: secondLifecycle),
        .capacityExhausted)
      XCTAssertNil(directory.pointee.owner(forProcessObjectKoid: fixture.secondProcessKoid))

      XCTAssertEqual(
        storage.pointee.withdrawProcess(objectKoid: fixture.processKoid, owner: firstOwner),
        .removed)
      guard case .admitted(let recycledOwner) = storage.pointee.admitProcess(
        objectKoid: fixture.secondProcessKoid, lifecycle: secondLifecycle)
      else {
        XCTFail("readmission after exact withdrawal refused")
        return
      }
      XCTAssertEqual(recycledOwner, firstOwner)
      XCTAssertEqual(
        directory.pointee.owner(forProcessObjectKoid: fixture.secondProcessKoid), recycledOwner)
    }
  }

  func testWithdrawnBackingResolvesAsUnsupportedBeforeAnyCopy() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, _, directory, storage in
      guard let processRequest = backingRequest(topic: .process, capacity: 96)
      else {
        XCTFail("request construction failed")
        return
      }
      guard case .admitted(let owner) = storage.pointee.admitProcess(
        objectKoid: fixture.processKoid, lifecycle: lifecycle)
      else {
        XCTFail("process admission refused")
        return
      }
      XCTAssertEqual(
        storage.pointee.withdrawProcess(objectKoid: fixture.processKoid, owner: owner),
        .removed)

      let backing = LifecycleTaskExecutionBackingStore(storage: storage)
      let primitive = BackingCopyPrimitive(base: 0x2000, byteCount: 256)
      let outcome = LifecycleTaskObjectInformationResolution.objectInfo(
        directory: directory.pointee,
        backing: backing,
        copy: primitive,
        userRange: 0x1000..<0x3000,
        object: fixture.processObject,
        request: processRequest)
      guard case .unsupported = outcome else {
        XCTFail("withdrawn process resolved")
        return
      }
      XCTAssertEqual(primitive.storeCalls, 0)
    }
  }
}
