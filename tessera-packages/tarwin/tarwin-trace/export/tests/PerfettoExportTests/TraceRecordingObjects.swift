import Synchronization
import TarwinTrace
import Testing

@testable import PerfettoExport

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func recordingObjectNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func publicationSucceeded(
  _ result: Result<Void, PerfettoTraceRecordingPublicationError>
) -> Bool {
  if case .success = result { return true }
  return false
}

private func publicationFailed(
  _ result: Result<Void, PerfettoTraceRecordingPublicationError>,
  _ expected: PerfettoTraceRecordingPublicationError
) -> Bool {
  guard case .failure(let actual) = result else { return false }
  return actual == expected
}

private final class RecordingObjectRing {
  let storage: UnsafeMutableRawBufferPointer
  var writer: UserTraceThreadRing

  init?(capacity: UInt64 = 64, thread: UInt64 = 1) {
    guard let bytes = UserTraceRingLayout.regionBytes(capacity: capacity) else { return nil }
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(bytes), alignment: 4096)
    guard let writer = UserTraceThreadRing(region: storage, capacity: capacity, thread: thread)
    else {
      storage.deallocate()
      return nil
    }
    self.storage = storage
    self.writer = writer
  }

  deinit { storage.deallocate() }

  func produce(monotonic: UInt64, thread: UInt64) -> UserTraceWriteResult {
    writer.write(
      enabled: true, currentThread: thread, { monotonic }, .instant, 0, 0,
      3, { UInt8(97 + Int($0)) }, 4, { UInt8(110 + Int($0)) }, 0, { _ in 0 })
  }
}

private final class RecordingObjectsWorld {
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

  init?(
    recordingSlots: Int = 4,
    evidenceUserCapacity: Int = 4,
    associationCapacity: Int = 4
  ) {
    guard let traceBytes = KernelTraceRings.storageBytes(cpus: 1, capacity: 64),
      let logBytes = KernelLog.storageBytes(capacity: 64)
    else { return nil }
    traceStorage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(traceBytes), alignment: 4096)
    logStorage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(logBytes), alignment: 4096)
    bitmapStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: 8, alignment: 8)
    bitmapReferences = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: 64)
    slotStorage = UnsafeMutableBufferPointer<TraceRecordingControlSlot>.allocate(
      capacity: recordingSlots)
    freeStorage = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: recordingSlots)
    guard let rings = KernelTraceRings(storage: traceStorage, cpus: 1, capacity: 64),
      let log = KernelLog(
        storage: logStorage, capacity: 64, filter: KernelLogFilter(defaultLevel: .trace)),
      let traceRegion = rings.ringRegion(cpu: 0),
      UserTraceEnableMemory(region: bitmapStorage, bitmapBytes: 8) != nil,
      let bitmap = UserTraceEnableBitmap(bitmap: bitmapStorage, references: bitmapReferences),
      let control = TraceRecordingControl(
        bitmap: bitmap, slots: slotStorage, freeSlots: freeStorage),
      let evidence = PerfettoTraceEvidence(
        logMapping: log.ringRegion, traceMappings: [traceRegion],
        userCapacity: evidenceUserCapacity, counterCapacity: 8),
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
  }

  deinit {
    traceStorage.deallocate()
    logStorage.deallocate()
    bitmapStorage.deallocate()
    bitmapReferences.deallocate()
    slotStorage.deallocate()
    freeStorage.deallocate()
  }

  func publish(
    _ ring: RecordingObjectRing, thread: UInt64, memoryObject: UInt64
  ) -> Result<Void, PerfettoTraceRecordingPublicationError> {
    objects.publishUserTraceRing(
      mapping: ring.storage, thread: thread, memoryObject: memoryObject,
      evidence: &evidence)
  }

  func withdraw(thread: UInt64) -> PerfettoTraceRecordingObjectWithdrawal? {
    objects.withdrawUserTraceRing(thread: thread, evidence: &evidence)
  }

  func start(userHash: UInt64 = 1) -> Result<TraceRecordingToken, PerfettoTraceRecordingStartError> {
    objects.startRecording(
      control: &control,
      kernelCount: 1, kernelKind: { _ in .contextSwitch },
      userCount: 1, userHash: { _ in userHash },
      gate: rings.gate, evidence: &evidence)
  }

  func stop(_ token: TraceRecordingToken) -> Bool {
    objects.stopRecording(token, control: &control, gate: rings.gate, evidence: &evidence)
  }

  func userEnabled(hash: UInt64) -> Bool {
    control.userCategoryEnabled(hash: hash)
  }

  func kernelEnabled(_ kind: TraceKind) -> Bool {
    rings.gate.enabled(kind)
  }

  var controlActiveCount: Int { control.activeCount }

  func ringPublished(thread: UInt64) -> Bool {
    objects.published(thread: thread)
  }

  func ringAttached(thread: UInt64) -> Bool {
    objects.attached(thread: thread)
  }

  func ringToken(thread: UInt64) -> PerfettoTraceEvidenceUserToken? {
    objects.token(thread: thread)
  }
}

@Test func recordingObjectsFirstStartAdoptsAndLastStopWithdrawsPublishedRings() throws {
  let world = try #require(RecordingObjectsWorld())
  let first = try #require(RecordingObjectRing())
  let second = try #require(RecordingObjectRing())

  #expect(publicationSucceeded(world.publish(first, thread: 41, memoryObject: 101)))
  #expect(world.ringPublished(thread: 41) && !world.ringAttached(thread: 41))
  #expect(world.evidence.activeUserCount == 0)

  let started = world.start(userHash: 1)
  guard case .success(let firstRecording) = started else {
    Issue.record("first recording refused")
    return
  }
  #expect(world.objects.activeRecordingCount == 1)
  #expect(world.ringAttached(thread: 41))
  #expect(world.evidence.activeUserCount == 1)
  #expect(world.evidence.userToken(thread: 41) == world.ringToken(thread: 41))
  #expect(world.userEnabled(hash: 1))
  #expect(world.kernelEnabled(.contextSwitch))

  #expect(publicationSucceeded(world.publish(second, thread: 42, memoryObject: 102)))
  #expect(world.ringAttached(thread: 42))
  #expect(world.evidence.activeUserCount == 2)

  let overlapping = world.start(userHash: 1)
  guard case .success(let secondRecording) = overlapping else {
    Issue.record("overlapping recording refused")
    return
  }
  #expect(world.objects.activeRecordingCount == 2)
  #expect(world.evidence.activeUserCount == 2)

  #expect(world.stop(firstRecording))
  #expect(world.objects.activeRecordingCount == 1)
  #expect(world.evidence.activeUserCount == 2)
  #expect(world.userEnabled(hash: 1))
  #expect(world.kernelEnabled(.contextSwitch))

  #expect(world.stop(secondRecording))
  #expect(world.objects.activeRecordingCount == 0)
  #expect(world.evidence.activeUserCount == 0)
  #expect(world.objects.publishedRingCount == 2)
  #expect(world.objects.attachedRingCount == 0)
  #expect(!world.userEnabled(hash: 1))
  #expect(!world.kernelEnabled(.contextSwitch))

  let withdrawal = try #require(world.withdraw(thread: 41))
  #expect(withdrawal.thread == 41 && withdrawal.memoryObject == 101)
  #expect(!world.ringPublished(thread: 41))
  #expect(world.objects.publishedRingCount == 1)
}

@Test func recordingObjectsStoppedEvidenceRemainsConsumedFromRingTailAfterReadoption() throws {
  let world = try #require(RecordingObjectsWorld())
  let ring = try #require(RecordingObjectRing(thread: 71))
  #expect(publicationSucceeded(world.publish(ring, thread: 71, memoryObject: 401)))
  guard case .success(let firstRecording) = world.start(userHash: 1) else {
    Issue.record("first recording refused")
    return
  }
  #expect(ring.produce(monotonic: 88, thread: 71) == .stored)
  #expect(world.stop(firstRecording))
  #expect(world.evidence.activeUserCount == 0)

  guard case .success(let secondRecording) = world.start(userHash: 1) else {
    Issue.record("readopting recording refused")
    return
  }
  let token = try #require(world.ringToken(thread: 71))
  var packets: [[UInt8]] = []
  let result = world.evidence.step { packet in
    packets.append(packet)
    return true
  }
  let consumed = world.evidence.userConsumed(token)
  #expect(result == .progress && consumed == 1 && packets.count == 2)
  #expect(world.stop(secondRecording))
}

@Test func recordingObjectsStartAttachmentFailureRollsBackControlAndPartialAdoption() throws {
  let world = try #require(RecordingObjectsWorld(
    evidenceUserCapacity: 1, associationCapacity: 4))
  let first = try #require(RecordingObjectRing())
  let second = try #require(RecordingObjectRing())
  #expect(publicationSucceeded(world.publish(first, thread: 51, memoryObject: 201)))
  #expect(publicationSucceeded(world.publish(second, thread: 52, memoryObject: 202)))

  let result = world.start(userHash: 3)
  #expect(result == .failure(.attachmentUnavailable))
  #expect(world.objects.activeRecordingCount == 0)
  #expect(world.objects.publishedRingCount == 2)
  #expect(world.objects.attachedRingCount == 0)
  #expect(world.evidence.activeUserCount == 0)
  #expect(world.controlActiveCount == 0)
  #expect(!world.userEnabled(hash: 3))
  #expect(!world.kernelEnabled(.contextSwitch))

  // After the failed start nothing was half-installed: the same fixed export
  // capacity still rejects adoption, and removing one association makes the
  // operation atomic rather than merely retryable in a different state.
  #expect(world.withdraw(thread: 52) != nil)
  let retry = world.start(userHash: 3)
  guard case .success(let token) = retry else {
    Issue.record("recording after rollback cleanup refused")
    return
  }
  #expect(world.evidence.activeUserCount == 1)
  #expect(world.stop(token))
}

@Test func recordingObjectsRejectInvalidDuplicateAndOvercapacityAssociations() throws {
  let world = try #require(RecordingObjectsWorld(associationCapacity: 1))
  let ring = try #require(RecordingObjectRing())
  let other = try #require(RecordingObjectRing())
  let malformedStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { malformedStorage.deallocate() }

  #expect(publicationFailed(
    world.objects.publishUserTraceRing(
      mapping: malformedStorage, thread: 61, memoryObject: 301,
      evidence: &world.evidence), .invalidAssociation))
  #expect(publicationFailed(
    world.objects.publishUserTraceRing(
      mapping: ring.storage, thread: 0, memoryObject: 301,
      evidence: &world.evidence), .invalidAssociation))
  #expect(publicationSucceeded(world.publish(ring, thread: 61, memoryObject: 301)))
  #expect(publicationFailed(
    world.publish(other, thread: 61, memoryObject: 302), .duplicateThread))
  #expect(publicationFailed(
    world.publish(other, thread: 62, memoryObject: 301), .duplicateObject))
  #expect(publicationFailed(
    world.objects.publishUserTraceRing(
      mapping: ring.storage, thread: 62, memoryObject: 302,
      evidence: &world.evidence), .duplicateObject))
  #expect(publicationFailed(
    world.publish(other, thread: 62, memoryObject: 302), .capacity))

  #expect(world.withdraw(thread: 61) != nil)
  #expect(publicationSucceeded(world.publish(other, thread: 62, memoryObject: 301)))
  #expect(world.ringPublished(thread: 62))
}

/// Publication and withdrawal are indexed service-directory operations. They
/// must remain flat as the fixed directory approaches a machine-scale entry
/// count and after long replacement history; neither operation may scan empty
/// slots, live rings or recording history.
@Test func recordingObjectPublicationCostDoesNotGrowWithDirectorySizeOrHistory() throws {
  func cost(capacity: Int, history: Int) throws -> Double {
    let world = try #require(RecordingObjectsWorld(
      evidenceUserCapacity: 0, associationCapacity: capacity))
    var population: [RecordingObjectRing] = []
    population.reserveCapacity(capacity)
    for index in 0..<capacity {
      let ring = try #require(RecordingObjectRing())
      population.append(ring)
      if index + 1 < capacity {
        #expect(publicationSucceeded(world.publish(
          ring, thread: UInt64(1_000 + index), memoryObject: UInt64(10_000 + index))))
      }
    }
    guard let spare = population.last else {
      Issue.record("benchmark population missing spare ring")
      return .infinity
    }
    var replacement: UInt64 = 0
    func operation() -> Bool {
      replacement &+= 1
      guard publicationSucceeded(world.publish(
        spare, thread: 900_000 &+ replacement, memoryObject: 910_000 &+ replacement)),
        world.withdraw(thread: 900_000 &+ replacement) != nil
      else { return false }
      return true
    }
    for _ in 0..<history {
      guard operation() else {
        Issue.record("benchmark replacement refused")
        return .infinity
      }
    }
    let batch = 1024
    var best = UInt64.max
    for _ in 0..<4 {
      let start = recordingObjectNanoseconds()
      for _ in 0..<batch {
        guard operation() else {
          Issue.record("measured replacement refused")
          return .infinity
        }
      }
      best = min(best, recordingObjectNanoseconds() - start)
    }
    return Double(best) / Double(batch)
  }

  let small = try cost(capacity: 4, history: 0)
  let large = try cost(capacity: 1024, history: 4096)
  print("recording object publication: 4 entries \(small) ns/op; 1,024 entries after history \(large) ns/op")
  // Validation canonicalizes nothing and touches one already initialized ring
  // header plus fixed-capacity hash directories. The allowance separates a
  // directory scan from shared-machine noise in an unoptimized test build.
  #expect(large <= small * 8 + 20_000)
}
