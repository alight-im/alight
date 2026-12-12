import Testing

@testable import TarwinHV

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private final class DirectRouteStorage {
  let buffer: UnsafeMutableRawBufferPointer
  init?(byteCount: Int) {
    guard byteCount > 0 else { return nil }
    buffer = UnsafeMutableRawBufferPointer.allocate(
      byteCount: byteCount, alignment: max(16, GICv4DirectRoutes.storageAlignment))
  }
  deinit { buffer.deallocate() }
}

private struct DirectRouteFixture {
  var routes: GICv4DirectRoutes
  let storage: DirectRouteStorage
}

private func directRouteFixture(capacity: Int) -> DirectRouteFixture? {
  guard let bytes = GICv4DirectRoutes.storageBytes(capacity: capacity),
    let storage = DirectRouteStorage(byteCount: bytes),
    let routes = GICv4DirectRoutes(storage: storage.buffer, capacity: capacity)
  else { return nil }
  return DirectRouteFixture(routes: routes, storage: storage)
}

private final class DirectRouteQueueRecording {
  var batches: [GICv4CommandBatch] = []
  var publishResult = true
  var completionResult = true
}

private struct DirectRouteQueue: GICv4PhysicalCommandQueue {
  let recording: DirectRouteQueueRecording
  mutating func publish(_ batch: GICv4CommandBatch) -> Bool {
    guard recording.publishResult else { return false }
    recording.batches.append(batch)
    return true
  }
  mutating func waitForCompletion() -> Bool { recording.completionResult }
}

private struct DirectRouteAcceptingQueue: GICv4PhysicalCommandQueue {
  mutating func publish(_ batch: GICv4CommandBatch) -> Bool { true }
  mutating func waitForCompletion() -> Bool { true }
}

private func directRouteVpe(id: UInt16, cpu: UInt32 = 0) -> GICv4Vpe {
  var vpe = GICv4Vpe(id: id, doorbell: 9000 + UInt32(id))
  _ = vpe.mapped(cpu: cpu)
  return vpe
}

private func routeField(_ command: ItsCommand, _ word: Int, _ high: Int, _ low: Int) -> UInt64 {
  (command[word] >> UInt64(low)) & ((UInt64(1) << UInt64(high - low + 1)) &- 1)
}

@Test func directRouteStorageAdmitsOnlyAlignedPowerOfTwoCapacity() throws {
  #expect(GICv4DirectRoutes.storageBytes(capacity: 1) != nil)
  #expect(GICv4DirectRoutes.storageBytes(capacity: 2) != nil)
  #expect(GICv4DirectRoutes.storageBytes(capacity: 0) == nil)
  #expect(GICv4DirectRoutes.storageBytes(capacity: 3) == nil)
  #expect(GICv4DirectRoutes.storageBytes(capacity: 6) == nil)

  let bytes = try #require(GICv4DirectRoutes.storageBytes(capacity: 8))
  let storage = try #require(DirectRouteStorage(byteCount: bytes))
  #expect(GICv4DirectRoutes(storage: storage.buffer, capacity: 8) != nil)
  #expect(GICv4DirectRoutes(storage: storage.buffer, capacity: 7) == nil)

  let shortStorage = try #require(DirectRouteStorage(byteCount: bytes - 1))
  #expect(GICv4DirectRoutes(storage: shortStorage.buffer, capacity: 8) == nil)

  let misalignedAllocation = UnsafeMutableRawBufferPointer.allocate(
    byteCount: bytes + 1, alignment: 16)
  defer { misalignedAllocation.deallocate() }
  let misaligned = UnsafeMutableRawBufferPointer(
    start: misalignedAllocation.baseAddress?.advanced(by: 1), count: bytes)
  #expect(GICv4DirectRoutes(storage: misaligned, capacity: 8) == nil)
}

@Test func directRouteMappingOwnsOneDeviceEventKeyAtomically() throws {
  let fixture = try #require(directRouteFixture(capacity: 8))
  var routes = fixture.routes
  let recording = DirectRouteQueueRecording()
  var coordinator = GICv4DirectInjectionCoordinator(queue: DirectRouteQueue(recording: recording))
  let vpe = directRouteVpe(id: 7)

  let mapped = routes.mapRoute(
    device: 0xabcd, event: 5, vpeSlot: 3, vpe: vpe, intid: 8200, tableBits: 16,
    coordinator: &coordinator)
  #expect(mapped == .mapped)
  #expect(routes.routesInUse == 1 && routes.quarantinedRoutes == 0)
  let route = try #require(routes.route(device: 0xabcd, event: 5))
  #expect(route.vpeSlot == 3 && route.vpeID == 7 && route.intid == 8200)
  #expect(route.state == .direct)
  #expect(routes.route(vpeSlot: 3, intid: 8200)?.device == 0xabcd)
  #expect(routes.route(vpeSlot: 3, intid: 8200)?.event == 5)
  let batch = try #require(recording.batches.first)
  #expect(batch.count == 2)
  #expect(routeField(batch.commands[0], 0, 7, 0) == 0x2a)
  #expect(routeField(batch.commands[1], 1, 47, 32) == 7)

  // Both duplicate ownership and malformed target geometry refuse before
  // emitting another physical command.
  let published = recording.batches.count
  let duplicate = routes.mapRoute(
    device: 0xabcd, event: 5, vpeSlot: 4, vpe: vpe, intid: 8201, tableBits: 16,
    coordinator: &coordinator)
  let targetAlias = routes.mapRoute(
    device: 2, event: 1, vpeSlot: 3, vpe: vpe, intid: 8200, tableBits: 16,
    coordinator: &coordinator)
  let invalidWidth = routes.mapRoute(
    device: 2, event: 1, vpeSlot: 4, vpe: vpe, intid: 20_000, tableBits: 14,
    coordinator: &coordinator)
  let beyondArchitecturalSpace = routes.mapRoute(
    device: 2, event: 2, vpeSlot: 4, vpe: vpe, intid: 0x0100_0000, tableBits: 32,
    coordinator: &coordinator)
  let unmappedVpe = GICv4Vpe(id: 8, doorbell: 9008)
  let unmappedTarget = routes.mapRoute(
    device: 3, event: 1, vpeSlot: 4, vpe: unmappedVpe, intid: 8201, tableBits: 16,
    coordinator: &coordinator)
  #expect(duplicate == .duplicate)
  #expect(targetAlias == .targetInUse)
  #expect(invalidWidth == .invalid)
  #expect(beyondArchitecturalSpace == .invalid)
  #expect(unmappedTarget == .invalid)
  #expect(recording.batches.count == published && routes.routesInUse == 1)
}

@Test func directRouteMoveInvalidateAndDiscardFollowPhysicalCompletionOrder() throws {
  let fixture = try #require(directRouteFixture(capacity: 8))
  var routes = fixture.routes
  let recording = DirectRouteQueueRecording()
  var coordinator = GICv4DirectInjectionCoordinator(queue: DirectRouteQueue(recording: recording))
  let first = directRouteVpe(id: 7)
  let second = directRouteVpe(id: 9)

  #expect(
    routes.mapRoute(
      device: 0xabcd, event: 5, vpeSlot: 3, vpe: first, intid: 8200, tableBits: 16,
      coordinator: &coordinator) == .mapped)
  let moved = routes.moveRoute(
    device: 0xabcd, event: 5, vpeSlot: 6, vpe: second, coordinator: &coordinator)
  #expect(moved == .moved)
  #expect(routes.route(device: 0xabcd, event: 5)?.vpeID == 9)
  #expect(routes.route(device: 0xabcd, event: 5)?.vpeSlot == 6)
  #expect(routes.route(vpeSlot: 3, intid: 8200) == nil)
  #expect(routes.route(vpeSlot: 6, intid: 8200)?.device == 0xabcd)
  #expect(routeField(recording.batches[1].commands[0], 0, 7, 0) == 0x21)
  #expect(routeField(recording.batches[1].commands[1], 1, 47, 32) == 9)

  let invalidated = routes.invalidateRoute(
    device: 0xabcd, event: 5, coordinator: &coordinator)
  #expect(invalidated == .invalidated)
  #expect(routeField(recording.batches[2].commands[0], 0, 7, 0) == 0x0c)
  #expect(routeField(recording.batches[2].commands[1], 1, 47, 32) == 9)

  let discarded = routes.discardRoute(
    device: 0xabcd, event: 5, coordinator: &coordinator)
  #expect(discarded == .discarded)
  #expect(routeField(recording.batches[3].commands[0], 0, 7, 0) == 0x0f)
  #expect(routes.route(device: 0xabcd, event: 5) == nil)
  #expect(routes.route(vpeSlot: 6, intid: 8200) == nil)
  #expect(routes.routesInUse == 0)

  // Once DISCARD and VSYNC complete, the key is available to a later route
  // rather than being retained as machine history.
  let remapped = routes.mapRoute(
    device: 0xabcd, event: 5, vpeSlot: 3, vpe: first, intid: 8200, tableBits: 16,
    coordinator: &coordinator)
  #expect(remapped == .mapped)
}

@Test func directRouteFullTableRefusesNewKeysWithoutTouchingHardware() throws {
  let fixture = try #require(directRouteFixture(capacity: 1))
  var routes = fixture.routes
  let recording = DirectRouteQueueRecording()
  var coordinator = GICv4DirectInjectionCoordinator(queue: DirectRouteQueue(recording: recording))
  let vpe = directRouteVpe(id: 3)

  #expect(
    routes.mapRoute(
      device: 1, event: 1, vpeSlot: 0, vpe: vpe, intid: 8192, tableBits: 16,
      coordinator: &coordinator) == .mapped)
  let published = recording.batches.count
  let full = routes.mapRoute(
    device: 1, event: 2, vpeSlot: 0, vpe: vpe, intid: 8193, tableBits: 16,
    coordinator: &coordinator)
  #expect(full == .full)
  #expect(recording.batches.count == published && routes.routesInUse == 1)
}

@Test func directRoutePublicationFailureConsumesNoOwnership() throws {
  let fixture = try #require(directRouteFixture(capacity: 4))
  var routes = fixture.routes
  let recording = DirectRouteQueueRecording()
  recording.publishResult = false
  var coordinator = GICv4DirectInjectionCoordinator(queue: DirectRouteQueue(recording: recording))
  let vpe = directRouteVpe(id: 4)

  let unpublished = routes.mapRoute(
    device: 1, event: 2, vpeSlot: 0, vpe: vpe, intid: 8192, tableBits: 16,
    coordinator: &coordinator)
  #expect(unpublished == .rejected)
  #expect(!coordinator.completionEvidenceLost)
  #expect(routes.routesInUse == 0)
  #expect(routes.route(device: 1, event: 2) == nil)

  recording.publishResult = true
  let retry = routes.mapRoute(
    device: 1, event: 2, vpeSlot: 0, vpe: vpe, intid: 8192, tableBits: 16,
    coordinator: &coordinator)
  #expect(retry == .mapped)
}

@Test func directRouteUnknownCompletionQuarantinesUntilPhysicalReset() throws {
  let fixture = try #require(directRouteFixture(capacity: 4))
  var routes = fixture.routes
  let recording = DirectRouteQueueRecording()
  var coordinator = GICv4DirectInjectionCoordinator(queue: DirectRouteQueue(recording: recording))
  let vpe = directRouteVpe(id: 4)
  recording.completionResult = false

  let uncertain = routes.mapRoute(
    device: 1, event: 2, vpeSlot: 0, vpe: vpe, intid: 8192, tableBits: 16,
    coordinator: &coordinator)
  #expect(uncertain == .quarantined)
  #expect(coordinator.completionEvidenceLost)
  #expect(routes.routesInUse == 1 && routes.quarantinedRoutes == 1)
  #expect(routes.route(device: 1, event: 2)?.state == .quarantined)

  // While silicon state is unknown the key cannot be retargeted, discarded
  // or reused under a supposedly clean lifecycle.
  let duplicate = routes.mapRoute(
    device: 1, event: 2, vpeSlot: 0, vpe: vpe, intid: 8192, tableBits: 16,
    coordinator: &coordinator)
  let moved = routes.moveRoute(
    device: 1, event: 2, vpeSlot: 0, vpe: vpe, coordinator: &coordinator)
  let invalidated = routes.invalidateRoute(device: 1, event: 2, coordinator: &coordinator)
  let discarded = routes.discardRoute(device: 1, event: 2, coordinator: &coordinator)
  #expect(duplicate == .duplicate)
  #expect(moved == .rejected)
  #expect(invalidated == .rejected)
  #expect(discarded == .rejected)
  #expect(routes.quarantinedRoutes == 1)

  let prematureReset = routes.resetAfterPhysicalItsReset(routesDiscarded: false)
  #expect(!prematureReset)
  #expect(routes.quarantinedRoutes == 1)

  recording.completionResult = true
  #expect(coordinator.recoverAfterQueueReset(vPEsQuiesced: true))
  #expect(routes.resetAfterPhysicalItsReset(routesDiscarded: true))
  #expect(routes.routesInUse == 0 && routes.quarantinedRoutes == 0)
  let remapped = routes.mapRoute(
    device: 1, event: 2, vpeSlot: 0, vpe: vpe, intid: 8192, tableBits: 16,
    coordinator: &coordinator)
  #expect(remapped == .mapped)
}

@Test func directRouteMoveRefusesAnOccupiedTargetBeforeHardware() throws {
  let fixture = try #require(directRouteFixture(capacity: 8))
  var routes = fixture.routes
  let recording = DirectRouteQueueRecording()
  var coordinator = GICv4DirectInjectionCoordinator(queue: DirectRouteQueue(recording: recording))
  let first = directRouteVpe(id: 5)
  let second = directRouteVpe(id: 6)

  #expect(
    routes.mapRoute(
      device: 7, event: 8, vpeSlot: 1, vpe: first, intid: 8200, tableBits: 16,
      coordinator: &coordinator) == .mapped)
  #expect(
    routes.mapRoute(
      device: 9, event: 8, vpeSlot: 2, vpe: second, intid: 8200, tableBits: 16,
      coordinator: &coordinator) == .mapped)
  let published = recording.batches.count
  let moved = routes.moveRoute(
    device: 7, event: 8, vpeSlot: 2, vpe: second, coordinator: &coordinator)
  #expect(moved == .targetInUse)
  #expect(recording.batches.count == published)
  #expect(routes.route(device: 7, event: 8)?.vpeSlot == 1)
  #expect(routes.route(vpeSlot: 2, intid: 8200)?.device == 9)
}

@Test func directRouteMoveUnknownCompletionRetainsOldTargetAndQuarantines() throws {
  let fixture = try #require(directRouteFixture(capacity: 4))
  var routes = fixture.routes
  let recording = DirectRouteQueueRecording()
  var coordinator = GICv4DirectInjectionCoordinator(queue: DirectRouteQueue(recording: recording))
  let first = directRouteVpe(id: 5)
  let second = directRouteVpe(id: 6)

  #expect(
    routes.mapRoute(
      device: 7, event: 8, vpeSlot: 1, vpe: first, intid: 8200, tableBits: 16,
      coordinator: &coordinator) == .mapped)
  recording.completionResult = false
  let moved = routes.moveRoute(
    device: 7, event: 8, vpeSlot: 2, vpe: second, coordinator: &coordinator)
  #expect(moved == .quarantined)
  let route = try #require(routes.route(device: 7, event: 8))
  // The physical move may or may not have happened. Keeping the old target
  // with quarantined state is deliberately weaker evidence than claiming
  // either the old or new target is the proven direct-injection owner.
  #expect(route.vpeID == 5 && route.vpeSlot == 1 && route.state == .quarantined)
  #expect(routes.route(vpeSlot: 1, intid: 8200)?.state == .quarantined)
  #expect(routes.route(vpeSlot: 2, intid: 8200) == nil)
  #expect(routes.quarantinedRoutes == 1)
}

@Test func directRouteDiscardUnknownCompletionRetainsTheKey() throws {
  let fixture = try #require(directRouteFixture(capacity: 4))
  var routes = fixture.routes
  let recording = DirectRouteQueueRecording()
  var coordinator = GICv4DirectInjectionCoordinator(queue: DirectRouteQueue(recording: recording))
  let vpe = directRouteVpe(id: 5)

  #expect(
    routes.mapRoute(
      device: 7, event: 8, vpeSlot: 1, vpe: vpe, intid: 8200, tableBits: 16,
      coordinator: &coordinator) == .mapped)
  recording.completionResult = false
  let discarded = routes.discardRoute(device: 7, event: 8, coordinator: &coordinator)
  #expect(discarded == .quarantined)
  #expect(routes.route(device: 7, event: 8)?.state == .quarantined)
  #expect(routes.routesInUse == 1 && routes.quarantinedRoutes == 1)
}

@Test func directRouteRemovalRepairsProbeChainsWithoutRetainingHistory() throws {
  let fixture = try #require(directRouteFixture(capacity: 64))
  var routes = fixture.routes
  let recording = DirectRouteQueueRecording()
  var coordinator = GICv4DirectInjectionCoordinator(queue: DirectRouteQueue(recording: recording))
  let vpe = directRouteVpe(id: 11)

  for event in 0..<48 {
    let mapped = routes.mapRoute(
      device: 1, event: UInt32(event), vpeSlot: 0, vpe: vpe,
      intid: 8192 + UInt32(event), tableBits: 16, coordinator: &coordinator)
    #expect(mapped == .mapped)
  }
  for event in stride(from: 0, to: 48, by: 3) {
    let discarded = routes.discardRoute(
      device: 1, event: UInt32(event), coordinator: &coordinator)
    #expect(discarded == .discarded)
  }

  for event in 0..<48 {
    let present = routes.route(device: 1, event: UInt32(event)) != nil
    #expect(present == (event % 3 != 0))
    #expect((routes.route(vpeSlot: 0, intid: 8192 + UInt32(event)) != nil) == present)
  }

  // Insertions after removal reuse empty slots while the surviving collision
  // chains remain exactly searchable.
  for event in 100..<112 {
    let mapped = routes.mapRoute(
      device: 1, event: UInt32(event), vpeSlot: 0, vpe: vpe,
      intid: 8192 + UInt32(event), tableBits: 16, coordinator: &coordinator)
    #expect(mapped == .mapped)
  }
  for event in 0..<48 where event % 3 != 0 {
    #expect(routes.route(device: 1, event: UInt32(event))?.intid == 8192 + UInt32(event))
  }
  for event in 100..<112 {
    #expect(routes.route(device: 1, event: UInt32(event)) != nil)
    #expect(routes.route(vpeSlot: 0, intid: 8192 + UInt32(event))?.event == UInt32(event))
  }
  #expect(routes.routesInUse == 44)
}

private func directRouteClockNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// §1.3 scale evidence for physical-route ownership: hashing and dense
/// backward-shift repair make lookup, insertion and removal depend on the
/// machine-sized table load rather than on how many route generations or
/// physical commands came before. Tombstones are deliberately absent, so a
/// long-running machine does not turn every later device hotplug operation
/// into a scan over ancient history.
@Test func directRouteLifecycleCostDoesNotGrowWithHistory() throws {
  let capacity = 4096
  let fixture = try #require(directRouteFixture(capacity: capacity))
  var routes = fixture.routes
  var coordinator = GICv4DirectInjectionCoordinator(queue: DirectRouteAcceptingQueue())
  let vpe = directRouteVpe(id: 12)
  let liveCount = 2048
  var keys: [(device: UInt32, event: UInt32)] = []
  keys.reserveCapacity(liveCount)
  for ordinal in 0..<liveCount {
    let key = (device: UInt32(ordinal / 1024), event: UInt32(ordinal))
    keys.append(key)
    let mapped = routes.mapRoute(
      device: key.device, event: key.event, vpeSlot: 0, vpe: vpe,
      intid: 8192 + UInt32(ordinal % 8192), tableBits: 16,
      coordinator: &coordinator)
    #expect(mapped == .mapped)
  }

  let iterations = 3_000
  let batch = 300
  var batchTimes: [UInt64] = []
  var checksum: UInt64 = 0
  var failures = 0
  var start = directRouteClockNanoseconds()

  for iteration in 0..<iterations {
    let keyIndex = (iteration * 37 + 11) % liveCount
    let key = keys[keyIndex]
    guard let before = routes.route(device: key.device, event: key.event),
      routes.route(vpeSlot: 0, intid: before.intid)?.event == key.event,
      routes.discardRoute(device: key.device, event: key.event, coordinator: &coordinator)
        == .discarded,
      routes.mapRoute(
        device: key.device, event: key.event, vpeSlot: 0, vpe: vpe,
        intid: before.intid, tableBits: 16, coordinator: &coordinator) == .mapped
    else {
      failures += 1
      continue
    }
    checksum = checksum &+ UInt64(key.device) &+ UInt64(key.event) &+ UInt64(before.vpeID)
    if (iteration + 1) % batch == 0 {
      let end = directRouteClockNanoseconds()
      batchTimes.append(end - start)
      start = end
    }
  }

  #expect(failures == 0 && checksum != 0)
  print("gicv4-direct-route lifecycle batch times (ns per \(batch)): \(batchTimes)")
  let halves = batchTimes.count / 2
  let early = batchTimes[..<halves].sorted()[halves / 2]
  let late = batchTimes[halves...].sorted()[halves / 2]
  #expect(late <= max(early * 3, 300_000))
}
