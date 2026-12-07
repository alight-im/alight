import TarwinObject
import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

@testable import TarwinTrace

private func lifecycleBenchmarkNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private final class LifecycleObjectBox {
  let object: UnsafeMutablePointer<ObjectHeader>
  let storage: RingStorage
  let allocation: UserTraceRingObjectAllocation
  private var destroyed = false

  init?(ownerJob: UInt64, capacity: UInt64) {
    let source = KoidSource()
    guard let bytes = UserTraceRingLayout.regionBytes(capacity: capacity),
      let header = ObjectHeader(
        source: source, ownerJob: ownerJob, kind: TarwinKind.memory,
        maximumRights: UserTraceMemoryRights.ringMaximum)
    else { return nil }
    let object = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    object.initialize(to: header)
    let storage = RingStorage(bytes: bytes)
    guard let allocation = UserTraceRingObjectAllocation(
      header: UnsafePointer(object), region: storage.buffer, capacity: capacity)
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

private final class UserTraceLifecycleWorld {
  var events: [String] = []
  var ownerJobs: [UInt64] = []
  var boxes: [UInt: LifecycleObjectBox] = [:]
  var failCreate = false
  var failProcessMap = false
  var failServiceMap = false
  var corruptProcessMap = false
  var provider: UserTraceRingObjectProvider!
  var mapper: UserTraceRingObjectMapper!
  var lifecycle: UserTraceRingObjectLifecycle!
  let corruptMapping = RingStorage(bytes: 4096, fill: 0)

  init() {
    provider = UserTraceRingObjectProvider(context: nil) { [unowned self] _, owner, capacity in
      self.events.append("create")
      self.ownerJobs.append(owner)
      guard !self.failCreate,
        let box = LifecycleObjectBox(ownerJob: owner, capacity: capacity)
      else { return nil }
      self.boxes[box.key] = box
      return box.allocation
    }
    mapper = UserTraceRingObjectMapper(
      context: nil,
      mapProcess: { [unowned self] _, _, _, allocation in
        let canonical = UserTraceRingView(mapping: allocation.region) != nil
        self.events.append(canonical ? "process-map-canonical" : "process-map-uninitialized")
        guard !self.failProcessMap else { return nil }
        if self.corruptProcessMap { return self.corruptMapping.buffer }
        return allocation.region
      },
      mapService: { [unowned self] _, _, _, allocation in
        let canonical = UserTraceRingView(mapping: allocation.region) != nil
        self.events.append(canonical ? "service-map-canonical" : "service-map-uninitialized")
        guard !self.failServiceMap else { return nil }
        return allocation.region
      },
      unmapProcess: { [unowned self] _, facts in
        self.events.append(facts.processMapping != nil ? "process-unmap" : "process-unmap-missing")
      },
      unmapService: { [unowned self] _, facts in
        self.events.append(facts.serviceMapping != nil ? "service-unmap" : "service-unmap-missing")
      },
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

  var liveObjectCount: Int { boxes.count }
}

private final class LifecycleSpaceBox {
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

@Test func userTraceLifecycleInstallsMapsPublishesProducesAndWithdrawsExactlyOnce() throws {
  let world = UserTraceLifecycleWorld()
  let box = try #require(LifecycleSpaceBox(entries: 2))
  let space = box.space
  let key = UserTraceThreadKey(slot: 1, koid: 91)

  let installed = world.lifecycle.install(
    thread: key, process: 17, ownerJob: 71, capacity: 64, space: space)
  guard case .success(let installation) = installed else {
    Issue.record("canonical lifecycle installation refused")
    return
  }
  #expect(installation.memoryObject != 0)
  #expect(world.ownerJobs == [71])
  #expect(world.events == ["create", "process-map-canonical", "service-map-canonical"])
  #expect(space.activeCount == 1)
  guard let association = space.association(thread: key) else {
    Issue.record("published lifecycle association missing")
    return
  }
  #expect(association.mappings != nil)
  #expect(association.mappings?.capacity == 64)

  guard var threadRing = UserTraceThreadRing(
    bindingInitialized: installation.mappings.process,
    capacity: 64, thread: key.koid)
  else {
    Issue.record("initialized process mapping did not bind")
    return
  }
  let produced = threadRing.write(
    enabled: true, currentThread: key.koid, { 100 }, .instant, 0, 0,
    3, { UInt8(97 + Int($0)) }, 4, { UInt8(110 + Int($0)) }, 0, { _ in 0 })
  #expect(produced == .stored)
  let serviceView = try #require(UserTraceRingView(mapping: installation.mappings.service))
  #expect(serviceView.head() == 1)

  guard let teardown = world.lifecycle.withdraw(
    installation.token, space: space)
  else {
    Issue.record("lifecycle withdrawal missing")
    return
  }
  #expect(teardown.thread == key.koid && teardown.process == 17)
  #expect(world.events == [
    "create", "process-map-canonical", "service-map-canonical",
    "service-unmap", "process-unmap", "release",
  ])
  #expect(world.liveObjectCount == 0)
  #expect(space.activeCount == 0)
  let repeatedWithdrawal = world.lifecycle.withdraw(installation.token, space: space)
  #expect(repeatedWithdrawal == nil)
}

@Test func userTraceLifecycleRollsBackEveryInstallationFailureExactlyOnce() throws {
  func eventsAfterFailure(
    configure: (UserTraceLifecycleWorld) -> Void,
    occupyingSpace: Bool = false
  ) throws -> (UserTraceRingObjectInstallError?, [String], Int) {
    let world = UserTraceLifecycleWorld()
    configure(world)
    guard let box = LifecycleSpaceBox(entries: 1) else { return (nil, [], -1) }
    let space = box.space
    var firstToken: UserTraceRingObjectToken?
    if occupyingSpace {
      guard case .success(let first) = world.lifecycle.install(
        thread: UserTraceThreadKey(slot: 0, koid: 31), process: 7,
        ownerJob: 70, capacity: 64, space: space)
      else { return (nil, [], -1) }
      firstToken = first.token
      world.events.removeAll()
    }
    let result = world.lifecycle.install(
      thread: UserTraceThreadKey(slot: 0, koid: occupyingSpace ? 32 : 31),
      process: 7, ownerJob: 70, capacity: 64, space: space)
    var error: UserTraceRingObjectInstallError?
    if case .failure(let actual) = result { error = actual }
    if let firstToken {
      let firstWithdrawal = world.lifecycle.withdraw(firstToken, space: space)
      #expect(firstWithdrawal != nil)
    }
    return (error, world.events, world.liveObjectCount)
  }

  let processFailure = try eventsAfterFailure { $0.failProcessMap = true }
  #expect(processFailure.0 == .processMappingUnavailable)
  #expect(processFailure.1 == ["create", "process-map-canonical", "release"])
  #expect(processFailure.2 == 0)

  let serviceFailure = try eventsAfterFailure { $0.failServiceMap = true }
  #expect(serviceFailure.0 == .serviceMappingUnavailable)
  #expect(serviceFailure.1 == [
    "create", "process-map-canonical", "service-map-canonical",
    "process-unmap", "release",
  ])
  #expect(serviceFailure.2 == 0)

  let mappingFailure = try eventsAfterFailure { $0.corruptProcessMap = true }
  #expect(mappingFailure.0 == .invalidMapping)
  #expect(mappingFailure.1 == [
    "create", "process-map-canonical", "service-map-canonical",
    "service-unmap", "process-unmap", "release",
  ])
  #expect(mappingFailure.2 == 0)

  let associationFailure = try eventsAfterFailure(configure: { _ in }, occupyingSpace: true)
  #expect(associationFailure.0 == .associationUnavailable)
  #expect(associationFailure.1 == [
    "create", "process-map-canonical", "service-map-canonical",
    "service-unmap", "process-unmap", "release",
    "service-unmap", "process-unmap", "release",
  ])
  #expect(associationFailure.2 == 0)
}

@Test func userTraceBindingNeverReinitializesAnInstalledRing() throws {
  let bytes = try #require(UserTraceRingLayout.regionBytes(capacity: 64))
  let storage = RingStorage(bytes: bytes)
  #expect(UserTraceRingMemory(region: storage.buffer, capacity: 64) != nil)
  guard var producer = UserTraceThreadRing(
    bindingInitialized: storage.buffer, capacity: 64, thread: 12)
  else {
    Issue.record("initialized storage did not bind")
    return
  }
  let produced = producer.write(
    enabled: true, currentThread: 12, { 50 }, .instant, 0, 0,
    1, { _ in 65 }, 1, { _ in 66 }, 0, { _ in 0 })
  #expect(produced == .stored)
  let before = try #require(UserTraceRingView(mapping: storage.buffer)).head()
  #expect(before == 1)

  guard let rebound = UserTraceThreadRing(
    bindingInitialized: storage.buffer, capacity: 64, thread: 12)
  else {
    Issue.record("initialized storage did not rebind")
    return
  }
  #expect(rebound.memory.consumed() == 0)
  #expect(UserTraceRingView(mapping: storage.buffer)?.head() == before)

  storage.buffer[0] = 0
  if case .some = UserTraceThreadRing(
    bindingInitialized: storage.buffer, capacity: 64, thread: 12)
  {
    Issue.record("corrupt initialized header still bound")
  }
}

/// Scale benchmark for the complete thread-ring object lifecycle. Creation,
/// canonicalization, two mapping operations, indexed publication, withdrawal,
/// two unmaps and exact-once release must remain constant in machine thread
/// slots and replacement history; thread creation or exit cannot scan the
/// object table or prior generations.
@Test func userTraceLifecycleCostDoesNotGrowWithThreadSlotsOrHistory() throws {
  func cost(entries: Int, history: Int) throws -> Double {
    let world = UserTraceLifecycleWorld()
    guard let box = LifecycleSpaceBox(entries: entries) else {
      Issue.record("lifecycle association space was refused")
      return .infinity
    }
    let space = box.space
    var thread: UInt64 = 1_000
    func operation() -> Bool {
      thread &+= 1
      let key = UserTraceThreadKey(slot: 0, koid: thread)
      guard case .success(let installation) = world.lifecycle.install(
        thread: key, process: 9, ownerJob: 90, capacity: 64, space: space)
      else { return false }
      return world.lifecycle.withdraw(installation.token, space: space) != nil
    }
    for _ in 0..<history {
      guard operation() else { return .infinity }
    }
    let batch = 64
    var best = UInt64.max
    for _ in 0..<4 {
      let start = lifecycleBenchmarkNanoseconds()
      for _ in 0..<batch {
        guard operation() else { return .infinity }
      }
      best = min(best, lifecycleBenchmarkNanoseconds() - start)
    }
    #expect(world.liveObjectCount == 0)
    return Double(best) / Double(batch)
  }

  let small = try cost(entries: 4, history: 0)
  let large = try cost(entries: 65_536, history: 512)
  print("user trace object lifecycle: 4 slots \(small) ns/operation; 65,536 slots after 512 replacements \(large) ns/operation")
  #expect(large <= small * 8 + 20_000)
}
