import TarwinObject
import TarwinTrace
import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

@testable import PerfettoExport

private func objectCompositionNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private final class CompositionObjectBox {
  let object: UnsafeMutablePointer<ObjectHeader>
  let storage: UnsafeMutableRawBufferPointer
  let allocation: UserTraceRingObjectAllocation

  init?(ownerJob: UInt64, capacity: UInt64) {
    let source = KoidSource()
    guard let bytes = UserTraceRingLayout.regionBytes(capacity: capacity),
      let header = ObjectHeader(
        source: source, ownerJob: ownerJob, kind: TarwinKind.memory,
        maximumRights: UserTraceMemoryRights.ringMaximum)
    else { return nil }
    let object = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    object.initialize(to: header)
    let storage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(bytes), alignment: 4096)
    storage.initializeMemory(as: UInt8.self, repeating: 0xA5)
    guard let allocation = UserTraceRingObjectAllocation(
      header: UnsafePointer(object), region: storage, capacity: capacity)
    else {
      storage.deallocate()
      #expect(object.pointee.release() == .destroy)
      object.deinitialize(count: 1)
      object.deallocate()
      return nil
    }
    self.object = object
    self.storage = storage
    self.allocation = allocation
  }

  func destroy() -> Bool {
    guard object.pointee.release() == .destroy else { return false }
    object.deinitialize(count: 1)
    object.deallocate()
    return true
  }

  deinit { storage.deallocate() }
}

private final class CompositionSpaceBox {
  let storage: UnsafeMutableBufferPointer<UserTraceRingObjectEntry>
  let space: UserTraceRingObjectSpace

  init?(entries: Int) {
    let storage = UnsafeMutableBufferPointer<UserTraceRingObjectEntry>.allocate(
      capacity: entries)
    guard let space = UserTraceRingObjectSpace(entries: storage) else {
      storage.deallocate()
      return nil
    }
    self.storage = storage
    self.space = space
  }

  deinit {
    if let base = storage.baseAddress {
      base.deinitialize(count: storage.count)
    }
    storage.deallocate()
  }
}

private final class TraceObjectCompositionWorld {
  let traceStorage: UnsafeMutableRawBufferPointer
  let logStorage: UnsafeMutableRawBufferPointer
  let bitmapStorage: UnsafeMutableRawBufferPointer
  let bitmapReferences: UnsafeMutableBufferPointer<UInt16>
  let slotStorage: UnsafeMutableBufferPointer<TraceRecordingControlSlot>
  let freeStorage: UnsafeMutableBufferPointer<UInt16>
  let rings: KernelTraceRings
  let log: KernelLog
  var control: TraceRecordingControl
  var evidence: PerfettoTraceEvidence
  var objects: PerfettoTraceRecordingObjects
  var lifecycle: UserTraceRingObjectLifecycle!
  var boxes: [UInt: CompositionObjectBox] = [:]
  var events: [String] = []

  init?(evidenceUserCapacity: Int = 2, associationCapacity: Int = 2) {
    guard let traceBytes = KernelTraceRings.storageBytes(cpus: 1, capacity: 64),
      let logBytes = KernelLog.storageBytes(capacity: 64)
    else { return nil }
    traceStorage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(traceBytes), alignment: 4096)
    logStorage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(logBytes), alignment: 4096)
    bitmapStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: 8, alignment: 8)
    bitmapReferences = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: 64)
    slotStorage = UnsafeMutableBufferPointer<TraceRecordingControlSlot>.allocate(capacity: 4)
    freeStorage = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: 4)
    guard let rings = KernelTraceRings(storage: traceStorage, cpus: 1, capacity: 64),
      let log = KernelLog(
        storage: logStorage, capacity: 64,
        filter: KernelLogFilter(defaultLevel: .trace)),
      let traceRegion = rings.ringRegion(cpu: 0),
      UserTraceEnableMemory(region: bitmapStorage, bitmapBytes: 8) != nil,
      let bitmap = UserTraceEnableBitmap(bitmap: bitmapStorage, references: bitmapReferences),
      let control = TraceRecordingControl(
        bitmap: bitmap, slots: slotStorage, freeSlots: freeStorage),
      let evidence = PerfettoTraceEvidence(
        logMapping: log.ringRegion, traceMappings: [traceRegion],
        userCapacity: evidenceUserCapacity, counterCapacity: 4),
      let objects = PerfettoTraceRecordingObjects(capacity: associationCapacity)
    else {
      traceStorage.deallocate()
      logStorage.deallocate()
      bitmapStorage.deallocate()
      bitmapReferences.deallocate()
      slotStorage.deallocate()
      freeStorage.deallocate()
      return nil
    }
    self.rings = rings
    self.log = log
    self.control = control
    self.evidence = evidence
    self.objects = objects

    let provider = UserTraceRingObjectProvider(context: nil) { [unowned self] _, owner, capacity in
      self.events.append("create")
      guard let box = CompositionObjectBox(ownerJob: owner, capacity: capacity)
      else { return nil }
      self.boxes[UInt(bitPattern: box.object)] = box
      return box.allocation
    }
    let mapper = UserTraceRingObjectMapper(
      context: nil,
      mapProcess: { _, _, _, allocation in allocation.region },
      mapService: { _, _, _, allocation in allocation.region },
      unmapProcess: { [unowned self] _, _ in self.events.append("process-unmap") },
      unmapService: { [unowned self] _, _ in self.events.append("service-unmap") },
      releaseObject: { [unowned self] _, facts in
        let key = UInt(bitPattern: facts.header)
        guard let box = self.boxes.removeValue(forKey: key), box.destroy() else {
          self.events.append("release-missing")
          return
        }
        self.events.append("release")
      })
    lifecycle = UserTraceRingObjectLifecycle(provider: provider, mapper: mapper)
  }

  deinit {
    traceStorage.deallocate()
    logStorage.deallocate()
    bitmapStorage.deallocate()
    bitmapReferences.deallocate()
    slotStorage.deallocate()
    freeStorage.deallocate()
  }

  func start() -> Result<TraceRecordingToken, PerfettoTraceRecordingStartError> {
    objects.startRecording(
      control: &control,
      kernelCount: 1, kernelKind: { _ in .contextSwitch },
      userCount: 1, userHash: { _ in 1 },
      gate: rings.gate, evidence: &evidence)
  }
}

@Test func kernelUserTraceObjectInstallsIntoExportAndWithdrawsInSafetyOrder() throws {
  let world = try #require(TraceObjectCompositionWorld())
  let spaceBox = try #require(CompositionSpaceBox(entries: 2))
  let key = UserTraceThreadKey(slot: 1, koid: 51)

  let installed = world.objects.installKernelUserTraceRing(
    thread: key, process: 9, ownerJob: 90, capacity: 64,
    lifecycle: world.lifecycle, space: spaceBox.space, evidence: &world.evidence)
  guard case .success(let installation) = installed else {
    Issue.record("paired object installation refused")
    return
  }
  #expect(spaceBox.space.activeCount == 1)
  let publishedBeforeRecording = world.objects.published(thread: key.koid)
  let memoryObject = world.objects.memoryObject(thread: key.koid)
  let mappingBase = world.objects.mapping(thread: key.koid)?.baseAddress
  #expect(publishedBeforeRecording)
  #expect(memoryObject == installation.memoryObject)
  #expect(mappingBase == installation.mappings.service.baseAddress)

  guard case .success(let recording) = world.start() else {
    Issue.record("recording refused")
    return
  }
  let attachedDuringRecording = world.objects.attached(thread: key.koid)
  #expect(attachedDuringRecording)
  #expect(world.evidence.activeUserCount == 1)
  let stopped = world.objects.stopRecording(
    recording, control: &world.control, gate: world.rings.gate,
    evidence: &world.evidence)
  #expect(stopped)
  #expect(world.evidence.activeUserCount == 0)

  let withdrawn = world.objects.withdrawKernelUserTraceRing(
    thread: key, lifecycle: world.lifecycle, space: spaceBox.space,
    evidence: &world.evidence)
  guard case .success(let withdrawal) = withdrawn else {
    Issue.record("paired object withdrawal refused")
    return
  }
  #expect(withdrawal.service.thread == key.koid)
  #expect(withdrawal.kernel.thread == key.koid)
  #expect(world.events == ["create", "service-unmap", "process-unmap", "release"])
  #expect(world.boxes.isEmpty)
  #expect(spaceBox.space.activeCount == 0)
  let publishedAfterWithdrawal = world.objects.published(thread: key.koid)
  #expect(!publishedAfterWithdrawal)
}

@Test func activeRecordingAttachmentFailureRollsBackTheWholeKernelObjectInstall() throws {
  let world = try #require(TraceObjectCompositionWorld(
    evidenceUserCapacity: 0, associationCapacity: 1))
  let spaceBox = try #require(CompositionSpaceBox(entries: 1))
  guard case .success(let recording) = world.start() else {
    Issue.record("empty recording refused")
    return
  }
  let key = UserTraceThreadKey(slot: 0, koid: 77)
  let result = world.objects.installKernelUserTraceRing(
    thread: key, process: 4, ownerJob: 40, capacity: 64,
    lifecycle: world.lifecycle, space: spaceBox.space, evidence: &world.evidence)
  guard case .failure(let installError) = result else {
    Issue.record("install without export attachment unexpectedly succeeded")
    return
  }
  #expect(installError == .service(.attachmentUnavailable))
  #expect(spaceBox.space.activeCount == 0)
  let publishedAfterRollback = world.objects.published(thread: key.koid)
  #expect(!publishedAfterRollback)
  #expect(world.events == ["create", "service-unmap", "process-unmap", "release"])
  #expect(world.boxes.isEmpty)
  let stopped = world.objects.stopRecording(
    recording, control: &world.control, gate: world.rings.gate,
    evidence: &world.evidence)
  #expect(stopped)
}

@Test func mismatchedOrMissingPairedAssociationsRefuseWithdrawalBeforeChangingState() throws {
  let world = try #require(TraceObjectCompositionWorld())
  let spaceBox = try #require(CompositionSpaceBox(entries: 1))
  let key = UserTraceThreadKey(slot: 0, koid: 81)
  let missing = world.objects.withdrawKernelUserTraceRing(
    thread: key, lifecycle: world.lifecycle, space: spaceBox.space,
    evidence: &world.evidence)
  guard case .failure(let missingError) = missing else {
    Issue.record("missing withdrawal unexpectedly succeeded")
    return
  }
  #expect(missingError == .missingKernelAssociation)

  guard case .success(let installation) = world.objects.installKernelUserTraceRing(
    thread: key, process: 9, ownerJob: 90, capacity: 64,
    lifecycle: world.lifecycle, space: spaceBox.space, evidence: &world.evidence)
  else {
    Issue.record("paired object installation refused")
    return
  }
  let wrongThread = UserTraceThreadKey(slot: 0, koid: 82)
  let stale = world.objects.withdrawKernelUserTraceRing(
    thread: wrongThread, lifecycle: world.lifecycle, space: spaceBox.space,
    evidence: &world.evidence)
  guard case .failure(let staleError) = stale else {
    Issue.record("stale withdrawal unexpectedly succeeded")
    return
  }
  #expect(staleError == .missingKernelAssociation)
  #expect(spaceBox.space.activeCount == 1)
  let publishedBeforeFinalWithdrawal = world.objects.published(thread: key.koid)
  #expect(publishedBeforeFinalWithdrawal)

  guard world.objects.withdrawUserTraceRing(thread: key.koid, evidence: &world.evidence) != nil
  else {
    Issue.record("service association did not detach for mismatch setup")
    return
  }
  guard let fakeBytes = UserTraceRingLayout.regionBytes(capacity: 64) else {
    Issue.record("fake ring geometry refused")
    return
  }
  let fakeMapping = UnsafeMutableRawBufferPointer.allocate(
    byteCount: Int(fakeBytes), alignment: 4096)
  defer { fakeMapping.deallocate() }
  guard UserTraceRingMemory(region: fakeMapping, capacity: 64) != nil else {
    Issue.record("fake ring initialization refused")
    return
  }
  guard case .success = world.objects.publishUserTraceRing(
    mapping: fakeMapping, thread: key.koid,
    memoryObject: installation.memoryObject + 1, evidence: &world.evidence)
  else {
    Issue.record("mismatched service publication refused")
    return
  }
  let mismatched = world.objects.withdrawKernelUserTraceRing(
    thread: key, lifecycle: world.lifecycle, space: spaceBox.space,
    evidence: &world.evidence)
  guard case .failure(let mismatchError) = mismatched else {
    Issue.record("mismatched paired withdrawal unexpectedly succeeded")
    return
  }
  #expect(mismatchError == .associationMismatch)
  #expect(spaceBox.space.activeCount == 1)
  guard world.objects.withdrawUserTraceRing(thread: key.koid, evidence: &world.evidence) != nil
  else {
    Issue.record("mismatched service association did not detach")
    return
  }
  guard case .success = world.objects.publishUserTraceRing(
    mapping: installation.mappings.service, thread: key.koid,
    memoryObject: installation.memoryObject, evidence: &world.evidence)
  else {
    Issue.record("original service association did not restore")
    return
  }

  let withdrawn = world.objects.withdrawKernelUserTraceRing(
    thread: key, lifecycle: world.lifecycle, space: spaceBox.space,
    evidence: &world.evidence)
  guard case .success = withdrawn else {
    Issue.record("final paired withdrawal refused")
    return
  }
  #expect(spaceBox.space.activeCount == 0)
}

/// Scale benchmark for the paired kernel-object/service-directory operation.
/// Install and withdraw are indexed by the thread slot and directory keys:
/// their cost must not scan machine thread capacity, service directory
/// capacity or replacement history.
@Test func kernelUserTraceObjectCompositionCostDoesNotGrowWithCapacityOrHistory() throws {
  func cost(entries: Int, history: Int) throws -> Double {
    let world = try #require(TraceObjectCompositionWorld(
      evidenceUserCapacity: 0, associationCapacity: entries))
    let spaceBox = try #require(CompositionSpaceBox(entries: entries))
    var thread: UInt64 = 500
    func operation() -> Bool {
      thread &+= 1
      let key = UserTraceThreadKey(slot: 0, koid: thread)
      guard case .success = world.objects.installKernelUserTraceRing(
        thread: key, process: 4, ownerJob: 40, capacity: 64,
        lifecycle: world.lifecycle, space: spaceBox.space, evidence: &world.evidence),
        case .success = world.objects.withdrawKernelUserTraceRing(
          thread: key, lifecycle: world.lifecycle, space: spaceBox.space,
          evidence: &world.evidence)
      else { return false }
      return true
    }
    for _ in 0..<history {
      guard operation() else { return .infinity }
    }
    let batch = 32
    var best = UInt64.max
    for _ in 0..<4 {
      let start = objectCompositionNanoseconds()
      for _ in 0..<batch {
        guard operation() else { return .infinity }
      }
      best = min(best, objectCompositionNanoseconds() - start)
    }
    return Double(best) / Double(batch)
  }

  let small = try cost(entries: 4, history: 0)
  let large = try cost(entries: 1024, history: 256)
  print("paired user trace object composition: 4 entries \(small) ns/operation; 1,024 entries after history \(large) ns/operation")
  #expect(large <= small * 8 + 20_000)
}
