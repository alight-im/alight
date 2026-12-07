import TarwinObject
import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

@testable import TarwinTrace

private func enableLifecycleBenchmarkNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private final class EnableLifecycleObjectBox {
  let object: UnsafeMutablePointer<ObjectHeader>
  let storage: RingStorage
  let allocation: UserTraceEnableObjectAllocation
  private var destroyed = false

  init?(ownerJob: UInt64, bitmapBytes: UInt64) {
    let source = KoidSource()
    guard let header = ObjectHeader(
      source: source, ownerJob: ownerJob, kind: TarwinKind.memory,
      maximumRights: UserTraceMemoryRights.enableMaximum)
    else { return nil }
    let object = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    object.initialize(to: header)
    let storage = RingStorage(bytes: 4096)
    guard let allocation = UserTraceEnableObjectAllocation(
      header: UnsafePointer(object), region: storage.buffer, bitmapBytes: bitmapBytes)
    else {
      #expect(object.pointee.release() == .destroy)
      object.deinitialize(count: 1)
      object.deallocate()
      return nil
    }
    self.object = object
    self.storage = storage
    self.allocation = allocation
  }

  var key: UInt { UInt(bitPattern: object) }

  func destroy() -> Bool {
    guard !destroyed else { return false }
    destroyed = true
    guard object.pointee.release() == .destroy else { return false }
    object.deinitialize(count: 1)
    object.deallocate()
    return true
  }
}

private final class EnableLifecycleWorld {
  var events: [String] = []
  var ownerJobs: [UInt64] = []
  var boxes: [UInt: EnableLifecycleObjectBox] = [:]
  var failCreate = false
  var failServiceMap = false
  var failProcessMap = false
  var corruptServiceMap = false
  var corruptProcessMap = false
  var provider: UserTraceEnableObjectProvider!
  var mapper: UserTraceEnableObjectMapper!
  let corruptMapping = RingStorage(bytes: 4096, fill: 0x5c)

  init() {
    provider = UserTraceEnableObjectProvider(context: nil) { [unowned self] _, owner, bytes in
      self.events.append("create")
      self.ownerJobs.append(owner)
      guard !self.failCreate,
        let box = EnableLifecycleObjectBox(ownerJob: owner, bitmapBytes: bytes)
      else { return nil }
      self.boxes[box.key] = box
      return box.allocation
    }
    mapper = UserTraceEnableObjectMapper(
      context: nil,
      mapService: { [unowned self] _, allocation in
        let initialized = allocation.region.allSatisfy { $0 == 0 }
        self.events.append(initialized ? "service-map-zero" : "service-map-nonzero")
        guard !self.failServiceMap else { return nil }
        if self.corruptServiceMap { return self.corruptMapping.buffer }
        return allocation.region
      },
      mapProcess: { [unowned self] _, _, allocation in
        self.events.append("process-map")
        guard !self.failProcessMap else { return nil }
        if self.corruptProcessMap {
          return UnsafeMutableRawBufferPointer(
            start: self.corruptMapping.buffer.baseAddress, count: 8)
        }
        return allocation.region
      },
      unmapService: { [unowned self] _, facts in
        self.events.append(facts.serviceMapping != nil ? "service-unmap" : "service-unmap-missing")
      },
      unmapProcess: { [unowned self] _, _ in
        self.events.append("process-unmap")
      },
      releaseObject: { [unowned self] _, facts in
        let key = UInt(bitPattern: facts.header)
        guard let box = self.boxes.removeValue(forKey: key), box.destroy() else {
          self.events.append("release-missing")
          return
        }
        self.events.append("release")
      })
  }

  func makeLifecycle() -> UserTraceEnableObjectLifecycle {
    UserTraceEnableObjectLifecycle(provider: provider, mapper: mapper)
  }

  var liveObjectCount: Int { boxes.count }
}

private final class EnableObjectSpaceBox {
  let storage: UnsafeMutableBufferPointer<UserTraceEnableObjectEntry>
  let space: UserTraceEnableObjectSpace

  init?(entries: Int) {
    let storage = UnsafeMutableBufferPointer<UserTraceEnableObjectEntry>.allocate(
      capacity: entries)
    guard let space = UserTraceEnableObjectSpace(entries: storage) else {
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

private func installEnableService(
  _ world: EnableLifecycleWorld,
  _ lifecycle: inout UserTraceEnableObjectLifecycle,
  bitmapBytes: UInt64 = 1024
) -> UserTraceEnableObjectInstallation? {
  guard case .success(let installation) = lifecycle.installService(
    ownerJob: 71, bitmapBytes: bitmapBytes)
  else { return nil }
  return installation
}

private func serviceFailure(
  _ result: Result<UserTraceEnableObjectInstallation, UserTraceEnableObjectInstallError>,
  _ error: UserTraceEnableObjectInstallError
) -> Bool {
  guard case .failure(let actual) = result else { return false }
  return actual == error
}

private func processFailure(
  _ result: Result<UserTraceEnableProcessInstallation, UserTraceEnableProcessInstallError>,
  _ error: UserTraceEnableProcessInstallError
) -> Bool {
  guard case .failure(let actual) = result else { return false }
  return actual == error
}

@Test func userTraceEnableLifecycleInstallsPublishesReadsWithdrawsAndClosesExactlyOnce() throws {
  let world = EnableLifecycleWorld()
  var lifecycle = world.makeLifecycle()
  let box = try #require(EnableObjectSpaceBox(entries: 2))
  let space = box.space
  guard let installation = installEnableService(world, &lifecycle) else {
    Issue.record("enable service installation refused")
    return
  }
  #expect(installation.memoryObject != 0)
  #expect(world.ownerJobs == [71])
  #expect(world.events == ["create", "service-map-zero"])

  let references = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: 1024 * 8)
  defer { references.deallocate() }
  var writer = try #require(installation.writer(references: references))
  let writerEnabled = writer.enable(hash: 77)
  #expect(writerEnabled)

  let key = UserTraceProcessKey(slot: 1, koid: 91)
  guard case .success(let processInstallation) = lifecycle.publishProcess(key, space: space) else {
    Issue.record("process enable association refused")
    return
  }
  #expect(processInstallation.token.process == key.koid)
  #expect(processInstallation.memoryObject == installation.memoryObject)
  #expect(processInstallation.reader() != nil)
  #expect(space.activeCount == 1)
  guard let association = space.association(process: key),
    let mapping = UserTraceEnableObjectMapping(
      mapping: association.mapping, bitmapBytes: association.bitmapBytes),
    let reader = UserTraceEnableReader(bitmap: UnsafeRawBufferPointer(mapping.bitmap))
  else {
    Issue.record("published process association missing or unreadable")
    return
  }
  #expect(association.memoryObject == installation.memoryObject)
  #expect(reader.enabled(hash: 77))

  guard let teardown = lifecycle.withdrawProcess(key, space: space) else {
    Issue.record("process enable withdrawal missing")
    return
  }
  #expect(teardown.process == key.koid)
  #expect(teardown.memoryObject == installation.memoryObject)
  #expect(space.activeCount == 0)
  let closed = lifecycle.close(space: space)
  #expect(closed)
  #expect(world.events == [
    "create", "service-map-zero", "process-map", "process-unmap",
    "service-unmap", "release",
  ])
  #expect(world.liveObjectCount == 0)
}

@Test func userTraceEnableLifecycleRollsBackServiceAndProcessFailuresExactlyOnce() throws {
  do {
    let world = EnableLifecycleWorld()
    world.failServiceMap = true
    var lifecycle = world.makeLifecycle()
    let result = lifecycle.installService(ownerJob: 70, bitmapBytes: 1024)
    #expect(serviceFailure(result, .serviceMappingUnavailable))
    #expect(world.events == ["create", "service-map-zero", "release"])
    #expect(world.liveObjectCount == 0)
  }

  do {
    let world = EnableLifecycleWorld()
    world.corruptServiceMap = true
    var lifecycle = world.makeLifecycle()
    let result = lifecycle.installService(ownerJob: 70, bitmapBytes: 1024)
    #expect(serviceFailure(result, .invalidServiceMapping))
    #expect(world.events == [
      "create", "service-map-zero", "service-unmap", "release",
    ])
    #expect(world.liveObjectCount == 0)
  }

  do {
    let world = EnableLifecycleWorld()
    var lifecycle = world.makeLifecycle()
    let box = try #require(EnableObjectSpaceBox(entries: 1))
    let space = box.space
    #expect(installEnableService(world, &lifecycle) != nil)
    world.failProcessMap = true
    let result = lifecycle.publishProcess(
      UserTraceProcessKey(slot: 0, koid: 44), space: space)
    #expect(processFailure(result, .processMappingUnavailable))
    #expect(space.activeCount == 0)
    let closed = lifecycle.close(space: space)
    #expect(closed)
    #expect(world.events == [
      "create", "service-map-zero", "process-map", "service-unmap", "release",
    ])
  }

  do {
    let world = EnableLifecycleWorld()
    var lifecycle = world.makeLifecycle()
    let box = try #require(EnableObjectSpaceBox(entries: 1))
    let space = box.space
    #expect(installEnableService(world, &lifecycle) != nil)
    world.corruptProcessMap = true
    let result = lifecycle.publishProcess(
      UserTraceProcessKey(slot: 0, koid: 44), space: space)
    #expect(processFailure(result, .invalidProcessMapping))
    #expect(space.activeCount == 0)
    let closed = lifecycle.close(space: space)
    #expect(closed)
    #expect(world.events == [
      "create", "service-map-zero", "process-map", "process-unmap",
      "service-unmap", "release",
    ])
  }
}

@Test func userTraceEnableAssociationsAreGenerationExactAndCloseWaitsForProcesses() throws {
  let world = EnableLifecycleWorld()
  var lifecycle = world.makeLifecycle()
  let box = try #require(EnableObjectSpaceBox(entries: 1))
  let space = box.space
  guard installEnableService(world, &lifecycle) != nil else {
    Issue.record("enable service installation refused")
    return
  }

  guard case .success(let first) = lifecycle.publishProcess(
    UserTraceProcessKey(slot: 0, koid: 10), space: space)
  else {
    Issue.record("first process association refused")
    return
  }
  let duplicate = lifecycle.publishProcess(
    UserTraceProcessKey(slot: 0, koid: 11), space: space)
  #expect(processFailure(duplicate, .associationUnavailable))
  #expect(space.activeCount == 1)
  let closeWithProcess = lifecycle.close(space: space)
  #expect(!closeWithProcess)

  let firstWithdrawn = lifecycle.withdrawProcess(first.token, space: space) != nil
  #expect(firstWithdrawn)
  #expect(space.activeCount == 0)
  guard case .success(let replacement) = lifecycle.publishProcess(
    UserTraceProcessKey(slot: 0, koid: 11), space: space)
  else {
    Issue.record("replacement process association refused")
    return
  }
  #expect(replacement.token.generation != first.token.generation)
  let staleTokenWithdrawn = lifecycle.withdrawProcess(first.token, space: space) != nil
  #expect(!staleTokenWithdrawn)
  let staleProcessWithdrawn = lifecycle.withdrawProcess(
    UserTraceProcessKey(slot: 0, koid: 10), space: space) != nil
  #expect(!staleProcessWithdrawn)
  #expect(space.activeCount == 1)
  let replacementWithdrawn = lifecycle.withdrawProcess(replacement.token, space: space) != nil
  #expect(replacementWithdrawn)
  let closed = lifecycle.close(space: space)
  #expect(closed)
  #expect(world.liveObjectCount == 0)
}

@Test func userTraceEnableProcessSeesRecordingAlreadyInProgress() throws {
  let world = EnableLifecycleWorld()
  var lifecycle = world.makeLifecycle()
  let box = try #require(EnableObjectSpaceBox(entries: 1))
  let space = box.space
  guard let installation = installEnableService(world, &lifecycle) else {
    Issue.record("enable service installation refused")
    return
  }
  let references = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: 1024 * 8)
  defer { references.deallocate() }
  var writer = try #require(installation.writer(references: references))
  let writerEnabled = writer.enable(hash: 1234)
  #expect(writerEnabled)

  let key = UserTraceProcessKey(slot: 0, koid: 88)
  guard case .success = lifecycle.publishProcess(key, space: space),
    let association = space.association(process: key),
    let mapping = UserTraceEnableObjectMapping(
      mapping: association.mapping, bitmapBytes: association.bitmapBytes),
    let reader = UserTraceEnableReader(bitmap: UnsafeRawBufferPointer(mapping.bitmap))
  else {
    Issue.record("process admission during recording failed")
    return
  }
  #expect(reader.enabled(hash: 1234))
  #expect(!mapping.zeroed)
  let withdrawn = lifecycle.withdrawProcess(key, space: space) != nil
  #expect(withdrawn)
  let closed = lifecycle.close(space: space)
  #expect(closed)
}

@Test func recordingControlReachesProcessReadersThroughTheCanonicalEnableObject() throws {
  let world = EnableLifecycleWorld()
  var lifecycle = world.makeLifecycle()
  let box = try #require(EnableObjectSpaceBox(entries: 1))
  let space = box.space
  guard let installation = installEnableService(world, &lifecycle) else {
    Issue.record("enable service installation refused")
    return
  }
  let references = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: 1024 * 8)
  var slotStorage = [TraceRecordingControlSlot](
    repeating: TraceRecordingControlSlot(), count: 4)
  var freeStorage = [UInt16](repeating: 0, count: 4)
  defer { references.deallocate() }

  let key = UserTraceProcessKey(slot: 0, koid: 902)
  slotStorage.withUnsafeMutableBufferPointer { slots in
    freeStorage.withUnsafeMutableBufferPointer { freeSlots in
      guard let bitmap = installation.writer(references: references),
        var control = TraceRecordingControl(
          bitmap: bitmap, slots: slots, freeSlots: freeSlots)
      else {
        Issue.record("canonical enable writer did not make recording control")
        return
      }
      let gate = KernelTraceGate()
      guard case .success(let token) = control.start(
        kernelCount: 0, kernelKind: { _ in nil },
        userCount: 1, userHash: { _ in 77 }, gate: gate)
      else {
        Issue.record("user-category recording refused")
        return
      }
      guard case .success = lifecycle.publishProcess(key, space: space),
        let association = space.association(process: key),
        let mapping = UserTraceEnableObjectMapping(
          mapping: association.mapping, bitmapBytes: association.bitmapBytes),
        let reader = UserTraceEnableReader(bitmap: UnsafeRawBufferPointer(mapping.bitmap))
      else {
        Issue.record("active recording process admission failed")
        return
      }
      #expect(reader.enabled(hash: 77))
      let stopped = control.stop(token, gate: gate)
      #expect(stopped)
      #expect(!reader.enabled(hash: 77))
    }
  }
  let withdrawn = lifecycle.withdrawProcess(key, space: space) != nil
  #expect(withdrawn)
  let closed = lifecycle.close(space: space)
  #expect(closed)
}

/// Scale benchmark for enable-bitmap process admission and exit. Mapping,
/// indexed publication, generation lookup, withdrawal and unmapping must
/// remain constant in machine process slots and replacement history; process
/// lifecycle work cannot scan the object table or prior generations.
@Test func userTraceEnableLifecycleCostDoesNotGrowWithProcessSlotsOrHistory() throws {
  func cost(entries: Int, history: Int) throws -> Double {
    let world = EnableLifecycleWorld()
    var lifecycle = world.makeLifecycle()
    guard let box = EnableObjectSpaceBox(entries: entries) else {
      Issue.record("enable association space was refused")
      return .infinity
    }
    let space = box.space
    guard installEnableService(world, &lifecycle) != nil else { return .infinity }
    var process: UInt64 = 1_000
    func operation() -> Bool {
      process &+= 1
      let key = UserTraceProcessKey(slot: 0, koid: process)
      guard case .success(let processInstallation) = lifecycle.publishProcess(key, space: space)
      else { return false }
      return lifecycle.withdrawProcess(processInstallation.token, space: space) != nil
    }
    for _ in 0..<history {
      guard operation() else { return .infinity }
    }
    let batch = 64
    var best = UInt64.max
    for _ in 0..<4 {
      let start = enableLifecycleBenchmarkNanoseconds()
      for _ in 0..<batch {
        guard operation() else { return .infinity }
      }
      best = min(best, enableLifecycleBenchmarkNanoseconds() - start)
    }
    let closed = lifecycle.close(space: space)
    #expect(closed)
    #expect(world.liveObjectCount == 0)
    return Double(best) / Double(batch)
  }

  let small = try cost(entries: 4, history: 0)
  let large = try cost(entries: 65_536, history: 512)
  print("user trace enable lifecycle: 4 slots \(small) ns/operation; 65,536 slots after 512 replacements \(large) ns/operation")
  #expect(large <= small * 8 + 20_000)
}
